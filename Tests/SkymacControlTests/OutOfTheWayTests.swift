import AppKit
import FreefallClient
import SkymacCore
import Testing

@testable import SkymacControl

extension LiveTests {
    /// Each kind of step works in the test app while the person's pointer and focus stay where they are.
    @MainActor
    @Suite(.serialized)
    final class OutOfTheWayTests {
        private let fixture: TestApp
        private let app: NSRunningApplication
        private var questions = 0
        private var hands: Hands!
        private var request = ""

        init() async throws {
            fixture = try await TestApp(["--rows", "300"])
            app = fixture.app
            hands = Hands(log: ActionLog(nil)) { [weak self] _ in
                self?.questions += 1
                return true
            }
            request = hands.begin()
        }

        private func lines() async throws -> [String] { try await hands.look(at: app).lines }
        private func shows(_ part: String) async throws -> Bool { try await lines().contains { $0.contains(part) } }
        private func id(_ part: String) async throws -> String {
            String(try #require(try await lines().first { $0.contains(part) }, "\(part)").prefix { $0 != " " })
        }
        private func frame(_ id: String) async throws -> CGRect {
            try #require(try await DryRun().controls(of: RunningApp(id: app.processIdentifier, name: "")).first { $0.identifier == id }).frame
        }
        private func run(_ step: Step, in app: NSRunningApplication? = nil) async -> StepResult { await hands.run(step, in: app ?? self.app, for: request) }

        @Test func pressing() async throws {
            let count = try await id("button \"Count\"")
            try await undisturbed("press") { #expect(await run(.press(id: count)) == .done("press “Count”")) }
            #expect(try await shows("Pressed count-button"))
        }

        @Test func clickingAControl() async throws {
            let place = try await frame("count-button")
            try await undisturbed("click on a control") { #expect(await run(.click(CGPoint(x: place.midX, y: place.midY))) == .done("press “Count”")) }
            #expect(try await shows("Pressed count-button"))
        }

        /// A row has no press action, so it is selected.
        @Test func pressingARow() async throws {
            let (row, other) = (try await id("\"Subject 3\""), try await id("\"Subject 2\""))
            try await undisturbed("press a row", reset: { () async throws in
                _ = await run(.press(id: other))
                #expect(try await shows("Selected 2"))
            }) { #expect(await run(.press(id: row)) == .done("selected the row of “Subject 3”")) }
            #expect(try await shows("Selected 3"))
        }

        /// What a click would do is judged, not the words that it lands on.
        @Test func pressingNeverHitsAnotherControl() async throws {
            let other = try await TestApp(["--card"])
            // One copy at a time: the first one ends here.
            app.terminate()
            _ = fixture.finish()
            try await Task.sleep(for: .milliseconds(500))
            var asked: [Question] = []
            hands = Hands(log: ActionLog(nil)) { question in
                asked.append(question)
                return false
            }
            request = hands.begin()
            func id(_ part: String) async throws -> String {
                String(try #require(try await hands.look(at: other.app).lines.first { $0.contains(part) }, "\(part)").prefix { $0 != " " })
            }
            func middle(_ part: String) async throws -> CGPoint {
                let root = AXNode.application(pid: other.app.processIdentifier)
                let frame = try #require(root.first { $0.label == part || $0.value == part }?.frame, "\(part)")
                return CGPoint(x: frame.midX, y: frame.midY)
            }

            // An invoice with a Delete button in its middle.
            guard case .failed(let why) = await run(.press(id: try await id("\"Invoice\"")), in: other.app) else {
                Issue.record("It was clicked.")
                return
            }
            #expect(why.contains("another control") && asked.isEmpty)
            // A receipt in something that deletes everything, by its id and by its place.
            for step in [Step.press(id: try await id("\"Receipt\"")), .click(try await middle("Receipt"))] {
                asked = []
                guard case .failed = await run(step, in: other.app) else {
                    Issue.record("It was clicked.")
                    continue
                }
                #expect(asked.map(\.what) == ["press “Delete all”"])
            }
            // The name of the group around it does not say what is there.
            asked = []
            guard case .failed = await run(.click(try await middle("Options")), in: other.app) else {
                Issue.record("It was clicked.")
                return
            }
            #expect(asked.count == 1 && asked.first?.what.contains("something without a name") == true)

            // A button without a press action is clicked, by its id and by its place.
            asked = []
            for step in [Step.press(id: try await id("button \"Drawn\"")), .click(try await middle("Drawn"))] {
                #expect(await run(step, in: other.app) == .done("press “Drawn”"))
            }
            #expect(asked.isEmpty)
            try await Task.sleep(for: .milliseconds(200))
            let output = other.finish()
            #expect(output.contains("Drawn 2"))
            for wrong in ["delete-card", "Wiped", "Hidden"] { #expect(!output.contains(wrong), "\(output)") }
        }

        /// Accessibility does not know the pad, so this one is a real click event, sent to the app alone.
        @Test func clickingWhatHasNoControl() async throws {
            // The pad is right below Save.
            let save = try await frame("save-button")
            let place = CGPoint(x: save.midX, y: save.maxY + 8 + 12)
            try await undisturbed("click by position") {
                let result = await run(.click(place))
                #expect({ if case .done = result { true } else { false } }(), "\(result)")
            }
            // The window's name is not the pad's.
            #expect(questions > 0)
            #expect(fixture.finish().contains("Pad 1"))
        }

        @Test func typing() async throws {
            let note = try await id("\"Note\"")
            try await undisturbed("type") { #expect(await run(.type("hello", id: note, replacing: false)) == .done("type “hello” into “Note”")) }
            #expect(try await shows("hello"))
            try await undisturbed("replace", reset: { _ = await run(.type("hello", id: note, replacing: true)) }) { #expect(await run(.type("bye", id: note, replacing: true)) == .done("type “bye” into “Note”")) }
            #expect(try await shows("= \"bye\""))
        }

        @Test func keys() async throws {
            let note = try await id("\"Note\"")
            #expect(await run(.type("hello", id: note, replacing: false)) == .done("type “hello” into “Note”"))
            var focused: String? { AXNode.application(pid: app.processIdentifier).focused?.identifier }
            #expect(focused == "note-field")
            // Return is an accessibility action. The others are key events, sent to the app alone.
            // Shift-Tab goes to the list. Tab would go to the password field, where macOS opens a small menu of its own, and that lifts
            // the window of the app over the others.
            for keys in [["left"], ["cmd", "a"], ["return"], ["shift", "tab"]] {
                try await undisturbed("keys \(keys.joined(separator: "+"))", reset: { if keys == ["shift", "tab"] { _ = await run(.press(id: note)) } }) {
                    let result = await run(.keys(keys))
                    #expect({ if case .done = result { true } else { false } }(), "\(result)")
                }
                guard keys == ["left"] else { continue }
                // The key did arrive: the cursor is before the last letter.
                #expect(await run(.type("X", id: nil, replacing: false)) == .done("type “X” into “Note”"))
                #expect(try await lines().contains { $0.contains("= \"hellXo\"") || $0.contains("= \"helXlo\"") }, "A second round moves it twice.")
            }
            #expect(focused != "note-field")
        }

        @Test func scrolling() async throws {
            var row = ""
            try await undisturbed("scroll", reset: { () async throws in
                // One in the middle. The first can be half under the header.
                let rows = try await lines().filter { $0.contains("\"Subject ") }
                #expect(await run(.scroll(id: String(rows[rows.count / 2].prefix { $0 != " " }), down: -200, right: 0)) == .done("scroll"))
                try await Task.sleep(for: .milliseconds(200))
                row = try await id("\"Subject 3\"")
            }) { #expect(await run(.scroll(id: row, down: 20, right: 0)) == .done("scroll")) }
            #expect(try await !shows("Subject 1\""))
        }

        /// The person turns to the very app that skymac works in, just before the step.
        @Test func waitsWhenThePersonTurnsToTheAppInTheMiddleOfAStep() async throws {
            var isInUse = false
            hands.isInUse = { _ in isInUse }
            hands.onAim = { _, _, _ in isInUse = true }
            let count = try await id("button \"Count\"")
            let step = Task { await run(.press(id: count)) }
            try await Task.sleep(for: .seconds(1))
            #expect(isInUse)
            #expect(try await shows("Nothing yet"))
            isInUse = false
            #expect(await step.value == .done("press “Count”"))
            #expect(try await shows("Pressed count-button"))
        }

        /// Work waits while its app is in use, asks again before the step, and then goes to its own app and not to a second one.
        /// The test only says that the app is in use: it brings none to the front, which would take the person's focus. So a real
        /// change of the front app in the middle of a step is not tested.
        @Test func waitsWhileItsAppIsInUseAndKeepsToIt() async throws {
            let other = try await TestApp()
            var asks = 0
            hands.isInUse = { [app] in
                #expect($0 == app)
                asks += 1
                return asks == 1
            }
            let note = try await id("\"Note\"")
            #expect(await run(.type("hello", id: note, replacing: false)) == .done("type “hello” into “Note”"))
            #expect(asks == 3)
            #expect(try await shows("= \"hello\""))
            #expect(try await !hands.look(at: other.app).lines.contains { $0.contains("hello") })
        }

        /// Keys find their app by its name, which two copies share.
        @Test func refusesASecondCopyOfAnApp() async throws {
            let second = try await TestApp()
            let first = NSWorkspace.shared.runningApplications.first { $0.localizedName == app.localizedName }
            let later = try #require([app, second.app].first { $0 != first })
            for step in [Step.keys(["tab"]), .scroll(id: nil, down: 3, right: 0)] {
                guard case .failed(let why) = await run(step, in: later) else {
                    Issue.record("It went to another copy.")
                    continue
                }
                #expect(why.contains("second copy"))
            }
        }
    }
}
