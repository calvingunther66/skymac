import AVFoundation
import AppKit
import CoreAudio

/// What says things aloud. A test plays one that makes no sound.
@MainActor
protocol Speaker: AnyObject {
    /// For a request that was made without speech.
    var isMuted: Bool { get set }
    /// Whether the sound of this Mac is on, as far as it can be known.
    var isAudible: Bool { get }
    /// Every `say` that returned an id reports one end, however it ends.
    var onSpeech: (UUID, Voice.Speech) -> Void { get set }
    /// Nil if there is nothing to say.
    @discardableResult func say(_ text: String) -> UUID?
    func chime()
    func quiet()
    /// Speech may come soon.
    func prepare()
    /// Says it even after a request without speech.
    func sample(_ text: String)
}

/// Says one text in a voice of its own. A test plays one.
@MainActor
protocol Talker: AnyObject {
    /// `done` comes once, unless `quiet()` comes first.
    func say(_ text: String, began: @escaping @MainActor (Double) -> Void, done: @escaping @MainActor (Voice.Speech) -> Void)
    func quiet()
}

/// Plays 24 kHz samples. A test plays one that makes no sound.
@MainActor
protocol SoundOut: AnyObject {
    /// False if it did not start. `done` says whether all of it was played.
    func play(_ samples: [Float], done: @escaping @MainActor (Bool) -> Void) -> Bool
    func stop()
}

extension Speaker {
    func prepare() {}
    func sample(_ text: String) { say(text) }
}

/// Reads answers aloud, in the natural voice if it is there and else in macOS's own.
///
/// It plays through a device it names, and never through Bluetooth headphones: a sound from
/// the Mac makes AirPods leave the phone they are playing from.
@MainActor
final class Voice: Speaker {
    enum Speech: Equatable {
        /// Sent again when more is known about how long it takes.
        case began(seconds: Double)
        /// To its last word.
        case spoken
        /// Cut off, or it never began.
        case ended
    }

    /// Every `say` that returned an id reports one end, however it ends.
    var onSpeech: (UUID, Speech) -> Void = { _, _ in }
    private var sound: NSSound?
    /// For a request that was made without speech.
    var isMuted = false
    var isAudible: Bool { OutputDevice.isAudible() }
    /// Something is being read aloud.
    var isSaying: Bool { saying != nil }

    private let natural: NaturalVoice?
    private let old: any Talker
    private let out: any SoundOut
    private var saying: UUID?
    /// The natural voice at work: what says it, the piece being made next, and who waits for the one being played.
    private var work: Task<Void, Never>?
    private var ahead: Task<[Float]?, Never>?
    private var playing: CheckedContinuation<Heard, Never>?
    private var plays = 0

    private enum Heard { case all, cut, never }

    /// Without `natural`, only macOS's own voice speaks.
    init(natural: NaturalVoice? = nil, old: any Talker = SystemTalker(), out: any SoundOut = PlayerOut()) {
        (self.natural, self.old, self.out) = (natural, old, out)
    }

    /// Nil if there is nothing to say.
    @discardableResult func say(_ text: String) -> UUID? {
        say(text, wait: natural?.times.ready ?? .zero)
    }

    /// For Settings: the chosen voice, even if its load takes a while.
    func sample(_ text: String) {
        let wasMuted = isMuted
        isMuted = false
        say(text, wait: .seconds(30))
        isMuted = wasMuted
    }

    func prepare() { natural?.prepare() }

    @discardableResult private func say(_ text: String, wait: Duration) -> UUID? {
        // Marks that Claude was asked to leave out sound odd when read.
        let plain = text.replacing(/[*_`#]+/, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !plain.isEmpty, !isMuted else { return nil }
        quiet()
        let id = UUID()
        saying = id
        let pieces = SpokenText.pieces(SpokenText.plain(text))
        if let natural, let voice = natural.chosen, !pieces.isEmpty {
            natural.hold()
            work = Task {
                defer { natural.release() }
                await speak(pieces, plain, id, natural, voice, wait)
            }
        } else {
            sayOld(plain, id)
        }
        return id
    }

    /// Piece by piece, each made while the one before it plays. A piece is only played once all of it is made, so that
    /// macOS's voice can take over from there with nothing left out and nothing twice.
    private func speak(_ pieces: [String], _ plain: String, _ id: UUID, _ natural: NaturalVoice, _ voice: String, _ wait: Duration) async {
        // Silenced, or something newer, before it began.
        guard saying == id, !Task.isCancelled else { return }
        func make(_ index: Int) -> Task<[Float]?, Never> {
            let (wait, within) = index == 0 ? (wait, natural.times.first) : (natural.times.stall, natural.times.longest)
            return Task { await natural.speech(pieces[index], voice: voice, wait: wait, within: within) }
        }
        ahead = make(0)
        for index in pieces.indices {
            let samples = await ahead?.value
            guard saying == id, !Task.isCancelled else { return }
            let next = index + 1
            if next < pieces.count { ahead = make(next) }
            var heard = Heard.never
            if let samples {
                let rest = pieces.dropFirst(next).reduce(0) { $0 + SpokenText.seconds($1) }
                heard = await play(samples, seconds: Double(samples.count) / 24_000 + rest, id)
                guard saying == id, !Task.isCancelled else { return }
            }
            switch heard {
            case .all: continue
            case .cut: return finish(id)
            case .never:
                ahead?.cancel()
                return sayOld(index == 0 ? plain : pieces.dropFirst(index).joined(separator: " "), id)
            }
        }
        finish(id, .spoken)
    }

    /// `seconds`: of this piece and about those after it.
    private func play(_ samples: [Float], seconds: Double, _ id: UUID) async -> Heard {
        plays += 1
        let number = plays
        return await withCheckedContinuation { done in
            playing = done
            let began = out.play(samples) { [weak self] isWhole in self?.played(number, isWhole ? .all : .cut) }
            if began { onSpeech(id, .began(seconds: seconds)) } else { played(number, .never) }
        }
    }

    private func played(_ number: Int, _ heard: Heard) {
        guard number == plays else { return }
        playing?.resume(returning: heard)
        playing = nil
    }

    private func sayOld(_ text: String, _ id: UUID) {
        old.say(text) { [weak self] seconds in
            if self?.saying == id { self?.onSpeech(id, .began(seconds: seconds)) }
        } done: { [weak self] end in
            self?.finish(id, end)
        }
    }

    /// Only the first end of what is being said counts.
    private func finish(_ id: UUID, _ end: Speech = .ended) {
        guard saying == id else { return }
        saying = nil
        onSpeech(id, end)
    }

    /// The request was taken.
    func chime() {
        guard !isMuted else { return }
        sound = NSSound(named: "Tink")
        sound?.playbackDeviceIdentifier = OutputDevice.best()
        sound?.play()
    }

    func quiet() {
        work?.cancel()
        ahead?.cancel()
        (work, ahead) = (nil, nil)
        old.quiet()
        out.stop()
        // A player that is stopped does not say so.
        played(plays, .cut)
        if let saying { finish(saying) }
    }

    /// The system's voice has no choice of device, so it goes to a file first. This takes a
    /// fraction of the time that the words do. `isComplete` is false if that took too long and the end is missing.
    static func record(_ text: String, with speaker: AVSpeechSynthesizer, seconds: Double = 15) async -> (file: URL, isComplete: Bool)? {
        let url = FileManager.default.temporaryDirectory.appending(path: "skymac-\(UUID().uuidString).caf")
        let recording = Recording(url)
        let (ended, end) = AsyncStream<Void>.makeStream()
        let watch = EndOfSpeech { isWhole in
            if isWhole { recording.complete() }
            end.finish()
        }
        speaker.delegate = watch
        speaker.write(AVSpeechUtterance(string: text)) { recording.add($0) }
        let limit = Task {
            try? await Task.sleep(for: .seconds(seconds))
            end.finish()
        }
        for await _ in ended {}
        withExtendedLifetime(watch) { limit.cancel() }
        guard recording.close() else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return (url, recording.isComplete)
    }
}

/// macOS 27 sends no empty last buffer, only this.
private final class EndOfSpeech: NSObject, AVSpeechSynthesizerDelegate {
    private let done: @Sendable (Bool) -> Void
    init(_ done: @escaping @Sendable (Bool) -> Void) { self.done = done }
    func speechSynthesizer(_: AVSpeechSynthesizer, didFinish _: AVSpeechUtterance) { done(true) }
    func speechSynthesizer(_: AVSpeechSynthesizer, didCancel _: AVSpeechUtterance) { done(false) }
}

private final class Recording: @unchecked Sendable {
    private let lock = NSLock()
    private let url: URL
    private var file: AVAudioFile?
    private var isClosed = false
    private var hasAll = false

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

    /// The voice came to its end before the file was closed.
    func complete() { lock.withLock { if !isClosed { hasAll = true } } }
    var isComplete: Bool { lock.withLock { hasAll } }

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

    /// Not if that device is muted or at 0. One without a volume, such as many displays, counts as on.
    static func isAudible() -> Bool {
        let uid = best()
        guard let id = devices().first(where: { $0.uid == uid })?.id else { return false }
        /// For the device, or else for its channels.
        func read<T>(_ selector: AudioObjectPropertySelector) -> [T] {
            func one(_ element: AudioObjectPropertyElement) -> T? { value(id, selector, kAudioObjectPropertyScopeOutput, element) }
            return one(kAudioObjectPropertyElementMain).map { [$0] } ?? [1, 2].compactMap(one)
        }
        return isAudible(mutes: read(kAudioDevicePropertyMute), volumes: read(kAudioDevicePropertyVolumeScalar))
    }

    static func isAudible(mutes: [UInt32], volumes: [Float32]) -> Bool {
        (mutes.isEmpty || mutes.contains(0)) && (volumes.isEmpty || volumes.contains { $0 > 0 })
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

    private static func value<T>(
        _ id: AudioObjectID, _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> T? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
        var size = UInt32(MemoryLayout<T>.size)
        let place = UnsafeMutablePointer<T>.allocate(capacity: 1)
        defer { place.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, place) == noErr else { return nil }
        return place.pointee
    }
}
