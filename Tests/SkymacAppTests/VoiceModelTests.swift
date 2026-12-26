import Foundation
import SkymacControl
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

    /// Claude may not listen after a typed request, also if it only went through the second time.
    @Test func whatWasTypedStaysTyped() {
        let model = model()
        model.receive(.utterance("Open Notes."))
        #expect(!model.isTyped)
        model.type()
        model.phase = .failed(.claudeMissing)
        #expect(model.isTyped)
    }

    /// The app that is in front then is the one that they mean.
    @Test func tellsWhenTheyBegin() {
        let model = model(sendsOnPause: false)
        var begins = 0
        model.onText = { if $0.isEmpty { begins += 1 } }
        model.receive(.ready)
        #expect(begins == 0)
        model.receive(.partial("Scroll"))
        model.receive(.utterance("Scroll down."))
        #expect(begins == 1)
        model.type()
        model.text = "Scroll up"
        #expect(begins == 1)
        // They begin again, perhaps for another app.
        model.text = ""
        model.text = "R"
        #expect(begins == 2)
        model.stopTimers()
    }

    @Test func aDeniedMicrophoneIsNamed() {
        let model = model()
        model.receive(.failed(.microphoneDenied))
        #expect(model.phase == .failed(.microphone))
    }

    @Test func aSilentMicrophoneIsNamed() {
        let model = model()
        model.receive(.switched(from: "AirPods"))
        #expect(model.phase == .starting)
        #expect(model.silentMicrophone == "AirPods")
    }
}

@MainActor
@Suite struct MacToolsTests {
    private func step(_ item: [String: Any], picture: CGRect? = nil) -> Step? { try? MacTools.step(item, picture: picture).get() }

    @Test func readsEachKindOfStep() {
        #expect(step(["press": "e1"]) == .press(id: "e1"))
        #expect(step(["type": "hi", "into": "e2", "replace": true]) == .type("hi", id: "e2", replacing: true))
        #expect(step(["keys": ["cmd", "f"]]) == .keys(["cmd", "f"]))
        #expect(step(["open": "Mail"]) == .open("Mail", show: true))
        #expect(step(["scroll": ["down": 5]]) == .scroll(id: nil, down: 5, right: 0))
    }

    @Test func aPlaceNeedsAPicture() {
        let place = ["click": ["x": 0.5, "y": 0.25]]
        #expect(step(place) == nil)
        #expect(step(place, picture: CGRect(x: 100, y: 50, width: 200, height: 400)) == .click(CGPoint(x: 200, y: 150)))
        #expect(step(["click": ["x": 3.0, "y": 0.0]], picture: .zero) == nil)
    }

    @Test func readsWhatAStepShouldBring() throws {
        func expected(_ item: [String: Any]) throws -> Expected? { try MacTools.expectation(item).get() }
        #expect(try expected(["press": "e1"]) == nil)
        #expect(try expected(["press": "e1", "expect": "Saved"]) == Expected(text: "Saved", gone: nil))
        #expect(try expected(["press": "e1", "gone": "Saving", "expect": "Saved"]) == Expected(text: "Saved", gone: "Saving"))
        for wrong in [["expect": ""], ["gone": "  "], ["expect": 3], ["expect": String(repeating: "a", count: 300)]] as [[String: Any]] {
            #expect(throws: MacTools.Problem.self, "\(wrong)") { try expected(wrong) }
        }
        #expect(step(["press": "e1", "expect": "Saved"]) == .press(id: "e1"))
    }

    @Test func refusesTwoThingsInOneStep() {
        #expect(step(["press": "e1", "keys": ["a"]]) == nil)
        #expect(step([:]) == nil)
    }
}
