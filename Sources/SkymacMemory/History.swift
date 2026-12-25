import Foundation
import RecorderExport
import RecorderShared
import RecorderStorage
import SkymacCore

/// A place in the screen history, short enough to read in a list.
public struct Moment: Equatable, Sendable {
    /// The number of the picture.
    public let id: Int64
    public let time: Date
    public let app: String
    public let window: String?
    /// Without its query, which can hold tokens.
    public let address: String?
    public let snippet: String
}

/// A stretch in one window.
public struct Stretch: Equatable, Sendable {
    public var start: Date
    public var end: Date
    public let app: String
    public let window: String?
    public let address: String?
    /// The last picture of it.
    public var moment: Int64?
}

/// Everything known about one moment.
public struct MomentDetail: Sendable {
    public let moment: Moment
    public let text: String
    /// What a vision model wrote about the picture, if the recorder asked one.
    public let description: String?
}

/// Whether the screen is being recorded, by what has arrived.
public struct RecordingHealth: Equatable, Sendable {
    public var lastPicture: Date?
    public var lastAction: Date?
    public var recentPictures = 0
    public var recentActions = 0

    public init(lastPicture: Date? = nil, lastAction: Date? = nil, recentPictures: Int = 0, recentActions: Int = 0) {
        (self.lastPicture, self.lastAction, self.recentPictures, self.recentActions) = (lastPicture, lastAction, recentPictures, recentActions)
    }

    /// Pictures keep coming but clicks and keys do not. In October 2026 that failed for two
    /// months without anyone being told.
    public var actionsStopped: Bool { recentPictures >= 60 && recentActions == 0 }
}

/// The screen history, to read. Nothing here can write to it.
public actor History {
    /// How far back `RecordingHealth` counts.
    public static let healthMinutes = 15.0

    private let path: String
    private let folder: String
    private let rules: @Sendable () throws(HistoryError) -> HistoryRules
    private var names: [String: String]?

    public init(
        path: String = AppPaths.databasePath,
        rules: @escaping @Sendable () throws(HistoryError) -> HistoryRules = { () throws(HistoryError) in try HistoryRules.load() }
    ) {
        self.path = NSString(string: path).expandingTildeInPath
        folder = URL(filePath: self.path).deletingLastPathComponent().path
        self.rules = rules
    }

    // MARK: Searching

    /// The best matches, one for each stretch in a window. Looks in the words that were on the
    /// screen and in the descriptions of the pictures.
    public func search(_ words: String, app: String? = nil, from: Date? = nil, to: Date? = nil, limit: Int = 12) throws -> [Moment] {
        let rules = try rules()
        let terms = Self.terms(words)
        guard !terms.isEmpty else { return [] }
        return try Reader.visit(path, seconds: 12) { reader in
            let apps = try app.map { try bundles(named: $0, reader) }
            guard apps?.isEmpty != true else { return [] }
            let all = terms.map(Self.quoted).joined(separator: " ")
            var found = try find(all, terms, apps, from, to, limit, rules, reader)
            if found.isEmpty, terms.count > 1 {
                found = try find(terms.map(Self.quoted).joined(separator: " OR "), terms, apps, from, to, limit, rules, reader)
            }
            return found
        }
    }

    private struct Index { let table, map: String }
    private static let onScreen = Index(table: "searchRanking", map: "doc_segment")
    private static let described = Index(table: "semanticRanking", map: "semantic_doc_frame")

    private func find(
        _ query: String, _ terms: [String], _ apps: [String]?, _ from: Date?, _ to: Date?, _ limit: Int, _ rules: HistoryRules, _ reader: Reader
    ) throws -> [Moment] {
        var lists: [[(segment: Int64, moment: Moment)]] = []
        for index in [Self.onScreen, Self.described] {
            guard try reader.first("SELECT 1 FROM sqlite_master WHERE name = ?", [.text(index.table)], { $0.int(0) }) != nil else { continue }
            lists.append(try find(in: index, query, terms, apps, from, to, limit, rules, reader))
        }
        // One from each in turn, so neither hides the other.
        var (seen, result) = (Set<Int64>(), [Moment]())
        for place in 0..<limit {
            for list in lists where place < list.count && seen.insert(list[place].segment).inserted { result.append(list[place].moment) }
        }
        return Array(result.prefix(limit))
    }

    private func find(
        in index: Index, _ query: String, _ terms: [String], _ apps: [String]?, _ from: Date?, _ to: Date?, _ limit: Int, _ rules: HistoryRules,
        _ reader: Reader
    ) throws -> [(segment: Int64, moment: Moment)] {
        var values: [Reader.Value] = [.text(query)]
        var range = ""
        if from != nil || to != nil {
            // Documents are numbered as pictures come in. Asking the word index for a range of them is far
            // quicker than looking up the time of every match.
            let first = try reader.first("SELECT id FROM frame WHERE createdAt >= ? ORDER BY createdAt LIMIT 1", [.int(Self.ms(from ?? .distantPast))]) { $0.int(0) }
            let last = try reader.first("SELECT id FROM frame WHERE createdAt <= ? ORDER BY createdAt DESC LIMIT 1", [.int(Self.ms(to ?? .now))]) { $0.int(0) }
            guard let first, let last, first <= last else { return [] }
            let ends = try reader.first(
                "SELECT min(docid), max(docid) FROM \(index.map) WHERE frameId BETWEEN ? AND ?", [.int(first), .int(last)]
            ) { row in row.int(0).flatMap { low in row.int(1).map { (low, $0) } } }
            guard let ends else { return [] }
            range = " AND rowid BETWEEN ? AND ?"
            values += [.int(ends.0), .int(ends.1)]
        }
        values.append(.int(apps == nil ? 600 : 6000))
        let places = apps.map { " AND s.bundleID IN (\($0.map { _ in "?" }.joined(separator: ",")))" } ?? ""
        values += (apps ?? []).map { .text($0) }
        let names = names(reader)
        var (seen, result) = (Set<Int64>(), [(segment: Int64, moment: Moment)]())
        try reader.each(
            """
            WITH hits AS MATERIALIZED (SELECT rowid AS doc, rank AS score FROM \(index.table) WHERE \(index.table) MATCH ?\(range) ORDER BY rank LIMIT ?)
            SELECT f.id, f.createdAt, s.id, s.bundleID, s.windowName, s.browserUrl, \(Self.hidden), c.c0
            FROM hits CROSS JOIN \(index.map) m ON m.docid = hits.doc CROSS JOIN frame f ON f.id = m.frameId
            CROSS JOIN segment s ON s.id = f.segmentId CROSS JOIN \(index.table)_content c ON c.id = hits.doc
            WHERE f.redactionReason IS NULL\(places) ORDER BY hits.score
            """, values
        ) { row in
            guard let id = row.int(0), let time = row.int(1), let segment = row.int(2), !seen.contains(segment) else { return true }
            let (bundle, window, url) = (row.text(3), row.text(4), row.text(5))
            guard rules.allows(bundleID: bundle, windows: [window], urls: [url], isHidden: row.int(6) == 1) else { return true }
            if let from, time < Self.ms(from) { return true }
            if let to, time > Self.ms(to) { return true }
            seen.insert(segment)
            result.append((segment, Moment(
                id: id, time: Self.date(time), app: Self.name(bundle, names), window: window, address: Self.address(url),
                snippet: Self.snippet(Self.readable(row.text(7) ?? ""), around: terms))))
            return result.count < limit
        }
        return result
    }

    // MARK: A stretch of time

    /// What was in front, in order. Short stops are left out first when there are too many.
    public func stretches(from: Date, to: Date, app: String? = nil, limit: Int = 60) throws -> [Stretch] {
        let rules = try rules()
        return try Reader.visit(path, seconds: 8) { reader in
            let apps = try app.map { Set(try bundles(named: $0, reader)) }
            let names = names(reader)
            var list: [Stretch] = []
            try reader.each(
                """
                SELECT s.bundleID, s.windowName, s.browserUrl, s.startDate, s.endDate, \(Self.hidden),
                  (SELECT id FROM frame WHERE segmentId = s.id ORDER BY createdAt DESC LIMIT 1)
                FROM segment s
                WHERE s.startDate >= ? AND s.startDate <= ? ORDER BY s.startDate LIMIT 20000
                """, [.int(Self.ms(from.addingTimeInterval(-1800))), .int(Self.ms(to))]
            ) { row in
                let (bundle, window, url) = (row.text(0), row.text(1), row.text(2))
                guard let start = row.int(3), let end = row.int(4), end > Self.ms(from), apps?.contains(bundle ?? "") != false,
                    rules.allows(bundleID: bundle, windows: [window], urls: [url], isHidden: row.int(5) == 1)
                else { return true }
                let next = Stretch(
                    start: max(Self.date(start), from), end: min(Self.date(end), to), app: Self.name(bundle, names), window: window, address: Self.address(url),
                    moment: row.int(6))
                if let last = list.last, last.app == next.app, last.window == next.window, last.address == next.address,
                    next.start.timeIntervalSince(last.end) < 120
                {
                    list[list.count - 1].end = max(last.end, next.end)
                    list[list.count - 1].moment = next.moment ?? last.moment
                } else {
                    list.append(next)
                }
                return true
            }
            guard list.count > limit else { return list }
            let keep = Set(list.indices.sorted { list[$0].seconds > list[$1].seconds }.prefix(limit))
            return list.indices.filter(keep.contains).map { list[$0] }
        }
    }

    // MARK: One moment

    public func detail(_ id: Int64) throws -> MomentDetail {
        let rules = try rules()
        return try Reader.visit(path, seconds: 5) { reader in
            let names = names(reader)
            var found: MomentDetail?
            try reader.each(
                """
                SELECT f.createdAt, s.bundleID, s.windowName, s.browserUrl, \(Self.hidden), f.redactionReason,
                  (SELECT c0 FROM searchRanking_content WHERE id = (SELECT max(docid) FROM doc_segment WHERE frameId = f.id))
                FROM frame f JOIN segment s ON s.id = f.segmentId WHERE f.id = ?
                """, [.int(id)]
            ) { row in
                guard rules.allows(bundleID: row.text(1), windows: [row.text(2)], urls: [row.text(3)], isHidden: row.int(4) == 1), row.text(5) == nil else { return false }
                let text = Self.readable(row.text(6) ?? "")
                let moment = Moment(
                    id: id, time: Self.date(row.int(0) ?? 0), app: Self.name(row.text(1), names), window: row.text(2), address: Self.address(row.text(3)), snippet: "")
                found = MomentDetail(moment: moment, text: text, description: nil)
                return false
            }
            guard let found else { throw HistoryError.notThere }
            let description = try? reader.first(
                "SELECT c0 FROM semanticRanking_content WHERE id = (SELECT docid FROM semantic_doc_frame WHERE frameId = ?)", [.int(id)]
            ) { $0.text(0) }
            return MomentDetail(moment: found.moment, text: found.text, description: description ?? nil)
        }
    }

    private struct Place: Sendable { let video: String, index: Int, rate: Double? }

    /// The picture, once the recorder has finished with everything it hides in it. Follows the
    /// checks of the recorder's export (`ExportGate`), which are not public.
    public func picture(_ id: Int64, side: Int = 1280) async throws -> Data {
        let rules = try rules()
        let place: Place = try Reader.visit(path, seconds: 5) { reader in
            var place: Place?
            try reader.each(
                """
                SELECT s.bundleID, s.windowName, s.browserUrl, \(Self.hidden), f.redactionReason, f.processingStatus, f.encodedAt, f.rewritePurpose,
                  f.rewrittenAt, v.path, f.videoFrameIndex, v.frameRate, v.processingState
                FROM frame f JOIN segment s ON s.id = f.segmentId LEFT JOIN video v ON v.id = f.videoId WHERE f.id = ?
                """, [.int(id)]
            ) { row in
                guard rules.allows(bundleID: row.text(0), windows: [row.text(1)], urls: [row.text(2)], isHidden: row.int(3) == 1) else { throw HistoryError.notThere }
                if row.text(4) != nil { throw HistoryError.notSafe("something in it was private") }
                guard [2, 7].contains(row.int(5)), row.int(6) != nil else { throw HistoryError.notSafe("skymac is not finished with it") }
                if row.text(7) == "deletion" { throw HistoryError.notSafe("it is being deleted") }
                if row.text(7) == "redaction", row.int(8) == nil { throw HistoryError.notSafe("something in it is being hidden") }
                guard let video = row.text(9), let index = row.int(10), row.int(12) == 0 else { throw HistoryError.notSafe("its video is still being written") }
                place = Place(video: video, index: Int(index), rate: row.double(11))
                return false
            }
            guard let place else { throw HistoryError.notThere }
            return place
        }
        do {
            let image = try await HEVCStorageExtractor(storageRoot: folder).extractFrameCGImage(videoPath: place.video, frameIndex: place.index, frameRate: place.rate)
            return try FrameImageEncoder.encode(image, maxSide: side, format: .jpeg, quality: 0.7).data
        } catch { throw HistoryError.notSafe("its video cannot be read") }
    }

    // MARK: Clicks and keys

    /// What the person did, oldest first. What was typed is never stored.
    /// `hidden` counts what the privacy rules or the recorder's own checks kept back.
    public func actions(from: Date, to: Date, limit: Int = 600) throws -> (actions: [RecordedAction], hidden: Int) {
        let rules = try rules()
        return try Reader.visit(path, seconds: 8) { reader in
            guard try reader.first("SELECT 1 FROM sqlite_master WHERE name = 'input_event'", [], { $0.int(0) }) != nil else { return ([], 0) }
            let names = names(reader)
            var (actions, hidden) = ([RecordedAction](), 0)
            try reader.each(
                """
                SELECT e.tsMs, e.kind, e.button, e.clickCount, e.keyCombo, e.typedCount, e.scrollDx, e.scrollDy, e.bundleId, e.windowTitle,
                  e.axRole, e.axSubrole, e.axTitle, e.axIdentifier, e.privacyState, e.redacted, e.preFrameId, e.postFrameId,
                  s.browserUrl, s.bundleID, s.windowName, f.redactionReason, \(Self.hidden)
                FROM input_event e LEFT JOIN frame f ON f.id = e.preFrameId LEFT JOIN segment s ON s.id = f.segmentId
                WHERE e.tsMs >= ? AND e.tsMs <= ? ORDER BY e.tsMs LIMIT ?
                """, [.int(Self.ms(from)), .int(Self.ms(to)), .int(Int64(limit))]
            ) { row in
                guard let time = row.int(0), let kind = row.text(1).flatMap(RecordedAction.Kind.init) else { return true }
                let (bundle, isSecure) = (row.text(8), [row.text(10), row.text(11)].contains("AXSecureTextField"))
                // The picture before a click can still show the app that was left with it.
                let isSameApp = row.text(19) == bundle
                guard row.text(14) == "ok", row.int(15) != 1, !isSecure, row.text(21) == nil,
                    rules.allows(
                        bundleID: bundle, windows: [row.text(9), isSameApp ? row.text(20) : nil], urls: [isSameApp ? row.text(18) : nil], isHidden: row.int(22) == 1)
                else {
                    hidden += 1
                    return true
                }
                actions.append(RecordedAction(
                    time: Self.date(time), kind: kind, app: Self.name(bundle, names), bundleID: bundle, window: row.text(9),
                    address: isSameApp ? Self.address(row.text(18)) : nil, role: row.text(10), name: row.text(12), identifier: row.text(13), button: row.text(2),
                    count: Int(row.int(3) ?? 1), keys: row.text(4), typed: Int(row.int(5) ?? 0), right: row.double(6) ?? 0, down: row.double(7) ?? 0,
                    moment: row.int(17) ?? row.int(16)))
                return true
            }
            return (actions, hidden)
        }
    }

    public func health() throws -> RecordingHealth {
        try Reader.visit(path, seconds: 3) { reader in
            var health = RecordingHealth()
            let since = Self.ms(Date.now.addingTimeInterval(-Self.healthMinutes * 60))
            health.lastPicture = try reader.first("SELECT max(createdAt) FROM frame") { $0.int(0).map(Self.date) }
            health.recentPictures = Int(try reader.first("SELECT count(*) FROM frame WHERE createdAt > ?", [.int(since)]) { $0.int(0) } ?? 0)
            guard try reader.first("SELECT 1 FROM sqlite_master WHERE name = 'input_event'", [], { $0.int(0) }) != nil else { return health }
            health.lastAction = try reader.first("SELECT max(tsMs) FROM input_event") { $0.int(0).map(Self.date) }
            health.recentActions = Int(try reader.first("SELECT count(*) FROM input_event WHERE tsMs > ?", [.int(since)]) { $0.int(0) } ?? 0)
            return health
        }
    }

    // MARK: Helpers

    /// Hidden in the timeline by the person.
    private static let hidden =
        "EXISTS (SELECT 1 FROM segment_tag st JOIN tag t ON t.id = st.tagId WHERE st.segmentId = s.id AND t.name = 'hidden')"

    private func names(_ reader: Reader) -> [String: String] {
        if let names { return names }
        let file = URL(filePath: folder).appending(path: "app_names.json")
        let names = (try? JSONSerialization.jsonObject(with: Data(contentsOf: file))) as? [String: String] ?? [:]
        self.names = names
        return names
    }

    private func bundles(named app: String, _ reader: Reader) throws -> [String] {
        let names = names(reader)
        var (exact, loose) = ([String](), [String]())
        try reader.each("SELECT DISTINCT bundleID FROM segment") { row in
            guard let bundle = row.text(0) else { return true }
            let name = Self.name(bundle, names)
            if name.localizedCaseInsensitiveCompare(app) == .orderedSame || bundle.localizedCaseInsensitiveCompare(app) == .orderedSame { exact.append(bundle) }
            if name.localizedCaseInsensitiveContains(app) { loose.append(bundle) }
            return true
        }
        return exact.isEmpty ? Array(loose.prefix(40)) : exact
    }

    static func name(_ bundle: String?, _ names: [String: String]) -> String {
        guard let bundle else { return "An app" }
        return names[bundle] ?? bundle.split(separator: ".").last.map(String.init) ?? bundle
    }

    static func ms(_ date: Date) -> Int64 { Int64(max(min(date.timeIntervalSince1970, 1e11), 0) * 1000) }
    static func date(_ ms: Int64) -> Date { Date(timeIntervalSince1970: Double(ms) / 1000) }

    static func address(_ url: String?) -> String? {
        guard let url, !url.isEmpty else { return nil }
        return String(url.prefix { $0 != "?" && $0 != "#" }.prefix(200))
    }

    /// Words, and phrases in quotes. Everything else that the index would read as an operator is dropped.
    static func terms(_ words: String) -> [String] {
        var terms: [String] = []
        for (place, part) in words.replacing(/[“”]/, with: "\"").split(separator: "\"", omittingEmptySubsequences: false).enumerated() {
            let clean = part.map { $0.isLetter || $0.isNumber ? $0 : " " }
            let pieces = String(clean).split(separator: " ").map(String.init)
            if place % 2 == 1 { if !pieces.isEmpty { terms.append(pieces.joined(separator: " ")) } } else { terms += pieces }
        }
        return Array(terms.prefix(12))
    }

    private static func quoted(_ term: String) -> String { "\"\(term)\"" }

    /// Text without what the recorder encrypted in it.
    static func readable(_ text: String) -> String { text.replacing(/rtx1\.\S+/, with: "[hidden]") }

    static func snippet(_ text: String, around terms: [String], length: Int = 220) -> String {
        let flat = text.replacing(/\s+/, with: " ")
        let place = terms.lazy.compactMap { flat.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive])?.lowerBound }.first ?? flat.startIndex
        let start = flat.index(place, offsetBy: -length / 3, limitedBy: flat.startIndex) ?? flat.startIndex
        let end = flat.index(start, offsetBy: length, limitedBy: flat.endIndex) ?? flat.endIndex
        return (start > flat.startIndex ? "…" : "") + flat[start..<end].trimmingCharacters(in: .whitespaces) + (end < flat.endIndex ? "…" : "")
    }
}

extension Stretch {
    var seconds: TimeInterval { end.timeIntervalSince(start) }
}
