import AVFoundation

/// macOS's own voice. It goes to a file first, since it has no choice of device.
@MainActor
final class SystemTalker: Talker {
    private var speaker: AVSpeechSynthesizer?
    private var player: AVAudioPlayer?
    /// The player does not hold on to it.
    private var watch: EndOfSound?

    func say(_ text: String, began: @escaping @MainActor (Double) -> Void, done: @escaping @MainActor (Voice.Speech) -> Void) {
        quiet()
        let speaker = AVSpeechSynthesizer()
        self.speaker = speaker
        Task {
            defer { Self.letGo(speaker) }
            guard let (file, isComplete) = await Voice.record(text, with: speaker) else { return done(.ended) }
            defer { try? FileManager.default.removeItem(at: file) }
            // Something newer may have been said, or silence asked for, in the meantime.
            guard self.speaker === speaker, let player = try? AVAudioPlayer(contentsOf: file) else { return done(.ended) }
            player.currentDevice = OutputDevice.best()
            let watch = EndOfSound { isWhole in Task { @MainActor in done(isWhole && isComplete ? .spoken : .ended) } }
            player.delegate = watch
            (self.player, self.watch) = (player, watch)
            if player.play() { began(player.duration) } else { done(.ended) }
        }
    }

    func quiet() {
        speaker?.stopSpeaking(at: .immediate)
        speaker.map(Self.letGo)
        speaker = nil
        player?.stop()
        (player, watch) = (nil, nil)
    }

    /// The end of the system's voice waits for its audio service. If that does not answer, no window and no Stop may wait too, so
    /// the last one to hold it is a thread of its own.
    private static func letGo(_ speaker: AVSpeechSynthesizer) {
        nonisolated(unsafe) var last: AVSpeechSynthesizer? = speaker
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: 1)
            last = nil
        }
    }
}

/// Plays the natural voice's samples, on the same device as all else.
@MainActor
final class PlayerOut: SoundOut {
    private var player: AVAudioPlayer?
    private var watch: EndOfSound?

    func play(_ samples: [Float], done: @escaping @MainActor (Bool) -> Void) -> Bool {
        stop()
        guard let player = try? AVAudioPlayer(data: Self.wave(samples)) else { return false }
        player.currentDevice = OutputDevice.best()
        let watch = EndOfSound { isWhole in Task { @MainActor in done(isWhole) } }
        player.delegate = watch
        (self.player, self.watch) = (player, watch)
        return player.play()
    }

    func stop() {
        player?.stop()
        (player, watch) = (nil, nil)
    }

    /// A WAV file of them: 24 kHz, one channel, 16 bits.
    nonisolated static func wave(_ samples: [Float]) -> Data {
        var data = Data()
        func text(_ text: String) { data.append(contentsOf: text.utf8) }
        func number<T: FixedWidthInteger>(_ number: T) { withUnsafeBytes(of: number.littleEndian) { data.append(contentsOf: $0) } }
        let size = UInt32(samples.count * 2)
        text("RIFF")
        number(36 + size)
        text("WAVEfmt ")
        number(UInt32(16))
        number(UInt16(1))
        number(UInt16(1))
        number(UInt32(24_000))
        number(UInt32(48_000))
        number(UInt16(2))
        number(UInt16(16))
        text("data")
        number(size)
        for sample in samples { number(Int16(max(-1, min(1, sample)) * 32767)) }
        return data
    }
}

final class EndOfSound: NSObject, AVAudioPlayerDelegate {
    private let done: @Sendable (Bool) -> Void
    init(_ done: @escaping @Sendable (Bool) -> Void) { self.done = done }
    func audioPlayerDidFinishPlaying(_: AVAudioPlayer, successfully isWhole: Bool) { done(isWhole) }
    func audioPlayerDecodeErrorDidOccur(_: AVAudioPlayer, error _: (any Error)?) { done(false) }
}
