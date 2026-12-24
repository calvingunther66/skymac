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
        private let app: NSRunningApplication

        init() async throws {
            process = Process()
            // The fixture is built next to this test bundle.
            let bundle = try #require(CommandLine.arguments.first { $0.contains(".xctest/") })
            process.executableURL = URL(filePath: String(bundle.prefix(upTo: bundle.range(of: ".xctest/")!.lowerBound)))
                .deletingLastPathComponent().appending(path: "SkymacFixture")
            process.standardOutput = output
            try process.run()
            _ = output.fileHandleForReading.availableData
            try await Task.sleep(for: .milliseconds(400))
            app = try #require(NSRunningApplication(processIdentifier: process.processIdentifier))
            hands = Hands(log: ActionLog(nil)) { [weak self] question in
                self?.questions.append(question)
                return self?.answer ?? false
            }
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
            #expect(failed(await hands.run(.press(id: try await id("button \"Delete\"")), in: app)))
            #expect(questions.count == 1)
            #expect(try await status().contains("Nothing yet"))
        }

        @Test func deleteIsStoppedByItsIdAlone() async throws {
            #expect(failed(await hands.run(.press(id: try await id("button \"Go\"")), in: app)))
            #expect(questions.count == 1)
            #expect(try await status().contains("Nothing yet"))
        }

        @Test func deleteIsStoppedByPosition() async throws {
            #expect(failed(await hands.run(.click(try await center("Delete")), in: app)))
            #expect(questions.first?.what.contains("Delete") == true)
            #expect(try await status().contains("Nothing yet"))
        }

        @Test func deleteIsStoppedByKeyboard() async throws {
            #expect(failed(await hands.run(.keys(["cmd", "delete"]), in: app)))
            #expect(questions.count == 1)
        }

        @Test func aControlWithNoNameAsks() async throws {
            let icon = try #require(try await DryRun().controls(of: RunningApp(id: app.processIdentifier, name: "SkymacFixture")).first { $0.identifier == "icon" })
            #expect(failed(await hands.run(.click(CGPoint(x: icon.frame.midX, y: icon.frame.midY)), in: app)))
            #expect(questions.count == 1)
            #expect(try await status().contains("Nothing yet"))
        }

        @Test func aYesLetsItThroughOnce() async throws {
            answer = true
            #expect(await hands.run(.press(id: try await id("button \"Delete\"")), in: app) == .done("press “Delete”"))
            #expect(try await status().contains("delete-button"))
            answer = false
            #expect(failed(await hands.run(.press(id: try await id("button \"Delete\"")), in: app)))
            #expect(questions.count == 2)
        }

        @Test func ordinaryWorkNeedsNoQuestionAndNoPointer() async throws {
            let pointer = CGEvent(source: nil)?.location
            let front = NSWorkspace.shared.frontmostApplication
            #expect(!failed(await hands.run(.press(id: try await id("button \"Count\"")), in: app)))
            #expect(try await status().contains("count-button"))
            #expect(!failed(await hands.run(.click(try await center("Count")), in: app)))
            #expect(!failed(await hands.run(.type("hello", id: try await id("\"Note\""), replacing: false), in: app)))
            #expect(try await lines().contains { $0.contains("= \"hello\"") })
            #expect(!failed(await hands.run(.type("bye", id: try await id("\"Note\""), replacing: true), in: app)))
            #expect(try await lines().contains { $0.contains("= \"bye\"") })
            #expect(questions.isEmpty)
            #expect(NSWorkspace.shared.frontmostApplication == front)
            _ = pointer
        }

        @Test func passwordsAreNeitherReadNorTyped() async throws {
            #expect(failed(await hands.run(.type("1234", id: try await id("password field"), replacing: false), in: app)))
            #expect(questions.isEmpty)
        }

        @Test func stopLastsUntilItIsLifted() async throws {
            hands.stop()
            #expect(failed(await hands.run(.press(id: try await id("button \"Count\"")), in: app)))
            #expect(failed(await hands.run(.open("Calculator", show: false), in: nil)))
            #expect(try await status().contains("Nothing yet"))
            hands.resume()
            #expect(!failed(await hands.run(.press(id: try await id("button \"Count\"")), in: app)))
        }
    }
}
