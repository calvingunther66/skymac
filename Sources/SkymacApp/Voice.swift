import AVFoundation
import AppKit
import CoreAudio

/// Reads answers aloud.
///
/// It plays through a device it names, and never through Bluetooth headphones: a sound from
/// the Mac makes AirPods leave the phone they are playing from.
@MainActor
final class Voice {
    private var speaker: AVSpeechSynthesizer?
    private var player: AVAudioPlayer?
    private var sound: NSSound?
    /// For a request that was made without speech.
    var isMuted = false

    func say(_ text: String) {
        // Marks that Claude was asked to leave out sound odd when read.
        let plain = text.replacing(/[*_`#]+/, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !plain.isEmpty, !isMuted else { return }
        quiet()
        let speaker = AVSpeechSynthesizer()
        self.speaker = speaker
        Task {
            guard let file = await Self.record(plain, with: speaker) else { return }
            defer { try? FileManager.default.removeItem(at: file) }
            // Something newer may have been said, or silence asked for, in the meantime.
            guard self.speaker === speaker, let player = try? AVAudioPlayer(contentsOf: file) else { return }
            player.currentDevice = OutputDevice.best()
            self.player = player
            player.play()
        }
    }

    /// The request was taken.
    func chime() {
        guard !isMuted else { return }
        sound = NSSound(named: "Tink")
        sound?.playbackDeviceIdentifier = OutputDevice.best()
        sound?.play()
    }

    func quiet() {
        speaker?.stopSpeaking(at: .immediate)
        speaker = nil
        player?.stop()
        player = nil
    }

    /// The system's voice has no choice of device, so it goes to a file first. This takes a
    /// fraction of the time that the words do.
    static func record(_ text: String, with speaker: AVSpeechSynthesizer) async -> URL? {
        let url = FileManager.default.temporaryDirectory.appending(path: "skymac-\(UUID().uuidString).caf")
        let recording = Recording(url)
        let (ended, end) = AsyncStream<Void>.makeStream()
        let watch = EndOfSpeech { end.finish() }
        speaker.delegate = watch
        speaker.write(AVSpeechUtterance(string: text)) { recording.add($0) }
        let limit = Task {
            try? await Task.sleep(for: .seconds(15))
            end.finish()
        }
        for await _ in ended {}
        withExtendedLifetime(watch) { limit.cancel() }
        guard recording.close() else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return url
    }
}

/// macOS 27 sends no empty last buffer, only this.
private final class EndOfSpeech: NSObject, AVSpeechSynthesizerDelegate {
    private let done: @Sendable () -> Void
    init(_ done: @escaping @Sendable () -> Void) { self.done = done }
    func speechSynthesizer(_: AVSpeechSynthesizer, didFinish _: AVSpeechUtterance) { done() }
    func speechSynthesizer(_: AVSpeechSynthesizer, didCancel _: AVSpeechUtterance) { done() }
}

private final class Recording: @unchecked Sendable {
    private let lock = NSLock()
    private let url: URL
    private var file: AVAudioFile?
    private var isClosed = false

    init(_ url: URL) { self.url = url }

    func add(_ buffer: AVAudioBuffer) {
        guard let buffer = buffer as? AVAudioPCMBuffer, buffer.frameLength > 0 else { return }
        lock.withLock {
            guard !isClosed else { return }
            if file == nil {
                file = try? AVAudioFile(
                    forWriting: url, settings: buffer.format.settings, commonFormat: buffer.format.commonFormat, interleaved: buffer.format.isInterleaved)
            }
            try? file?.write(from: buffer)
        }
    }

    /// False if nothing was recorded.
    func close() -> Bool {
        lock.withLock {
            isClosed = true
            defer { file = nil }
            return file != nil
        }
    }
}

/// Where to play.
enum OutputDevice {
    /// The one in use, but the Mac's own speakers in place of Bluetooth. Nil lets macOS choose.
    static func best() -> String? {
        let all = devices()
        let current: AudioDeviceID? = value(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice)
        return pick(all, current: current)
    }

    struct Device {
        var id: AudioDeviceID
        var uid: String
        var transport: UInt32
    }

    static func pick(_ all: [Device], current: AudioDeviceID?) -> String? {
        let current = all.first { $0.id == current }
        if let current, ![kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE].contains(current.transport) { return current.uid }
        return (all.first { $0.transport == kAudioDeviceTransportTypeBuiltIn } ?? current)?.uid
    }

    private static func devices() -> [Device] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var streams = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
            var count: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &count) == noErr, count > 0,
                let uid: Unmanaged<CFString> = value(id, kAudioDevicePropertyDeviceUID), let transport: UInt32 = value(id, kAudioDevicePropertyTransportType)
            else { return nil }
            return Device(id: id, uid: uid.takeRetainedValue() as String, transport: transport)
        }
    }

    private static func value<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> T? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<T>.size)
        let place = UnsafeMutablePointer<T>.allocate(capacity: 1)
        defer { place.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, place) == noErr else { return nil }
        return place.pointee
    }
}
