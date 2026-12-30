import Foundation
import Recorder

/// Whether the screen is recorded, for the status menu and the first tab of the notch, in the same words.
struct RecordingFacts: Equatable {
    enum State: Equatable { case starting, failed, interrupted(isRecording: Bool), recording, paused(secondsLeft: Int), off }
    /// The notch's button.
    enum Button: Equatable { case pause, resume }

    var state = State.starting
    /// They have started a recording before. Until then nothing here starts one.
    var isSetUp = false

    var words: String {
        switch state {
        case .starting: "Opening the history"
        case .failed: "Not recording: see History"
        case .interrupted: "Can’t save the recording. Trying again"
        case .recording: "Recording the screen"
        case .paused(let left): "Paused for \(Duration.seconds(left).formatted(.time(pattern: .minuteSecond)))"
        case .off: "Not recording"
        }
    }

    /// For a while, or off after they have recorded, by them or by itself: the closed notch marks both.
    var isPaused: Bool {
        switch state {
        case .paused: true
        case .off: isSetUp
        default: false
        }
    }

    var button: Button? {
        switch state {
        case .recording, .interrupted(isRecording: true): .pause
        case .paused, .off: isPaused && isSetUp ? .resume : nil
        case .starting, .failed, .interrupted: nil
        }
    }
}

/// The one way from skymac's own controls to the recorder: to see whether it records, to pause it and to start it again.
/// Only a person's own menu or click reaches it.
@MainActor
struct RecordingSwitch {
    var facts: () -> RecordingFacts
    /// Without a duration it stays off.
    var pause: (TimeInterval?) -> Void
    var start: () -> Void

    /// The notch's one length. The menu has the others.
    static let notchPause: TimeInterval = 30 * 60

    /// The notch's press. It does nothing unless that button is still the one to have, so it never starts a recording
    /// that they have not set up.
    func press(_ button: RecordingFacts.Button) {
        guard facts().button == button else { return }
        switch button {
        case .pause: pause(Self.notchPause)
        case .resume: start()
        }
    }

    static let recorder = RecordingSwitch(
        facts: {
            let host = RecorderHost.shared
            let state: RecordingFacts.State =
                switch host.state {
                case .starting: .starting
                case .failed: .failed
                case .ready where host.isInterrupted: .interrupted(isRecording: host.isRecording)
                case .ready where host.isRecording: .recording
                case .ready: host.pauseRemaining.map { .paused(secondsLeft: $0) } ?? .off
                }
            return RecordingFacts(state: state, isSetUp: host.hasRecorded)
        },
        pause: { RecorderHost.shared.pauseRecording(for: $0) },
        start: { RecorderHost.shared.startRecording() })

    /// No recorder: nothing to show and nothing to press.
    static let none = RecordingSwitch(facts: { RecordingFacts() }, pause: { _ in }, start: {})
}
