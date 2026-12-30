import XCTest
import RecorderShared
import RecorderDatabase
import RecorderStorage
@testable import RecorderProcessing

/// The gate inside the real indexer, against a real in-memory database: what is sent, what is written, what is recorded.
final class SemanticIndexerGateTests: XCTestCase {
    private var database: DatabaseManager!
    private var indexer: SemanticIndexer!
    private var folder: URL!
    private var suite: String!
    private let start: Int64 = 1_800_000_000_000
    private let page = (0..<40).map { "garden\($0)word" }.joined(separator: " ")
    private let otherPage = (0..<40).map { "harbour\($0)word" }.joined(separator: " ")

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("gate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        database = DatabaseManager(databasePath: "file:memdb_gate_\(UUID().uuidString)?mode=memory&cache=private")
        try await database.initialize()
        // Settings of the test's own: whom the person picked decides the gate's usual mode.
        suite = "skymac-gate-test-\(UUID().uuidString)"
        indexer = SemanticIndexer(
            database: database, storage: StorageManager(storageRoot: folder),
            entityMesh: NoMesh(), cognitiveSessionizer: NoSessions(), vectorEngine: NoVectors(),
            settings: UserDefaults(suiteName: suite)
        )
    }

    override func tearDown() async throws {
        UserDefaults.standard.removePersistentDomain(forName: suite)
        try await database.close()
        try? FileManager.default.removeItem(at: folder)
    }

    func testWithoutPermissionForTheKeyTheCloudWaitsAndSaysSo() async {
        let refused = await indexer.cloudKey { .refused }
        let status = await indexer.currentStatus
        let message = await indexer.currentStatusMessage
        XCTAssertNil(refused)
        XCTAssertEqual(status, .needsPermission)
        XCTAssertTrue(message?.contains("Needs your OK") == true)

        let allowed = await indexer.cloudKey { .key("invented") }
        XCTAssertEqual(allowed, "invented")
        _ = await indexer.cloudKey { .missing }
        let missing = await indexer.currentStatus
        XCTAssertEqual(missing, .awaitingKey)
    }

    func testWithoutAModelTheFirstGroupsAreSentAndNothingIsRecorded() async throws {
        await indexer.useGate(modelURL: folder.appendingPathComponent("missing.json"), mode: "on")
        let result = try await run(limit: 2)
        XCTAssertEqual(result.mode, .off)
        XCTAssertEqual(result.toSend.map(\.representative.frameID), result.expected.prefix(2).map { $0 })
        XCTAssertEqual(result.reused, 0)
        let recorded = try await gateMetrics()
        XCTAssertEqual(recorded, 0)
    }

    func testABrokenModelChangesNothing() async throws {
        let url = folder.appendingPathComponent("broken.json")
        try Data("{}".utf8).write(to: url)
        await indexer.useGate(modelURL: url, mode: "on")
        let result = try await run(limit: 3)
        XCTAssertEqual(result.mode, .off)
        XCTAssertEqual(result.toSend.map(\.representative.frameID), result.expected)
    }

    func testShadowSendsTheSameGroupsAndOnlyDecides() async throws {
        await indexer.useGate(modelURL: try writeModel(), mode: nil)
        let result = try await run(limit: 3)
        XCTAssertEqual(result.mode, .shadow)
        XCTAssertEqual(result.toSend.map(\.representative.frameID), result.expected)
        XCTAssertEqual(result.reused, 0)
        XCTAssertEqual(result.decisions.map(\.reuse), [true, false, false])
        XCTAssertEqual(result.decisions.first?.candidateFrameID, result.described)
        let description = try await database.getSemanticDescription(frameID: result.expected[0])
        XCTAssertNil(description, "shadow must not write")
    }

    func testOnReusesTheDescriptionAndSendsTheRest() async throws {
        await indexer.useGate(modelURL: try writeModel(), mode: "on")
        let result = try await run(limit: 3)
        XCTAssertEqual(result.mode, .on)
        XCTAssertEqual(result.toSend.map(\.representative.frameID), Array(result.expected.dropFirst()))
        XCTAssertEqual(result.reused, 1)
        let description = try await database.getSemanticDescription(frameID: result.expected[0])
        XCTAssertEqual(description, "A page about the garden0word.")
        let recorded = try await gateMetrics()
        XCTAssertEqual(recorded, 1)

        // The copy must not become a source itself: only the frame the cloud model described is offered.
        let sources = try await database.selectDescribedSemanticFrames(
            bundleID: "com.example.notes", aroundMs: start, spanMs: 86_400_000, limit: 40
        )
        XCTAssertEqual(sources.map(\.frameID), [result.described])
    }

    func testAppsWhoseTextDoesNotTrackTheScreenAreAlwaysSent() async throws {
        await indexer.useGate(modelURL: try writeModel(), mode: "on")
        let result = try await run(limit: 3, bundleID: "com.anthropic.claudefordesktop")
        XCTAssertEqual(result.toSend.map(\.representative.frameID), result.expected)
        XCTAssertEqual(result.reused, 0)
        let terminal = try await run(limit: 3, bundleID: "com.apple.Terminal")
        XCTAssertEqual(terminal.toSend.count, 3)
        XCTAssertTrue(terminal.decisions.isEmpty, "never measured, so not even scored")
    }

    // MARK: - Helpers

    private struct Run {
        let mode: SemanticIndexGate.Mode
        let toSend: [SemanticFrameGrouper.Group]
        let reused: Int
        let decisions: [SemanticIndexGate.Decision]
        /// The new frames in the order given: same page as the described one, another page, too little text.
        let expected: [Int64]
        let described: Int64
    }

    private func run(limit: Int, bundleID: String = "com.example.notes") async throws -> Run {
        let segment = try await database.insertSegment(
            bundleID: bundleID, startDate: date(0), endDate: date(600), windowName: "Notes", browserUrl: nil, type: 0
        )
        let described = try await frame(atSecond: 0, text: page, segment: segment)
        let request = try await database.recordSemanticIndexDispatch(frameIDs: [described], lane: "fresh", requestedAtMs: start + 1000)
        try await database.updateSemanticIndexRequestOutcome(requestRowID: request, status: "success", httpStatus: 200, errorMessage: nil)
        try await database.writeSemanticDescription(
            frameID: described, description: "A page about the garden0word.", indexedAtMs: start + 5000
        )
        var pending: [SemanticIndexQueries.PendingFrame] = []
        for (index, text) in [page + " tick", otherPage, "tiny"].enumerated() {
            let id = try await frame(atSecond: 400 + index, text: text, segment: segment)
            pending.append(SemanticIndexQueries.PendingFrame(
                frameID: id, videoID: 0, frameIndexInSegment: 0, createdAtMs: start + Int64(400 + index) * 1000,
                bundleID: bundleID, windowName: "Notes", browserUrl: nil, segmentID: segment
            ))
        }
        let groups = pending.map { frame in
            SemanticFrameGrouper.Group(representative: SemanticFrameGrouper.Frame(
                frameID: frame.frameID, segmentID: segment, bundleID: bundleID, contextKey: "", createdAtMs: frame.createdAtMs, tokens: nil
            ), siblings: [])
        }
        let result = await indexer.applyGate(
            to: groups, byID: Dictionary(uniqueKeysWithValues: pending.map { ($0.frameID, $0) }), limit: limit
        )
        return Run(
            mode: result.mode, toSend: result.toSend, reused: result.reusedCount,
            decisions: result.decisions.map(\.decision), expected: pending.map(\.frameID), described: described
        )
    }

    private func date(_ second: Int) -> Date {
        Date(timeIntervalSince1970: Double(start) / 1000 + Double(second))
    }

    private func frame(atSecond second: Int, text: String, segment: Int64) async throws -> Int64 {
        let id = try await database.insertFrame(FrameReference(
            id: FrameID(value: 0), timestamp: date(second), segmentID: AppSegmentID(value: segment),
            videoID: VideoSegmentID(value: 0), frameIndexInSegment: 0,
            metadata: FrameMetadata(appBundleID: "com.example.notes", appName: "Notes", browserURL: nil, displayID: 1), source: .native
        ))
        _ = try await database.indexFrameText(mainText: text, chromeText: nil, windowTitle: "Notes", segmentId: segment, frameId: id)
        return id
    }

    private func gateMetrics() async throws -> Int64 {
        try await database.getDailyMetrics(
            metricType: .semanticIndexGate, from: Date(timeIntervalSinceNow: -86_400), to: Date(timeIntervalSinceNow: 86_400)
        ).reduce(0) { $0 + $1.value }
    }

    private func writeModel() throws -> URL { try writeGateModel(in: folder) }
}

/// Reuse exactly when more than half of all words are shared.
func writeGateModel(in folder: URL) throws -> URL {
    let count = SemanticIndexGate.screenFeatures.count + SemanticIndexGate.eventFeatures.count
    func only(_ index: Int, _ value: Double) -> [Double] { (0..<count).map { $0 == index ? value : 0 } }
    let model: [String: Any] = [
        "format": 1, "features": SemanticIndexGate.screenFeatures + SemanticIndexGate.eventFeatures,
        "weight": only(0, 10), "mean": only(0, 0.5), "scale": Array(repeating: 1.0, count: count),
        "bias": 0, "threshold": 0.5, "pool": 40, "span_ms": 86_400_000, "min_tokens": 8
    ]
    let url = folder.appendingPathComponent("model.json")
    try JSONSerialization.data(withJSONObject: model).write(to: url)
    return url
}

actor NoMesh: EntityMeshProtocol {
    func harvestEntities(
        from text: String, appName: String?, windowTitle: String?, browserURL: String?, frameID: Int64, episodeID: Int64?
    ) async throws -> [MemoryEntity] { [] }
    func findAssociatedEntities(for entityID: Int64, limit: Int) async throws -> [(entity: MemoryEntity, weight: Double)] { [] }
    func findFramesForEntity(normalizedValue: String, limit: Int) async throws -> [Int64] { [] }
}

actor NoSessions: CognitiveSessionizerProtocol {
    func clusterFrames(_ candidates: [PendingCognitiveFrame]) async throws -> [CognitiveEpisode] { [] }
    func getEpisode(for frameID: FrameID) async throws -> CognitiveEpisode? { nil }
    func getEpisodes(from startDate: Date, to endDate: Date, limit: Int) async throws -> [CognitiveEpisode] { [] }
}

actor NoVectors: AcceleratedVectorEngineProtocol {
    var vectorCount: Int { 0 }
    func initialize() async throws {}
    func addVector(frameID: FrameID, vector: [Float]) async throws {}
    func removeVector(frameID: FrameID) async throws {}
    func searchNearest(queryVector: [Float], limit: Int) async throws -> [(frameID: FrameID, similarity: Float)] { [] }
    func clear() async throws {}
    func embedTextOnDevice(_ text: String) -> [Float] { [1] }
    func flushPendingPersist() {}
}
