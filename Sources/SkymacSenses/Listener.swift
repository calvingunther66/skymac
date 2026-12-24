// From DeskDive (src/listen.rs), copyright (c) 2026 DeskDive contributors,
// MIT OR Apache-2.0. Changed for skymac. See THIRD_PARTY_NOTICES.md.
import AVFoundation

public enum VoiceEvent: Sendable, Equatable {
    /// macOS is fetching the speech model for this language.
    case downloading
    /// The microphone sends sound and the words will be understood.
    case ready
    /// The microphone with this name sent nothing, so the Mac's own is used.
    case switched(from: String)
    /// Loudness from 0 to 1.
    case level(Double)
    /// All of the current utterance so far.
    case partial(String)
    /// A pause ended it.
    case utterance(String)
    /// "Stop listening" was said.
    case stopped
    case failed(VoiceFailure)
}

public enum VoiceFailure: Error, Sendable, Equatable {
    case microphoneDenied
    case other(String)
}

/// Turns what is said into text on this Mac. The microphone is open from `init`
/// until `stop`, a failure or "stop listening". Nothing is stored.
public final class Listener: Sendable {
    /// Ends when listening does.
    public let events: AsyncStream<VoiceEvent>
    private let task: Task<Void, Never>

    /// After sleep or an audio restart the engine can run and deliver nothing.
    private static let stalled = Duration.seconds(2)
    /// Real microphones always have some noise. Bluetooth needs a moment to start.
    private static let deaf = Duration.milliseconds(1500)
    private static let levelInterval = Duration.milliseconds(60)

    public init(locale: Locale = .current, hints: [String] = ["skymac", "Claude"]) {
        let (events, out) = AsyncStream<VoiceEvent>.makeStream()
        self.events = events
        task = Task {
            do throws(VoiceFailure) {
                try await Self.allowMicrophone()
                guard !Task.isCancelled else { return out.finish() }
                let microphone = Microphone()
                do {
                    try microphone.start()
                } catch {
                    throw VoiceFailure.other(error.localizedDescription)
                }
                defer { microphone.stop() }
                try await Self.listen(
                    to: microphone.frames, restart: microphone.restart,
                    another: microphone.useAnother, locale, hints, out)
            } catch {
                out.yield(.failed(error))
            }
            out.finish()
        }
    }

    public func stop() { task.cancel() }

    /// The microphone that would be used now.
    public static var microphone: String? { InputDevice.best()?.name }

    deinit { task.cancel() }

    /// macOS asks the person the first time.
    private static func allowMicrophone() async throws(VoiceFailure) {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return
        case .notDetermined:
            if await AVCaptureDevice.requestAccess(for: .audio) { return }
            throw .microphoneDenied
        default: throw .microphoneDenied
        }
    }

    private enum Input: Sendable {
        /// From the session with this number.
        case speech(Int, SpeechEvent)
        case sound([Int16])
        case microphoneLost
        case tick
    }

    /// `sound` is 16 kHz mono in real time. `restart` is called when it stalls.
    static func listen(
        to sound: AsyncStream<[Int16]>, restart: () -> Void,
        another: () -> String? = { nil }, _ locale: Locale, _ hints: [String],
        _ out: AsyncStream<VoiceEvent>.Continuation
    ) async throws(VoiceFailure) {
        let (inputs, feed) = AsyncStream<Input>.makeStream()
        var session = 0
        func transcribe() -> SpeechSession {
            session += 1
            let speech = SpeechSession(locale: locale, hints: hints)
            Task { [session] in
                for await event in speech.events { feed.yield(.speech(session, event)) }
            }
            return speech
        }
        var speech = transcribe()
        let sources = [
            Task {
                for await samples in sound { feed.yield(.sound(samples)) }
                feed.yield(.microphoneLost)
            },
            Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(100))
                    feed.yield(.tick)
                }
            },
        ]
        defer {
            sources.forEach { $0.cancel() }
            speech.close()
        }

        let clock = ContinuousClock()
        var utterance = Utterance()
        var shown = ""
        var lastSound = clock.now
        var lastLevel = clock.now
        var isReady = false
        var hearsSound = false
        var silentSince: ContinuousClock.Instant?
        for await input in inputs {
            let now = clock.now
            switch input {
            case .speech(let from, let event):
                guard from == session else { continue }
                switch event {
                case .downloading: out.yield(.downloading)
                case .ready:
                    if session == 1, hearsSound { out.yield(.ready) }
                    isReady = true
                case .partial(let text): utterance.partial(text, at: now)
                case .settled(let text): utterance.settle(text, at: now)
                case .failed(let reason): throw .other(reason)
                }
            case .microphoneLost: throw .other("The microphone was disconnected.")
            case .sound(let samples):
                lastSound = now
                if !hearsSound {
                    if samples.contains(where: { $0 != 0 }) {
                        hearsSound = true
                        if isReady { out.yield(.ready) }
                    } else if now >= (silentSince ?? now) + deaf {
                        guard let silent = another() else {
                            throw .other("The microphone sends no sound. Choose another in System Settings > Sound > Input.")
                        }
                        silentSince = nil
                        out.yield(.switched(from: silent))
                    } else if silentSince == nil {
                        silentSince = now
                    }
                }
                speech.push(samples)
                if now >= lastLevel + levelInterval {
                    lastLevel = now
                    out.yield(.level(loudness(samples)))
                }
            case .tick:
                if now >= lastSound + stalled {
                    lastSound = now
                    restart()
                }
            }
            let live = utterance.soFar
            if !live.isEmpty, live != shown {
                shown = live
                out.yield(.partial(live))
            }
            if let (said, isSettled) = utterance.take(at: now) {
                shown = ""
                if !isSettled {
                    speech.close()
                    speech = transcribe()
                }
                if isStopCommand(said) {
                    out.yield(.stopped)
                    return
                }
                out.yield(.utterance(said))
            }
        }
    }
}
