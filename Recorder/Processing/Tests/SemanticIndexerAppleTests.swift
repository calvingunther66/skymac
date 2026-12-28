import XCTest
import RecorderShared
import RecorderDatabase
import RecorderStorage
@testable import RecorderSearch
@testable import RecorderProcessing

/// Who is sent what, with a pretended shortcut, a pretended network and settings of the test's own.
final class SemanticIndexerAppleTests: XCTestCase {
    private var database: DatabaseManager!
    private var indexer: SemanticIndexer!
    private var folder: URL!
    private var settings: UserDefaults!
    private var suite: String!
    private let apple = PretendApple()
    private let keyReads = Count()
    private let shortcut = "0B6F1C2A-1111-4222-8333-444455556666"
    private let start = Int64(Date().timeIntervalSince1970 * 1000) - 3_600_000

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("apple-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        suite = "skymac-apple-test-\(UUID().uuidString)"
        settings = UserDefaults(suiteName: suite)
        database = DatabaseManager(databasePath: "file:memdb_apple_\(UUID().uuidString)?mode=memory&cache=private")
        try await database.initialize()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NoNetwork.self]
        NoNetwork.requests.reset()
        let reads = keyReads
        indexer = SemanticIndexer(
            database: database, storage: StorageManager(storageRoot: folder),
            entityMesh: NoMesh(), cognitiveSessionizer: NoSessions(), vectorEngine: NoVectors(),
            openRouterClient: OpenRouterClient(session: URLSession(configuration: configuration)),
            appleCloud: apple, settings: UserDefaults(suiteName: suite),
            readKey: { reads.add(); return .key("invented") }
        )
        await indexer.useGate(modelURL: folder.appendingPathComponent("no-model.json"), mode: "off")
        await indexer.useFrameImages { _ in Data("picture".utf8) }
        settings.set(true, forKey: OpenRouterCredentialsManager.semanticIndexingEnabledDefaultsKey)
    }

    override func tearDown() async throws {
        settings.removePersistentDomain(forName: suite)
        try await database.close()
        try? FileManager.default.removeItem(at: folder)
    }

    private func pickApple() {
        settings.set(DescriptionProvider.apple.rawValue, forKey: DescriptionProvider.defaultsKey)
        settings.set(shortcut, forKey: DescriptionProvider.shortcutIDKey)
    }

    private func cycle() async -> SemanticIndexer.BatchOutcome {
        await indexer.describeInTheCloud(nowMs: Int64(Date().timeIntervalSince1970 * 1000))
    }

    func testNothingGoesToAppleUntilItIsPicked() async throws {
        _ = try await frames(3)
        settings.set(shortcut, forKey: DescriptionProvider.shortcutIDKey)
        _ = await cycle()
        let calls = await apple.calls
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(NoNetwork.requests.value, 1, "OpenRouter, as before; and its failure does not go to Apple")
        let after = await apple.listed
        XCTAssertEqual(after, 0)
    }

    func testWithApplePickedNothingGoesToOpenRouterAndTheKeyIsNotRead() async throws {
        let ids = try await frames(7)
        pickApple()
        _ = await cycle()
        let sent = await apple.sent
        XCTAssertEqual(sent.map(\.count), [5], "batches of five")
        XCTAssertEqual(NoNetwork.requests.value, 0)
        XCTAssertEqual(keyReads.value, 0)
        let described = try await database.getSemanticDescription(frameID: sent[0][0])
        XCTAssertEqual(described, "Pretended words about a screen.")
        XCTAssertTrue(ids.contains(sent[0][0]))
        let marked = try await database.isAppleDescribedSemanticFrame(frameID: sent[0][0])
        XCTAssertTrue(marked)

        // A failure does not fall back either.
        await apple.fail(.timedOut)
        _ = await cycle()
        XCTAssertEqual(NoNetwork.requests.value, 0)
        XCTAssertEqual(keyReads.value, 0)
    }

    func testAppleCountsApart() async throws {
        _ = try await frames(2)
        pickApple()
        _ = await cycle()
        let day = start - 90_000_000
        let applesToday = try await database.countAppleSemanticRequestsToday(utcDayStartMs: day)
        let others = try await database.countVisualIndexingSemanticRequestsToday(utcDayStartMs: day)
        let total = try await database.countTotalSemanticRequestsToday(utcDayStartMs: day)
        XCTAssertEqual([applesToday, others, total], [1, 0, 0])
    }

    func testAtMostTwoHundredADay() async throws {
        _ = try await frames(2)
        pickApple()
        for _ in 0..<SemanticIndexer.dailyAppleBudget {
            _ = try await database.recordSemanticIndexDispatch(
                frameIDs: [1], lane: "fresh", requestedAtMs: Int64(Date().timeIntervalSince1970 * 1000), arm: SemanticIndexQueries.appleArm)
        }
        _ = await cycle()
        let calls = await apple.calls
        let status = await indexer.currentStatus
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(status, .budgetExhausted)
    }

    func testARecordedSearchSendsNoPicturesAndDoesNotCountForApple() async throws {
        let ids = try await frames(2)
        pickApple()
        _ = try await database.recordSearchRequestDispatch(frameIDs: ids, requestedAtMs: Int64(Date().timeIntervalSince1970 * 1000))
        _ = await cycle()
        let sent = await apple.sent
        XCTAssertEqual(sent, [ids], "the batch of the queue and nothing for the search")
        XCTAssertEqual(NoNetwork.requests.value, 0)
        let applesToday = try await database.countAppleSemanticRequestsToday(utcDayStartMs: 0)
        XCTAssertEqual(applesToday, 1)
    }

    func testNothingIsSentIfTheChoiceChangesDuringTheWait() async throws {
        let ids = try await frames(2)
        let suite = self.suite!
        let changes: [@Sendable (UserDefaults) -> Void] = [
            { $0.set(false, forKey: OpenRouterCredentialsManager.semanticIndexingEnabledDefaultsKey) },
            { $0.set(DescriptionProvider.openRouter.rawValue, forKey: DescriptionProvider.defaultsKey) },
            { $0.set("0B6F1C2A-1111-4222-8333-000000000000", forKey: DescriptionProvider.shortcutIDKey) }
        ]
        for change in changes {
            pickApple()
            settings.set(true, forKey: OpenRouterCredentialsManager.semanticIndexingEnabledDefaultsKey)
            await apple.whileWaiting { change(UserDefaults(suiteName: suite)!) }
            let outcome = await cycle()
            guard case .waiting = outcome else { return XCTFail("\(outcome)") }
        }
        let calls = await apple.calls
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(NoNetwork.requests.value, 0)
        let pending = try await database.selectPendingSemanticFrames(limit: 10, freshCutoffMs: 0)
        XCTAssertEqual(Set(pending.map(\.frameID)), Set(ids))
    }

    func testAScreenAppleDoesNotAnswerAboutDoesNotHoldUpTheRest() async throws {
        let ids = try await frames(7)
        pickApple()
        await apple.refuse(ids[6])
        for _ in 0..<8 { _ = await cycle() }
        let sent = await apple.sent
        XCTAssertEqual(sent.map(\.count), [5, 2, 1, 1, 1, 1, 1], "the rest first, then those of the refused batch one by one")
        let pending = try await database.selectPendingSemanticFrames(limit: 10, freshCutoffMs: 0)
        XCTAssertEqual(pending.map(\.frameID), [ids[6]])
        let message = await indexer.currentStatusMessage
        XCTAssertTrue(message?.contains("left until") == true)
    }

    func testANearIdenticalSiblingIsNamedAsApples() async throws {
        let ids = try await frames(2, text: Self.page, apart: 1)
        pickApple()
        _ = await cycle()
        let sent = await apple.sent
        XCTAssertEqual(sent.map(\.count), [1])
        for id in ids {
            let described = try await database.getSemanticDescription(frameID: id)
            let marked = try await database.isAppleDescribedSemanticFrame(frameID: id)
            XCTAssertNotNil(described)
            XCTAssertTrue(marked, "frame \(id)")
        }
    }

    func testAReusedDescriptionOfApplesIsNamedAsApples() async throws {
        await indexer.useGate(modelURL: try writeGateModel(in: folder), mode: "on")
        let segment = try await database.insertSegment(
            bundleID: "com.example.notes", startDate: date(0), endDate: date(600), windowName: "Notes", browserUrl: nil, type: 0)
        _ = try await frames(1, text: Self.page, segment: segment)
        pickApple()
        _ = await cycle()
        let later = try await frames(1, text: Self.page + " tick", segment: segment, from: 400)[0]
        _ = await cycle()
        let calls = await apple.calls
        XCTAssertEqual(calls, 1, "the second was not sent")
        let described = try await database.getSemanticDescription(frameID: later)
        XCTAssertEqual(described, "Pretended words about a screen.")
        let marked = try await database.isAppleDescribedSemanticFrame(frameID: later)
        XCTAssertTrue(marked)
    }

    func testExcludedAppsAndPasswordManagersAreNeverInARun() async throws {
        let fine = try await frames(1)
        _ = try await frames(1, bundleID: "com.example.excluded")
        _ = try await frames(1, bundleID: "com.1password.1password")
        _ = try await frames(1, bundleID: "com.google.Chrome", url: "https://vault.bitwarden.com/#/vault")
        await indexer.updateAppFilterPolicy(AppFilterPolicy(excludedBundleIDs: ["com.example.excluded"]))
        pickApple()
        _ = await cycle()
        let sent = await apple.sent
        XCTAssertEqual(sent, [fine])
    }

    func testAShortcutThatIsGoneOrNotChosenGetsNothing() async throws {
        _ = try await frames(2)
        pickApple()
        await apple.lose()
        _ = await cycle()
        var status = await indexer.currentStatus
        var message = await indexer.currentStatusMessage
        XCTAssertEqual(status, .needsShortcut)
        XCTAssertTrue(message?.contains("gone") == true)
        settings.removeObject(forKey: DescriptionProvider.shortcutIDKey)
        _ = await cycle()
        status = await indexer.currentStatus
        message = await indexer.currentStatusMessage
        XCTAssertEqual(status, .needsShortcut)
        XCTAssertTrue(message?.contains("Choose a shortcut") == true)
        let calls = await apple.calls
        XCTAssertEqual(calls, 0)
        let day = try await database.countAppleSemanticRequestsToday(utcDayStartMs: 0)
        XCTAssertEqual(day, 0)
    }

    func testThreeFailuresWaitAndNoFrameIsStruck() async throws {
        let ids = try await frames(2)
        pickApple()
        await apple.fail(.unusableAnswer)
        for _ in 0..<5 { _ = await cycle() }
        let calls = await apple.calls
        let status = await indexer.currentStatus
        let message = await indexer.currentStatusMessage
        XCTAssertEqual(calls, 3)
        XCTAssertEqual(status, .waiting)
        XCTAssertTrue(message?.contains("Waiting until") == true)
        let pending = try await database.selectPendingSemanticFrames(limit: 10, freshCutoffMs: 0)
        XCTAssertEqual(Set(pending.map(\.frameID)), Set(ids), "still waiting, and none of them a try short")    }

    func testThreeSuchHoursWaitUntilTheNextDay() {
        var pace = AppleCloudPace()
        let now: Int64 = 1_800_000_000_000
        for hour in 1...3 {
            pace.failed(nowMs: now)
            pace.failed(nowMs: now)
            XCTAssertEqual(pace.hoursWaited, hour - 1)
            pace.failed(nowMs: now)
            XCTAssertEqual(pace.waitUntilMs, now + 3_600_000)
        }
        for _ in 0..<3 { pace.failed(nowMs: now) }
        let midnight = SemanticQuotaTime.nextUTCMidnight(after: Date(timeIntervalSince1970: Double(now) / 1000))
        XCTAssertEqual(pace.waitUntilMs, Int64(midnight.timeIntervalSince1970 * 1000))
        pace.succeeded()
        XCTAssertEqual(pace, AppleCloudPace())
    }

    // MARK: - Helpers

    private static let page = (0..<40).map { "garden\($0)word" }.joined(separator: " ")

    /// Frames that wait to be described, each of its own screen unless `text` is given.
    private func frames(
        _ count: Int, bundleID: String = "com.example.notes", url: String? = nil,
        text: String? = nil, segment existing: Int64? = nil, from: Int = 0, apart: Int = 60
    ) async throws -> [Int64] {
        var segment = existing ?? 0
        if existing == nil {
            segment = try await database.insertSegment(
                bundleID: bundleID, startDate: date(0), endDate: date(600), windowName: "Notes", browserUrl: url, type: 0)
        }
        var ids: [Int64] = []
        for index in 0..<count {
            let id = try await database.insertFrame(FrameReference(
                id: FrameID(value: 0), timestamp: date(from + index * apart), segmentID: AppSegmentID(value: segment),
                videoID: VideoSegmentID(value: 0), frameIndexInSegment: 0,
                metadata: FrameMetadata(appBundleID: bundleID, appName: "Notes", browserURL: url, displayID: 1), source: .native))
            try await database.updateFrameProcessingStatus(frameID: id, status: 4)
            try await database.markFrameReadable(frameID: id)
            let words = (0..<30).map { "screen\(id)word\($0)" }.joined(separator: " ")
            _ = try await database.indexFrameText(mainText: text ?? words, chromeText: nil, windowTitle: "Notes", segmentId: segment, frameId: id)
            ids.append(id)
        }
        return ids
    }

    private func date(_ second: Int) -> Date { Date(timeIntervalSince1970: Double(start) / 1000 + Double(second)) }
}

private actor PretendApple: AppleCloudDescribing {
    private(set) var sent: [[Int64]] = []
    private(set) var listed = 0
    private var gone = false
    private var failure: AppleCloudError?
    private var refused: Int64?
    private var meanwhile: (@Sendable () -> Void)?
    var calls: Int { sent.count }

    func lose() { gone = true }
    func fail(_ error: AppleCloudError) { failure = error }
    func refuse(_ frameID: Int64) { refused = frameID }
    func whileWaiting(_ change: @escaping @Sendable () -> Void) { meanwhile = change }

    func shortcuts() async throws -> [AppleShortcut] {
        listed += 1
        return gone ? [] : [AppleShortcut(id: "0B6F1C2A-1111-4222-8333-444455556666", name: "Describe")]
    }

    func describe(
        _ frames: [OpenRouterClient.SemanticFrameInput], shortcut: String, stillWanted: @Sendable () -> Bool
    ) async throws -> OpenRouterClient.DescribeOutcome {
        meanwhile?()
        guard stillWanted() else { throw CancellationError() }
        sent.append(frames.map(\.frameID))
        if let failure { throw failure }
        if frames.contains(where: { $0.frameID == refused }) { throw AppleCloudError.unusableAnswer }
        return OpenRouterClient.DescribeOutcome(
            parsed: frames.map { .init(frameID: $0.frameID, description: "Pretended words about a screen.") }, unparsedFrameIDs: [],
            truncated: false, finishReason: nil, promptTokens: nil, completionTokens: nil, bodyBytes: 0, latencyMs: 0,
            contentWasEmpty: false)
    }

    func removeLeftovers() async {}
}

private final class Count: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
    func reset() { lock.withLock { count = 0 } }
}

/// Counts what would go to OpenRouter, and lets none of it out.
private final class NoNetwork: URLProtocol, @unchecked Sendable {
    static let requests = Count()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests.add()
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}
