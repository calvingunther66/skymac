import AppKit
import SkymacCore
import Testing

@testable import SkymacApp
@testable import SkymacControl

/// Requests that need no Claude, up to where something would be done on the Mac. That is in `QuickWorkLiveTests`.
@MainActor
@Suite struct QuickWorkTests {
    private struct Wrong: Error {}

    private func places(_ stage: Stage) -> [String] { stage.events.compactMap { if case .began(_, _, let place) = $0 { place } else { nil } } }

    @Test func theTimeNeedsNoClaude() async throws {
        let stage = try Stage()
        stage.agent.ask("Hey, what time is it?")
        try await stage.until { stage.agent.current == nil && stage.voice.isSaying }
        #expect(stage.brain.ids.isEmpty && places(stage) == ["On this Mac"])
        #expect(stage.voice.said.count == 1 && stage.voice.said[0].hasPrefix("It is "))
        var ending = try #require(stage.ending)
        #expect(ending.how == .done(isSilent: false, says: stage.voice.said[0]) && ending.speech != nil)
        // With speech off it can still be read.
        stage.agent.ask("What’s the date?", speaking: false)
        try await stage.until { stage.agent.current == nil && stage.events.count == 5 }
        ending = try #require(stage.ending)
        guard case .done(isSilent: false, says: .some) = ending.how else { throw Wrong() }
        #expect(ending.speech == nil)
        #expect(stage.voice.said.count == 1 && stage.brain.ids.isEmpty)
    }

    @Test func theTimeDoesNotEndWhatRuns() async throws {
        let stage = try Stage()
        let id = try await stage.ask("Sort my mail")
        let stops = stage.brain.stops
        stage.agent.ask("What time is it?")
        #expect(stage.voice.said.last?.hasPrefix("It is ") == true)
        #expect(stage.brain.stops == stops && stage.agent.current == "Sort my mail" && stage.agent.hands.request == id && stage.events.count == 1)
    }

    @Test func stopStopsWhatRunsAndNothingElse() async throws {
        let stage = try Stage()
        stage.agent.ask("Never mind.")
        #expect(stage.events.isEmpty && stage.voice.said.isEmpty && !stage.agent.hands.isStopped)
        let id = try await stage.ask("Sort my mail")
        stage.agent.ask("Stop.")
        #expect(stage.agent.hands.isStopped && stage.agent.current == nil && stage.brain.ids.count == 1)
        #expect(stage.events.contains(.ended(id: id, .stopped, speech: nil)) && stage.voice.said == ["Stopped."])
        // Also while they show it something.
        stage.agent.teacher.begin(nil)
        _ = try await stage.ask("Sort my mail")
        stage.agent.ask("Stop.")
        #expect(stage.agent.hands.isStopped && stage.brain.ids.count == 2)
    }

    /// Nothing is in front, so there is nothing to press, scroll or reload.
    @Test(arguments: ["Press Reply", "Scroll down", "Reload the page"]) func whatFindsNothingGoesToClaudeUnchanged(request: String) async throws {
        let stage = try Stage()
        #expect(stage.agent.reads(request) != nil)
        let id = try await stage.ask(request)
        #expect(stage.brain.requests.last?.hasSuffix("\n" + request) == true)
        #expect(places(stage) == ["On this Mac", "Claude"] && stage.agent.place == "Claude")
        // It is one request, and nothing was done.
        #expect(stage.events.allSatisfy { if case .began(let other, _, _) = $0 { other == id } else { false } })
        #expect(stage.voice.chimes == 1 && stage.log.isEmpty)
    }

    /// Finder is only read: it is in front of nothing here, and no browser.
    @Test func aBrowserCommandIsOnlyForABrowser() async throws {
        let stage = try Stage()
        let finder = try #require(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first)
        let id = stage.agent.hands.begin()
        #expect(await QuickWork(stage.agent.hands).run(.browse(.reload), in: finder, for: id) == nil)
        // What is not running cannot be switched to.
        #expect(await QuickWork(stage.agent.hands).run(.open(AppName(file: "Xyzzy.app"), isSwitch: true), in: finder, for: id) == nil)
    }

    @Test func anAnswerToClaudeIsForClaude() async throws {
        let stage = try Stage()
        _ = try await stage.ask("Write to Ana")
        stage.brain.finish("Shall I open Notes, or do you want the time?")
        try await stage.until { stage.agent.current == nil }
        for answer in ["Open Notes", "What time is it?", "Cancel", "Yes", "Stop"] { #expect(stage.agent.reads(answer) == nil, "\(answer)") }
        _ = try await stage.ask("What time is it?")
        #expect(stage.brain.sessions == [nil, "talk"])
        // It asked nothing this time.
        stage.brain.finish("Done.")
        try await stage.until { stage.agent.current == nil }
        #expect(stage.agent.reads("What time is it?") == .time)
    }

    @Test func whileTheyShowItSomethingAllIsForClaude() throws {
        let stage = try Stage()
        stage.agent.teacher.begin(nil)
        #expect(stage.agent.reads("What time is it?") == nil)
        stage.agent.teacher.cancel()
        #expect(stage.agent.reads("What time is it?") == .time)
    }

    @Test func aConversationGoesOnAfterwards() async throws {
        let stage = try Stage()
        _ = try await stage.ask("My lucky number is 4")
        stage.brain.finish("Good to know.")
        try await stage.until { stage.agent.current == nil }
        stage.agent.ask("What time is it?")
        try await stage.until { stage.agent.current == nil }
        // Without speech it cannot be answered in passing, so it takes the place of what runs, and Claude hears of that.
        _ = try await stage.ask("Sort my mail", speaking: false)
        stage.agent.ask("What time is it?", speaking: false)
        try await stage.until { stage.agent.current == nil }
        _ = try await stage.ask("What was my number?")
        #expect(stage.brain.sessions == [nil, "talk", "talk"])
        #expect(stage.brain.requests.last?.contains("they broke off “Sort my mail” before it was done") == true)
        #expect(stage.brain.requests.last?.contains("What time") == false)
        // It is told once.
        stage.brain.finish("4.")
        try await stage.until { stage.agent.current == nil }
        _ = try await stage.ask("Thanks")
        #expect(stage.brain.requests.last?.contains("broke off") == false)
    }

    @Test func aNewRequestReplacesOneFromARule() async throws {
        let stage = try Stage()
        stage.agent.ask("Press Reply")
        stage.agent.ask("Scroll down")
        try await stage.until { stage.brain.ids.count == 1 }
        #expect(stage.brain.requests.last?.hasSuffix("Scroll down") == true)
    }

    @Test func thePanelSaysWhereItGoes() {
        let model = VoiceModel()
        model.isQuick = { $0 == "Open Notes" }
        model.phase = .typing
        for (text, isHere) in [("Open Notes", true), ("Open Notes and write", false), ("", false)] {
            model.text = text
            #expect(VoiceView(model: model).status.contains("this Mac") == isHere)
            // A rule that finds nothing hands the words to Claude.
            #expect(!VoiceView(model: model).status.contains("stays"))
        }
        // The countdown runs.
        model.phase = .listening
        model.sendsOnPause = true
        model.text = ""
        model.receive(.utterance("Open Notes"))
        #expect(VoiceView(model: model).status == "Starting on this Mac. Keep talking to add more.")
        model.receive(.utterance("and write"))
        #expect(VoiceView(model: model).status == "Starting with Claude. Keep talking to add more.")
        model.stopTimers()
    }
}
