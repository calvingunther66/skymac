import Foundation
import Testing

@testable import SkymacSenses

@Suite struct SilenceTests {
    /// Plays blocks of 0.1 s in real time and returns what the listener said.
    private func listen(_ blocks: [Int16], another: @escaping @Sendable () -> String?) async -> ([VoiceEvent], VoiceFailure?) {
        let (sound, play) = AsyncStream<[Int16]>.makeStream()
        let (events, out) = AsyncStream<VoiceEvent>.makeStream()
        let player = Task {
            for value in blocks {
                play.yield([Int16](repeating: value, count: 1600))
                try? await Task.sleep(for: .milliseconds(100))
            }
            play.finish()
        }
        var failure: VoiceFailure?
        do throws(VoiceFailure) {
            try await Listener.listen(to: sound, restart: {}, another: another, Locale(identifier: "en_US"), [], out)
        } catch { failure = error }
        player.cancel()
        out.finish()
        var all: [VoiceEvent] = []
        for await event in events { all.append(event) }
        return (all, failure)
    }

    @Test func aSilentMicrophoneIsReplaced() async {
        let (events, _) = await listen([Int16](repeating: 0, count: 20) + [Int16](repeating: 3, count: 5)) { "AirPods" }
        #expect(events.filter { $0 == .switched(from: "AirPods") }.count == 1)
    }

    @Test func aQuietRoomIsNotSilence() async {
        let (events, _) = await listen([Int16](repeating: 1, count: 20)) { "AirPods" }
        #expect(!events.contains(.switched(from: "AirPods")))
    }

    @Test func withoutAnotherItSaysSo() async {
        let (events, failure) = await listen([Int16](repeating: 0, count: 25)) { nil }
        #expect(!events.contains(.ready))
        guard case .other(let reason) = failure else { Issue.record("no failure"); return }
        #expect(reason.contains("no sound"))
    }
}
