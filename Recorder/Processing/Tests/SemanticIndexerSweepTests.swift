import XCTest
import RecorderShared
import RecorderDatabase
import RecorderStorage
@testable import RecorderProcessing

/// The sweep in the real indexer, against a real in-memory database: it sends nothing and ends.
final class SemanticIndexerSweepTests: XCTestCase {
    private var database: DatabaseManager!
    private var folder: URL!
    private var settings: UserDefaults!
    private var suite: String!
    private let mac = PretendMac()
    private let start = Int64(Date().timeIntervalSince1970 * 1000) - 7_200_000
    private let page = (0..<40).map { "garden\($0)word" }.joined(separator: " ")

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("sweep-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        suite = "skymac-sweep-test-\(UUID().uuidString)"
        settings = UserDefaults(suiteName: suite)
        settings.set(true, forKey: OpenRouterCredentialsManager.semanticIndexingEnabledDefaultsKey)
        settings.set(DescriptionProvider.apple.rawValue, forKey: DescriptionProvider.defaultsKey)
        database = DatabaseManager(databasePath: "file:memdb_sweep_\(UUID().uuidString)?mode=memory&cache=private")
        try await database.initialize()
    }

    override func tearDown() async throws {
        settings.removePersistentDomain(forName: suite)
        try await database.close()
        try? FileManager.default.removeItem(at: folder)
    }

    /// Nothing is stored for the gate's mode, as on a Mac that never set it.
    private func indexer(policy: AppFilterPolicy = .allowAll) async throws -> SemanticIndexer {
        let indexer = SemanticIndexer(
            database: database, storage: StorageManager(storageRoot: folder),
            entityMesh: NoMesh(), cognitiveSessionizer: NoSessions(), vectorEngine: NoVectors(),
            settings: UserDefaults(suiteName: suite), conditions: { [mac] in mac.work }, presence: { [mac] in mac.presence })
        await indexer.useGate(modelURL: try writeGateModel(in: folder), mode: nil)
        await indexer.updateAppFilterPolicy(policy)
        return indexer
    }

    private func drain(_ indexer: SemanticIndexer) async -> Int {
        var slices = 0
        while await indexer.sweepOnce(), slices < 100 { slices += 1 }
        return slices
    }

    func testItCopiesWithTheDayUsedUpAndTheUserThereThenEnds() async throws {
        let described = try await describedScreen()
        let waiting = try await screens(40, from: 400)
        let other = try await screens(1, from: 900, text: (0..<40).map { "harbour\($0)word" }.joined(separator: " "))[0]
        for _ in 0..<20 {
            _ = try await database.recordSemanticIndexDispatch(
                frameIDs: [1], lane: "fresh", requestedAtMs: Int64(Date().timeIntervalSince1970 * 1000), arm: SemanticIndexQueries.appleArm)
        }
        mac.presence = Presence(idleSeconds: 1)
        let indexer = try await indexer()
        let slices = await drain(indexer)
        XCTAssertLessThan(slices, 100, "it ends")
        for id in waiting {
            let words = try await database.getSemanticDescription(frameID: id)
            let marked = try await database.isAppleDescribedSemanticFrame(frameID: id)
            XCTAssertEqual(words, "Pretended words about the garden.")
            XCTAssertTrue(marked, "every copy keeps the mark")
        }
        let left = try await database.getSemanticDescription(frameID: other)
        XCTAssertNil(left)
        var counts = try await database.semanticSentAndReused(sinceMs: 0)
        XCTAssertEqual(counts.reused, 40)
        XCTAssertEqual(counts.sent, 21, "the described one and the made-up twenty; a sweep sends none")
        _ = described

        // A restart walks again and writes nothing twice.
        let requests = try await database.answeredSemanticRequests(after: 0, before: nil, limit: 100).count
        let again = try await self.indexer()
        _ = await drain(again)
        counts = try await database.semanticSentAndReused(sinceMs: 0)
        XCTAssertEqual(counts.reused, 40)
        let after = try await database.answeredSemanticRequests(after: 0, before: nil, limit: 100).count
        XCTAssertEqual(after, requests)

        // A new description near them: judged again, the one that did not fit too.
        _ = try await describedScreen(second: 950, text: (0..<40).map { "harbour\($0)word" }.joined(separator: " "))
        _ = await drain(again)
        let fitted = try await database.getSemanticDescription(frameID: other)
        XCTAssertNotNil(fitted)
    }

    func testNotForOpenRouterUnlessItsGateIsOnNorWhileTheMacIsBusy() async throws {
        _ = try await describedScreen()
        let waiting = try await screens(2, from: 400)
        let indexer = try await indexer()
        settings.set(DescriptionProvider.openRouter.rawValue, forKey: DescriptionProvider.defaultsKey)
        var ran = await indexer.sweepOnce()
        XCTAssertFalse(ran, "shadow is OpenRouter's default")
        settings.set(DescriptionProvider.apple.rawValue, forKey: DescriptionProvider.defaultsKey)
        mac.work = WorkConditions(onPower: false, idleSeconds: 1, battery: 0.9)
        ran = await indexer.sweepOnce()
        XCTAssertFalse(ran)
        var words = try await database.getSemanticDescription(frameID: waiting[0])
        XCTAssertNil(words)
        mac.work = WorkConditions(onPower: true, idleSeconds: 1)
        _ = await drain(indexer)
        words = try await database.getSemanticDescription(frameID: waiting[0])
        XCTAssertNotNil(words)
    }

    func testAnExcludedAppGetsNoCopy() async throws {
        _ = try await describedScreen()
        let waiting = try await screens(2, from: 400)
        let indexer = try await indexer(policy: AppFilterPolicy(excludedBundleIDs: ["com.example.notes"]))
        _ = await drain(indexer)
        let words = try await database.getSemanticDescription(frameID: waiting[0])
        XCTAssertNil(words)
    }

    /// Left out of a partial answer, then given a copy within minutes of the request that carried it.
    func testACopyForAScreenLeftOutOfAnAnswerIsNotCopiedAgain() async throws {
        let described = try await describedScreen()
        let leftOut = try await screens(1, from: 400)[0]
        let request = try await database.recordSemanticIndexDispatch(
            frameIDs: [described, leftOut], lane: "fresh", requestedAtMs: Int64(Date().timeIntervalSince1970 * 1000), arm: SemanticIndexQueries.appleArm)
        try await database.updateSemanticIndexRequestOutcome(requestRowID: request, status: "partial", httpStatus: 200, errorMessage: nil)
        let indexer = try await indexer()
        _ = await drain(indexer)
        let words = try await database.getSemanticDescription(frameID: leftOut)
        XCTAssertNotNil(words)
        let sources = try await database.selectDescribedSemanticFrames(bundleID: "com.example.notes", aroundMs: start, spanMs: 86_400_000, limit: 40)
        XCTAssertEqual(sources.map(\.frameID), [described])
    }

    /// Far more screens than the gate's pool between the described one and where the walk begins.
    func testCopiesDoNotCrowdOutTheScreenTheyCameFrom() async throws {
        _ = try await describedScreen()
        let waiting = try await screens(200, from: 100)
        let indexer = try await indexer()
        _ = await drain(indexer)
        let counts = try await database.semanticSentAndReused(sinceMs: 0)
        XCTAssertEqual(counts.reused, waiting.count)
    }

    func testAnOlderRequestDoesNotWalkTheSameStretchAgain() async throws {
        let described = try await describedScreen()
        _ = try await screens(40, from: 400, text: (0..<40).map { "harbour\($0)word" }.joined(separator: " "))
        for _ in 0..<24 {
            let request = try await database.recordSemanticIndexDispatch(
                frameIDs: [described], lane: "fresh", requestedAtMs: Int64(Date().timeIntervalSince1970 * 1000), arm: SemanticIndexQueries.appleArm)
            try await database.updateSemanticIndexRequestOutcome(requestRowID: request, status: "success", httpStatus: 200, errorMessage: nil)
        }
        let indexer = try await indexer()
        let slices = await drain(indexer)
        XCTAssertEqual(slices, 5, "20 requests, three slices of the 40, and 5 older requests with nothing left to walk")
    }

    func testWhatWasWalkedIsTakenOut() {
        var sweep = SemanticIndexer.Sweep()
        XCTAssertEqual(sweep.take(10...20, of: "a"), [10...20])
        XCTAssertEqual(sweep.take(40...50, of: "a"), [40...50])
        XCTAssertEqual(sweep.take(5...60, of: "a"), [5...9, 21...39, 51...60])
        XCTAssertEqual(sweep.take(12...55, of: "a"), [])
        XCTAssertEqual(sweep.take(55...70, of: "a"), [61...70])
        XCTAssertEqual(sweep.take(10...20, of: "b"), [10...20])
    }

    // MARK: - Helpers

    private func describedScreen(second: Int = 0, text: String? = nil) async throws -> Int64 {
        let id = try await screens(1, from: second, text: text)[0]
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let request = try await database.recordSemanticIndexDispatch(
            frameIDs: [id], lane: "fresh", requestedAtMs: now, arm: SemanticIndexQueries.appleArm)
        try await database.updateSemanticIndexRequestOutcome(requestRowID: request, status: "success", httpStatus: 200, errorMessage: nil)
        try await database.writeSemanticDescription(frameID: id, description: "Pretended words about the garden.", indexedAtMs: now)
        return id
    }

    private func screens(_ count: Int, from second: Int, text: String? = nil) async throws -> [Int64] {
        func date(_ second: Int) -> Date { Date(timeIntervalSince1970: Double(start) / 1000 + Double(second)) }
        let segment = try await database.insertSegment(
            bundleID: "com.example.notes", startDate: date(second), endDate: date(second + 600), windowName: "Notes", browserUrl: nil, type: 0)
        var ids: [Int64] = []
        for index in 0..<count {
            let id = try await database.insertFrame(FrameReference(
                id: FrameID(value: 0), timestamp: date(second + index * 10), segmentID: AppSegmentID(value: segment),
                videoID: VideoSegmentID(value: 0), frameIndexInSegment: 0,
                metadata: FrameMetadata(appBundleID: "com.example.notes", appName: "Notes", browserURL: nil, displayID: 1), source: .native))
            try await database.updateFrameProcessingStatus(frameID: id, status: 4)
            try await database.markFrameReadable(frameID: id)
            _ = try await database.indexFrameText(mainText: text ?? page, chromeText: nil, windowTitle: "Notes", segmentId: segment, frameId: id)
            ids.append(id)
        }
        return ids
    }
}
