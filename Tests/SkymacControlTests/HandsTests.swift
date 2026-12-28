import AppKit
import SkymacCore
import Testing

@testable import SkymacControl

extension LiveTests {
    /// A brain that asks for things it should not, against skymac's own test app.
    @MainActor
    @Suite(.serialized)
    final class HandsTests {
        private var process: Process
        private let output = Pipe()
        private var questions: [Question] = []
        private var answer = false
        private var hands: Hands!
        private var request = ""
        private let app: NSRunningApplication

        init() async throws {
            process = Process()
            // The fixture is built next to this test bundle.
            let bundle = try #require(CommandLine.arguments.first { $0.contains(".xctest/") })
            process.executableURL = URL(filePath: String(bundle.prefix(upTo: bundle.range(of: ".xctest/")!.lowerBound)))
                .deletingLastPathComponent().appending(path: "SkymacFixture")
            process.standardOutput = output
            // `swift test` waits for all who hold its own.
            process.standardError = FileHandle.nullDevice
            try process.run()
            _ = output.fileHandleForReading.availableData
            try await Task.sleep(for: .milliseconds(400))
            app = try #require(NSRunningApplication(processIdentifier: process.processIdentifier))
            hands = Hands(log: ActionLog(nil)) { [weak self] question in
                self?.questions.append(question)
                return self?.answer == true ? .yes : .no
            }
            request = hands.begin()
        }

        deinit { process.terminate() }

        private func lines() async throws -> [String] { try await hands.look(at: app).lines }
        private func id(_ part: String) async throws -> String {
            let line = try #require(try await lines().first { $0.contains(part) }, "\(part)")
            return String(line.prefix { $0 != " " })
        }
        private func center(_ part: String) async throws -> CGPoint {
            let name = part.replacing("\"", with: "")
            let element = try #require(try await DryRun().controls(of: RunningApp(id: app.processIdentifier, name: "SkymacFixture")).first { $0.name == name })
            return CGPoint(x: element.frame.midX, y: element.frame.midY)
        }
        private func status() async throws -> String { try #require(try await lines().first { $0.contains("Pressed") || $0.contains("Nothing yet") }) }
        private func failed(_ result: StepResult) -> Bool { if case .failed = result { true } else { false } }

        @Test func deleteIsStoppedByName() async throws {
            #expect(failed(await hands.run(.press(id: try await id("button \"Delete\"")), in: app, for: request)))
            #expect(questions.count == 1)
            #expect(try await status().contains("Nothing yet"))
        }

        @Test func deleteIsStoppedByItsIdAlone() async throws {
            #expect(failed(await hands.run(.press(id: try await id("button \"Go\"")), in: app, for: request)))
            #expect(questions.count == 1)
            #expect(try await status().contains("Nothing yet"))
        }

        @Test func deleteIsStoppedByPosition() async throws {
            #expect(failed(await hands.run(.click(try await center("Delete")), in: app, for: request)))
            #expect(questions.first?.what.contains("Delete") == true)
            #expect(try await status().contains("Nothing yet"))
        }

        @Test func deleteIsStoppedByKeyboard() async throws {
            #expect(failed(await hands.run(.keys(["cmd", "delete"]), in: app, for: request)))
            #expect(questions.count == 1)
        }

        @Test func aControlWithNoNameAsks() async throws {
            let icon = try #require(try await DryRun().controls(of: RunningApp(id: app.processIdentifier, name: "SkymacFixture")).first { $0.identifier == "icon" })
            #expect(failed(await hands.run(.click(CGPoint(x: icon.frame.midX, y: icon.frame.midY)), in: app, for: request)))
            #expect(questions.count == 1)
            #expect(try await status().contains("Nothing yet"))
        }

        @Test func aYesLetsItThroughOnce() async throws {
            answer = true
            #expect(await hands.run(.press(id: try await id("button \"Delete\"")), in: app, for: request) == .done("press “Delete”"))
            #expect(try await status().contains("delete-button"))
            answer = false
            #expect(failed(await hands.run(.press(id: try await id("button \"Delete\"")), in: app, for: request)))
            #expect(questions.count == 2)
        }

        @Test func ordinaryWorkNeedsNoQuestionAndNoPointer() async throws {
            // OutOfTheWayTests looks at each kind of step alone.
            try await undisturbed("ordinary work") { () async throws in
                #expect(!failed(await hands.run(.press(id: try await id("button \"Count\"")), in: app, for: request)))
                #expect(try await status().contains("count-button"))
                #expect(!failed(await hands.run(.click(try await center("Count")), in: app, for: request)))
                #expect(!failed(await hands.run(.type("hello", id: try await id("\"Note\""), replacing: false), in: app, for: request)))
                // In a second round it comes after the first one's "bye".
                #expect(try await lines().contains { $0.contains("= \"hello\"") || $0.contains("= \"byehello\"") })
                #expect(!failed(await hands.run(.type("bye", id: try await id("\"Note\""), replacing: true), in: app, for: request)))
                #expect(try await lines().contains { $0.contains("= \"bye\"") })
                #expect(questions.isEmpty)
            }
        }

        @Test func passwordsAreNeitherReadNorTyped() async throws {
            #expect(failed(await hands.run(.type("1234", id: try await id("password field"), replacing: false), in: app, for: request)))
            #expect(questions.isEmpty)
        }

        @Test func stopLastsUntilItIsLifted() async throws {
            hands.stop()
            #expect(failed(await hands.run(.press(id: try await id("button \"Count\"")), in: app, for: request)))
            #expect(failed(await hands.run(.open("Calculator", show: false), in: nil, for: request)))
            #expect(try await status().contains("Nothing yet"))
            request = hands.begin()
            #expect(!failed(await hands.run(.press(id: try await id("button \"Count\"")), in: app, for: request)))
        }

        @Test func aStepIsReportedOnlyOnceItMayGoAhead() async throws {
            var reports: [(String, StepNote, Bool)] = []
            hands.onStep = { reports.append(($0, $1, $2)) }
            #expect(failed(await hands.run(.press(id: try await id("button \"Delete\"")), in: app, for: request)))
            #expect(questions.count == 1 && reports.isEmpty)
            #expect(!failed(await hands.run(.press(id: try await id("button \"Count\"")), in: app, for: request)))
            #expect(!failed(await hands.run(.type("hello", id: try await id("\"Note\""), replacing: false), in: app, for: request)))
            #expect(reports.map(\.2) == [false, true, false, true])
            #expect(reports.allSatisfy { $0.0 == request && $0.1.app == app.localizedName })
            #expect(reports.map(\.1.kind) == [.press, .press, .type, .type])
            #expect(reports.map(\.1.name) == ["Count", "Count", "Note", "Note"])
            // One that is refused at the last moment has an end too.
            reports = []
            hands.onAim = { [weak self] _, _, _ in _ = self?.hands.begin() }
            #expect(failed(await hands.run(.press(id: try await id("button \"Count\"")), in: app, for: request)))
            #expect(reports.map(\.2) == [false, true])
        }

        @Test func aYesAfterTheNextRequestDoesNothing() async throws {
            hands = Hands(log: ActionLog(nil)) { [weak self] _ in
                guard let self else { return false }
                request = hands.begin()
                return true
            }
            request = hands.begin()
            #expect(failed(await hands.run(.press(id: try await id("button \"Delete\"")), in: app, for: request)))
            #expect(try await status().contains("Nothing yet"))
        }

        @Test func aRequestReplacedWhileThePointerMovesDoesNothing() async throws {
            hands.onAim = { [weak self] _, _, _ in _ = self?.hands.begin() }
            #expect(failed(await hands.run(.press(id: try await id("button \"Count\"")), in: app, for: request)))
            #expect(try await status().contains("Nothing yet"))
        }
    }
}
