// From DeskDive (src/listen.rs), copyright (c) 2026 DeskDive contributors,
// MIT OR Apache-2.0. Changed for skymac. See THIRD_PARTY_NOTICES.md.
import Foundation
import Testing

@testable import SkymacSenses

@Suite struct UtteranceTests {
    let start = ContinuousClock.now
    func at(_ milliseconds: Int) -> Utterance.Instant { start + .milliseconds(milliseconds) }

    // A mutating call cannot stand inside #expect.
    func take(_ heard: inout Utterance, _ time: Int) -> String? { heard.take(at: at(time))?.text }

    @Test func aPauseJoinsWhatWasSettled() {
        var heard = Utterance()
        #expect(take(&heard, 5000) == nil)
        heard.partial("Open the", at: at(0))
        heard.settle("Open the door.", at: at(300))
        heard.partial("Then", at: at(900))
        #expect(heard.soFar == "Open the door. Then")
        #expect(take(&heard, 2200) == nil, "waits for the last words")
        heard.settle("Then leave.", at: at(2300))
        #expect(take(&heard, 3499) == nil)
        #expect(take(&heard, 3500) == "Open the door. Then leave.")
        #expect(take(&heard, 9000) == nil)
    }

    @Test func aRecognizerThatNeverSettlesLosesNothing() throws {
        var heard = Utterance()
        heard.partial("One", at: at(0))
        heard.partial("One two", at: at(1300))
        // The same guess again is not new speech.
        heard.partial("One two", at: at(2000))
        #expect(take(&heard, 4499) == nil)
        let last = heard.take(at: at(4500))
        #expect(last?.text == "One two")
        #expect(last?.isSettled == false)
    }

    @Test func nonstopSpeechIsPassedOnInPieces() {
        var heard = Utterance()
        heard.settle(String(repeating: "word ", count: 130), at: at(0))
        #expect(take(&heard, 1) != nil)
    }

    @Test func loudnessSpansSilenceToSpeech() {
        #expect(loudness([]) == 0)
        #expect(loudness([Int16](repeating: 0, count: 320)) == 0)
        #expect(loudness([Int16](repeating: .max, count: 320)) == 1)
        #expect((0.4..<0.8).contains(loudness([Int16](repeating: 1500, count: 320))))
    }

    @Test func onlyTheWholeCommandStopsListening() {
        #expect(isStopCommand("Stop listening."))
        #expect(!isStopCommand("Stop listening to that song."))
        #expect(!isStopCommand(""))
    }
}
