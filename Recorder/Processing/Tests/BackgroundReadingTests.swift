import CoreGraphics
import Foundation
import RecorderDatabase
import RecorderRead
import RecorderShared
import XCTest

@testable import RecorderProcessing

private actor QuietSearch: SearchProtocol {
    let database: DatabaseManager
    init(_ database: DatabaseManager) { self.database = database }
    func initialize(config: SearchConfig) async throws {}
    func search(query: SearchQuery) async throws -> SearchResults { SearchResults(query: query, results: [], searchTimeMs: 0) }
    func search(text: String, limit: Int) async throws -> SearchResults {
        try await search(query: SearchQuery(text: text, limit: limit))
    }
    func getSuggestions(prefix: String, limit: Int) async throws -> [String] { [] }
    /// As the real search stores it.
    func index(text: ExtractedText, segmentId: Int64, frameId: Int64) async throws -> Int64 {
        try await database.indexFrameText(
            mainText: text.fullText, chromeText: text.chromeText.isEmpty ? nil : text.chromeText,
            windowTitle: text.metadata.windowName, segmentId: segmentId, frameId: frameId)
    }
    func removeFromIndex(frameID: FrameID) async throws {}
    func rebuildIndex() async throws {}
    func getStatistics() async -> SearchStatistics { SearchStatistics(totalDocuments: 0, totalSearches: 0, averageSearchTimeMs: 0) }
}

/// Made-up text. The first call can be made to hang until `letGo`.
private actor MadeUpProcessing: ProcessingProtocol {
    static let lines: [(String, CGRect)] = [
        ("Menu File Edit", CGRect(x: 0, y: 0, width: 200, height: 20)),
        ("Quarterly garden plan", CGRect(x: 40, y: 100, width: 400, height: 48)),
        ("Caf\u{65}\u{301} list: 👨‍👩‍👧 tulips and e\u{301}toiles", CGRect(x: 40, y: 200, width: 500, height: 22)),
        ("Water the beans on Tuesday", CGRect(x: 40, y: 300, width: 500, height: 30)),
        ("Ordered seeds from the catalogue", CGRect(x: 40, y: 400, width: 500, height: 26)),
    ]
    private var hang: Bool
    private var waiting: CheckedContinuation<Void, Never>?
    private(set) var calls = 0
    private(set) var returned = 0

    init(hangFirst: Bool = false) { hang = hangFirst }

    func letGo() {
        waiting?.resume()
        waiting = nil
    }

    func initialize(config: ProcessingConfig) async throws {}
    func extractText(from frame: CapturedFrame) async throws -> ExtractedText {
        calls += 1
        // Such a frame stands for one the helper cannot read.
        if frame.width == 999 { throw ReadFailure.failed("ended") }
        var suffix = ""
        if hang {
            hang = false
            await withCheckedContinuation { waiting = $0 }
            suffix = " LATE"
        }
        let regions = Self.lines.map { TextRegion(frameID: FrameID(value: 0), text: $0.0 + suffix, bounds: $0.1, confidence: 1) }
        let main = Array(regions.dropFirst()), chrome = [regions[0]]
        returned += 1
        return ExtractedText(
            frameID: FrameID(value: 0), timestamp: frame.timestamp, regions: main, chromeRegions: chrome,
            fullText: main.map(\.text).joined(separator: " "), chromeText: chrome[0].text, metadata: frame.metadata)
    }
    func extractTextViaOCR(from frame: CapturedFrame) async throws -> [TextRegion] { [] }
    func extractTextViaAccessibility() async throws -> [TextRegion] { [] }
    func updateConfig(_ config: ProcessingConfig) async {}
    func getConfig() async -> ProcessingConfig { .default }
}

private actor SegmentlessStorage: StorageProtocol {
    let bad: Set<Int64>
    init(bad: Set<Int64> = []) { self.bad = bad }
    func initialize(config: StorageConfig) async throws {}
    func createSegmentWriter() async throws -> SegmentWriter { throw StorageError.fileNotFound(path: "none") }
    func readFrame(segmentID: VideoSegmentID, frameIndex: Int) async throws -> Data { Data() }
    func readFrameFromWAL(segmentID: VideoSegmentID, frameID: Int64, fallbackFrameIndex: Int) async throws -> CapturedFrame? {
        CapturedFrame(
            timestamp: Date(), imageData: Data(count: 1000 * 800 * 4), width: bad.contains(frameID) ? 999 : 1000, height: 800, bytesPerRow: 4000,
            metadata: FrameMetadata(appBundleID: "com.example.garden", appName: "Garden", windowName: "Garden plan", displayID: 1))
    }
    func getSegmentPath(id: VideoSegmentID) async throws -> URL { FileManager.default.temporaryDirectory }
    func deleteSegment(id: VideoSegmentID) async throws {}
    func segmentExists(id: VideoSegmentID) async throws -> Bool { true }
    func countFramesInSegment(id: VideoSegmentID) async throws -> Int { 1 }
    func applySegmentRewrite(segmentID: VideoSegmentID, plan: SegmentRewritePlan, secret: String?) async throws {}
    func recoverInterruptedSegmentRewrites() async throws -> [SegmentRewriteRecoveryAction] { [] }
    func finishInterruptedSegmentRewriteRecovery(segmentID: VideoSegmentID) async throws {}
    func isVideoValid(id: VideoSegmentID) async throws -> Bool { true }
    func getTotalStorageUsed(includeRewind: Bool) async throws -> Int64 { 0 }
    func getStorageUsedForDateRange(from startDate: Date, to endDate: Date) async throws -> Int64 { 0 }
    func getAvailableDiskSpace() async throws -> Int64 { 0 }
    func cleanupOldSegments(olderThan date: Date) async throws -> [VideoSegmentID] { [] }
    func getStorageDirectory() -> URL { FileManager.default.temporaryDirectory }
}

final class BackgroundWorkTests: XCTestCase {
    func testWorkThatCanWaitNeedsPowerOrAnIdleMac() {
        func hold(_ change: (inout WorkConditions) -> Void) -> BackgroundWork.Hold? {
            var now = WorkConditions(onPower: false, idleSeconds: 0, battery: 0.8)
            change(&now)
            return BackgroundWork.hold(now)
        }
        XCTAssertEqual(hold { _ in }, .inUse)
        XCTAssertNil(hold { $0.idleSeconds = 300 })
        XCTAssertEqual(hold { $0.idleSeconds = 299 }, .inUse)
        XCTAssertNil(hold { $0.onPower = true })
        XCTAssertNil(hold { ($0.onPower, $0.battery) = (true, 0.05) })
        XCTAssertEqual(hold { ($0.idleSeconds, $0.battery) = (900, 0.1) }, .lowBattery)
        XCTAssertEqual(hold { ($0.onPower, $0.lowPowerMode) = (true, true) }, .lowPowerMode)
        XCTAssertEqual(hold { ($0.onPower, $0.hot) = (true, true) }, .hot)
        XCTAssertEqual(hold { ($0.onPower, $0.memoryPressure) = (true, true) }, .memory)
    }

    func testTheWatchWaitsLongerEachTimeAndNeverStops() {
        var watch = ProgressWatch()
        let start = Date(timeIntervalSince1970: 0)
        var restarted: [Double] = []
        for second in stride(from: 0.0, through: 30_000, by: 30) where watch.check(now: start + second, waiting: 5) {
            restarted.append(second)
        }
        XCTAssertEqual(Array(restarted.prefix(5)), [300, 900, 2100, 4500, 8100])
        XCTAssertGreaterThan(restarted.count, 8)
        XCTAssertFalse(watch.check(now: start + 40_000, waiting: 0))
        XCTAssertEqual(watch.restarts, 0)
        XCTAssertFalse(watch.check(now: start + 40_030, waiting: 1))
        watch.finished(at: start + 40_300)
        XCTAssertFalse(watch.check(now: start + 40_400, waiting: 1))
        watch.slept(36_000)
        XCTAssertFalse(watch.check(now: start + 76_500, waiting: 1), "time asleep does not count")
        XCTAssertTrue(watch.check(now: start + 76_700, waiting: 1))
    }
}

final class BackgroundQueueTests: XCTestCase {
    private var database: DatabaseManager!

    override func setUp() async throws {
        database = DatabaseManager(databasePath: "file:memdb_background_\(UUID().uuidString)?mode=memory&cache=private")
        try await database.initialize()
    }

    override func tearDown() async throws { try await database.close() }

    /// A pending frame of a video still being written, so that it is read from the (made-up) WAL.
    private func frame(at time: Date, in shared: Int64? = nil) async throws -> Int64 {
        var video = shared ?? 0
        if shared == nil { video = try await database.insertVideoSegment(VideoSegment(
            id: VideoSegmentID(value: 0), startTime: time, endTime: time, frameCount: 1, fileSizeBytes: 1,
            relativePath: "segments/\(Int.random(in: 1...1_000_000_000))", width: 1000, height: 800, source: .native)) }
        let segment = try await database.insertSegment(
            bundleID: "com.example.garden", startDate: time, endDate: time, windowName: "Garden plan", browserUrl: nil, type: 0)
        let id = try await database.insertFrame(FrameReference(
            id: FrameID(value: 0), timestamp: time, segmentID: AppSegmentID(value: segment), videoID: VideoSegmentID(value: video),
            frameIndexInSegment: 0, metadata: FrameMetadata(appBundleID: "com.example.garden", displayID: 1), source: .native))
        try await database.updateFrameProcessingStatus(frameID: id, status: 0)
        return id
    }

    private func queue(
        _ processing: ProcessingProtocol = MadeUpProcessing(), size: Int = 1000, bad: Set<Int64> = []
    ) -> FrameProcessingQueue {
        FrameProcessingQueue(
            database: database, storage: SegmentlessStorage(bad: bad), processing: processing, search: QuietSearch(database),
            config: ProcessingQueueConfig(workerCount: 1, maxQueueSize: size))
    }

    private func until(_ what: String, _ done: () async throws -> Bool) async throws {
        for _ in 0..<300 {
            if try await done() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("never: \(what)")
    }

    private func status(_ id: Int64) async throws -> Int? { try await database.getFrameProcessingStatuses(frameIDs: [id])[id] }

    func testNewScreensComeFirstAndOldOnesWait() async throws {
        let old = try await frame(at: Date() - 3600), older = try await frame(at: Date() - 7200)
        let new = try await frame(at: Date())
        try await database.enqueueFrameForProcessing(frameID: old, priority: 0)
        try await database.enqueueFrameForProcessing(frameID: older, priority: 0)
        try await database.enqueueFrameForProcessing(frameID: new, priority: -1)
        let since = Date() - 600

        let first = try await database.dequeueFrameForProcessing(newSince: since, includeOld: false)
        XCTAssertEqual(first?.frameID, new)
        let held = try await database.dequeueFrameForProcessing(newSince: since, includeOld: false)
        XCTAssertNil(held)
        let then = try await database.dequeueFrameForProcessing(newSince: since, includeOld: true)
        XCTAssertEqual(then?.frameID, old)
        let unread = try await database.countUnreadFrames(since: since)
        XCTAssertEqual(unread, 1)
    }

    /// Pixels wait to be removed from the video, which cannot happen before all of it is read.
    func testOldScreensOfAVideoAwaitingARewriteAreNotHeld() async throws {
        let rewrite = try await frame(at: Date() - 3600)
        let found = try await database.getFrameWithVideoInfoByID(id: FrameID(value: rewrite))
        let video = try XCTUnwrap(found).frame.videoID.value
        let old = try await frame(at: Date() - 3600, in: video)
        try await database.updateFrameProcessingStatus(frameID: rewrite, status: 5)
        try await database.enqueueFrameForProcessing(frameID: old, priority: 0)
        let since = Date() - 600
        let unread = try await database.countUnreadFrames(since: since)
        XCTAssertEqual(unread, 1)
        let next = try await database.dequeueFrameForProcessing(newSince: since, includeOld: false)
        XCTAssertEqual(next?.frameID, old)
    }

    func testAQueueInUseReadsOnlyNewScreensAndSaysWhy() async throws {
        let old = try await frame(at: Date() - 3600), new = try await frame(at: Date())
        let queue = queue()
        await queue.setBackgroundRule { WorkConditions(onPower: false, idleSeconds: 0, battery: 0.9) }
        try await queue.enqueueBatch(frameIDs: [old, new])
        await queue.startWorkers()
        try await until("the new screen is read") { try await status(new) == 2 }
        try await Task.sleep(for: .milliseconds(300))
        let left = try await status(old)
        XCTAssertEqual(left, 0)
        let statistics = await queue.getStatistics()
        XCTAssertEqual(statistics.heldCount, 1)
        XCTAssertEqual(statistics.readingNote, "1 older screen waits for power or an idle Mac. New screens are read at once.")

        await queue.setBackgroundRule { WorkConditions(onPower: true, idleSeconds: 0) }
        try await until("the old screen is read on power") { try await status(old) == 2 }
        await queue.stopWorkers()
    }

    func testFramesThatLostTheirPlaceAreTakenUpWhenThereIsRoom() async throws {
        var ids: [Int64] = []
        for n in 0..<8 { ids.append(try await frame(at: Date() - Double(n))) }
        let queue = queue(size: 3)
        for id in ids { try await queue.enqueue(frameID: id) }
        var rows = try await database.getProcessingQueueRowCount()
        XCTAssertEqual(rows, 3)
        // Full: nothing is taken up, so nothing is dropped again.
        await queue.takeUpDroppedFrames()
        var lost = try await database.countPendingFramesNotInQueue()
        XCTAssertEqual(lost, 5)

        while let next = try await database.dequeueFrameForProcessing() {
            try await database.updateFrameProcessingStatus(frameID: next.frameID, status: 2)
        }
        await queue.takeUpDroppedFrames()
        rows = try await database.getProcessingQueueRowCount()
        lost = try await database.countPendingFramesNotInQueue()
        XCTAssertEqual(rows, 3)
        XCTAssertEqual(lost, 2)
    }

    func testAWorkerThatNeverReturnsIsReplacedAndCannotWriteTheFrameTwice() async throws {
        let id = try await frame(at: Date())
        let processing = MadeUpProcessing(hangFirst: true)
        let queue = queue(processing)
        try await queue.enqueue(frameID: id)
        await queue.startWorkers()
        try await until("the worker hangs") { await processing.calls == 1 }

        let start = Date()
        await queue.watchTick(now: start)
        var calls = await processing.calls
        XCTAssertEqual(calls, 1)
        await queue.watchTick(now: start + 301)
        try await until("another worker reads it") { try await status(id) == 2 }
        let nodes = try await database.getNodes(frameID: FrameID(value: id), frameWidth: 1000, frameHeight: 800)

        await processing.letGo()
        try await until("the old worker comes back") { await processing.returned == 2 }
        try await Task.sleep(for: .milliseconds(300))
        calls = await processing.calls
        XCTAssertEqual(calls, 2)
        let after = try await database.getNodesWithText(frameID: FrameID(value: id), frameWidth: 1000, frameHeight: 800)
        XCTAssertEqual(after.map(\.node.id), nodes.map(\.id))
        XCTAssertFalse(after.contains { $0.text.contains("LATE") })
        let stalls = try await database.getDailyMetricCount(metricType: .ocrStall, from: Date() - 86_400, to: Date() + 60)
        XCTAssertEqual(stalls, 2, "its start and its end")
        await queue.stopWorkers()
    }

    func testOneBadFrameIsGivenUpAndTheOthersAreRead() async throws {
        let bad = try await frame(at: Date()), good = try await frame(at: Date()), other = try await frame(at: Date())
        let queue = queue(bad: [bad])
        try await queue.enqueueBatch(frameIDs: [bad, good, other])
        await queue.startWorkers()
        try await until("all settled") {
            let all = try await [status(bad), status(good), status(other)]
            return all == [3, 2, 2]
        }
        await queue.stopWorkers()
    }

    func testBadFramesThatAreGivenBackDoNotStayAheadOfGoodOnes() async throws {
        var bad: [Int64] = []
        for _ in 0..<3 { bad.append(try await frame(at: Date())) }
        let good = try await frame(at: Date())
        let queue = queue(bad: Set(bad))
        try await queue.enqueueBatch(frameIDs: bad)
        try await queue.enqueue(frameID: good, priority: -1)
        await queue.startWorkers()
        try await until("the good frame is read") { try await status(good) == 2 }
        await queue.stopWorkers()
    }

    /// Then it is the helper that is broken, and the frames wait for it.
    func testAHelperThatFailsOnEveryFrameDoesNotUseUpTheirTries() async throws {
        var ids: [Int64] = []
        for _ in 0..<5 { ids.append(try await frame(at: Date())) }
        let processing = MadeUpProcessing()
        let queue = queue(processing, bad: Set(ids))
        try await queue.enqueueBatch(frameIDs: ids)
        await queue.startWorkers()
        try await until("many tries") { await processing.calls >= 40 }
        await queue.stopWorkers()
        try await Task.sleep(for: .milliseconds(200))
        let statuses = try await database.getFrameProcessingStatuses(frameIDs: ids)
        XCTAssertFalse(statuses.values.contains(3), "\(statuses)")
    }

    func testAPausingSettingIsNotAStall() async throws {
        let id = try await frame(at: Date())
        let queue = queue()
        await queue.updatePowerConfig(
            ocrEnabled: true, pauseOnBattery: true, pauseOnLowPowerMode: false, isLowPowerModeEnabled: false,
            currentPowerSource: .battery, maxFPS: 0, workerCount: 1, taskPriority: .utility, excludedBundleIDs: [], includedBundleIDs: [])
        try await queue.enqueue(frameID: id)
        await queue.startWorkers()
        let start = Date()
        await queue.watchTick(now: start)
        await queue.watchTick(now: start + 3600)
        let stalls = try await database.getDailyMetricCount(metricType: .ocrStall, from: Date() - 86_400, to: Date() + 60)
        XCTAssertEqual(stalls, 0)
        let statistics = await queue.getStatistics()
        XCTAssertEqual(statistics.readingNote, "Paused: waiting for power.")
        await queue.stopWorkers()
    }

    func testLabelsReadTheSameTextFromTheDatabaseAsFromTheFrame() async throws {
        let id = try await frame(at: Date())
        let processing = MadeUpProcessing()
        let queue = queue(processing)
        try await queue.enqueue(frameID: id)
        await queue.startWorkers()
        try await until("read") { try await status(id) == 2 }
        await queue.stopWorkers()

        // What the frame held when it was read, as the classifier was given it then.
        let live = ScreenText.student(
            bundleID: "com.example.garden", title: "Garden plan", url: nil,
            lines: MadeUpProcessing.lines.dropFirst().map { ScreenText.Line(text: $0.0, height: Double($0.1.height)) })
        let classifier = FrameClassifier(database: database, folder: FileManager.default.temporaryDirectory)
        let saved = try await classifier.screen(frameID: id)
        XCTAssertEqual(saved?.text, live)
        XCTAssertTrue(live.contains("Water the beans"))
        XCTAssertFalse(live.contains("Menu"))
    }

    func testLabellingGoesOldestFirstOnlyAFewDaysBackAndStopsBetweenFrames() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("labels-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent("model.json"))
        defer { try? FileManager.default.removeItem(at: folder) }

        var ids: [Int64] = []
        for age: Double in [30, 600, 3600, 2_592_000] { ids.append(try await frame(at: Date() - age)) }
        let queue = queue()
        try await queue.enqueueBatch(frameIDs: ids)
        await queue.startWorkers()
        try await until("read") { try await database.countUnreadFrames() == 0 }
        await queue.stopWorkers()

        let classifier = FrameClassifier(database: database, folder: folder)
        let seen = Seen()
        let done = try await classifier.labelBatch(
            conditions: { WorkConditions(onPower: false, idleSeconds: seen.count < 2 ? 900 : 0) },
            label: { seen.add($0.frameID) })
        XCTAssertEqual(done, 2)
        XCTAssertEqual(seen.ids, [ids[2], ids[1]])

        let all = Seen()
        _ = try await classifier.labelBatch(conditions: { WorkConditions(onPower: true, idleSeconds: 0) }, label: { all.add($0.frameID) })
        XCTAssertEqual(all.ids, [ids[2], ids[1], ids[0]])
    }
}

private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Int64] = []
    var ids: [Int64] { lock.withLock { values } }
    var count: Int { ids.count }
    func add(_ id: Int64) { lock.withLock { values.append(id) } }
}
