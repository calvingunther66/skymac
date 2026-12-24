import AVFoundation
import Foundation
import Testing

@testable import SkymacSenses

@Suite struct SpeechTests {
    /// Uses the system speech model and no microphone. SKYMAC_SPEECH_TEST=1 runs it.
    @Test(
        .enabled(if: ProcessInfo.processInfo.environment["SKYMAC_SPEECH_TEST"] == "1"),
        .timeLimit(.minutes(1)))
    func turnsSpeechIntoARequestAndStopsWhenTold() async throws {
        let request = try synthesize("Open the settings and search for sound.")
        let stop = try synthesize("Stop listening.")
        let silence = [Int16](repeating: 0, count: 16_000 * 4)
        let (sound, feed) = AsyncStream<[Int16]>.makeStream()
        let (events, out) = AsyncStream<VoiceEvent>.makeStream()
        let listening = Task {
            try await Listener.listen(
                to: sound, restart: {}, Locale(identifier: "en_US"), [], out)
            out.finish()
        }
        let playing = Task {
            let samples = request + silence + stop + silence
            for start in stride(from: 0, to: samples.count, by: 320) {
                feed.yield(Array(samples[start..<min(start + 320, samples.count)]))
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        defer {
            playing.cancel()
            listening.cancel()
        }
        var said: [String] = []
        var last: VoiceEvent?
        for await event in events {
            if case .utterance(let text) = event { said.append(text) }
            last = event
        }
        // A busy Mac can hear a pause in the middle.
        #expect(said.joined(separator: " ").lowercased() == "open the settings and search for sound.")
        #expect(last == .stopped)
    }

    private func synthesize(_ text: String) throws -> [Int16] {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: file) }
        let say = Process()
        say.executableURL = URL(filePath: "/usr/bin/say")
        say.arguments = ["-v", "Samantha", "--data-format=LEI16@16000", "-o", file.path, text]
        try say.run()
        say.waitUntilExit()
        let audio = try AVAudioFile(forReading: file, commonFormat: .pcmFormatInt16, interleaved: true)
        let buffer = try #require(
            AVAudioPCMBuffer(
                pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.length)))
        try audio.read(into: buffer)
        let samples = try #require(buffer.int16ChannelData)
        return Array(UnsafeBufferPointer(start: samples[0], count: Int(buffer.frameLength)))
    }
}
