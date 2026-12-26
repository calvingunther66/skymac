// From DeskDive (macos/DeskDive/VoiceModel.swift), copyright (c) 2026 DeskDive contributors,
// MIT OR Apache-2.0. Changed for skymac. See THIRD_PARTY_NOTICES.md.
import Foundation
import Observation
import SkymacSenses

@MainActor
@Observable
final class VoiceModel {
    enum Phase: Equatable {
        case starting, downloading, listening
        /// Claude's question is read aloud, and the microphone is still closed.
        case asking
        /// The microphone is closed and the words are typed.
        case typing
        /// "Stop listening" was said. The words wait for a decision.
        case finished
        case failed(Problem)
    }

    enum Problem: Equatable {
        case microphone, claudeMissing
        /// skymac could not start its own tools.
        case toolsMissing
        case other(String)
    }

    var phase = Phase.starting { didSet { if phase != oldValue { onPhase() } } }
    /// The microphone may have opened or closed.
    var onPhase: () -> Void = {}
    var text = "" { didSet { if text != oldValue { onText(oldValue) } } }
    /// With the words before the change.
    var onText: (String) -> Void = { _ in }
    /// They turned to the keyboard. It stays so if sending fails.
    private(set) var isTyped = false
    /// Recent loudness, oldest first, each from 0 to 1.
    private(set) var levels = [Double](repeating: 0, count: 5)
    /// The person is showing skymac something.
    var isTeaching = false
    /// What Claude wants to know. Then the words here are the answer, and not a new request.
    let question: String?
    /// Whether a rule understands these words. If it finds nothing to act on, they go to Claude all the same.
    var isQuick: (String) -> Bool = { _ in false }
    /// The microphone that sent nothing, if the Mac's own is used instead.
    private(set) var silentMicrophone: String?
    /// Set while a pause is about to send the text.
    private(set) var sendingAt: Date?

    var sendsOnPause: Bool {
        didSet { UserDefaults.standard.set(sendsOnPause, forKey: "sendsOnPause") }
    }
    var send: () -> Void = {}
    var close: () -> Void = {}
    /// Closes the microphone and keeps the panel.
    var stopListening: () -> Void = {}

    static let grace: Duration = .milliseconds(1800)
    static let graceSeconds = 1.8
    /// Nothing heard for this long closes the microphone.
    static let silence: Duration = .seconds(20)

    private var settled = ""
    private var countdown: Task<Void, Never>?
    private var silenceTimer: Task<Void, Never>?

    init(question: String? = nil) {
        self.question = question
        sendsOnPause = UserDefaults.standard.object(forKey: "sendsOnPause") as? Bool ?? true
    }

    /// The microphone is open. For a question that is so from the start, since it opens only once that was read out.
    var isHearing: Bool { phase == .listening || question != nil && [.starting, .downloading].contains(phase) }

    var hasText: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func receive(_ event: VoiceEvent) {
        // Late words must not overwrite what is being typed.
        guard phase != .typing else { return }
        switch event {
        case .downloading: phase = .downloading
        case .ready:
            phase = .listening
            closeAfterSilence()
        case .switched(let name): silentMicrophone = name
        case .level(let level):
            levels.removeFirst()
            levels.append(min(max(level, 0), 1))
        case .partial(let partial):
            guard !partial.isEmpty else { return }
            cancelCountdown()
            text = join(settled, partial)
        case .utterance(let said):
            guard !said.isEmpty else { return }
            settled = join(settled, said)
            text = settled
            if sendsOnPause { startCountdown() }
        case .stopped: finish()
        case .failed(.microphoneDenied): fail(.microphone)
        case .failed(.other(let reason)): fail(.other(reason))
        }
    }

    /// Whatever was said so far stays, to be corrected or added to.
    func type() {
        guard phase != .typing else { return }
        stopTimers()
        stopListening()
        isTyped = true
        phase = .typing
    }

    private func fail(_ problem: Problem) {
        stopTimers()
        phase = .failed(problem)
    }

    func cancelCountdown() {
        countdown?.cancel()
        countdown = nil
        sendingAt = nil
    }

    func stopTimers() {
        cancelCountdown()
        silenceTimer?.cancel()
        silenceTimer = nil
    }

    private func finish() {
        stopTimers()
        // The command itself is not part of the request.
        text = settled
        guard hasText else { return close() }
        phase = .finished
        if sendsOnPause { startCountdown() }
    }

    /// Speaking again, or any key or button, stops it.
    private func startCountdown() {
        cancelCountdown()
        sendingAt = .now.addingTimeInterval(Self.graceSeconds)
        countdown = after(Self.grace) { $0.send() }
    }

    private func closeAfterSilence() {
        silenceTimer?.cancel()
        // A question has its own limit.
        guard question == nil else { return }
        silenceTimer = after(Self.silence) { if !$0.hasText { $0.close() } }
    }

    private func after(
        _ delay: Duration, _ act: @escaping @MainActor (VoiceModel) -> Void
    ) -> Task<Void, Never> {
        Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            act(self)
        }
    }

    private func join(_ first: String, _ second: String) -> String {
        first.isEmpty ? second : first + " " + second
    }
}
