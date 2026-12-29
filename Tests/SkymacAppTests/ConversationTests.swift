import AppKit
import SkymacMCP
import Testing

@testable import SkymacApp
@testable import SkymacControl

/// What Claude says and asks on the way, with an invented voice and invented ears. There is no sound and no microphone.
@MainActor
@Suite struct ConversationTests {
    private let question: [String: Any] = ["question": "Which Ana, Berg or Costa?"]
    private let save: [String: Any] = ["save": ["name": "Sort mail", "description": "Sorts mail.", "steps": "1. Open Mail."]]

    /// Asks the question, and has it read out to its end.
    private func listening(_ stage: Stage, _ id: String) async throws -> Task<ToolReply, Never> {
        let count = stage.ears.openings
        let reply = stage.call("listen", question, id)
        try await stage.until { stage.voice.isSaying }
        stage.voice.speakOut()
        try await stage.until { stage.ears.openings == count + 1 }
        stage.ears.hear(.ready)
        try await stage.until { stage.panel?.phase == .listening }
        return reply
    }

    // MARK: say

    @Test func sayReturnsOnceItWasSpoken() async throws {
        let stage = try Stage()
        let id = try await stage.ask("one")
        var isBack = false
        let reply = Task {
            let reply = await stage.call("say", ["text": " Half of it\nis done. "], id).value
            isBack = true
            return reply
        }
        try await stage.until { stage.voice.isSaying }
        #expect(stage.voice.said == ["Half of it is done."])
        try await Task.sleep(for: .milliseconds(100))
        #expect(!isBack)
        stage.voice.speakOut()
        let said = await reply.value
        #expect(said.text == "Said." && !said.isError)
        // What it says is not for the island.
        #expect(stage.events.contains(.tool(id: id, .say)) && !"\(stage.events)".contains("Half"))
    }

    @Test func saySaysWhyNot() async throws {
        let stage = try Stage()
        var id = try await stage.ask("one")
        for wrong in [[:], ["text": " "], ["text": 3], ["text": String(repeating: "a", count: 241)]] as [[String: Any]] { #expect(await stage.call("say", wrong, id).value.isError) }
        let cut = stage.call("say", ["text": "Half of it is done."], id)
        try await stage.until { stage.voice.isSaying }
        // They turned to skymac.
        stage.agent.quiet()
        #expect(await cut.value.text.contains("cut off"))
        stage.isTalking = true
        #expect(await stage.call("say", ["text": "Hello."], id).value.text.contains("busy"))
        stage.isTalking = false
        id = try await stage.ask("two", speaking: false, typed: true)
        let count = stage.voice.said.count
        #expect(await stage.call("say", ["text": "Hello."], id).value.text.contains("speech is off"))
        #expect(stage.voice.said.count == count)
    }

    @Test func hearItSaysNothingIntoAMicrophone() async throws {
        let stage = try Stage()
        stage.isTalking = true
        stage.agent.sampleVoice()
        #expect(stage.voice.said.isEmpty)
        stage.isTalking = false
        let reply = try await listening(stage, try await stage.ask("one"))
        stage.agent.sampleVoice()
        #expect(stage.voice.said == ["Which Ana, Berg or Costa?"])
        stage.ears.hear(.utterance("Berg."))
        _ = await reply.value
        stage.agent.sampleVoice()
        #expect(stage.voice.said.count == 2)
    }

    @Test func sayEndsWithItsRequest() async throws {
        let stage = try Stage()
        let id = try await stage.ask("one")
        let reply = stage.call("say", ["text": "Hello."], id)
        try await stage.until { stage.voice.isSaying }
        _ = try await stage.ask("two")
        #expect(await reply.value.text.contains("this request is over"))
        #expect(await stage.call("say", ["text": "Hello."], id).value.text.contains("this request is over"))
    }

    // MARK: listen

    @Test func theMicrophoneOpensOnlyAfterTheQuestion() async throws {
        let stage = try Stage()
        let id = try await stage.ask("Write to Ana")
        let reply = stage.call("listen", question, id)
        try await stage.until { stage.voice.isSaying }
        #expect(stage.voice.said == ["Which Ana, Berg or Costa?"] && stage.panel?.question == "Which Ana, Berg or Costa?")
        try await Task.sleep(for: .milliseconds(150))
        #expect(stage.ears.openings == 0 && stage.panel?.phase == .asking)
        // At the moment that it opens, nothing is said and the question is there.
        stage.ears.onOpen = { #expect(!stage.voice.isSaying && stage.panel?.question != nil) }
        stage.voice.speakOut()
        #expect(stage.ears.openings == 0)
        try await stage.until { stage.ears.isOpen }
        stage.ears.hear(.ready)
        stage.ears.hear(.partial("The sec"))
        try await stage.until { stage.panel?.text == "The sec" }
        #expect(stage.panel?.phase == .listening)
        stage.ears.hear(.utterance("The second one."))
        let answer = await reply.value
        #expect(answer.text.contains("“The second one.”") && !answer.isError)
        #expect(!stage.ears.isOpen && stage.panel == nil && stage.agent.current == "Write to Ana")
        // The log says that it listened, and no words.
        try await stage.until { stage.log.contains("closed") }
        #expect(stage.log.contains("opened") && stage.log.contains("question 1 of at most 3"))
        for word in ["second", "Berg"] { #expect(!stage.log.contains(word) && !"\(stage.events)".contains(word)) }
    }

    @Test func aQuestionThatIsCutOffOpensNothing() async throws {
        let stage = try Stage()
        let id = try await stage.ask("one")
        let reply = stage.call("listen", question, id)
        try await stage.until { stage.voice.isSaying }
        stage.voice.quiet()
        let answer = await reply.value
        #expect(answer.isError && answer.text.contains("not read out to its end"))
        try await Task.sleep(for: .milliseconds(150))
        #expect(stage.ears.openings == 0 && stage.panel == nil)
    }

    enum Interruption: CaseIterable { case stop, escape, close, request, quick, watch, done, sleep, screen, session, lock, saver, quit }

    private func interrupt(_ stage: Stage, by what: Interruption) {
        func post(_ name: Notification.Name) { stage.center.post(name: name, object: nil) }
        switch what {
        case .stop: stage.agent.stop()
        case .escape:
            stage.agent.hands.hearEscape(at: 100)
            stage.agent.hands.hearEscape(at: 100.4)
        // The cross, Escape in the panel, the shortcut and Stop on the island.
        case .close: stage.panel?.close()
        case .request: stage.agent.ask("two")
        case .quick: stage.agent.ask("What time is it?")
        // It says something itself.
        case .watch: stage.agent.watch()
        case .done: stage.brain.finish("Done")
        case .sleep: post(NSWorkspace.willSleepNotification)
        case .screen: post(NSWorkspace.screensDidSleepNotification)
        case .session: post(NSWorkspace.sessionDidResignActiveNotification)
        case .lock: post(Notification.Name("com.apple.screenIsLocked"))
        case .saver: post(Notification.Name("com.apple.screensaver.didstart"))
        case .quit: stage.agent.close()
        }
    }

    @Test(arguments: Interruption.allCases) func endsAtOnce(by what: Interruption) async throws {
        let stage = try Stage()
        let reply = try await listening(stage, try await stage.ask("one"))
        #expect(stage.ears.isOpen)
        interrupt(stage, by: what)
        if what == .done { try await stage.until { !stage.ears.isOpen } }
        #expect(!stage.ears.isOpen && stage.panel == nil, "\(what)")
        let answer = await reply.value
        #expect(answer.isError && !answer.text.contains("They answered"), "\(answer.text)")
        #expect(stage.ears.openings == 1)
    }

    @Test(arguments: Interruption.allCases) func neverOpensIfInterruptedBefore(by what: Interruption) async throws {
        let stage = try Stage()
        let reply = stage.call("listen", question, try await stage.ask("one"))
        try await stage.until { stage.voice.isSaying }
        interrupt(stage, by: what)
        #expect(await reply.value.isError)
        try await Task.sleep(for: .milliseconds(150))
        #expect(stage.ears.openings == 0 && stage.panel == nil, "\(what)")
    }

    @Test func threeQuestionsForEachRequest() async throws {
        let stage = try Stage()
        var id = try await stage.ask("one")
        for _ in 0..<3 {
            let reply = try await listening(stage, id)
            stage.ears.hear(.utterance("Yes."))
            #expect(!(await reply.value.isError))
        }
        #expect(await stage.call("listen", question, id).value.text.contains("no more questions"))
        #expect(stage.ears.openings == 3 && stage.panels == 3)
        id = try await stage.ask("two")
        let reply = try await listening(stage, id)
        stage.ears.hear(.utterance("Yes."))
        #expect(!(await reply.value.isError))
    }

    /// Silence, a closed question and a microphone that fails: Claude may not go on trying.
    @Test(arguments: ["silence", "closed", "stop listening", "broken"]) func withoutAnAnswerItDoesNotListenAgain(why: String) async throws {
        let stage = try Stage(listenLimit: why == "silence" ? 0.3 : 5)
        let id = try await stage.ask("one")
        let reply = try await listening(stage, id)
        switch why {
        case "closed": stage.panel?.close()
        case "stop listening": stage.ears.hear(.stopped)
        case "broken": stage.ears.hear(.failed(.other("The microphone was disconnected.")))
        default: break
        }
        #expect(await reply.value.isError)
        #expect(!stage.ears.isOpen && stage.agent.current == "one")
        #expect(await stage.call("listen", question, id).value.text.contains("no more questions"))
        #expect(stage.ears.openings == 1)
    }

    @Test func whoStillTalksWhenTimeIsUpIsHeard() async throws {
        let stage = try Stage(listenLimit: 0.4)
        let reply = try await listening(stage, try await stage.ask("one"))
        stage.ears.hear(.partial("The blue one with the"))
        #expect(await reply.value.text.contains("“The blue one with the”"))
        #expect(!stage.ears.isOpen)
    }

    @Test func neverWithoutPermissionAPanelOrAPerson() async throws {
        let stage = try Stage()
        let id = try await stage.ask("one")
        func refusal() async -> String {
            let reply = await stage.call("listen", question, id).value
            return reply.isError ? reply.text : "asked"
        }
        stage.ears.mayListen = false
        #expect(await refusal().contains("may not use the microphone"))
        stage.ears.mayListen = true
        stage.agent.conversation.isAway = { true }
        #expect(await refusal().contains("away"))
        stage.agent.conversation.isAway = { false }
        stage.isTalking = true
        #expect(await refusal().contains("busy"))
        stage.isTalking = false
        let panel = stage.agent.conversation.panel
        stage.agent.conversation.panel = nil
        #expect(await refusal().contains("no panel"))
        stage.agent.conversation.panel = panel
        for wrong in [[:], ["question": ""], ["question": String(repeating: "a", count: 201)]] as [[String: Any]] { #expect(await stage.call("listen", wrong, id).value.isError) }
        #expect(await stage.call("listen", question, nil).value.text.contains("over"))
        #expect(stage.voice.said.isEmpty && stage.panels == 0)
        // Taken back, or gone away, while the question was read out.
        for isGone in [false, true] {
            let reply = stage.call("listen", question, id)
            try await stage.until { stage.voice.isSaying }
            if isGone { stage.agent.conversation.isAway = { true } } else { stage.ears.mayListen = false }
            stage.voice.speakOut()
            #expect(await reply.value.isError)
            stage.ears.mayListen = true
        }
        #expect(stage.ears.openings == 0)
    }

    /// Nothing says so again once the question is there.
    @Test func whoWasAwayBeforeIsNotAsked() async throws {
        let stage = try Stage()
        let id = try await stage.ask("one")
        stage.center.post(name: Notification.Name("com.apple.screensaver.didstart"), object: nil)
        #expect(await stage.call("listen", question, id).value.text.contains("away"))
        #expect(stage.voice.said.isEmpty && stage.panels == 0)
        stage.center.post(name: Notification.Name("com.apple.screensaver.didstop"), object: nil)
        let reply = try await listening(stage, id)
        stage.ears.hear(.utterance("Berg."))
        #expect(!(await reply.value.isError))
        // As macOS describes a session: another user has the screen, or it is locked, or there is none.
        #expect(!Conversation.isAway(["kCGSSessionOnConsoleKey": true]))
        #expect(Conversation.isAway(["kCGSSessionOnConsoleKey": false]) && Conversation.isAway([:]) && Conversation.isAway(nil))
        #expect(Conversation.isAway(["kCGSSessionOnConsoleKey": true, "CGSSessionScreenIsLocked": true]))
    }

    /// A question that nobody can hear opens no microphone. It can be typed.
    @Test(arguments: [false, true]) func aMacWithoutSoundDoesNotListen(isTurnedOffMeanwhile: Bool) async throws {
        let stage = try Stage(listenLimit: 0.3)
        let id = try await stage.ask("one")
        stage.voice.isAudible = isTurnedOffMeanwhile
        let reply = stage.call("listen", question, id)
        if isTurnedOffMeanwhile {
            try await stage.until { stage.voice.isSaying }
            stage.voice.isAudible = false
            stage.voice.speakOut()
        }
        try await stage.until { stage.panel?.phase == .typing }
        try await Task.sleep(for: .milliseconds(500))
        #expect(stage.ears.openings == 0)
        stage.panel?.text = "Berg"
        stage.panel?.send()
        #expect(await reply.value.text.contains("“Berg”"))
        #expect(await stage.call("say", ["text": "Hello."], id).value.text.contains("sound of this Mac is off"))
    }

    @Test func aSpokenYesAnswersNoCard() async throws {
        let stage = try Stage()
        let id = try await stage.ask("one")
        let reply = try await listening(stage, id)
        stage.ears.hear(.utterance("Yes, allow it, I approve."))
        #expect(await reply.value.text.contains("no OK for a step"))
        let saving = stage.call("skill", save, id)
        try await stage.until { !stage.cards.isEmpty }
        #expect(stage.cards.first?.question.who == "Claude")
        // Nothing is asked aloud while it is open, also past the line in which calls wait.
        let second = await stage.agent.conversation.listen(question, for: id)
        #expect(second.isError && second.text.contains("busy") && stage.ears.openings == 1)
        #expect(stage.agent.memory.skills.all().isEmpty)
        stage.cards.removeFirst().answer.resume(returning: false)
        #expect(await saving.value.isError)
        #expect(stage.agent.memory.skills.all().isEmpty)
    }

    /// Calls wait for each other, so this can only come from somewhere else.
    @Test func aCardThatOpensClosesTheMicrophone() async throws {
        let stage = try Stage()
        let id = try await stage.ask("one")
        let reply = try await listening(stage, id)
        let saving = Task { await stage.agent.memory.call("skill", save) {} }
        try await stage.until { !stage.cards.isEmpty }
        #expect(!stage.ears.isOpen && stage.panel == nil)
        #expect(await reply.value.isError)
        stage.cards.removeFirst().answer.resume(returning: false)
        _ = await saving.value
    }

    @Test func stopIsNoAnswer() async throws {
        let stage = try Stage()
        let reply = try await listening(stage, try await stage.ask("one"))
        stage.ears.hear(.utterance("Stop."))
        #expect(await reply.value.text.contains("the person pressed Stop"))
        #expect(stage.agent.current == nil && stage.agent.hands.isStopped && !stage.ears.isOpen)
    }

    /// With speech off nothing is said. With a typed request and speech on, the question is said, and the microphone stays closed all the same.
    @Test(arguments: [true, false]) func aTypedRequestIsAnsweredByTyping(speaking: Bool) async throws {
        let stage = try Stage()
        // Not even a permission is needed.
        stage.ears.mayListen = false
        let id = try await stage.ask("one", speaking: speaking, typed: speaking)
        let reply = stage.call("listen", question, id)
        try await stage.until { stage.panel != nil }
        let panel = try #require(stage.panel)
        #expect(panel.phase == .typing && stage.voice.said.count == (speaking ? 1 : 0))
        // Return with nothing in the field.
        panel.send()
        #expect(stage.panel != nil)
        panel.text = "Berg"
        panel.send()
        #expect(await reply.value.text.contains("“Berg”"))
        #expect(stage.ears.openings == 0 && stage.panel == nil)
    }

    @Test func theyCanTurnToTheKeyboard() async throws {
        let stage = try Stage(listenLimit: 0.5)
        let id = try await stage.ask("one")
        var reply = try await listening(stage, id)
        stage.ears.hear(.partial("Berk"))
        try await stage.until { stage.panel?.text == "Berk" }
        stage.panel?.type()
        #expect(!stage.ears.isOpen && stage.panel?.phase == .typing)
        // The time for listening does not count for typing.
        try await Task.sleep(for: .milliseconds(700))
        stage.panel?.text = "Berg"
        stage.panel?.send()
        #expect(await reply.value.text.contains("“Berg”"))
        // Before the microphone opened.
        reply = stage.call("listen", question, id)
        try await stage.until { stage.voice.isSaying }
        stage.panel?.type()
        #expect(!stage.voice.isSaying)
        try await Task.sleep(for: .milliseconds(150))
        #expect(stage.ears.openings == 1)
        stage.panel?.text = "Costa"
        stage.panel?.send()
        #expect(await reply.value.text.contains("“Costa”"))
    }

    /// The time counts from the last key.
    @Test func whoStillTypesIsNotCutOff() async throws {
        let stage = try Stage()
        stage.agent.conversation.typeLimit = 0.6
        let reply = stage.call("listen", question, try await stage.ask("one", typed: true))
        try await stage.until { stage.panel != nil }
        for _ in 0..<6 {
            stage.panel?.text += "a"
            try await Task.sleep(for: .milliseconds(200))
        }
        #expect(stage.panel?.text == "aaaaaa")
        // They went away.
        #expect(await reply.value.text.contains("No answer came"))
        #expect(stage.panel == nil)
    }

    @Test func theIslandShowsTheMicrophoneFromTheStart() {
        let (question, request) = (VoiceModel(question: "Which one?"), VoiceModel())
        for (phase, isOpen) in [(VoiceModel.Phase.asking, false), (.starting, true), (.downloading, true), (.listening, true), (.typing, false)] {
            (question.phase, request.phase) = (phase, phase)
            #expect(question.isHearing == isOpen && request.isHearing == (phase == .listening), "\(phase)")
        }
    }

    @Test func thePanelSaysWhatHappens() {
        let model = VoiceModel(question: "Which one?")
        model.phase = .asking
        #expect(VoiceView(model: model).status == "The microphone opens after the question")
        model.phase = .listening
        #expect(VoiceView(model: model).status.contains("Your answer goes to Claude"))
        model.phase = .typing
        #expect(VoiceView(model: model).status.hasPrefix("The microphone is off"))
    }
}
