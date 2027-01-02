import Foundation
import SQLCipher
import RecorderShared

/// Raw SQL operations backing `SemanticIndexer` (AI visual semantic indexing).
/// Mirrors the style of `FTSQueries`/`FrameQueries`: static functions taking a raw
/// `OpaquePointer` connection, called from `DatabaseManager` wrapper methods.
public enum SemanticIndexQueries {

    public struct PendingFrame: Sendable {
        public let frameID: Int64
        public let videoID: Int64
        public let frameIndexInSegment: Int
        public let createdAtMs: Int64
        public let bundleID: String?
        public let windowName: String?
        public let browserUrl: String?
        public let segmentID: Int64

        public init(
            frameID: Int64,
            videoID: Int64,
            frameIndexInSegment: Int,
            createdAtMs: Int64,
            bundleID: String?,
            windowName: String? = nil,
            browserUrl: String? = nil,
            segmentID: Int64 = 0
        ) {
            self.frameID = frameID
            self.videoID = videoID
            self.frameIndexInSegment = frameIndexInSegment
            self.createdAtMs = createdAtMs
            self.bundleID = bundleID
            self.windowName = windowName
            self.browserUrl = browserUrl
            self.segmentID = segmentID
        }
    }

    /// A frame that carries its own cloud description (see `selectDescribedFrames`).
    public struct DescribedFrame: Sendable, Equatable {
        public let frameID: Int64
        public let createdAtMs: Int64
        public let segmentID: Int64
        public let windowName: String?
        public let browserUrl: String?
    }

    /// When and where a described screen was, without its words.
    public struct DescribedContext: Sendable, Equatable {
        public let createdAtMs: Int64
        public let bundleID: String?
        public let windowName: String?
        public let browserUrl: String?
    }

    // MARK: - Selection

    /// Selects up to `limit` pending/retryable frames, never-tried (status 0) and handed back (5) ones first:
    /// those of the last days (status 0, then 5), then the older ones (status 0, then 5), then the retries (3),
    /// recent before older. Within a tier fewest retries first, newest first: when the day's requests run out,
    /// the screens closest to now are the ones to have. Excludes non-finalized (WAL-only) and redacted frames.
    ///
    /// The priority order is walked one tier at a time, each an ordered index seek
    /// (`idx_frame_semantic_queue`). As a single `ORDER BY CASE …` it read and sorted the whole
    /// backlog (hundreds of thousands of rows) on every batch.
    public static func selectPending(
        db: OpaquePointer,
        limit: Int,
        freshCutoffMs: Int64
    ) throws -> [PendingFrame] {
        try selectTiers(
            db: db, limit: limit, freshCutoffMs: freshCutoffMs,
            tiers: [(0, true), (5, true), (0, false), (5, false), (3, true), (3, false)])
    }

    /// The never-tried and handed-back frames of the last days alone, in the same order.
    public static func selectRecentPending(db: OpaquePointer, limit: Int, freshCutoffMs: Int64) throws -> [PendingFrame] {
        try selectTiers(db: db, limit: limit, freshCutoffMs: freshCutoffMs, tiers: [(0, true), (5, true)])
    }

    private static func selectTiers(
        db: OpaquePointer, limit: Int, freshCutoffMs: Int64, tiers: [(status: Int32, fresh: Bool)]
    ) throws -> [PendingFrame] {
        var results: [PendingFrame] = []
        guard limit > 0 else { return results }

        let fresh = try prepare(db, pendingTierSQL(createdAtComparison: ">="))
        defer { sqlite3_finalize(fresh) }
        let older = try prepare(db, pendingTierSQL(createdAtComparison: "<"))
        defer { sqlite3_finalize(older) }

        for tier in tiers {
            let statement = tier.fresh ? fresh : older
            for retryCount in 0..<maxSelectableRetryCount {
                sqlite3_reset(statement)
                sqlite3_bind_int(statement, 1, tier.status)
                sqlite3_bind_int(statement, 2, retryCount)
                sqlite3_bind_int64(statement, 3, freshCutoffMs)
                sqlite3_bind_int(statement, 4, Int32(limit - results.count))
                try appendRows(of: statement, db: db, to: &results)
                if results.count >= limit { return results }
            }
        }
        return results
    }

    /// Frames that have failed this many times are no longer selected.
    private static let maxSelectableRetryCount: Int32 = 3

    static func pendingTierSQL(createdAtComparison: String) -> String {
        """
        SELECT f.id, f.videoId, f.videoFrameIndex, f.createdAt, s.bundleID, s.windowName, s.browserUrl, f.segmentId
        FROM frame f
        JOIN segment s ON f.segmentId = s.id
        WHERE f.semanticStatus = ?1
          AND f.semanticRetryCount = ?2
          AND f.createdAt \(createdAtComparison) ?3
          AND f.encodedAt IS NOT NULL
          AND f.redactionReason IS NULL
        ORDER BY f.createdAt DESC
        LIMIT ?4;
        """
    }

    private static func prepare(_ db: OpaquePointer, _ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            sqlite3_finalize(statement)
            throw DatabaseError.queryFailed(query: sql, underlying: String(cString: sqlite3_errmsg(db)))
        }
        return statement
    }

    private static func appendRows(
        of statement: OpaquePointer,
        db: OpaquePointer,
        to results: inout [PendingFrame]
    ) throws {
        var code = sqlite3_step(statement)
        while code == SQLITE_ROW {
            let frameID = sqlite3_column_int64(statement, 0)
            let videoID = sqlite3_column_int64(statement, 1)
            let frameIndex = Int(sqlite3_column_int64(statement, 2))
            let createdAt = sqlite3_column_int64(statement, 3)
            let bundleID = sqlite3_column_text(statement, 4).map { String(cString: $0) }
            let windowName = sqlite3_column_text(statement, 5).map { String(cString: $0) }
            let browserUrl = sqlite3_column_text(statement, 6).map { String(cString: $0) }
            let segmentID = sqlite3_column_int64(statement, 7)
            results.append(PendingFrame(
                frameID: frameID,
                videoID: videoID,
                frameIndexInSegment: frameIndex,
                createdAtMs: createdAt,
                bundleID: bundleID,
                windowName: windowName,
                browserUrl: browserUrl,
                segmentID: segmentID
            ))
            code = sqlite3_step(statement)
        }
        guard code == SQLITE_DONE else {
            throw DatabaseError.queryFailed(query: "selectPending", underlying: String(cString: sqlite3_errmsg(db)))
        }
    }

    /// Selects newly OCR'd frames (semanticStatus = 0) for Stage 1 fast on-device baseline indexing.
    public static func selectPendingBaseline(
        db: OpaquePointer,
        limit: Int
    ) throws -> [PendingFrame] {
        let sql = """
            SELECT f.id, f.videoId, f.videoFrameIndex, f.createdAt, s.bundleID, s.windowName, s.browserUrl
            FROM frame f
            JOIN segment s ON f.segmentId = s.id
            WHERE f.semanticStatus = 0
              AND f.encodedAt IS NOT NULL
              AND f.redactionReason IS NULL
            ORDER BY f.createdAt DESC
            LIMIT ?;
            """

        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }

        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw DatabaseError.queryFailed(query: sql, underlying: String(cString: sqlite3_errmsg(db)))
        }

        sqlite3_bind_int(statement, 1, Int32(limit))

        var results: [PendingFrame] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let frameID = sqlite3_column_int64(statement, 0)
            let videoID = sqlite3_column_int64(statement, 1)
            let frameIndex = Int(sqlite3_column_int64(statement, 2))
            let createdAt = sqlite3_column_int64(statement, 3)
            let bundleID = sqlite3_column_text(statement, 4).map { String(cString: $0) }
            let windowName = sqlite3_column_text(statement, 5).map { String(cString: $0) }
            let browserUrl = sqlite3_column_text(statement, 6).map { String(cString: $0) }
            results.append(PendingFrame(
                frameID: frameID,
                videoID: videoID,
                frameIndexInSegment: frameIndex,
                createdAtMs: createdAt,
                bundleID: bundleID,
                windowName: windowName,
                browserUrl: browserUrl
            ))
        }
        return results
    }

    // MARK: - Status updates

    public static func markSkipped(db: OpaquePointer, frameIDs: [Int64]) throws {
        try updateStatus(db: db, frameIDs: frameIDs, status: 4, incrementRetry: false)
    }

    /// Marks frames failed. When `permanently` is false, mirrors `markRetryPending`'s retry-cap
    /// guard: without it, a frame that fails 3 times sits at status 3 with
    /// `semanticRetryCount >= 3` forever — excluded by `selectPending`'s `semanticRetryCount < 3`
    /// filter, so it's never retried AND never surfaces as failed. Silent, permanent limbo.
    public static func markFailed(db: OpaquePointer, frameIDs: [Int64], permanently: Bool) throws {
        guard !frameIDs.isEmpty else { return }
        if permanently {
            try updateStatus(db: db, frameIDs: frameIDs, status: 8, incrementRetry: true)
            return
        }

        let placeholders = frameIDs.map { _ in "?" }.joined(separator: ",")
        let sql = """
            UPDATE frame
            SET semanticRetryCount = semanticRetryCount + 1,
                semanticStatus = CASE WHEN semanticRetryCount + 1 >= 3 THEN 8 ELSE 3 END
            WHERE id IN (\(placeholders));
            """

        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }

        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw DatabaseError.queryFailed(query: sql, underlying: String(cString: sqlite3_errmsg(db)))
        }
        for (offset, frameID) in frameIDs.enumerated() {
            sqlite3_bind_int64(statement, Int32(1 + offset), frameID)
        }
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw DatabaseError.queryFailed(query: sql, underlying: String(cString: sqlite3_errmsg(db)))
        }
    }

    /// Resets frames back to pending WITHOUT incrementing the retry counter — for lane/API-wide
    /// transient failures (429 rate limits, 5xx, transport errors) that say nothing about
    /// whether these particular frames are processable. Using `markFailed` here would burn
    /// through the 3-attempt cap on failures that have nothing to do with the frame itself,
    /// permanently stranding frames that just had the bad luck to be in-flight during a blip.
    public static func markTransientRetry(db: OpaquePointer, frameIDs: [Int64]) throws {
        guard !frameIDs.isEmpty else { return }
        let placeholders = frameIDs.map { _ in "?" }.joined(separator: ",")
        // Frames that already hold a baseline description go back to 5, not 0. Status 0 sends them through
        // `processBaselineStage` again (Apple FM call, entity harvest, sessionizer, embedding) and overwrites the
        // baseline row — pure waste, and it happened for every frame of every failed request.
        let sql = """
            UPDATE frame
            SET semanticStatus = CASE
                WHEN EXISTS (SELECT 1 FROM semantic_doc_frame d WHERE d.frameId = frame.id) THEN 5
                ELSE 0 END
            WHERE id IN (\(placeholders));
            """
        try execute(db: db, sql: sql, int64Params: frameIDs)
    }

    /// Resets a frame back to pending (e.g. an unparsed image in an otherwise-successful batch)
    /// UNLESS this exhausts the retry cap, in which case it's marked permanently failed (8)
    /// instead. Without this, a frame that keeps failing to parse would sit at status 0 with
    /// `semanticRetryCount >= 3` forever — invisible to the `semanticRetryCount < 3` selection
    /// filter, so it's never retried AND never counted as failed. Silent, permanent limbo.
    public static func markRetryPending(db: OpaquePointer, frameIDs: [Int64]) throws {
        guard !frameIDs.isEmpty else { return }
        let placeholders = frameIDs.map { _ in "?" }.joined(separator: ",")
        let sql = """
            UPDATE frame
            SET semanticRetryCount = semanticRetryCount + 1,
                semanticStatus = CASE
                    WHEN semanticRetryCount + 1 >= 3 THEN 8
                    WHEN EXISTS (SELECT 1 FROM semantic_doc_frame d WHERE d.frameId = frame.id) THEN 5
                    ELSE 0 END
            WHERE id IN (\(placeholders));
            """

        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }

        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw DatabaseError.queryFailed(query: sql, underlying: String(cString: sqlite3_errmsg(db)))
        }
        for (offset, frameID) in frameIDs.enumerated() {
            sqlite3_bind_int64(statement, Int32(1 + offset), frameID)
        }
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw DatabaseError.queryFailed(query: sql, underlying: String(cString: sqlite3_errmsg(db)))
        }
    }

    private static func updateStatus(
        db: OpaquePointer,
        frameIDs: [Int64],
        status: Int,
        incrementRetry: Bool
    ) throws {
        guard !frameIDs.isEmpty else { return }
        let placeholders = frameIDs.map { _ in "?" }.joined(separator: ",")
        let retryClause = incrementRetry ? ", semanticRetryCount = semanticRetryCount + 1" : ""
        let sql = "UPDATE frame SET semanticStatus = ?\(retryClause) WHERE id IN (\(placeholders));"

        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }

        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw DatabaseError.queryFailed(query: sql, underlying: String(cString: sqlite3_errmsg(db)))
        }

        sqlite3_bind_int(statement, 1, Int32(status))
        for (offset, frameID) in frameIDs.enumerated() {
            sqlite3_bind_int64(statement, Int32(2 + offset), frameID)
        }

        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw DatabaseError.queryFailed(query: sql, underlying: String(cString: sqlite3_errmsg(db)))
        }
    }

    /// Writes a completed description: inserts into `semanticRanking` (FTS5), links it via
    /// `semantic_doc_frame`, and marks the frame completed. Deletes any prior description first
    /// (idempotent re-index, e.g. after a manual reprocess).
    ///
    /// Wrapped in a transaction (matching `MigrationRunner`'s pattern) — this is 4 sequential
    /// statements, and a mid-sequence failure (WAL busy, disk full) without a rollback path
    /// would otherwise be able to leave an orphaned `semanticRanking` row (invisible to search,
    /// permanently un-reclaimable since `deleteDescriptions` finds rows via the very link table
    /// that failed to insert) or a frame that's searchable but stuck at a non-completed status
    /// (re-selected and re-billed against the daily budget forever).
    public static func writeDescription(
        db: OpaquePointer,
        frameID: Int64,
        description: String,
        indexedAtMs: Int64,
        isCopy: Bool = false
    ) throws {
        try execute(db: db, sql: "BEGIN IMMEDIATE TRANSACTION;", int64Params: [])
        do {
            try writeDescriptionUnguarded(db: db, frameID: frameID, description: description, indexedAtMs: indexedAtMs, isCopy: isCopy)
            try execute(db: db, sql: "COMMIT;", int64Params: [])
        } catch {
            try? execute(db: db, sql: "ROLLBACK;", int64Params: [])
            throw error
        }
    }

    private static func writeDescriptionUnguarded(
        db: OpaquePointer,
        frameID: Int64,
        description: String,
        indexedAtMs: Int64,
        isCopy: Bool
    ) throws {
        try deleteDescriptions(db: db, frameIDs: [frameID])

        let insertSQL = "INSERT INTO semanticRanking (description) VALUES (?);"
        var insertStatement: OpaquePointer?
        defer { sqlite3_finalize(insertStatement) }

        guard sqlite3_prepare_v2(db, insertSQL, -1, &insertStatement, nil) == SQLITE_OK else {
            throw DatabaseError.queryFailed(query: insertSQL, underlying: String(cString: sqlite3_errmsg(db)))
        }
        let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(insertStatement, 1, description, -1, SQLITE_TRANSIENT)

        guard sqlite3_step(insertStatement) == SQLITE_DONE else {
            throw DatabaseError.queryFailed(query: insertSQL, underlying: String(cString: sqlite3_errmsg(db)))
        }
        let docid = sqlite3_last_insert_rowid(db)

        let linkSQL = "INSERT INTO semantic_doc_frame (docid, frameId, createdAt) VALUES (?, ?, ?);"
        var linkStatement: OpaquePointer?
        defer { sqlite3_finalize(linkStatement) }

        guard sqlite3_prepare_v2(db, linkSQL, -1, &linkStatement, nil) == SQLITE_OK else {
            throw DatabaseError.queryFailed(query: linkSQL, underlying: String(cString: sqlite3_errmsg(db)))
        }
        sqlite3_bind_int64(linkStatement, 1, docid)
        sqlite3_bind_int64(linkStatement, 2, frameID)
        sqlite3_bind_int64(linkStatement, 3, indexedAtMs)

        guard sqlite3_step(linkStatement) == SQLITE_DONE else {
            throw DatabaseError.queryFailed(query: linkSQL, underlying: String(cString: sqlite3_errmsg(db)))
        }

        // A copy has no time of its own: that is what keeps it from being copied again, or taken for a label.
        let updateSQL = "UPDATE frame SET semanticStatus = 2, semanticIndexedAt = ? WHERE id = ?;"
        var updateStatement: OpaquePointer?
        defer { sqlite3_finalize(updateStatement) }

        guard sqlite3_prepare_v2(db, updateSQL, -1, &updateStatement, nil) == SQLITE_OK else {
            throw DatabaseError.queryFailed(query: updateSQL, underlying: String(cString: sqlite3_errmsg(db)))
        }
        if isCopy { sqlite3_bind_null(updateStatement, 1) } else { sqlite3_bind_int64(updateStatement, 1, indexedAtMs) }
        sqlite3_bind_int64(updateStatement, 2, frameID)

        guard sqlite3_step(updateStatement) == SQLITE_DONE else {
            throw DatabaseError.queryFailed(query: updateSQL, underlying: String(cString: sqlite3_errmsg(db)))
        }
        // Deleted while the words were being made: keep none of them.
        guard sqlite3_changes(db) > 0 else {
            throw DatabaseError.queryFailed(query: updateSQL, underlying: "The frame is gone")
        }
    }

    /// Writes a Stage 1 baseline description (from on-device Apple Foundation Models):
    /// inserts into `semanticRanking` (FTS5), links via `semantic_doc_frame`, and marks the frame
    /// with `semanticStatus = 5` (Baseline Indexed), keeping it eligible for Stage 2 deep visual upgrade.
    public static func writeBaselineDescription(
        db: OpaquePointer,
        frameID: Int64,
        description: String,
        indexedAtMs: Int64
    ) throws {
        try execute(db: db, sql: "BEGIN IMMEDIATE TRANSACTION;", int64Params: [])
        do {
            try writeBaselineDescriptionUnguarded(db: db, frameID: frameID, description: description, indexedAtMs: indexedAtMs)
            try execute(db: db, sql: "COMMIT;", int64Params: [])
        } catch {
            try? execute(db: db, sql: "ROLLBACK;", int64Params: [])
            throw error
        }
    }

    private static func writeBaselineDescriptionUnguarded(
        db: OpaquePointer,
        frameID: Int64,
        description: String,
        indexedAtMs: Int64
    ) throws {
        try deleteDescriptions(db: db, frameIDs: [frameID])

        let insertSQL = "INSERT INTO semanticRanking (description) VALUES (?);"
        var insertStatement: OpaquePointer?
        defer { sqlite3_finalize(insertStatement) }

        guard sqlite3_prepare_v2(db, insertSQL, -1, &insertStatement, nil) == SQLITE_OK else {
            throw DatabaseError.queryFailed(query: insertSQL, underlying: String(cString: sqlite3_errmsg(db)))
        }
        let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(insertStatement, 1, description, -1, SQLITE_TRANSIENT)

        guard sqlite3_step(insertStatement) == SQLITE_DONE else {
            throw DatabaseError.queryFailed(query: insertSQL, underlying: String(cString: sqlite3_errmsg(db)))
        }
        let docid = sqlite3_last_insert_rowid(db)

        let linkSQL = "INSERT INTO semantic_doc_frame (docid, frameId, createdAt) VALUES (?, ?, ?);"
        var linkStatement: OpaquePointer?
        defer { sqlite3_finalize(linkStatement) }

        guard sqlite3_prepare_v2(db, linkSQL, -1, &linkStatement, nil) == SQLITE_OK else {
            throw DatabaseError.queryFailed(query: linkSQL, underlying: String(cString: sqlite3_errmsg(db)))
        }
        sqlite3_bind_int64(linkStatement, 1, docid)
        sqlite3_bind_int64(linkStatement, 2, frameID)
        sqlite3_bind_int64(linkStatement, 3, indexedAtMs)

        guard sqlite3_step(linkStatement) == SQLITE_DONE else {
            throw DatabaseError.queryFailed(query: linkSQL, underlying: String(cString: sqlite3_errmsg(db)))
        }

        let updateSQL = "UPDATE frame SET semanticStatus = 5, semanticIndexedAt = ? WHERE id = ?;"
        var updateStatement: OpaquePointer?
        defer { sqlite3_finalize(updateStatement) }

        guard sqlite3_prepare_v2(db, updateSQL, -1, &updateStatement, nil) == SQLITE_OK else {
            throw DatabaseError.queryFailed(query: updateSQL, underlying: String(cString: sqlite3_errmsg(db)))
        }
        sqlite3_bind_int64(updateStatement, 1, indexedAtMs)
        sqlite3_bind_int64(updateStatement, 2, frameID)

        guard sqlite3_step(updateStatement) == SQLITE_DONE else {
            throw DatabaseError.queryFailed(query: updateSQL, underlying: String(cString: sqlite3_errmsg(db)))
        }
    }

    /// Retrieves extracted OCR text for a frame (from `searchRanking_content` via `doc_segment`).
    public static func getOCRTextForFrame(
        db: OpaquePointer,
        frameID: Int64
    ) throws -> (mainText: String, chromeText: String?, title: String?)? {
        let sql = """
            SELECT sc.c0, sc.c1, sc.c2
            FROM doc_segment ds
            JOIN searchRanking_content sc ON ds.docid = sc.id
            WHERE ds.frameId = ?;
            """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }

        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw DatabaseError.queryFailed(query: sql, underlying: String(cString: sqlite3_errmsg(db)))
        }
        sqlite3_bind_int64(statement, 1, frameID)

        guard sqlite3_step(statement) == SQLITE_ROW else {
            return nil
        }
        let mainText = getTextOrEmpty(statement, 0)
        let chromeText = getTextOrNil(statement, 1)
        let title = getTextOrNil(statement, 2)
        return (mainText: mainText, chromeText: chromeText, title: title)
    }

    // MARK: - Reuse candidates (SemanticIndexGate)

    /// Frames of one app that the cloud model described itself, nearest in time to `aroundMs`.
    ///
    /// Status 2 alone does not prove that: near-identical siblings and reused descriptions are copies with the same
    /// status. The proof is the time of its own description and an answered request that carried the frame, sent within
    /// the minutes before it. Copies have no time, and are left out before the limit: they must not crowd out the
    /// screens they were copied from.
    static let describedFramesSQL = """
        SELECT f.id, f.createdAt, f.segmentId, s.windowName, s.browserUrl
        FROM segment s
        JOIN frame f ON f.segmentId = s.id
        WHERE s.bundleID = ?1
          AND s.startDate BETWEEN ?2 - ?3 - 86400000 AND ?2 + ?3
          AND f.createdAt BETWEEN ?2 - ?3 AND ?2 + ?3
          AND f.semanticStatus = 2
          AND f.redactionReason IS NULL
          AND f.semanticIndexedAt IS NOT NULL
          AND EXISTS (
              SELECT 1 FROM semantic_index_requests r
              WHERE r.requestedAt BETWEEN f.semanticIndexedAt - 600000 AND f.semanticIndexedAt
                AND r.status IN ('success', 'partial')
                AND r.lane != 'search'
                AND INSTR(',' || TRIM(r.frameIds, '[]') || ',', ',' || f.id || ',') > 0
          )
        ORDER BY ABS(f.createdAt - ?2)
        LIMIT ?4;
        """

    public static func selectDescribedFrames(
        db: OpaquePointer,
        bundleID: String,
        aroundMs: Int64,
        spanMs: Int64,
        limit: Int
    ) throws -> [DescribedFrame] {
        let statement = try prepare(db, describedFramesSQL)
        defer { sqlite3_finalize(statement) }
        let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, 1, bundleID, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int64(statement, 2, aroundMs)
        sqlite3_bind_int64(statement, 3, spanMs)
        sqlite3_bind_int(statement, 4, Int32(limit))

        var results: [DescribedFrame] = []
        var code = sqlite3_step(statement)
        while code == SQLITE_ROW {
            results.append(DescribedFrame(
                frameID: sqlite3_column_int64(statement, 0),
                createdAtMs: sqlite3_column_int64(statement, 1),
                segmentID: sqlite3_column_int64(statement, 2),
                windowName: getTextOrNil(statement, 3),
                browserUrl: getTextOrNil(statement, 4)
            ))
            code = sqlite3_step(statement)
        }
        guard code == SQLITE_DONE else {
            throw DatabaseError.queryFailed(query: "selectDescribedFrames", underlying: String(cString: sqlite3_errmsg(db)))
        }
        return results
    }

    public static func getDescription(db: OpaquePointer, frameID: Int64) throws -> String? {
        let statement = try prepare(db, """
            SELECT c.c0 FROM semantic_doc_frame d
            JOIN semanticRanking_content c ON c.id = d.docid
            WHERE d.frameId = ?;
            """)
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, frameID)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return getTextOrNil(statement, 0)
    }

    /// Deletes semantic descriptions for the given frames (retention cleanup, or reprocess-before-rewrite).
    public static func deleteDescriptions(db: OpaquePointer, frameIDs: [Int64]) throws {
        guard !frameIDs.isEmpty else { return }
        let placeholders = frameIDs.map { _ in "?" }.joined(separator: ",")

        let deleteRankingSQL = """
            DELETE FROM semanticRanking WHERE rowid IN (
                SELECT docid FROM semantic_doc_frame WHERE frameId IN (\(placeholders))
            );
            """
        try execute(db: db, sql: deleteRankingSQL, int64Params: frameIDs)

        let deleteLinkSQL = "DELETE FROM semantic_doc_frame WHERE frameId IN (\(placeholders));"
        try execute(db: db, sql: deleteLinkSQL, int64Params: frameIDs)
    }

    // MARK: - Budget tracking

    public static func recordDispatch(
        db: OpaquePointer,
        frameIDs: [Int64],
        lane: String,
        requestedAtMs: Int64,
        batchTarget: Int? = nil,
        arm: String? = nil
    ) throws -> Int64 {
        let sql = """
            INSERT INTO semantic_index_requests (requestedAt, frameIds, frameCount, lane, status, batchTarget, arm)
            VALUES (?, ?, ?, ?, 'dispatched', ?, ?);
            """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }

        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw DatabaseError.queryFailed(query: sql, underlying: String(cString: sqlite3_errmsg(db)))
        }

        let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        let frameIdsJSON = "[\(frameIDs.map(String.init).joined(separator: ","))]"

        sqlite3_bind_int64(statement, 1, requestedAtMs)
        sqlite3_bind_text(statement, 2, frameIdsJSON, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int(statement, 3, Int32(frameIDs.count))
        sqlite3_bind_text(statement, 4, lane, -1, SQLITE_TRANSIENT)
        if let batchTarget {
            sqlite3_bind_int(statement, 5, Int32(batchTarget))
        } else {
            sqlite3_bind_null(statement, 5)
        }
        bindTextOrNull(statement, 6, arm)

        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw DatabaseError.queryFailed(query: sql, underlying: String(cString: sqlite3_errmsg(db)))
        }
        return sqlite3_last_insert_rowid(db)
    }

    /// Per-request telemetry written alongside the outcome (all optional, best-effort).
    public struct RequestTelemetry: Sendable {
        public var bodyBytes: Int?
        public var promptTokens: Int?
        public var completionTokens: Int?
        public var finishReason: String?
        public var latencyMs: Int?
        public var parsedCount: Int?
        public var contentEmpty: Bool?
        public var errorKind: String?

        public init(
            bodyBytes: Int? = nil, promptTokens: Int? = nil, completionTokens: Int? = nil,
            finishReason: String? = nil, latencyMs: Int? = nil, parsedCount: Int? = nil,
            contentEmpty: Bool? = nil, errorKind: String? = nil
        ) {
            self.bodyBytes = bodyBytes
            self.promptTokens = promptTokens
            self.completionTokens = completionTokens
            self.finishReason = finishReason
            self.latencyMs = latencyMs
            self.parsedCount = parsedCount
            self.contentEmpty = contentEmpty
            self.errorKind = errorKind
        }
    }

    public static func updateRequestTelemetry(
        db: OpaquePointer,
        requestRowID: Int64,
        telemetry: RequestTelemetry
    ) throws {
        let sql = """
            UPDATE semantic_index_requests
            SET bodyBytes = ?, promptTokens = ?, completionTokens = ?, finishReason = ?,
                latencyMs = ?, parsedCount = ?, contentEmpty = ?, errorKind = ?
            WHERE id = ?;
            """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw DatabaseError.queryFailed(query: sql, underlying: String(cString: sqlite3_errmsg(db)))
        }
        func bindInt(_ index: Int32, _ value: Int?) {
            if let value { sqlite3_bind_int64(statement, index, Int64(value)) } else { sqlite3_bind_null(statement, index) }
        }
        bindInt(1, telemetry.bodyBytes)
        bindInt(2, telemetry.promptTokens)
        bindInt(3, telemetry.completionTokens)
        bindTextOrNull(statement, 4, telemetry.finishReason)
        bindInt(5, telemetry.latencyMs)
        bindInt(6, telemetry.parsedCount)
        bindInt(7, telemetry.contentEmpty.map { $0 ? 1 : 0 })
        bindTextOrNull(statement, 8, telemetry.errorKind)
        sqlite3_bind_int64(statement, 9, requestRowID)
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw DatabaseError.queryFailed(query: sql, underlying: String(cString: sqlite3_errmsg(db)))
        }
    }

    /// One finished visual-indexing request, as the batch-size controller needs it when it reseeds after a restart.
    public struct RecentRequestOutcome: Sendable {
        public let requestedAtMs: Int64
        public let status: String
        public let frameCount: Int
        public let batchTarget: Int?
        public let arm: String?
        public let finishReason: String?
        public let parsedCount: Int?
        public let httpStatus: Int?
        public let errorKind: String?
    }

    /// Newest-first finished (non-cancelled, non-dispatched) visual-indexing requests that carry an `arm`.
    public static func recentArmedRequests(db: OpaquePointer, limit: Int) throws -> [RecentRequestOutcome] {
        let sql = """
            SELECT requestedAt, status, frameCount, batchTarget, arm, finishReason, parsedCount, httpStatus, errorKind
            FROM semantic_index_requests
            WHERE lane != 'search' AND arm IS NOT NULL AND arm NOT LIKE 'apple-cloud%' AND status NOT IN ('cancelled', 'dispatched')
            ORDER BY id DESC
            LIMIT ?;
            """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw DatabaseError.queryFailed(query: sql, underlying: String(cString: sqlite3_errmsg(db)))
        }
        sqlite3_bind_int(statement, 1, Int32(limit))
        func optInt(_ i: Int32) -> Int? { sqlite3_column_type(statement, i) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(statement, i)) }
        func optText(_ i: Int32) -> String? { sqlite3_column_text(statement, i).map { String(cString: $0) } }
        var rows: [RecentRequestOutcome] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            rows.append(RecentRequestOutcome(
                requestedAtMs: sqlite3_column_int64(statement, 0),
                status: optText(1) ?? "",
                frameCount: Int(sqlite3_column_int64(statement, 2)),
                batchTarget: optInt(3),
                arm: optText(4),
                finishReason: optText(5),
                parsedCount: optInt(6),
                httpStatus: optInt(7),
                errorKind: optText(8)
            ))
        }
        return rows
    }

    /// Completed (HTTP 200) visual-indexing requests today. Shown next to the attempt count so the effect of
    /// failed attempts on the shared provider allowance can be seen.
    public static func countVisualIndexingCompletionsToday(db: OpaquePointer, utcDayStartMs: Int64) throws -> Int {
        let sql = "SELECT COUNT(*) FROM semantic_index_requests WHERE requestedAt >= ? AND lane != 'search' AND status IN ('success', 'partial') AND IFNULL(arm, '') NOT LIKE 'apple-cloud%';"
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw DatabaseError.queryFailed(query: sql, underlying: String(cString: sqlite3_errmsg(db)))
        }
        sqlite3_bind_int64(statement, 1, utcDayStartMs)
        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw DatabaseError.queryFailed(query: sql, underlying: "No result row")
        }
        return Int(sqlite3_column_int64(statement, 0))
    }

    // MARK: - Spreading and the sweep

    static let describedSinceSQL = """
        SELECT f.createdAt, s.bundleID, s.windowName, s.browserUrl
        FROM frame f
        JOIN segment s ON f.segmentId = s.id
        WHERE f.semanticStatus = 2 AND f.semanticRetryCount IN (0, 1, 2) AND f.createdAt >= ?1;
        """

    /// Every screen since `sinceMs` that has a cloud description, its own or a copy.
    public static func describedContexts(db: OpaquePointer, sinceMs: Int64) throws -> [DescribedContext] {
        let statement = try prepare(db, describedSinceSQL)
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, sinceMs)
        var results: [DescribedContext] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            results.append(DescribedContext(
                createdAtMs: sqlite3_column_int64(statement, 0), bundleID: getTextOrNil(statement, 1),
                windowName: getTextOrNil(statement, 2), browserUrl: getTextOrNil(statement, 3)))
        }
        return results
    }

    /// Answered requests after row `after` (oldest first), or before row `before` (newest first), with their frames.
    public static func answeredRequests(
        db: OpaquePointer, after: Int64?, before: Int64?, limit: Int
    ) throws -> [(row: Int64, frameIDs: [Int64])] {
        let statement = try prepare(db, """
            SELECT id, frameIds FROM semantic_index_requests
            WHERE id \(after == nil ? "<" : ">") ?1 AND status IN ('success', 'partial') AND lane != 'search'
            ORDER BY id \(after == nil ? "DESC" : "ASC") LIMIT ?2;
            """)
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, after ?? before ?? Int64.max)
        sqlite3_bind_int(statement, 2, Int32(limit))
        var rows: [(row: Int64, frameIDs: [Int64])] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let ids = getTextOrEmpty(statement, 1).split { !$0.isNumber }.compactMap { Int64($0) }
            rows.append((sqlite3_column_int64(statement, 0), ids))
        }
        return rows
    }

    /// App and time of those of these frames that have a description.
    public static func describedTimes(db: OpaquePointer, frameIDs: [Int64]) throws -> [(bundleID: String, createdAtMs: Int64)] {
        guard !frameIDs.isEmpty else { return [] }
        let statement = try prepare(db, """
            SELECT s.bundleID, f.createdAt FROM frame f JOIN segment s ON f.segmentId = s.id
            WHERE f.semanticStatus = 2 AND f.id IN (\(frameIDs.map(String.init).joined(separator: ",")));
            """)
        defer { sqlite3_finalize(statement) }
        var results: [(bundleID: String, createdAtMs: Int64)] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            results.append((getTextOrEmpty(statement, 0), sqlite3_column_int64(statement, 1)))
        }
        return results
    }

    static let waitingNearSQL = """
        SELECT f.id, f.videoId, f.videoFrameIndex, f.createdAt, s.bundleID, s.windowName, s.browserUrl, f.segmentId
        FROM segment s
        JOIN frame f ON f.segmentId = s.id
        WHERE s.bundleID = ?1
          AND s.startDate BETWEEN ?2 - 86400000 AND ?3
          AND f.createdAt BETWEEN ?2 AND ?3
          AND (f.createdAt, f.id) < (?4, ?5)
          AND f.semanticStatus IN (0, 3, 5)
          AND f.semanticRetryCount < 3
          AND f.encodedAt IS NOT NULL
          AND f.redactionReason IS NULL
        ORDER BY f.createdAt DESC, f.id DESC
        LIMIT ?6;
        """

    /// Waiting frames of one app between two times, newest first, after the one at `before`.
    public static func selectWaiting(
        db: OpaquePointer, bundleID: String, fromMs: Int64, toMs: Int64, before: (createdAtMs: Int64, frameID: Int64), limit: Int
    ) throws -> [PendingFrame] {
        let statement = try prepare(db, waitingNearSQL)
        defer { sqlite3_finalize(statement) }
        let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, 1, bundleID, -1, SQLITE_TRANSIENT)
        for (index, value) in [fromMs, toMs, before.createdAtMs, before.frameID, Int64(limit)].enumerated() {
            sqlite3_bind_int64(statement, Int32(2 + index), value)
        }
        var results: [PendingFrame] = []
        try appendRows(of: statement, db: db, to: &results)
        return results
    }

    /// A request that sent nothing after all, so that it does not count against the day.
    public static func deleteRequest(db: OpaquePointer, requestRowID: Int64) throws {
        try execute(db: db, sql: "DELETE FROM semantic_index_requests WHERE id = ?;", int64Params: [requestRowID])
    }

    /// Screens sent to be described and screens that got an earlier description, since `sinceMs`.
    public static func sentAndReused(db: OpaquePointer, sinceMs: Int64) throws -> (sent: Int, reused: Int) {
        func sum(_ sql: String) throws -> Int {
            let statement = try prepare(db, sql)
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, sinceMs)
            guard sqlite3_step(statement) == SQLITE_ROW else {
                throw DatabaseError.queryFailed(query: sql, underlying: String(cString: sqlite3_errmsg(db)))
            }
            return Int(sqlite3_column_int64(statement, 0))
        }
        return (
            try sum("SELECT IFNULL(SUM(frameCount), 0) FROM semantic_index_requests WHERE requestedAt >= ?1 AND lane NOT IN ('search', 'copy') AND status != 'cancelled';"),
            try sum("SELECT IFNULL(SUM(json_extract(metadata, '$.frames')), 0) FROM daily_metrics WHERE metricType = 'semantic_index_reused' AND timestamp >= ?1;"))
    }

    // MARK: - Apple's cloud

    /// The name Apple's requests have in this table, so that they count against a budget of their own.
    public static let appleArm = "apple-cloud"
    /// Rows that only name the frames that got a copy of what Apple wrote. Nothing was sent for them.
    public static let appleCopyArm = "apple-cloud-copy"

    /// Every request counts, also a cancelled one, except those that Apple surely did not answer (`AppleCloudError.kind`).
    /// `AppleCloudPace` and `AppleDailyLimit` keep those few.
    public static func countAppleRequestsToday(db: OpaquePointer, utcDayStartMs: Int64) throws -> Int {
        let sql = """
            SELECT COUNT(*) FROM semantic_index_requests
            WHERE requestedAt >= ? AND arm = 'apple-cloud'
              AND NOT (status = 'failed' AND IFNULL(errorKind, '') IN ('timeout', 'could not start', 'daily limit'))
              AND NOT (status = 'failed' AND IFNULL(errorKind, '') LIKE 'exit %');
            """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw DatabaseError.queryFailed(query: sql, underlying: String(cString: sqlite3_errmsg(db)))
        }
        sqlite3_bind_int64(statement, 1, utcDayStartMs)
        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw DatabaseError.queryFailed(query: sql, underlying: "No result row")
        }
        return Int(sqlite3_column_int64(statement, 0))
    }

    /// Whether Apple's model was asked about this frame, or its words were copied to it.
    public static func isAppleDescribed(db: OpaquePointer, frameID: Int64) throws -> Bool {
        let sql = """
            SELECT 1 FROM semantic_index_requests
            WHERE arm LIKE 'apple-cloud%' AND INSTR(',' || TRIM(frameIds, '[]') || ',', ',' || ? || ',') > 0 LIMIT 1;
            """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw DatabaseError.queryFailed(query: sql, underlying: String(cString: sqlite3_errmsg(db)))
        }
        sqlite3_bind_int64(statement, 1, frameID)
        return sqlite3_step(statement) == SQLITE_ROW
    }

    public static func updateRequestOutcome(
        db: OpaquePointer,
        requestRowID: Int64,
        status: String,
        httpStatus: Int?,
        errorMessage: String?
    ) throws {
        let sql = "UPDATE semantic_index_requests SET status = ?, httpStatus = ?, errorMessage = ? WHERE id = ?;"
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }

        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw DatabaseError.queryFailed(query: sql, underlying: String(cString: sqlite3_errmsg(db)))
        }

        let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, 1, status, -1, SQLITE_TRANSIENT)
        if let httpStatus {
            sqlite3_bind_int(statement, 2, Int32(httpStatus))
        } else {
            sqlite3_bind_null(statement, 2)
        }
        bindTextOrNull(statement, 3, errorMessage)
        sqlite3_bind_int64(statement, 4, requestRowID)

        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw DatabaseError.queryFailed(query: sql, underlying: String(cString: sqlite3_errmsg(db)))
        }
    }

    /// Counts non-cancelled visual indexing requests today (all lanes except 'search').
    /// Used to enforce the daily 600-request visual indexing quota without being affected by direct searches.
    public static func countVisualIndexingRequestsToday(db: OpaquePointer, utcDayStartMs: Int64) throws -> Int {
        let sql = "SELECT COUNT(*) FROM semantic_index_requests WHERE requestedAt >= ? AND lane != 'search' AND status != 'cancelled' AND IFNULL(arm, '') NOT LIKE 'apple-cloud%';"
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }

        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw DatabaseError.queryFailed(query: sql, underlying: String(cString: sqlite3_errmsg(db)))
        }
        sqlite3_bind_int64(statement, 1, utcDayStartMs)

        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw DatabaseError.queryFailed(query: sql, underlying: "No result row")
        }
        return Int(sqlite3_column_int64(statement, 0))
    }

    /// Counts non-cancelled timeline direct AI search requests today (lane = 'search').
    /// Used to enforce the daily 100-request search quota without being affected by visual indexing.
    public static func countSearchRequestsToday(db: OpaquePointer, utcDayStartMs: Int64) throws -> Int {
        let sql = "SELECT COUNT(*) FROM semantic_index_requests WHERE requestedAt >= ? AND lane = 'search' AND status != 'cancelled' AND IFNULL(arm, '') NOT LIKE 'apple-cloud%';"
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }

        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw DatabaseError.queryFailed(query: sql, underlying: String(cString: sqlite3_errmsg(db)))
        }
        sqlite3_bind_int64(statement, 1, utcDayStartMs)

        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw DatabaseError.queryFailed(query: sql, underlying: "No result row")
        }
        return Int(sqlite3_column_int64(statement, 0))
    }

    /// Counts requests in the backfill lane today (legacy compatibility).
    public static func countBackfillRequestsToday(db: OpaquePointer, utcDayStartMs: Int64) throws -> Int {
        let sql = "SELECT COUNT(*) FROM semantic_index_requests WHERE requestedAt >= ? AND lane = 'backfill' AND status != 'cancelled' AND IFNULL(arm, '') NOT LIKE 'apple-cloud%';"
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }

        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw DatabaseError.queryFailed(query: sql, underlying: String(cString: sqlite3_errmsg(db)))
        }
        sqlite3_bind_int64(statement, 1, utcDayStartMs)

        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw DatabaseError.queryFailed(query: sql, underlying: "No result row")
        }
        return Int(sqlite3_column_int64(statement, 0))
    }

    /// Counts TOTAL non-cancelled semantic index requests dispatched today across ALL lanes.
    public static func countTotalRequestsToday(db: OpaquePointer, utcDayStartMs: Int64) throws -> Int {
        let sql = "SELECT COUNT(*) FROM semantic_index_requests WHERE requestedAt >= ? AND status != 'cancelled' AND IFNULL(arm, '') NOT LIKE 'apple-cloud%';"
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }

        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw DatabaseError.queryFailed(query: sql, underlying: String(cString: sqlite3_errmsg(db)))
        }
        sqlite3_bind_int64(statement, 1, utcDayStartMs)

        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw DatabaseError.queryFailed(query: sql, underlying: "No result row")
        }
        return Int(sqlite3_column_int64(statement, 0))
    }

    // MARK: - Recovery & Maintenance

    /// Resets frames stuck in status 1 (in-flight) or 3 (retryable error) back to status 0 (pending)
    /// and resets their retry count to 0 so they can be re-indexed immediately.
    /// If `includePermanentlyFailed` is true, status 8 frames are also reset.
    public static func resetStalledAndFailedFrames(
        db: OpaquePointer,
        includePermanentlyFailed: Bool = false
    ) throws -> Int {
        let statusClause = includePermanentlyFailed ? "1, 3, 8" : "1, 3"
        let sql = """
            UPDATE frame
            SET semanticStatus = 0,
                semanticRetryCount = 0
            WHERE semanticStatus IN (\(statusClause));
            """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }

        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw DatabaseError.queryFailed(query: sql, underlying: String(cString: sqlite3_errmsg(db)))
        }
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw DatabaseError.queryFailed(query: sql, underlying: String(cString: sqlite3_errmsg(db)))
        }
        return Int(sqlite3_changes(db))
    }

    /// Marks any orphaned `semantic_index_requests` rows in 'dispatched' status as 'cancelled'.
    public static func cleanDanglingDispatchedRequests(db: OpaquePointer) throws -> Int {
        let sql = """
            UPDATE semantic_index_requests
            SET status = 'cancelled',
                errorMessage = 'Interrupted / reset'
            WHERE status = 'dispatched';
            """
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }

        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw DatabaseError.queryFailed(query: sql, underlying: String(cString: sqlite3_errmsg(db)))
        }
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw DatabaseError.queryFailed(query: sql, underlying: String(cString: sqlite3_errmsg(db)))
        }
        return Int(sqlite3_changes(db))
    }

    // MARK: - Progress reporting

    /// Total indexed frames (both Stage 1 baseline and Stage 2 deep visual).
    public static func countIndexed(db: OpaquePointer) throws -> Int {
        try scalarCount(db: db, sql: "SELECT COUNT(*) FROM frame WHERE semanticStatus IN (2, 5);")
    }

    /// Frames with deep Stage 2 visual descriptions.
    public static func countDeepIndexed(db: OpaquePointer) throws -> Int {
        try scalarCount(db: db, sql: "SELECT COUNT(*) FROM frame WHERE semanticStatus = 2;")
    }

    /// Frames with Stage 1 baseline descriptions.
    public static func countBaselineIndexed(db: OpaquePointer) throws -> Int {
        try scalarCount(db: db, sql: "SELECT COUNT(*) FROM frame WHERE semanticStatus = 5;")
    }

    public static func countFailed(db: OpaquePointer) throws -> Int {
        try scalarCount(db: db, sql: "SELECT COUNT(*) FROM frame WHERE semanticStatus IN (3, 8);")
    }

    public static func countPending(db: OpaquePointer) throws -> Int {
        try scalarCount(
            db: db,
            sql: "SELECT COUNT(*) FROM frame WHERE semanticStatus = 0 AND encodedAt IS NOT NULL AND redactionReason IS NULL;"
        )
    }

    public static func countEligibleTotal(db: OpaquePointer) throws -> Int {
        try scalarCount(
            db: db,
            sql: "SELECT COUNT(*) FROM frame WHERE encodedAt IS NOT NULL AND redactionReason IS NULL;"
        )
    }

    private static func scalarCount(db: OpaquePointer, sql: String) throws -> Int {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }

        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw DatabaseError.queryFailed(query: sql, underlying: String(cString: sqlite3_errmsg(db)))
        }
        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw DatabaseError.queryFailed(query: sql, underlying: "No result row")
        }
        return Int(sqlite3_column_int64(statement, 0))
    }

    // MARK: - Helpers

    private static func execute(db: OpaquePointer, sql: String, int64Params: [Int64]) throws {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }

        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw DatabaseError.queryFailed(query: sql, underlying: String(cString: sqlite3_errmsg(db)))
        }
        for (offset, value) in int64Params.enumerated() {
            sqlite3_bind_int64(statement, Int32(1 + offset), value)
        }
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw DatabaseError.queryFailed(query: sql, underlying: String(cString: sqlite3_errmsg(db)))
        }
    }

    private static func bindTextOrNull(_ statement: OpaquePointer?, _ index: Int32, _ value: String?) {
        let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        if let value {
            sqlite3_bind_text(statement, index, value, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(statement, index)
        }
    }

    private static func getTextOrEmpty(_ statement: OpaquePointer?, _ index: Int32) -> String {
        guard let text = sqlite3_column_text(statement, index) else { return "" }
        return String(cString: text)
    }

    private static func getTextOrNil(_ statement: OpaquePointer?, _ index: Int32) -> String? {
        guard let text = sqlite3_column_text(statement, index) else { return nil }
        return String(cString: text)
    }
}
