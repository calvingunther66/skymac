import AppKit
import Recorder
import SkymacMemory

/// The person shows skymac how something is done. The recorder records it; this only keeps the time.
@MainActor
final class Teacher {
    struct Lesson: Equatable {
        /// What it is about, if they said.
        var name: String?
        let start: Date
    }

    private(set) var lesson: Lesson? { didSet { if lesson != oldValue { onChange() } } }
    var onChange: () -> Void = {}
    private var turned: Date?

    func begin(_ name: String?) {
        turned = nil
        lesson = Lesson(name: name, start: .now)
    }

    /// They turned to skymac: its panel or menu opened. What follows is not part of the task,
    /// and neither is the key press or click that opened it.
    func personTurnedHere() { if lesson != nil { turned = .now.addingTimeInterval(-0.3) } }

    /// The lesson and when it ended, if it ends now.
    var shown: (Lesson, Date)? { lesson.map { ($0, max(turned ?? .now, $0.start)) } }

    func finish() -> (Lesson, Date)? {
        defer { cancel() }
        return shown
    }

    func cancel() { (lesson, turned) = (nil, nil) }
}

extension RecorderHost {
    /// Why a demonstration would miss something, in words for the person.
    func problem(_ health: RecordingHealth?) -> String? {
        if case .failed(let why) = state { return why }
        if !isRecording { return "skymac isn’t recording the screen. Start that in its menu." }
        if isInterrupted { return "skymac can’t save its recording right now. It keeps trying." }
        return clicksProblem(health)
    }

    /// Also for a check from a terminal, where nothing records.
    func clicksProblem(_ health: RecordingHealth?) -> String? {
        if !recordsClicks { return "Clicks aren’t recorded yet. Turn that on in skymac’s menu, under History." }
        if !mayRecordClicks { return "macOS doesn’t let skymac see clicks. Allow it under Input Monitoring in System Settings." }
        if health?.actionsStopped == true { return "The screen is recorded, but no clicks have arrived for a while." }
        return nil
    }
}
