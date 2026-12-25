import XCTest
import RecorderShared
@testable import RecorderDatabase
@testable import RecorderProcessing

final class SemanticIndexGateTests: XCTestCase {

    private struct Fixture: Decodable {
        struct Screen: Decodable {
            let ms: Int64
            let segment: Int64
            let title: String?
            let url: String?
            let texts: [String?]
            let description: String?
        }
        let screens: [Screen]
        let model: SemanticIndexGate.Model
        let token_counts: [Int]
        let features: [[Double?]]
        let scores: [Double]
    }

    private func loadFixture() throws -> Fixture {
        try JSONDecoder().decode(Fixture.self, from: Data(semanticIndexGateFixture.utf8))
    }

    private func screens(_ fixture: Fixture) -> [SemanticIndexGate.Screen] {
        fixture.screens.enumerated().map { index, s in
            SemanticIndexGate.Screen(
                frameID: Int64(index + 1), createdAtMs: s.ms, segmentID: s.segment, windowName: s.title, browserURL: s.url,
                ocrTexts: s.texts, description: s.description
            )
        }
    }

    // MARK: - Same numbers as Python

    func testFeaturesAndScoresMatchPython() throws {
        let fixture = try loadFixture()
        try fixture.model.validate()
        let screens = screens(fixture)
        XCTAssertEqual(screens.map(\.tokens.count), fixture.token_counts)

        let rows = SemanticIndexGate.features(of: screens[0], against: Array(screens.dropFirst()))
        XCTAssertEqual(rows.count, fixture.features.count)
        for (screen, (row, expected)) in zip(rows, fixture.features).enumerated() {
            XCTAssertEqual(row.count, fixture.model.features.count)
            for (name, (value, wanted)) in zip(fixture.model.features, zip(row, expected)) {
                if let wanted {
                    XCTAssertEqual(value, wanted, accuracy: 1e-9, "screen \(screen), \(name)")
                } else {
                    XCTAssertTrue(value.isNaN, "screen \(screen), \(name)")
                }
            }
            XCTAssertEqual(fixture.model.score(row), fixture.scores[screen], accuracy: 1e-9)
        }
    }

    // MARK: - Decisions

    func testReusesTheBestCandidateAndNothingWithoutOne() throws {
        let fixture = try loadFixture()
        let gate = SemanticIndexGate(model: fixture.model)
        let all = screens(fixture)
        let decision = gate.decide(all[0], pool: Array(all.dropFirst()))
        let best = try XCTUnwrap(fixture.scores.indices.max { fixture.scores[$0] < fixture.scores[$1] })
        XCTAssertEqual(decision.candidateFrameID, Int64(best + 2))
        XCTAssertEqual(decision.score, fixture.scores[best], accuracy: 1e-9)
        XCTAssertEqual(decision.reuse, fixture.scores[best] >= fixture.model.threshold)

        XCTAssertEqual(gate.decide(all[0], pool: []), .ask)
        XCTAssertEqual(gate.decide(all[0], pool: [all[0]]), .ask, "a frame is no candidate for itself")
        XCTAssertEqual(gate.decide(all[4], pool: [all[1]]), .ask, "equal emptiness proves nothing")
        let dayLater = SemanticIndexGate.Screen(
            frameID: 99, createdAtMs: all[1].createdAtMs + fixture.model.span_ms + 1, segmentID: 7,
            windowName: "Garden plan", browserURL: nil, ocrTexts: fixture.screens[1].texts
        )
        XCTAssertEqual(gate.decide(dayLater, pool: [all[1]]), .ask)
    }

    func testDecisionIsFastEnough() throws {
        let gate = SemanticIndexGate(model: try loadFixture().model)
        func screen(_ id: Int64) -> SemanticIndexGate.Screen {
            let text = (0..<400).map { "word\($0 + Int(id) * 7)" }.joined(separator: " ")
            return SemanticIndexGate.Screen(
                frameID: id, createdAtMs: id * 1000, segmentID: 1, windowName: "w", browserURL: nil,
                ocrTexts: [text], description: String(text.prefix(300))
            )
        }
        let pool = (1...40).map { screen(Int64($0)) }
        let new = screen(41)
        let clock = ContinuousClock()
        let time = clock.measure { for _ in 0..<20 { _ = gate.decide(new, pool: pool) } }
        print("gate: \(time / 20) per decision (400 words, 40 candidates)")
        // Generous: debug builds are many times slower than what ships.
        XCTAssertLessThan(time / 20, .milliseconds(200))
    }

    // MARK: - Modes and broken files

    func testModeNeedsAModelAndIsNeverOnByItself() {
        XCTAssertEqual(SemanticIndexGate.mode(stored: nil, hasModel: false), .off)
        XCTAssertEqual(SemanticIndexGate.mode(stored: "on", hasModel: false), .off)
        XCTAssertEqual(SemanticIndexGate.mode(stored: nil, hasModel: true), .shadow)
        XCTAssertEqual(SemanticIndexGate.mode(stored: "off", hasModel: true), .off)
        XCTAssertEqual(SemanticIndexGate.mode(stored: "on", hasModel: true), .on)
        XCTAssertEqual(SemanticIndexGate.mode(stored: "enabled?", hasModel: true), .off)
    }

    func testUnusableModelFilesAreRefused() throws {
        let start = try XCTUnwrap(semanticIndexGateFixture.data(using: .utf8))
        let whole = try XCTUnwrap(JSONSerialization.jsonObject(with: start) as? [String: Any])
        let good = try XCTUnwrap(whole["model"] as? [String: Any])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("gate-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }

        func load(_ change: (inout [String: Any]) -> Void) throws -> SemanticIndexGate.Model {
            var model = good
            change(&model)
            try JSONSerialization.data(withJSONObject: model).write(to: url)
            return try SemanticIndexGate.Model(contentsOf: url)
        }
        func change(_ key: String, _ index: Int, _ value: Double) -> (inout [String: Any]) -> Void {
            { model in
                var numbers = model[key] as! [Double]
                numbers[index] = value
                model[key] = numbers
            }
        }

        XCTAssertNoThrow(try load { _ in })
        XCTAssertThrowsError(try load { $0["format"] = 2 })
        XCTAssertThrowsError(try load { $0["features"] = ["jaccard"] })
        XCTAssertThrowsError(try load { $0["threshold"] = 0 })
        XCTAssertThrowsError(try load { $0["weight"] = [0.5] })
        XCTAssertThrowsError(try load { $0["pool"] = nil })
        XCTAssertThrowsError(try load(change("scale", 3, 0)), "division by zero")
        // Uses "clicks", which this version cannot compute: scoring it as missing would be wrong silently.
        XCTAssertThrowsError(try load(change("weight", SemanticIndexGate.screenFeatures.count, 0.2)))
        try Data("not json".utf8).write(to: url)
        XCTAssertThrowsError(try SemanticIndexGate.Model(contentsOf: url))
        try FileManager.default.removeItem(at: url)
        XCTAssertThrowsError(try SemanticIndexGate.Model(contentsOf: url))
    }

    func testMetadataHoldsNumbersOnly() throws {
        let text = SemanticIndexGate.metadata(
            mode: .shadow, threshold: 0.66,
            decisions: [(7, .init(candidateFrameID: 3, score: 0.71239, reuse: true)), (8, .ask)], microseconds: 120
        )
        XCTAssertEqual(text, #"{"mode":"shadow","threshold":0.6600,"us":120,"decisions":[[7,3,0.7124,1],[8,0,0.0000,0]]}"#)
        XCTAssertNoThrow(try JSONSerialization.jsonObject(with: Data(text.utf8)))
    }
}
