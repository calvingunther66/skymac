import Foundation
import SkymacSenses
import Testing

@testable import SkymacApp

@MainActor
@Suite struct VoiceModelTests {
    private func model(sendsOnPause: Bool = true) -> VoiceModel {
        let model = VoiceModel()
        model.sendsOnPause = sendsOnPause
        return model
    }

    @Test func aPauseStartsTheCountdownAndMoreSpeechStopsIt() {
        let model = model()
        model.receive(.ready)
        model.receive(.partial("Open"))
        model.receive(.utterance("Open Notes."))
        #expect(model.text == "Open Notes.")
        #expect(model.sendingAt != nil)
        model.receive(.partial("And"))
        #expect(model.sendingAt == nil)
        #expect(model.text == "Open Notes. And")
        model.stopTimers()
    }

    @Test func stopListeningIsNotPartOfTheRequest() {
        let model = model(sendsOnPause: false)
        model.receive(.utterance("Open Notes."))
        model.receive(.partial("Stop listening"))
        model.receive(.stopped)
        #expect(model.text == "Open Notes.")
        #expect(model.phase == .finished)
        model.stopTimers()
    }

    @Test func typingClosesTheMicrophoneAndKeepsTheWords() {
        let model = model()
        var closed = 0
        model.stopListening = { closed += 1 }
        model.receive(.utterance("Open Nots."))
        model.type()
        model.type()
        #expect(closed == 1)
        #expect(model.sendingAt == nil)
        #expect(model.phase == .typing)
        model.receive(.partial("late words"))
        #expect(model.text == "Open Nots.")
    }

    @Test func aDeniedMicrophoneIsNamed() {
        let model = model()
        model.receive(.failed(.microphoneDenied))
        #expect(model.phase == .failed(.microphone))
    }
}

@Suite struct ClaudeLinkTests {
    @Test func aChatIsToldToUseThisMac() {
        let message = Destination.chat.message("Open my email")
        #expect(message.hasPrefix("Open my email\n\n"))
        #expect(message.contains("skymac tools"))
        #expect(Destination.chat.message("").isEmpty)
        #expect(Destination.code.message("Fix the tests") == "Fix the tests")
    }

    @Test func opensAChatWithTheWords() {
        #expect(
            Destination.chat.link("1 + 1 & more?").absoluteString
                == "claude://claude.ai/new?surface=chat&q=1%20%2B%201%20%26%20more?")
        #expect(Destination.code.link("").absoluteString == "claude://code/new")
    }
}
