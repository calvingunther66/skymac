import AppKit
import SkymacCore
import Testing

@testable import SkymacApp
@testable import SkymacControl
@testable import SkymacModel

/// Requests without Claude, in skymac's own test app. They need Accessibility, so they only run with SKYMAC_LIVE_TEST=1. No sound, no picture of the screen,
/// and no app comes to the front.
/// Run the live suites one at a time: each starts its own copy of the test app, and skymac presses nothing while it cannot tell two copies apart.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["SKYMAC_LIVE_TEST"] == "1"))
struct QuickWorkLiveTests {
    /// SkymacFixture, which ends with it.
    @MainActor
    private final class TestApp {
        let process = Process()
        private let output = Pipe()
        private(set) var printed = ""
        var app: NSRunningApplication { get throws { try #require(NSRunningApplication(processIdentifier: process.processIdentifier)) } }

        convenience init(_ arguments: String...) async throws { try await self.init(arguments) }

        init(_ arguments: [String]) async throws {
            let bundle = try #require(CommandLine.arguments.first { $0.contains(".xctest/") })
            process.executableURL = URL(filePath: String(bundle.prefix(upTo: bundle.range(of: ".xctest/")!.lowerBound))).deletingLastPathComponent().appending(path: "SkymacFixture")
            process.arguments = ["--named"] + arguments
            (process.standardOutput, process.standardError) = (output, FileHandle.nullDevice)
            try process.run()
            let reader = output.fileHandleForReading
            _ = await Task.detached { reader.availableData }.value
            reader.readabilityHandler = { [weak self] handle in
                let text = String(decoding: handle.availableData, as: UTF8.self)
                Task { @MainActor in self?.printed += text }
            }
            try await Task.sleep(for: .milliseconds(400))
        }

        isolated deinit {
            output.fileHandleForReading.readabilityHandler = nil
            process.terminate()
        }
    }

    /// No control is called "counting". A pretended model says which is meant, and the person is asked although "Count" is harmless.
    @Test func whatAModelPicksIsAlwaysAskedAbout() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sk-\(UUID().uuidString.prefix(8))")
        let hub = ModelHub(folder: folder, timing: Timing(refusal: 0.05))
        defer {
            hub.stop()
            try? FileManager.default.removeItem(at: folder)
        }
        let model = try await PretendModel.connected(to: hub) { screen in
            let count = (screen["elements"] as? [[String: Any]])?.first { $0["name"] as? String == "Count" }
            return ["pick": count?["id"] ?? "none"]
        }
        try hub.set(.use, for: .choose, of: "mine")
        let (stage, fixture) = (try stage(models: hub), try await TestApp())
        let app = try fixture.app
        for isAllowed in [false, true] {
            stage.agent.ask("Press the counting button", front: app)
            try await stage.until { !stage.cards.isEmpty }
            let card = stage.cards.removeFirst()
            #expect(card.question.who == "your model “mine”" && card.question.why == "no rule could tell which control you meant")
            #expect(!fixture.printed.contains("count-button"))
            card.answer.resume(returning: isAllowed ? .yes : .no)
            try await stage.until { stage.agent.current == nil }
        }
        #expect(stage.ending?.how == .done(isSilent: true, says: "Pressed what your model picked in SkymacFixture."))
        try await stage.until { fixture.printed.contains("Pressed count-button") }
        #expect(stage.brain.ids.isEmpty && model.messages("open").count == 2)

        // A control that is not as it was seen is not pressed.
        let id = stage.agent.hands.begin()
        let reading = try await stage.agent.hands.find(named: "Count", nil, in: app, for: id).reading
        var seen = try #require(reading.controls.first { $0.names.first == "Count" })
        seen = Reading.Control(
            id: seen.id, line: seen.line, role: seen.role, isActionable: true, names: seen.names, value: nil, frame: seen.frame.offsetBy(dx: 5, dy: 0))
        #expect(await stage.agent.hands.run(.press(id: seen.id), in: app, for: id, seen: seen) == .failed("what is there has changed. Look again."))
        #expect(fixture.printed.components(separatedBy: "Pressed count-button").count == 2)
    }

    /// The same with Apple's model, pretended. A No stays, and one that has no answer or is stopped presses nothing.
    @Test func whatApplePicksIsAlwaysAskedAbout() async throws {
        let name = "sk-\(UUID().uuidString.prefix(8))"
        let folder = FileManager.default.temporaryDirectory.appending(path: name)
        let defaults = try #require(UserDefaults(suiteName: name))
        let hub = ModelHub(folder: folder)
        defer {
            hub.stop()
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: folder)
        }
        let chooser = AppleChooser(problem: { nil }) { goal, screen in
            if goal.contains("slow ") { try await Task.sleep(for: .seconds(20)) }
            return goal.contains("counting") ? screen.elements.first { $0.name == "Count" }?.id : "none"
        }
        let apple = AppleModel(defaults: defaults, chooser: chooser) { false }
        apple.use = .use
        let (stage, fixture) = (try stage(models: hub, apple: apple), try await TestApp())
        let app = try fixture.app
        for isAllowed in [false, true] {
            stage.agent.ask("Press the counting button", front: app)
            try await stage.until { !stage.cards.isEmpty }
            let card = stage.cards.removeFirst()
            #expect(card.question.who == "Apple's model on this Mac" && card.question.why == "no rule could tell which control you meant")
            #expect(!fixture.printed.contains("count-button"))
            card.answer.resume(returning: isAllowed ? .yes : .no)
            try await stage.until { stage.agent.current == nil }
        }
        #expect(stage.ending?.how == .done(isSilent: true, says: "Pressed what Apple's model picked in SkymacFixture."))
        try await stage.until { fixture.printed.contains("Pressed count-button") }
        #expect(stage.brain.ids.isEmpty)

        stage.agent.ask("Press the slow counting button", front: app)
        try await Task.sleep(for: .milliseconds(700))
        stage.agent.stop()
        try await stage.until { stage.agent.current == nil }
        #expect(stage.ending?.how == .stopped && stage.cards.isEmpty && stage.brain.ids.isEmpty)

        stage.agent.ask("Press the dancing button", front: app)
        try await stage.until { stage.brain.requests.last?.hasSuffix("Press the dancing button") == true }
        #expect(stage.cards.isEmpty && fixture.printed.components(separatedBy: "Pressed count-button").count == 2)
    }

    private func stage(models: ModelHub? = nil, apple: AppleModel? = nil) throws -> Stage {
        let stage = try Stage(models: models, apple: apple)
        stage.agent.hands.words = WordReader { _ in [] }
        stage.agent.hands.mayPhotograph = { _, _ in }
        stage.agent.hands.photograph = { _, _, _ in throw PictureError.noWindow }
        return stage
    }

    /// Seconds from the text to the end of the request.
    @discardableResult private func ask(_ request: String, _ stage: Stage, _ app: NSRunningApplication) async throws -> Double {
        let start = ContinuousClock.now
        stage.agent.ask(request, front: app)
        while stage.agent.current != nil, start.duration(to: .now) < .seconds(30) { try await Task.sleep(for: .milliseconds(2)) }
        try #require(stage.agent.current == nil && stage.brain.ids.isEmpty, "\(request) did not end here.")
        return start.duration(to: .now) / .seconds(1)
    }

    @Test(arguments: [false, true]) func pressesWhatWasNamed(isSlow: Bool) async throws {
        let (stage, fixture) = (try stage(), try await isSlow ? TestApp("--rows", "300") : TestApp())
        let app = try fixture.app
        var times: [Double] = []
        for round in 1...10 {
            times.append(try await ask("Press Count.", stage, app))
            #expect(stage.ending?.how == .done(isSilent: true, says: "Pressed “Count” in SkymacFixture."))
            try await stage.until { fixture.printed.components(separatedBy: "Pressed count-button").count == round + 1 }
        }
        times.sort()
        let clock = ContinuousClock()
        let reading = clock.measure { for _ in 0..<100 { _ = stage.agent.reads("Press Count.") } }
        func ms(_ seconds: Double) -> String { (seconds * 1000).formatted(.number.precision(.fractionLength(0))) }
        print("\"Press Count\"\(isSlow ? " beside a slow list of 300" : ""): \(ms(times[0])) ms at best, \(ms(times[5])) in the middle, \(ms(times[9])) at worst. The rule alone: \(reading / 100)")
        #expect(stage.voice.said.isEmpty && stage.panels == 0)
        // The log is the same as for Claude's steps.
        try await stage.until { stage.log.contains("Count") }
    }

    @Test func asksAsForClaude() async throws {
        let (stage, fixture) = (try stage(), try await TestApp())
        let app = try fixture.app
        for (request, button) in [("Press Send", "send-button"), ("Press the Delete button", "delete-button"), ("Press Go", "delete-all")] {
            for isAllowed in [false, true] {
                stage.agent.ask(request, front: app)
                try await stage.until { !stage.cards.isEmpty }
                let card = stage.cards.removeFirst()
                #expect(card.question.who == "skymac" && !fixture.printed.contains(button))
                card.answer.resume(returning: isAllowed ? .yes : .no)
                try await stage.until { stage.agent.current == nil }
                if isAllowed {
                    try await stage.until { fixture.printed.contains(button) }
                } else {
                    guard case .failed(.said(let says)) = stage.ending?.how else {
                        Issue.record("\(String(describing: stage.ending))")
                        continue
                    }
                    #expect(says.hasPrefix("You did not approve: press") && stage.voice.said.last == says)
                }
            }
        }
        // Claude is not asked to try again after a No.
        #expect(stage.brain.ids.isEmpty)
        // It hears of it with the next request.
        _ = try await stage.ask("Why?")
        #expect(stage.brain.requests.last?.contains("without you: the person did not approve: press “Go”.") == true)
    }

    @Test func stopEndsOneThatWaits() async throws {
        let (stage, fixture) = (try stage(), try await TestApp())
        stage.agent.ask("Press Send", front: try fixture.app)
        try await stage.until { !stage.cards.isEmpty }
        stage.agent.stop()
        stage.cards.removeFirst().answer.resume(returning: true)
        try await Task.sleep(for: .milliseconds(500))
        #expect(!fixture.printed.contains("send-button") && stage.brain.ids.isEmpty && stage.ending?.how == .stopped)
    }

    /// The old one waits for its card, and gets a yes when it no longer counts.
    @Test func aNewerRequestReplacesOneUnderWay() async throws {
        let (stage, fixture) = (try stage(), try await TestApp())
        stage.agent.ask("Press Send", front: try fixture.app)
        try await stage.until { !stage.cards.isEmpty }
        let id = try await stage.ask("Sort my mail")
        stage.cards.removeFirst().answer.resume(returning: true)
        try await Task.sleep(for: .milliseconds(500))
        #expect(!fixture.printed.contains("send-button"))
        #expect(stage.agent.current == "Sort my mail" && stage.agent.place == "Claude" && stage.agent.hands.request == id && stage.brain.ids == [id])
        #expect(stage.events.last { if case .began = $0 { true } else { false } } == .began(id: id, text: "Sort my mail", place: "Claude"))
        #expect(stage.ending == nil && stage.voice.said.count == 1)
    }

    /// What a rule costs that finds nothing: from the text until Claude gets it.
    @Test(arguments: [[], ["--rows", "300"], ["--rows", "300", "--slow", "20000"]]) func aMissDoesNotKeepClaudeWaiting(arguments: [String]) async throws {
        let (stage, fixture) = (try stage(), try await TestApp(arguments))
        let app = try fixture.app
        var times: [Double] = []
        for round in 1...5 {
            let start = ContinuousClock.now
            stage.agent.ask("Press Xyzzy", front: app)
            while stage.brain.ids.count < round, start.duration(to: .now) < .seconds(10) { try await Task.sleep(for: .milliseconds(2)) }
            times.append(start.duration(to: .now) / .seconds(1))
        }
        times.sort()
        print("\"Press Xyzzy\" \(arguments) went to Claude after \(times.map { ($0 * 1000).formatted(.number.precision(.fractionLength(0))) }) ms")
        #expect(stage.brain.ids.count == 5 && times[2] < 1.5)
    }

    /// Two have the name, or none: nothing is pressed, and it is for Claude.
    @Test func whatIsNotClearGoesToClaude() async throws {
        let (stage, fixture) = (try stage(), try await TestApp("--card"))
        for request in ["Press Delete", "Press Xyzzy", "Go back"] {
            stage.agent.ask(request, front: try fixture.app)
            try await stage.until { stage.brain.requests.last?.hasSuffix(request) == true }
        }
        #expect(stage.brain.ids.count == 3 && !fixture.printed.contains("delete") && stage.cards.isEmpty)
    }

    @Test func scrollsWhereTheyAre() async throws {
        let (stage, fixture) = (try stage(), try await TestApp("--rows", "300", "--tall"))
        let app = try fixture.app
        /// The first and last message in view.
        func rows() async throws -> ClosedRange<Int> {
            // The list moves on for a moment.
            try await Task.sleep(for: .milliseconds(600))
            let found = try await stage.agent.hands.look(at: app, limit: 400).lines.joined(separator: "\n").matches(of: /Subject (\d+)/).compactMap { Int($0.1) }
            return try #require(found.min())...found.max()!
        }
        let start = try await rows()
        #expect(start.lowerBound == 1)
        let down = try await ask("Scroll down", stage, app)
        #expect(stage.ending?.how == .done(isSilent: true, says: "Scrolled down in SkymacFixture."))
        let some = try await rows()
        print("\"Scroll down\": \(down) s, from messages \(start) to \(some)")
        // It overlaps with what was there.
        #expect(some.lowerBound > 1 && some.lowerBound <= start.upperBound)
        let far = try await ask("Scroll to the bottom", stage, app)
        #expect(try await rows().upperBound == 300)
        print("\"Scroll to the bottom\" of 300 messages: \(far) s")
        try await ask("Scroll up", stage, app)
        #expect(try await rows().upperBound < 300)
        try await ask("Scroll to the top", stage, app)
        #expect(try await rows().lowerBound == 1)
    }
}
