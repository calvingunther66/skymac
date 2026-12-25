import RecorderDatabase
import XCTest
@testable import RecorderProcessing

final class FrameClassifierTests: XCTestCase {
    private struct Row: Decodable {
        struct Line: Decodable {
            let text: String
            let height: Double
            init(from decoder: Decoder) throws {
                var values = try decoder.unkeyedContainer()
                (text, height) = (try values.decode(String.self), try values.decode(Double.self))
            }
        }
        let bundle, title, url: String?
        let lines: [Line]
        let text: String
        let short: String?
        let ids: [UInt32]?
        let activity: String?
        let sensitive: Double?

        var screenLines: [ScreenText.Line] { lines.map { ScreenText.Line(text: $0.text, height: $0.height) } }
        var student: String { ScreenText.student(bundleID: bundle, title: title, url: url, lines: screenLines) }
    }

    func testTheTextIsTheOneTheModelWasTrainedOn() throws {
        let rows = try JSONDecoder().decode([Row].self, from: Data(screenTextFixture.utf8))
        XCTAssertGreaterThan(rows.count, 5)
        for row in rows {
            XCTAssertEqual(row.student, row.text)
            XCTAssertEqual(
                ScreenText.screen(bundleID: row.bundle, title: row.title, url: row.url, lines: row.screenLines, limit: 120), row.short)
        }
    }

    func testPrivateConversationsAndSecretsNeverReachTheModel() {
        let lines = ["dear ada", "secret plans", "see you"].map { ScreenText.Line(text: $0, height: 1) }
        let mail = ScreenText.student(bundleID: "com.apple.mail", title: "From Ada", url: nil, lines: lines)
        XCTAssertFalse(mail.contains("ada") || mail.contains("Ada") || mail.contains("plans"))
        XCTAssertFalse(ScreenText.mask("password: hunter2").contains("hunter2"))
    }

    /// Letters a, b, c and "ab", "abc", where "bc" was learned before "ab".
    func testPiecesJoinInTheOrderTheyWereLearned() throws {
        var data = Data()
        func add(_ values: UInt32...) { for v in values { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } } }
        add(0x534B_544B, 4, 3, 0)
        add(97, 1, 98, 2, 99, 3, 0x2581, 4)
        for byte in 0..<256 { add(1000 + UInt32(byte)) }
        func merge(_ a: UInt32, _ b: UInt32, _ rank: UInt32, _ id: UInt32) { add(b, a, rank, id) }
        merge(1, 2, 5, 12)
        merge(1, 23, 9, 123)
        merge(2, 3, 1, 23)
        let pieces = try WordPieces(data: data, special: ["<end>": 77])
        XCTAssertEqual(pieces.ids(of: "ab"), [12])
        XCTAssertEqual(pieces.ids(of: "abc"), [123])
        XCTAssertEqual(pieces.ids(of: "ab c<end>b"), [12, 4, 3, 77, 2])
        XCTAssertEqual(pieces.ids(of: "é"), [1000 + 0xC3, 1000 + 0xA9])
        XCTAssertEqual(pieces.ids(of: ""), [])
        XCTAssertThrowsError(try WordPieces(data: data.dropLast(4), special: [:]))
    }

    func testOnlyActivitiesTheModelIsGoodAtAreBelieved() {
        let limits = ["email": 0.5, "coding": 0.75]
        XCTAssertEqual(FrameClassifier.believed("email", 0.6, limits), "email")
        XCTAssertNil(FrameClassifier.believed("coding", 0.6, limits))
        XCTAssertNil(FrameClassifier.believed("media", 0.99, limits))
    }

    func testWithoutAModelNothingHappens() async {
        let nowhere = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let classifier = FrameClassifier(database: DatabaseManager(databasePath: ":memory:"), folder: nowhere)
        let line = ScreenText.Line(text: "some words", height: 1)
        await classifier.add(.init(frameID: 1, time: Date(), bundleID: nil, title: nil, url: nil, lines: [line, line, line]))
        await classifier.finish()
    }

    /// Real screens against Python. Only numbers are printed. See ml/frame-model/frame_model/fixture.py.
    func testRealScreensGiveTheSameAnswersAsPython() async throws {
        guard let path = ProcessInfo.processInfo.environment["SKYMAC_FRAME_PARITY"] else { throw XCTSkip("Needs the owner's screens") }
        let rows = try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n")
            .map { try JSONDecoder().decode(Row.self, from: Data($0.utf8)) }
        let model = try await FrameModel.load(from: FrameModel.folder)
        let clock = ContinuousClock()
        var texts = 0, ids = 0, judged = 0, activities = 0, apart = 0.0
        var building = Duration.zero, answering = Duration.zero
        for row in rows {
            var text = "", mine: [UInt32] = []
            building += clock.measure { text = row.student; mine = model.ids(of: text) }
            texts += text == row.text ? 1 : 0
            ids += model.ids(of: row.text) == row.ids ? 1 : 0
            _ = mine
            if let activity = row.activity, let sensitive = row.sensitive {
                judged += 1
                let began = clock.now
                let answer = try await model.answer(row.text)
                answering += clock.now - began
                activities += answer.guess == activity ? 1 : 0
                apart = max(apart, abs(answer.sensitive - sensitive))
            }
        }
        print("PARITY screens \(rows.count) texts \(texts) ids \(ids) activities \(activities)/\(judged) sensitive apart \(apart)",
            "text+ids \(building / rows.count) model \(answering / max(1, judged))")
        XCTAssertGreaterThanOrEqual(Double(texts), 0.99 * Double(rows.count))
        XCTAssertEqual(ids, rows.count)
        XCTAssertGreaterThanOrEqual(Double(activities), 0.95 * Double(judged))
        XCTAssertLessThan(apart, 0.05)
    }
}
