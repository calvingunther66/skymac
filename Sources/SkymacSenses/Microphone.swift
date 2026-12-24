import AVFoundation

/// Sound as 16 kHz mono samples. `frames` ends when the microphone is gone for good.
///
/// A capture session opens only the device it is given. AVAudioEngine also opens the
/// system's own choice, and after AirPods it could run and deliver nothing.
final class Microphone: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    let frames: AsyncStream<[Int16]>
    private let out: AsyncStream<[Int16]>.Continuation

    // Everything below is used on this queue only.
    private let queue = DispatchQueue(label: "skymac.microphone")
    private let samples = DispatchQueue(label: "skymac.microphone.samples")
    private var session: AVCaptureSession?
    private var observers: [NSObjectProtocol] = []
    private var isStopped = false
    private var device: InputDevice?

    override init() {
        (frames, out) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(500))
        super.init()
    }

    func start() throws { try queue.sync { try open() } }

    /// For when it runs but delivers nothing, as after sleep.
    func restart() { queue.async { self.reopen(attempts: 5) } }

    /// For when the device sends only zeros. Returns the silent one's name, or nil if there
    /// is no other microphone.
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
        guard let chosen = InputDevice.best() else { throw SpeechFailure("No microphone is connected.") }
        let session = AVCaptureSession()
        let input = try AVCaptureDeviceInput(device: chosen.device)
        let output = AVCaptureAudioDataOutput()
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: SpeechSession.format.sampleRate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        output.setSampleBufferDelegate(self, queue: samples)
        guard session.canAddInput(input), session.canAddOutput(output) else {
            throw SpeechFailure("\(chosen.name) cannot be used.")
        }
        session.addInput(input)
        session.addOutput(output)
        session.startRunning()
        guard session.isRunning else { throw SpeechFailure("\(chosen.name) did not start.") }
        self.session = session
        device = chosen
        // Headphones leave, or another app takes the device over.
        observers = [
            NotificationCenter.default.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) {
                [weak self] _ in self?.restart()
            },
            NotificationCenter.default.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: chosen.device, queue: nil) {
                [weak self] _ in self?.restart()
            },
        ]
    }

    private func close() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        session?.stopRunning()
        session = nil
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

    func captureOutput(_: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from _: AVCaptureConnection) {
        guard let data = try? buffer.dataBuffer?.dataBytes() else { return }
        let samples = data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        if !samples.isEmpty { out.yield(samples) }
    }
}
