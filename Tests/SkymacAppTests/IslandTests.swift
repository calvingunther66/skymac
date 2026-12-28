import Foundation
import SkymacLook
import SwiftUI
import Testing

@testable import SkymacApp
@testable import SkymacControl

extension Island {
    static let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    /// Sends one after another, seconds after the start.
    @discardableResult mutating func take(_ event: Event, at seconds: Double) -> [Effect] { take(event, at: Self.start + seconds) }

    /// One that has a request.
    static func asked(_ text: String = "Reply to Ana and say I’ll be there at seven", id: String = "one") -> Island {
        var island = Island()
        island.take(.began(id: id, text: text, place: "Claude"), at: 0)
        return island
    }

    /// An example of each mood, at the start.
    static func example(_ mood: Mood) -> Island {
        var island = asked()
        let speech = UUID()
        switch mood {
        case .listening:
            island = Island()
            island.take(.microphone(true), at: 0)
        case .thinking: island.take(.tool(id: "one", .look("Mail")), at: 0)
        case .remembering: island.take(.tool(id: "one", .recall), at: 0)
        case .acting: island.take(.step(id: "one", StepNote(kind: .press, name: "Send", app: "Mail"), isOver: false), at: 0)
        case .needsYou: island.take(.asking(true), at: 0)
        case .watching:
            island = Island()
            island.take(.recording(true), at: 0)
            island.take(.lesson(Teacher.Lesson(name: "File an expense", start: start)), at: 0)
        case .speaking:
            island.take(.ended(id: "one", .done(isSilent: false), speech: speech), at: 0)
            island.take(.speechBegan(speech, seconds: 3), at: 0)
        case .done: island.take(.ended(id: "one", .done(isSilent: true), speech: nil), at: 0)
        case .stopped: island.take(.ended(id: "one", .stopped, speech: nil), at: 0)
        case .failed: island.take(.ended(id: "one", .failed(.noAnswer), speech: nil), at: 0)
        }
        return island
    }

    /// Everything it can say.
    var words: String { [word, place, subject, line].compactMap(\.self).joined(separator: "|") }
}

/// Facts and an invented clock. Nothing is shown.
@Suite struct IslandTests {
    private let press = StepNote(kind: .press, name: "Send", app: "Mail")
    private let lesson = Teacher.Lesson(name: nil, start: Island.start)

    @Test func extraAccessStaysUpWithEndForAsLongAsItLasts() {
        var island = Island()
        let access = Island.Access(apps: ["Shortcuts"], until: Island.start + 30 * 60)
        island.take(.access(access), at: 0)
        #expect(island.shape == .pill && island.mood == nil && island.word == "Idle" && island.cursor == .idle)
        #expect(island.accessLine == "Extra access: Shortcuts, 30 min" && island.accessBrief == island.accessLine)
        #expect(Island.Access(apps: ["Microsoft PowerPoint", "Mail"], until: Island.start + 60).brief(at: Island.start) == "Extra access: Microsof… +1, 1 min")
        // It wakes when the minutes change, and no sooner.
        #expect(island.wake == Island.start + 60)
        island.take(.tick, at: 6 * 60)
        #expect(island.accessLine == "Extra access: Shortcuts, 24 min")
        // It stays through a request and after it.
        island.take(.began(id: "one", text: "go", place: "Claude"), at: 6 * 60)
        #expect(island.accessLine != nil && island.mood == .thinking)
        island.take(.ended(id: "one", .done(isSilent: true), speech: nil), at: 6 * 60)
        island.take(.tick, at: 7 * 60)
        #expect(island.shape == .pill && island.mood == nil && island.accessLine == "Extra access: Shortcuts, 23 min")
        // End, not at once after it appears.
        island.take(.clicked, at: 8 * 60)
        #expect(island.shape == .open)
        #expect(island.take(.endAccess, at: 8 * 60 + 0.1) == [])
        #expect(island.take(.endAccess, at: 8 * 60 + 1) == [.endAccess])
        island.take(.access(nil), at: 8 * 60 + 1)
        #expect(island.shape == .none && island.isIdle && island.wake == nil)
        // Nor past its time, whoever forgets to say so.
        island.take(.access(access), at: 0)
        island.take(.tick, at: 30 * 60)
        #expect(island.access == nil && island.shape == .none)
        // Switched off, the Now page still says it.
        island.take(.on(false), at: 0)
        island.take(.access(access), at: 0)
        #expect(island.shape == .none && island.wake == nil)
        #expect(NowState(island, now: Island.start).access == "Extra access: Shortcuts, 30 min")
        #expect(NowState(island, now: Island.start + 3600).access == nil)
        #expect(Island.Access(apps: ["A", "B", "C", "D"], until: Island.start + 60).line(at: Island.start) == "Extra access: A, B and 2 more, 1 min")
        // Long names are cut, so that the minutes stay.
        let long = Island.Access(apps: ["System Settings", "Terminal", "Shortcuts"], until: Island.start + 24 * 60)
        #expect(long.line(at: Island.start) == "Extra access: System Settings and 2 more, 24 min")
        #expect(Island.Access([]) == nil)
    }

    @Test func nothingHappeningMeansNoWindowAndNoTimer() {
        func isAtRest(_ island: Island) -> Bool { island.mood == nil && island.shape == .none && island.wake == nil }
        #expect(isAtRest(Island()))
        for mood in [Island.Mood.done, .stopped, .failed] {
            var island = Island.example(mood)
            #expect(island.mood == mood && island.shape == .peek)
            while let wake = island.wake { _ = island.take(.tick, at: wake) as [Island.Effect] }
            #expect(isAtRest(island), "\(mood)")
        }
        // What is known without a request shows nothing.
        var island = Island()
        island.take(.recording(true), at: 0)
        island.take(.entered, at: 1)
        #expect(isAtRest(island) && !island.isInside)
    }

    @Test func eachExampleHasItsMood() {
        for mood in Island.Mood.allCases { #expect(Island.example(mood).mood == mood) }
    }

    @Test func aRequestGoesFromThinkingToActingAndBack() {
        var island = Island.asked()
        #expect(island.mood == .thinking && island.line == "Working out what to do." && island.wake == nil)
        island.take(.tool(id: "one", .act), at: 1)
        #expect(island.line == "Checking the screen.")
        island.take(.step(id: "one", press, isOver: false), at: 2)
        #expect(island.mood == .acting && island.wake == nil)
        #expect(island.line == "Pressing “Send” in Mail.")
        island.take(.step(id: "one", press, isOver: true), at: 3)
        island.take(.tick, at: 3.39)
        #expect(island.mood == .acting)
        island.take(.tick, at: 3.41)
        #expect(island.mood == .thinking && island.wake == nil)
    }

    @Test func eightQuickStepsDoNotFlicker() {
        var island = Island.asked()
        island.take(.tool(id: "one", .act), at: 0)
        for step in 0..<8 {
            let time = Double(step) * 0.3
            island.take(.step(id: "one", press, isOver: false), at: time)
            #expect(island.mood == .acting)
            island.take(.step(id: "one", press, isOver: true), at: time + 0.1)
            island.take(.tick, at: time + 0.29)
            #expect(island.mood == .acting)
        }
    }

    @Test func afterAnOpenItWaitsForTheApp() {
        var island = Island.asked()
        island.take(.tool(id: "one", .act), at: 0)
        let open = StepNote(kind: .open, name: nil, app: "Notes")
        island.take(.step(id: "one", open, isOver: false), at: 0)
        #expect(island.line == "Opening Notes.")
        island.take(.step(id: "one", open, isOver: true), at: 0)
        island.take(.tick, at: 1)
        #expect(island.line == "Waiting for Notes.")
        island.take(.step(id: "one", press, isOver: false), at: 2)
        island.take(.step(id: "one", press, isOver: true), at: 2)
        island.take(.tick, at: 3)
        #expect(island.line == "Checking the screen.")
    }

    @Test func readingThePastIsRemembering() {
        for tool in [Island.Tool.recall, .study, .skill, .hub] {
            var island = Island.asked()
            island.take(.tool(id: "one", tool), at: 0)
            #expect(island.mood == .remembering, "\(tool)")
            island.take(.tool(id: "one", nil), at: 1)
            #expect(island.mood == .thinking)
        }
        for tool in [Island.Tool.look(nil), .act, .web, .other] {
            var island = Island.asked()
            island.take(.tool(id: "one", tool), at: 0)
            #expect(island.mood == .thinking, "\(tool)")
        }
    }

    @Test func namesEachTool() {
        #expect(Island.Tool("mcp__skymac__look", ["app": "Mail"]) == .look("Mail"))
        #expect(Island.Tool("look", [:]) == .look(nil) && Island.Tool("look", ["app": ""]) == .look(nil))
        #expect(Island.Tool("act", [:]) == .act && Island.Tool("recall", ["words": "tent"]) == .recall)
        #expect(Island.Tool("learn", ["finish": true]) == .study && Island.Tool("learn", ["from": "2026-12-24", "to": "2026-12-25"]) == .study)
        #expect(Island.Tool("learn", ["start": "x"]) == .other && Island.Tool("learn", ["cancel": true]) == .other)
        #expect(Island.Tool("skill", ["read": "x"]) == .skill && Island.Tool("skill", [:]) == .skill)
        #expect(Island.Tool("skill", ["save": [:]]) == .other && Island.Tool("skill", ["forget": "x"]) == .other)
        #expect(Island.Tool("WebSearch", [:]) == .web && Island.Tool("ToolSearch", [:]) == .other)
        #expect(Island.Tool("mcp__claude_ai_AgentPages__hub_read", [:]) == .hub)
    }

    @Test func aQuestionHidesIt() {
        for opens in [false, true] {
            var island = Island.asked()
            if opens { island.take(.clicked, at: 0) }
            #expect(island.shape == (opens ? .open : .pill))
            island.take(.asking(true), at: 1)
            #expect(island.mood == .needsYou && island.shape == .none && island.wake == nil)
            island.take(.asking(false), at: 9)
            #expect(island.shape == .pill)
        }
    }

    @Test func lateNewsOfAnOldRequestIsIgnored() {
        var island = Island.asked()
        island.take(.began(id: "two", text: "Two", place: "Claude"), at: 1)
        let before = island
        let late: [Island.Event] = [
            .tool(id: "one", .recall), .tool(id: "one", nil), .step(id: "one", press, isOver: false), .step(id: "one", press, isOver: true),
            .ended(id: "one", .stopped, speech: nil), .speechBegan(UUID(), seconds: 3), .speechEnded(UUID()),
        ]
        for event in late {
            #expect(island.take(event, at: 2).isEmpty)
            #expect(island == before, "\(event)")
        }
    }

    @Test func aReplacedRequestIsNotCalledStopped() {
        var island = Island.example(.stopped)
        island.take(.began(id: "two", text: "Two", place: "Claude"), at: 0.1)
        #expect(island.mood == .thinking && island.subject == "Two")
        island.take(.tick, at: 9)
        #expect(island.mood == .thinking)
    }

    @Test func peeksLastAsLongAsTheyShould() {
        for (mood, seconds) in [(Island.Mood.done, 2.0), (.stopped, 1.5), (.failed, 5)] {
            var island = Island.example(mood)
            #expect(island.wake == Island.start + seconds)
            island.take(.tick, at: seconds - 0.01)
            #expect(island.mood == mood)
            island.take(.tick, at: seconds)
            #expect(island.mood == nil)
            // The pointer holds it, but not for good.
            island = Island.example(mood)
            island.take(.entered, at: 0.1)
            island.take(.tick, at: 0.4)
            #expect(island.shape == .open && island.wake == Island.start + 10)
            island.take(.tick, at: 9.9)
            #expect(island.shape == .open)
            island.take(.tick, at: 10)
            #expect(island.mood == nil)
        }
        // A second after it leaves, and never past the limit.
        for (left, end) in [(6.0, 7.0), (9.5, 10)] {
            var island = Island.example(.done)
            island.take(.entered, at: 0.1)
            island.take(.tick, at: 0.4)
            island.take(.left, at: left)
            island.take(.tick, at: end - 0.01)
            #expect(island.mood == .done)
            island.take(.tick, at: end)
            #expect(island.mood == nil)
        }
    }

    @Test func theAnswerIsReadBeforeThePeek() {
        var island = Island.asked()
        let speech = UUID()
        island.take(.ended(id: "one", .done(isSilent: false), speech: speech), at: 0)
        #expect(island.mood == .thinking && island.line == "Getting ready to speak.")
        island.take(.speechBegan(speech, seconds: 4), at: 1)
        #expect(island.mood == .speaking && island.shape == .pill && island.canStop)
        island.take(.speechEnded(speech), at: 5)
        #expect(island.mood == .done && island.word == "Finished" && island.line == "The answer was read aloud.")
        #expect(island.wake == Island.start + 7)
        // One that was cut short, or could not be read aloud, is not called read.
        island = Island.asked()
        island.take(.ended(id: "one", .done(isSilent: false), speech: speech), at: 0)
        island.take(.speechBegan(speech, seconds: 4), at: 1)
        island.take(.speechEnded(speech), at: 2)
        #expect(island.word == "Finished" && island.line == nil)
        island = Island.asked()
        island.take(.ended(id: "one", .done(isSilent: false), speech: speech), at: 0)
        island.take(.speechEnded(speech), at: 1)
        #expect(island.word == "Finished" && island.line == nil)
    }

    @Test func aVoiceThatNeverReportsDoesNotHang() {
        var island = Island.asked()
        let speech = UUID()
        island.take(.ended(id: "one", .failed(.other), speech: speech), at: 0)
        #expect(island.wake == Island.start + 20)
        island.take(.tick, at: 20)
        #expect(island.mood == .failed)
        island.take(.tick, at: 25)
        #expect(island.mood == nil)

        island = Island.asked()
        island.take(.ended(id: "one", .done(isSilent: false), speech: speech), at: 0)
        island.take(.speechBegan(speech, seconds: 3), at: 1)
        island.take(.tick, at: 5.9)
        #expect(island.mood == .speaking)
        island.take(.tick, at: 6)
        #expect(island.mood == .done)
    }

    @Test func beingWatchedWinsOverSpeaking() {
        var island = Island.asked()
        let speech = UUID()
        island.take(.recording(true), at: 0)
        island.take(.lesson(lesson), at: 0)
        #expect(island.mood == .thinking)
        island.take(.ended(id: "one", .done(isSilent: false), speech: speech), at: 0)
        #expect(island.mood == .watching && island.canFinish && island.place == nil && island.subject == nil)
        island.take(.speechBegan(speech, seconds: 3), at: 0)
        #expect(island.mood == .watching)
        island.take(.speechEnded(speech), at: 1)
        #expect(island.mood == .watching)
        // A failure is told, and then it goes on.
        for ending in [Island.Ending.stopped, .failed(.other)] {
            island.take(.began(id: "two", text: "Two", place: "Claude"), at: 10)
            island.take(.ended(id: "two", ending, speech: nil), at: 11)
            #expect(island.shape == .peek)
            island.take(.tick, at: 17)
            #expect(island.mood == .watching && island.wake == nil)
        }
    }

    @Test func notRecordingIsSaid() {
        var island = Island()
        island.take(.lesson(lesson), at: 0)
        #expect(island.cursor == .stopped && island.word == "Not recording" && island.line?.hasPrefix("Nothing is recorded right now.") == true)
        island.take(.recording(true), at: 1)
        #expect(island.cursor == .watching && island.word == "Watching" && island.line == "Show me, then choose Finish.")
    }

    @Test func aPassingPointerDoesNotOpenIt() {
        var island = Island.asked()
        island.take(.entered, at: 0)
        island.take(.left, at: 0.2)
        island.take(.tick, at: 1)
        #expect(island.shape == .pill && island.wake == nil)
        island.take(.entered, at: 2)
        island.take(.tick, at: 2.25)
        #expect(island.shape == .open)
        island.take(.left, at: 3)
        island.take(.tick, at: 3.39)
        #expect(island.shape == .open)
        // Back in time.
        island.take(.entered, at: 3.39)
        island.take(.tick, at: 5)
        #expect(island.shape == .open)
        island.take(.left, at: 6)
        island.take(.tick, at: 6.4)
        #expect(island.shape == .pill)
        // A click keeps it open, and the next one shuts it.
        island.take(.entered, at: 7)
        island.take(.clicked, at: 7.1)
        island.take(.left, at: 8)
        island.take(.tick, at: 20)
        #expect(island.shape == .open)
        island.take(.clicked, at: 21)
        #expect(island.shape == .pill)
        // Open by hover: a click pins it.
        island.take(.entered, at: 22)
        island.take(.tick, at: 22.3)
        island.take(.clicked, at: 23)
        #expect(island.shape == .open)
    }

    @Test func openingTurnsThePersonHereOnce() {
        var island = Island.example(.watching)
        #expect(island.take(.entered, at: 0).isEmpty)
        #expect(island.take(.tick, at: 0.3) == [.turnedHere])
        #expect(island.take(.clicked, at: 1).isEmpty)
        #expect(island.take(.left, at: 2).isEmpty)
        // It stayed open while they went on.
        #expect(island.take(.entered, at: 30) == [.turnedHere])
        #expect(island.take(.clicked, at: 31).isEmpty)
        #expect(island.take(.clicked, at: 32) == [.turnedHere])
    }

    /// The lesson has its end then, and stays set until Claude has read it.
    @Test func aLookAtARunningRequestDoesNotMoveTheEnd() {
        var island = Island.example(.watching)
        island.take(.began(id: "one", text: "I’m done", place: "Claude"), at: 1)
        #expect(island.take(.entered, at: 60).isEmpty)
        #expect(island.take(.tick, at: 61).isEmpty && island.shape == .open)
        #expect(island.take(.clicked, at: 62).isEmpty)
        #expect(island.take(.left, at: 63).isEmpty)
        #expect(island.take(.entered, at: 64).isEmpty)
        #expect(island.take(.clicked, at: 65).isEmpty)
        #expect(island.take(.clicked, at: 66).isEmpty && island.shape == .open)
    }

    @Test func finishEndsTheLessonWhereItShould() {
        // Soon after they turned to it: that was the end.
        var island = Island.example(.watching)
        #expect(island.take(.clicked, at: 10) == [.turnedHere])
        #expect(island.take(.finish, at: 12) == [.finish])
        // They went on while it was open, with the keyboard or VoiceOver.
        #expect(island.take(.finish, at: 40) == [.turnedHere, .finish])
        // It was never opened.
        island = .example(.watching)
        #expect(island.take(.finish, at: 1) == [.turnedHere, .finish])
        // It was open before the next lesson began.
        island = .example(.watching)
        island.take(.clicked, at: 1)
        island.take(.lesson(nil), at: 1.1)
        island.take(.lesson(lesson), at: 1.2)
        #expect(island.take(.finish, at: 2) == [.turnedHere, .finish])
        island = .asked()
        #expect(island.take(.finish, at: 5).isEmpty)
    }

    /// The pointer was aiming at the pill, or at another button.
    @Test func aPressTooSoonDoesNothing() {
        // The second half of a double click on the pill.
        var island = Island.example(.watching)
        island.take(.clicked, at: 5)
        #expect(island.take(.stop(.lesson), at: 5.2).isEmpty && island.take(.finish, at: 5.59).isEmpty)
        #expect(island.take(.stop(.lesson), at: 5.6) == [.stop(.lesson)])
        // Opened by hover.
        island = .example(.watching)
        island.take(.entered, at: 5)
        island.take(.tick, at: 5.25)
        #expect(island.take(.stop(.lesson), at: 5.7).isEmpty)
        #expect(island.take(.stop(.lesson), at: 5.9) == [.stop(.lesson)])
        // A double click on Finish does not stop the request that it made.
        #expect(island.take(.finish, at: 6) == [.finish])
        island.take(.began(id: "one", text: "I’m done", place: "Claude"), at: 6)
        #expect(island.take(.stop(.request("one")), at: 6.3).isEmpty)
        #expect(island.take(.stop(.request("one")), at: 6.7) == [.stop(.request("one"))])
        // The answer comes just before the click on Stop.
        island.take(.ended(id: "one", .done(isSilent: false), speech: nil), at: 9)
        #expect(island.mood == .watching && island.shape == .open)
        #expect(island.take(.finish, at: 9.3).isEmpty && island.take(.stop(.lesson), at: 9.3).isEmpty)
    }

    /// The button may have been drawn before that changed.
    @Test func stopOnlyStopsWhatWasShown() {
        var island = Island.asked()
        for target in [Island.Target.microphone, .lesson, .request("two")] { #expect(island.take(.stop(target), at: 5).isEmpty) }
        // It works right through the steps of one request.
        for step in 0..<8 {
            let time = 6 + Double(step) * 0.3
            island.take(.step(id: "one", press, isOver: false), at: time)
            #expect(island.take(.stop(.request("one")), at: time + 0.1) == [.stop(.request("one"))])
            island.take(.step(id: "one", press, isOver: true), at: time + 0.2)
        }
        island.take(.began(id: "two", text: "Two", place: "Claude"), at: 10)
        #expect(island.take(.stop(.request("one")), at: 12).isEmpty)
        #expect(Island.example(.listening).target == .microphone && Island.example(.speaking).target == .request("one"))
        for mood in [Island.Mood.needsYou, .done, .stopped, .failed] { #expect(Island.example(mood).target == nil, "\(mood)") }
    }

    @Test func fullScreenHidesItAndNothingStaleComesBack() {
        var island = Island.asked()
        island.take(.clicked, at: 0)
        island.take(.covered(true), at: 1)
        #expect(island.shape == .none && island.mood == .thinking && island.wake == nil)
        island.take(.covered(false), at: 2)
        #expect(island.shape == .pill)
        island.take(.covered(true), at: 3)
        island.take(.ended(id: "one", .done(isSilent: true), speech: nil), at: 4)
        #expect(island.shape == .none)
        // It ends by itself down there, so nobody has to go on looking.
        #expect(island.wake == Island.start + 6)
        island.take(.covered(false), at: 60)
        #expect(island.mood == nil && island.shape == .none && island.wake == nil)
    }

    @Test func offShowsNothingAndOnShowsWhatIsRunning() {
        var island = Island()
        island.take(.on(false), at: 0)
        for mood in Island.Mood.allCases {
            var off = Island.example(mood)
            off.take(.on(false), at: 0)
            #expect(off.shape == .none && off.wake == nil, "\(mood)")
        }
        island.take(.began(id: "one", text: "One", place: "Claude"), at: 1)
        #expect(island.take(.ended(id: "one", .done(isSilent: true), speech: nil), at: 2).isEmpty)
        island.take(.began(id: "two", text: "Two", place: "Claude"), at: 3)
        island.take(.on(true), at: 4)
        #expect(island.shape == .pill && island.subject == "Two")
    }

    /// Looks at what is drawn.
    @Test func onlyLiveMoodsAreWarm() {
        let warm = Island.Mood.allCases.filter { mood in
            let colors = SkyArrow.cells(Island.example(mood).cursor, tick: 0, level: 0.5, size: 2).colors
            return [SkyColor.act, SkyColor.actLight, SkyColor.actDeep].contains(where: colors.contains)
        }
        #expect(Set(warm) == [.listening, .acting, .needsYou, .watching])
    }

    @Test func typedTextKeysAndSearchWordsAreNeverShown() {
        var island = Island.asked()
        for (tool, arguments) in [("recall", ["words": "secret"]), ("WebSearch", ["query": "secret"]), ("act", ["steps": [["type": "secret"]]]), ("skill", ["read": "secret"])] as [(String, [String: Any])] {
            island.take(.tool(id: "one", Island.Tool(tool, arguments)), at: 0)
            #expect(!island.words.contains("secret"), "\(tool)")
        }
        island.take(.step(id: "one", StepNote(kind: .type, name: "To", app: "Mail"), isOver: false), at: 0)
        #expect(island.line == "Typing into “To” in Mail.")
        island.take(.step(id: "one", StepNote(kind: .keys, name: nil, app: "Mail"), isOver: false), at: 0)
        #expect(island.line == "Pressing keys in Mail.")
        island.take(.step(id: "one", StepNote(kind: .click, name: nil, app: "Mail"), isOver: false), at: 0)
        #expect(island.line == "Pressing something in Mail.")
    }

    @Test func aFailureShowsNoOutputOfClaude() {
        var island = Island.asked()
        let failure = Island.Failure(ClaudeCode.Problem.noAnswer("secret stack trace"))
        island.take(.ended(id: "one", .failed(failure), speech: nil), at: 0)
        #expect(island.line == "Claude Code gave no answer." && !island.words.contains("secret"))
        #expect(Island.Failure(ClaudeCode.Problem.missing) == .missing && Island.Failure(ClaudeCode.Problem.start(2)) == .start)
        #expect(Island.Failure(CocoaError(.fileNoSuchFile)) == .other)
    }

    @Test func onlyASilentDoneIsAnnounced() {
        for (ending, effects) in [
            (Island.Ending.done(isSilent: true), [Island.Effect.announce("Done")]), (.done(isSilent: false), []), (.stopped, []), (.failed(.other), []),
        ] {
            var island = Island.asked()
            #expect(island.take(.ended(id: "one", ending, speech: nil), at: 0) == effects)
        }
    }

    /// What was done on this Mac is in skymac's own words, so it can be shown.
    @Test func whatWasDoneHereIsSaid() {
        var island = Island()
        island.take(.began(id: "one", text: "Open Notes", place: "On this Mac"), at: 0)
        #expect(island.place == "On this Mac")
        #expect(island.take(.ended(id: "one", .done(isSilent: true, says: "Opened Notes."), speech: nil), at: 0) == [.announce("Opened Notes.")])
        #expect(island.word == "Done" && island.line == "Opened Notes." && island.place == "On this Mac" && island.shape == .peek)
        island.take(.began(id: "two", text: "Press Send", place: "On this Mac"), at: 1)
        island.take(.ended(id: "two", .failed(.said("You did not approve: press “Send”.")), speech: nil), at: 1)
        #expect(island.mood == .failed && island.line == "You did not approve: press “Send”.")
        // It turned out to be for Claude after all.
        island.take(.began(id: "three", text: "Press Reply", place: "On this Mac"), at: 2)
        island.take(.began(id: "three", text: "Press Reply", place: "Claude"), at: 2.1)
        #expect(island.mood == .thinking && island.place == "Claude" && island.target == .request("three"))
    }

    @Test func sayingAndAskingOnTheWay() {
        var island = Island.asked()
        island.take(.tool(id: "one", Island.Tool("say", ["text": "secret"])), at: 0)
        #expect(island.mood == .speaking && island.word == "Speaking" && island.line == "Telling you how it goes." && island.target == .request("one"))
        island.take(.tool(id: "one", Island.Tool("listen", ["question": "secret"])), at: 1)
        #expect(island.mood == .speaking && island.word == "Asking" && !island.words.contains("secret"))
        // Orange, and with a Stop for the microphone, as when they talk by themselves.
        island.take(.microphone(true), at: 2)
        #expect(island.mood == .listening && island.cursor == .listening && island.target == .microphone && island.line?.contains("Claude’s question") == true)
        island.take(.microphone(false), at: 3)
        island.take(.tool(id: "one", nil), at: 3)
        #expect(island.mood == .thinking)
    }

    @Test func longWordsAreCut() {
        var island = Island.asked(String(repeating: "a", count: 900) + "\nb")
        #expect(island.subject?.count == 401)
        island.take(.step(id: "one", StepNote(kind: .press, name: String(repeating: "n", count: 90), app: String(repeating: "m", count: 90)), isOver: false), at: 0)
        #expect(island.line?.count == "Pressing “” in .".count + 82)
        island = Island.asked("One\n\ntwo")
        #expect(island.subject == "One two")
    }
}
