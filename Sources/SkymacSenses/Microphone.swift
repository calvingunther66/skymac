import AVFoundation

/// The system's input as 16 kHz mono samples. `frames` ends when the microphone
/// is gone for good.
final class Microphone: @unchecked Sendable {
    let frames: AsyncStream<[Int16]>
    private let out: AsyncStream<[Int16]>.Continuation

    // Everything below is used on this queue only.
    private let queue = DispatchQueue(label: "skymac.microphone")
    private var engine: AVAudioEngine?
    private var observer: NSObjectProtocol?
    private var isStopped = false
    private var device: InputDevice?

    init() { (frames, out) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(500)) }

    func start() throws { try queue.sync { try open() } }

    /// For when the engine runs but delivers nothing, as after sleep.
    func restart() { queue.async { self.reopen(attempts: 5) } }

    /// For when the device sends only zeros, as AirPods sometimes do. Returns the silent
    /// one's name, or nil if there is no other microphone.
    func useAnother() -> String? {
        queue.sync {
            guard !isStopped, let device, device.markSilent() else { return nil }
            reopen(attempts: 5)
            return device.name
        }
    }

    func stop() {
        queue.sync {
            isStopped = true
            close()
            out.finish()
        }
    }

    private func open() throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        device = InputDevice.best()
        if let device { try input.auAudioUnit.setDeviceID(device.id) }
        let hardware = input.inputFormat(forBus: 0)
        guard hardware.sampleRate > 0, hardware.channelCount > 0 else {
            throw SpeechFailure("No microphone is connected.")
        }
        let resampler = Resampler()
        // Without a format the tap takes the one that arrives, so it cannot mismatch.
        try input.installAudioTap(onBus: 0, bufferSize: 1024, format: nil) { [out] buffer, _ in
            let samples = resampler.convert(AVAudioPCMBuffer(copying: buffer))
            if !samples.isEmpty { out.yield(samples) }
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        self.engine = engine
        // Headphones connecting or leaving stop the engine.
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in self?.restart() }
    }

    private func close() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }

    private func reopen(attempts: Int) {
        guard !isStopped else { return }
        close()
        do {
            try open()
        } catch {
            guard attempts > 1 else { return out.finish() }
            queue.asyncAfter(deadline: .now() + 1) { self.reopen(attempts: attempts - 1) }
        }
    }
}

/// Used from one audio thread at a time.
final class Resampler: @unchecked Sendable {
    private var converter: AVAudioConverter?

    func convert(_ buffer: AVAudioPCMBuffer) -> [Int16] {
        if converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: SpeechSession.format)
            // Microphone arrays have no speaker layout to mix down from, and Core
            // Audio can answer with silence. The first channel is enough for speech.
            if buffer.format.channelCount > 1 { converter?.channelMap = [0] }
        }
        guard let converter else { return [] }
        let ratio = SpeechSession.format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 32)
        guard
            let output = AVAudioPCMBuffer(
                pcmFormat: SpeechSession.format, frameCapacity: capacity)
        else { return [] }
        var isUsed = false
        var problem: NSError?
        converter.convert(to: output, error: &problem) { _, status in
            status.pointee = isUsed ? .noDataNow : .haveData
            defer { isUsed = true }
            return isUsed ? nil : buffer
        }
        guard problem == nil, let samples = output.int16ChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: samples[0], count: Int(output.frameLength)))
    }
}
