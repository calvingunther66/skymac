import Foundation
import SkymacLook

/// Something that only the person can put right. The order of the cases is the order on the page: the worst first.
enum Need: Int, CaseIterable, Comparable, Identifiable {
    case historyClosed, accessibility, claudeMissing, screenRecording, recordingStopped, recordingEnded, recoveryFailed, storageFull, textStopped
    case crashed, restartNotAllowed, restartOff, microphone, inputMonitoring, openAtLogin, outsideOff

    var id: Self { self }

    static func < (a: Need, b: Need) -> Bool { a.rawValue < b.rawValue }

    /// What is known. Each default is "all is well".
    struct Facts: Equatable {
        var historyFailed = false
        var hasAccessibility = true, hasScreenRecording = true, hasMicrophone = true, hasInputMonitoring = true
        var recordsClicks = false
        var hasClaude = true
        var recordingInterrupted = false, recordingEnded = false, storageFull = false, textStopped = false
        /// Programs outside skymac could use it before it last started.
        var outsideWaits = false
        var crashed = false, recoveryFailed = false, restartNotAllowed = false, restartOff = false, remindsOfLogin = false
    }

    static func needs(_ facts: Facts) -> [Need] {
        var needs: [Need] = []
        if facts.historyFailed { needs.append(.historyClosed) }
        if !facts.hasAccessibility { needs.append(.accessibility) }
        if !facts.hasClaude { needs.append(.claudeMissing) }
        if !facts.hasScreenRecording { needs.append(.screenRecording) }
        if facts.recordingInterrupted { needs.append(.recordingStopped) }
        if facts.recordingEnded { needs.append(.recordingEnded) }
        if facts.recoveryFailed { needs.append(.recoveryFailed) }
        if facts.crashed { needs.append(.crashed) }
        if facts.restartNotAllowed { needs.append(.restartNotAllowed) }
        if facts.restartOff { needs.append(.restartOff) }
        if facts.remindsOfLogin { needs.append(.openAtLogin) }
        if facts.storageFull { needs.append(.storageFull) }
        if facts.textStopped { needs.append(.textStopped) }
        if !facts.hasMicrophone { needs.append(.microphone) }
        // Only wanted once clicks are to be recorded.
        if facts.recordsClicks, !facts.hasInputMonitoring { needs.append(.inputMonitoring) }
        if facts.outsideWaits { needs.append(.outsideOff) }
        return needs.sorted()
    }

    var text: String {
        switch self {
        case .historyClosed: "The screen history is not open, so nothing is recorded."
        case .accessibility: "Accessibility is not allowed, so skymac cannot act."
        case .claudeMissing: "Claude Code is not installed."
        case .screenRecording: "Screen Recording is not allowed, so the screen cannot be recorded."
        case .recordingStopped: "The recording can’t be saved right now. skymac keeps trying."
        case .recordingEnded: "Recording stopped unexpectedly."
        case .storageFull: "The disk that holds the history is nearly full."
        case .textStopped: "Reading the text in the recording has stopped."
        case .microphone: "The microphone is not allowed, so skymac cannot hear you."
        case .inputMonitoring: "Input Monitoring is not allowed, so clicks are not recorded."
        case .recoveryFailed: "skymac could not finish recovery after a crash. New recordings may fail until the storage is repaired."
        case .crashed: "skymac crashed or froze."
        case .restartNotAllowed: "skymac will not restart after a crash until you allow it in Login Items."
        case .restartOff: "skymac could not set up its restart after a crash."
        case .openAtLogin: "skymac does not open at login, so nothing is recorded until you open it."
        case .outsideOff: "Claude Code and the command line are off since skymac started."
        }
    }

    var action: String {
        switch self {
        case .historyClosed: "Show Why"
        case .claudeMissing: "Show How"
        case .storageFull: "Storage Settings"
        case .recordingEnded: "Show Why"
        case .recordingStopped, .textStopped: "Open Health"
        case .accessibility, .screenRecording, .microphone, .inputMonitoring: "Open Permissions"
        case .crashed, .recoveryFailed: "Show Report"
        case .restartNotAllowed: "Open Login Items"
        case .restartOff: "Try Again"
        case .openAtLogin: "Open at Login"
        case .outsideOff: "Claude Settings"
        }
    }

    /// Whether the person can put it away without doing anything about it.
    var canBePutAway: Bool { self == .crashed || self == .recoveryFailed || self == .openAtLogin }

    /// Nil where the action is done right there.
    var page: WindowPage? {
        switch self {
        case .crashed, .recoveryFailed, .restartNotAllowed, .restartOff, .openAtLogin: nil
        case .historyClosed, .recordingEnded: .history
        case .claudeMissing, .outsideOff: .claude
        case .storageFull: .storage
        case .recordingStopped, .textStopped: .health
        case .accessibility, .screenRecording, .microphone, .inputMonitoring: .permissions
        }
    }
}

/// The top of the Now page. It says what skymac is doing, and never the request's words or a control's name.
struct NowState: Equatable {
    var cursor = SkyState.idle
    var sentence = "Nothing is running."
    var canStop = false
    /// The app that is worked in out of sight.
    var away: String?
    /// "Extra access: Shortcuts, 24 min", as long as it lasts.
    var access: String?
    /// Commands are open and none runs, so there is a folder to show.
    var hasFiles = false
    /// The tasks beside the request.
    var beside: [Island.Beside] = []

    init(cursor: SkyState = .idle, sentence: String = "Nothing is running.", canStop: Bool = false, away: String? = nil) {
        (self.cursor, self.sentence, self.canStop, self.away) = (cursor, sentence, canStop, away)
    }

    init(_ island: Island, now: Date = .now) {
        // Worked out anew: the island may be off, and then nothing wakes it.
        let access = island.access.flatMap { $0.until > now ? $0.line(at: now) : nil }
        let hasFiles = access != nil && island.access?.showsFiles == true
        let who = island.place == QuickWork.place ? "skymac" : island.place == Agent.outsidePlace ? "Claude Code" : "Claude"
        let sentence: String
        let count = island.beside.count
        let tasks = count == 1 ? "1 task is working out of sight." : "\(count) tasks are working out of sight."
        if island.isOnlyBeside {
            self.init(cursor: island.cursor, sentence: tasks, canStop: true)
            (self.access, beside, self.hasFiles) = (access, island.beside, hasFiles)
            return
        }
        switch island.mood {
        case nil, .done, .stopped, .failed:
            // The request's end can still be shown while its tasks run on.
            self.init()
            if count > 0 { (cursor, self.sentence) = (island.beside.contains { $0.step != nil } ? .acting : .thinking, tasks) }
            (self.access, beside, canStop, self.hasFiles) = (access, island.beside, count > 0, hasFiles)
            return
        case .listening: sentence = "The microphone is open."
        case .thinking: sentence = "\(who) is thinking."
        case .remembering: sentence = "\(who) is looking something up."
        case .acting: sentence = "\(who) is working on the screen."
        case .needsYou: sentence = "\(who) needs your OK, on the card."
        case .watching: sentence = island.isWatchingInVain ? "skymac is watching, but the screen is not being recorded." : "skymac is watching what you do."
        case .speaking: sentence = "skymac is speaking."
        }
        // A card and the microphone say more.
        let away = [.needsYou, .listening].contains(island.mood) ? nil : island.awayLine.map { $0 + "." }
        self.init(cursor: island.cursor, sentence: away ?? sentence, canStop: island.canStop || !island.beside.isEmpty, away: island.away)
        (self.access, beside, self.hasFiles) = (access, island.beside, hasFiles)
    }
}

/// Screen history in one line.
struct HistoryLine: Equatable {
    enum Recording: Equatable { case on(since: Date?), paused(secondsLeft: Int), off, interrupted, starting, closed }
    var recording = Recording.starting
    var bytes: Int64?

    var text: String {
        let size = bytes.map { " · \($0.formatted(.byteCount(style: .file, spellsOutZero: false))) on disk" } ?? ""
        let state =
            switch recording {
            case .on(let since): since.map { "Recording since \($0.formatted(date: Calendar.current.isDateInToday($0) ? .omitted : .abbreviated, time: .shortened))" } ?? "Recording"
            case .paused(let left): "Paused for another \(Duration.seconds(left).formatted(.time(pattern: .minuteSecond)))"
            case .off: "Not recording"
            case .interrupted: "Recording can’t be saved"
            case .starting: "Opening the history"
            case .closed: "The history is not open"
            }
        return state + size
    }
}
