import Foundation
import RecorderShared

/// What Health shows, as plain values, so that it can be drawn without a history.
struct HealthState {
    enum TextReading: Equatable {
        case checking, unreadable, off, upToDate, reading
        /// New or old screens wait, for the reason given.
        case waiting(String)
        /// Since when, or why.
        case stopped(String)
    }

    enum Labels: Equatable {
        case checking, off, noModel, running
        case waiting(String)
    }

    enum Restart: Equatable { case no, inFlight, needsRelaunch }

    /// How much of the Mac skymac and its helper use. Percent is of all cores.
    struct Use: Equatable {
        var now: Double
        var average: Double
        var peak: Double
    }

    var text = TextReading.checking
    var unread = 0
    var olderWaiting = 0
    var restart = Restart.no
    /// Many wait and nothing holds reading back, so a higher priority would help.
    var wantsPriority = false
    /// How long the queues still need, at the rate of the last minutes. Nil while that is not known.
    var textLeft: String?
    var videoLeft: String?
    var redactionLeft: String?
    var textHours = Loadable<[Int]>.loading
    var labels = Labels.checking
    /// Screens that have a label.
    var labelled = Loadable<Int>.loading
    var buffered = Loadable<Int>.loading
    var redactions = Loadable<Int>.loading
    var savedHours = Loadable<[Int]>.loading
    var redactedHours = Loadable<[Int]>.loading
    var interrupted = false
    var descriptions = Loadable<SemanticIndexStatistics>.loading
    /// Bytes.
    var memory = Loadable<Use>.loading
    var processor = Loadable<Use>.loading
    /// How long the average and the peak cover, in seconds.
    var measured: TimeInterval = 0
    /// Since the page opened, one for each measurement.
    var memoryNow: [Int] = []
    /// Hundredths of a percent.
    var processorNow: [Int] = []

    static let barMinutes = 10

    /// The counts by minutes ago, as ten-minute bars over twelve hours, oldest first.
    static func bars(_ byMinutesAgo: [Int: Int]) -> [Int] {
        var bars = Array(repeating: 0, count: 12 * 60 / barMinutes)
        for (ago, count) in byMinutesAgo where ago >= 0 && ago / barMinutes < bars.count { bars[bars.count - 1 - ago / barMinutes] += count }
        return bars
    }

    /// `stalledSince`: screens may be read, and none has been for some minutes.
    static func reading(
        hasStats: Bool?, isOn: Bool, isDegraded: Bool, isPaused: Bool, unread: Int, held: Int, note: String?, stalledSince: Date?
    ) -> TextReading {
        guard let hasStats else { return .checking }
        guard hasStats else { return .unreadable }
        if !isOn { return .off }
        if isDegraded { return .stopped("Reading gave up after it hung several times.") }
        // The queue's own words for the two ways it can stand still.
        if let note, note.hasPrefix("No text has been read since") || note.hasPrefix("Reading failed") { return .stopped(note) }
        if let stalledSince { return .stopped("No text has been read since \(stalledSince.formatted(date: .omitted, time: .shortened)).") }
        if unread == 0 { return .upToDate }
        if isPaused { return .waiting(note ?? "Paused: waiting for power.") }
        if held >= unread { return .waiting(note ?? "Older screens wait for power or an idle Mac.") }
        return .reading
    }

    /// One sentence: all is well, or what is not.
    var verdict: (words: String, isTrouble: Bool) {
        switch text {
        case .checking: return ("Checking…", false)
        case .unreadable: return ("Health can’t be read right now.", true)
        default: break
        }
        var wrong: [String] = []
        if interrupted { wrong.append("the recording can’t be saved") }
        if case .stopped = text { wrong.append("text reading has stopped") }
        if let stats = descriptions.value, stats.isEnabled {
            switch stats.status {
            case .error: wrong.append("descriptions are failing")
            case .awaitingKey: wrong.append("descriptions need a key")
            case .needsPermission: wrong.append("descriptions need your OK")
            case .needsShortcut: wrong.append("descriptions need a shortcut")
            case .waiting: wrong.append("descriptions are waiting after failures")
            default: break
            }
        }
        if case .failed = buffered { wrong.append("video can’t be checked") }
        if case .failed = redactions { wrong.append("redaction can’t be checked") }
        if case .failed = descriptions { wrong.append("descriptions can’t be checked") }
        if !wrong.isEmpty {
            let list = wrong.count == 1 ? wrong[0] : wrong.dropLast().joined(separator: ", ") + " and " + wrong[wrong.count - 1]
            return (list.prefix(1).uppercased() + list.dropFirst() + ".", true)
        }
        var isWaiting = olderWaiting > 0
        switch text {
        case .off: return ("Text reading is turned off; the rest is well.", false)
        case .waiting: isWaiting = true
        default: break
        }
        // The row below says why.
        return (isWaiting ? "All is well. Some screens are still to be read." : "All is well.", false)
    }
}

/// What the page asks for. Each does nothing unless set.
struct HealthActions {
    var restartReading: () -> Void = {}
    var relaunch: () -> Void = {}
    var powerSettings: () -> Void = {}
    var prioritySettings: () -> Void = {}
    var aiSettings: () -> Void = {}
    var resetMeasures: () -> Void = {}
}
