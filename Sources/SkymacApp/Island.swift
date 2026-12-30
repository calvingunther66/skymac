import Foundation
import SkymacControl
import SkymacCore

/// What skymac is doing and what shape is shown, for the notch and the pill. Facts go in, and what is shown follows from them.
/// Clipboard text and power values do not go in.
///
/// It has no clock: `now` is passed in. Claude's answer, what it says or asks on the way, what is typed, keys, words
/// that are searched for and Claude's error output have no way in. What a rule did on this Mac has: those are skymac's own words.
struct Island: Equatable {
    /// What the person has open beyond the gate, for as long as it lasts: which apps, and until when.
    struct Access: Equatable {
        var apps: [String]
        var until: Date
        /// How many commands ran, if commands are open. In `apps` they are one entry.
        var commands: Int?
        /// One of them runs now.
        var isRunningOne: Bool
        /// Whether there is Show Files: not while a command runs.
        var showsFiles: Bool { commands != nil && !isRunningOne }

        init(apps: [String], until: Date, commands: Int? = nil, isRunningOne: Bool = false) {
            (self.apps, self.until, self.commands, self.isRunningOne) = (apps, until, commands, isRunningOne)
        }

        private static let commandsName = "commands"
        /// The entries with the count of commands in words.
        private var shown: [String] {
            apps.map { name in
                guard name == Self.commandsName, let commands, commands > 0 else { return name }
                return "\(commands) command\(commands == 1 ? "" : "s")"
            }
        }

        /// Nil with nothing open. Only app names, never what is in an item.
        init?(_ grants: [Consent.Grant], commands: Int? = nil, isRunningOne: Bool = false) {
            guard let until = grants.map(\.until).max() else { return nil }
            var apps: [String] = []
            for item in grants.flatMap(\.items) {
                let name = item.kind == .shell ? Self.commandsName : item.app?.name ?? "an address or file"
                if !apps.contains(name) { apps.append(name) }
            }
            self.init(apps: apps, until: until, commands: commands, isRunningOne: isRunningOne)
        }

        func minutes(at now: Date) -> Int { max(Int((until.timeIntervalSince(now) / 60).rounded(.up)), 1) }

        /// For the pill, which also has End: the minutes must not be what is cut off.
        func brief(at now: Date) -> String {
            let apps = shown
            let first = apps.first ?? ""
            let room = apps.count > 1 ? 9 : 13
            let name = first.count > room + 2 ? first.prefix(room - 1) + "…" : first
            return "Extra access: \(name)\(apps.count > 1 ? " +\(apps.count - 1)" : ""), \(minutes(at: now)) min"
        }

        func line(at now: Date) -> String {
            let apps = shown
            var names = apps.count > 3 ? apps.prefix(2).joined(separator: ", ") + " and \(apps.count - 2) more" : apps.joined(separator: ", ")
            // The pill has one line, and the minutes must not be what is cut off.
            if names.count > 28, let first = apps.first { names = (first.count > 18 ? first.prefix(18) + "…" : first) + (apps.count > 1 ? " and \(apps.count - 1) more" : "") }
            return "Extra access: \(names), \(minutes(at: now)) min"
        }
    }

    /// A task beside the request, out of sight: its app and step, never its words.
    struct Beside: Equatable, Identifiable {
        let id: String
        let number: Int
        var app: String?
        var step: StepNote?
        /// Its app is on the hidden display, so it can be brought here.
        var isAway = false
        fileprivate var stepEnds: Date?

        var line: String { "Task \(number): " + (step.map(Island.line) ?? app.map { "\($0), thinking." } ?? "Thinking.") }
    }

    /// The most lines of tasks.
    static let mostBeside = 4

    /// `needsYou` is never drawn: the approval card is the question.
    enum Mood: CaseIterable { case listening, thinking, remembering, acting, needsYou, watching, speaking, done, stopped, failed }
    /// Whose buttons the first tab shows, or whether macOS said no. Never a title: the words do not go in.
    struct Player: Equatable { var app: MusicApp; var isRefused = false }
    enum Shape { case none, lip, rest, pill, peek, open }
    /// The notch as they have set it. Without one there is only the pill.
    struct Notch: Equatable { var opensOnHover = true, isSmall = false, hasShelf = true, showsPlaying = true }
    enum Tab { case power, clipboard, files, day }
    /// Pressed on the Day tab: the timer's buttons, "Show my next events", and an event's Join by its id. No words of an event.
    enum DayAction: Equatable { case start(Int), change(Int), pause, resume, addFive, cancel, showEvents, join(String) }
    enum Failure: Equatable { case missing, start, noAnswer, other, said(String) }
    /// `says`: only for what was done on this Mac, without Claude.
    enum Ending: Equatable { case done(isSilent: Bool, says: String? = nil), stopped, failed(Failure) }
    enum Tool: Equatable { case look(String?), act, recall, study, skill, web, hub, say, listen, shell, other }
    /// What Stop and Finish act on.
    enum Target: Equatable { case microphone, lesson, request(String), tasks }
    enum Effect: Equatable { case turnedHere, announce(String), stop(Target), finish, bring, endAccess, showFiles, endTask(String), keepClips, pickClip(Int), removeClip(Int), skipClip(Bool), clearClips, lookAtShelf, showFile(Int), removeFile(Int), clearShelf, airDrop, day(DayAction), dismissTimeUp, press(RecordingFacts.Button), talk, playing(MusicCommand, MusicApp) }

    enum Event: Equatable {
        case on(Bool), covered(Bool), asking(Bool), microphone(Bool), recording(Bool), lesson(Teacher.Lesson?)
        case began(id: String, text: String, place: String)
        /// Nil when it has ended.
        case tool(id: String, Tool?)
        case step(id: String, StepNote, isOver: Bool)
        /// `speech`: what Voice will report about, if the answer is read aloud.
        case ended(id: String, Ending, speech: UUID?)
        case speechBegan(UUID, seconds: Double), speechEnded(UUID)
        case entered, left, clicked, tick
        /// Pressed, with what was there when the button was drawn.
        case stop(Target), finish
        /// The app that is worked in out of sight, or nil once that is over. And "Bring it here", pressed.
        case away(String?), bring
        /// What is open beyond the gate, or nil once that is over. And its End, pressed.
        case access(Access?), endAccess
        /// Their Show Files, for the folder of the commands.
        case showFiles
        /// A task beside began, or ended. And its End, pressed.
        case beside(id: String, number: Int, app: String?), besideEnded(String), endTask(String)
        /// Nil when it is switched off.
        case notch(Notch?)
        /// The app's menus reach under it, or the menu bar is hidden.
        case crowded(Bool)
        /// A tab of the open notch, pressed. And a click anywhere else.
        case tab(Tab), dismissed
        /// Pressed on the Clipboard tab: keep the history, take one up again, remove one, skip the next copy (or cancel that), and Clear.
        case keepClips, pickClip(Int), removeClip(Int), skipClip(Bool), clearClips
        /// Files are dragged over it, or out of it, or no longer.
        case dragging(Bool)
        /// A row came to the shelf: with a drop, or later, as promised.
        case shelfGrew
        /// Pressed on the Files tab: a row, its ✕, Clear and "AirDrop…".
        case showFile(Int), removeFile(Int), clearShelf, airDrop
        /// Whether the screen is recorded, with what is left of a pause. And the first tab's Pause or Resume, and Talk, pressed.
        case recorder(RecordingFacts), press(RecordingFacts.Button), talk
        /// What the music row is for, or nil with nothing to show. And one of its three buttons, pressed.
        case player(Player?), playing(MusicCommand, MusicApp)
        /// The timer has ended and was not clicked away, or no longer.
        case timeUp(Bool)
        /// Pressed on the Day tab. And what it shows got other buttons by itself.
        case day(DayAction), dayChanged
    }

    /// Seconds. The hold bridges the short wait between two steps.
    static let stepHold = 0.4
    static let openDwell = 0.25, closeDelay = 0.4
    /// At rest it takes longer, so that a pointer on its way to the menus does not open it.
    static let restDwell = 0.35
    static let peekDone = 2.0, peekStopped = 1.5, peekFailed = 5.0
    static let peekAfterLeave = 1.0, peekLimit = 10.0
    /// `Voice.record` gives up after 15.
    static let speechWait = 20.0, speechSlack = 2.0
    /// A press this soon was meant for what was there before, as on the approval card.
    static let buttonGuard = 0.6
    /// Finish this soon after they turned to it does not move the end of the lesson.
    static let turnLasts = 3.0

    private struct Request: Equatable { let id, text, place: String }
    private struct Speech: Equatable {
        let id: UUID
        var hasBegun = false
        var deadline: Date
    }
    private struct Peek: Equatable { var ends, limit: Date }

    /// Whether what skymac does is shown. The notch itself has its own switch.
    private(set) var isOn = true
    private(set) var notch: Notch?
    private(set) var isCrowded = false
    private(set) var tab = Tab.power
    private(set) var isTimeUp = false
    private var isCovered = false
    private var isAsking = false
    private var isListening = false
    private(set) var isRecording = false
    private(set) var recorder = RecordingFacts()
    private(set) var player: Player?
    /// Talk is left out also where nothing is said about why.
    private var hidesTalk = false
    /// When a pause's countdown is drawn next.
    private var countTick: Date?
    private var lesson: Teacher.Lesson?
    private(set) var away: String?
    private(set) var beside: [Beside] = []
    private(set) var access: Access?
    /// As of the last event, and when its minutes change next.
    private(set) var accessLine: String?
    private(set) var accessBrief: String?
    private var accessTick: Date?

    /// Stays until the peek is over.
    private var request: Request?
    private var isRunning = false
    private var tool: Tool?
    private var step: StepNote?
    /// Set once the step is over.
    private var stepEnds: Date?
    private var opened: String?
    private var ending: Ending?
    private var speech: Speech?
    private var wasSpoken = false
    private var peek: Peek?

    private(set) var isInside = false
    private(set) var isOpen = false
    private var isPinned = false
    /// While files are dragged over it or out of it, it does not shut.
    private var isDragging = false
    private var opensAt: Date?
    private var closesAt: Date?
    /// When the buttons appeared, or got something else to act on.
    private var buttonsSince: Date?
    /// When they last turned to it during this lesson.
    private var turned: Date?

    // MARK: Facts

    mutating func take(_ event: Event, at now: Date) -> [Effect] {
        let before = (isOpen: isOpen, target: target, away: away, apps: access?.apps, beside: beside.map(\.id), tab: tab, mood: mood, list: showsClipboardList, shelf: showsShelf, record: showsRecording, button: recorder.button, talk: canTalk, music: showsMusic, player: player)
        // First what is due, so that nothing old comes back after it was hidden.
        var effects = expire(now)
        // Also when the clock alone brought the list back, so that this very press is not taken.
        if showsClipboardList, !before.list { buttonsSince = now }
        let wasOpen = isOpen
        switch event {
        case .on(let isOn): self.isOn = isOn
        case .covered(let isCovered): self.isCovered = isCovered
        case .asking(let isAsking): self.isAsking = isAsking
        case .microphone(let isOpen): isListening = isOpen
        case .recording(let isRecording): self.isRecording = isRecording
        case .recorder(let recorder): self.recorder = recorder
        // What takes its place is not taken by the same click.
        case .press(let button): if showsRecording, recorder.button == button, mayPress(now) { (effects, buttonsSince) = (effects + [.press(button)], now) }
        case .talk: if showsRecording, canTalk, mayPress(now) { effects.append(.talk) }
        case .player(let player): self.player = player
        // Only the app that the button was drawn for, and only while macOS has not said no.
        case .playing(let command, let app): if showsMusic, player == Player(app: app), mayPress(now) { effects.append(.playing(command, app)) }
        case .lesson(let lesson):
            if lesson != self.lesson { turned = nil }
            self.lesson = lesson
        case .began(let id, let text, let place):
            forget()
            let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
            (request, isRunning) = (Request(id: id, text: Self.cut(line, 400), place: place), true)
        case .tool(let id, let tool):
            guard isRunning, id == request?.id else { break }
            self.tool = tool
            if tool != nil { opened = nil }
        case .step(let id, let note, let isOver):
            if let index = beside.firstIndex(where: { $0.id == id }) {
                beside[index].step = note
                beside[index].stepEnds = isOver ? now + Self.stepHold : nil
                beside[index].app = note.app
                if isOver, note.isOutOfSight { beside[index].isAway = true }
                break
            }
            guard isRunning, id == request?.id else { break }
            (step, stepEnds) = (note, isOver ? now + Self.stepHold : nil)
            opened = isOver && note.kind == .open ? note.app : nil
        case .ended(let id, let ending, let speech):
            guard isRunning, id == request?.id else { break }
            (isRunning, tool, step, stepEnds, opened, self.ending) = (false, nil, nil, nil, nil, ending)
            if let speech { self.speech = Speech(id: speech, deadline: now + Self.speechWait) } else { startPeek(now) }
            if case .done(isSilent: true, let says) = ending, isOn { effects.append(.announce(says ?? "Done")) }
        case .speechBegan(let id, let seconds):
            guard speech?.id == id else { break }
            speech = Speech(id: id, hasBegun: true, deadline: now + seconds + Self.speechSlack)
        case .speechEnded(let id):
            guard let speech, speech.id == id else { break }
            // Cut short is not read aloud.
            wasSpoken = speech.hasBegun && now >= speech.deadline - Self.speechSlack - 0.5
            self.speech = nil
            startPeek(now)
        case .entered:
            guard !isInside else { break }
            (isInside, closesAt) = (true, nil)
            // They turned to it again, and what they did in between belonged to the task.
            if isOpen { effects += turn(now) } else if notch?.opensOnHover != false { opensAt = now + ([.rest, .lip].contains(shape) ? Self.restDwell : Self.openDwell) }
        case .left:
            (isInside, opensAt) = (false, nil)
            if isOpen, !isPinned, !isDragging { closesAt = now + Self.closeDelay }
            if let peek { self.peek?.ends = max(peek.ends, min(now + Self.peekAfterLeave, peek.limit)) }
        case .clicked:
            // A click on it takes "Time is up" away.
            if showsTimeUp { (isTimeUp, effects) = (false, effects + [.dismissTimeUp]) }
            // Shut, or open by hover: it stays open. The next click shuts it.
            isPinned.toggle()
            (isOpen, opensAt, closesAt) = (isPinned, nil, nil)
        case .tick: break
        case .notch(let notch): self.notch = notch
        case .crowded(let isCrowded): self.isCrowded = isCrowded
        case .tab(let tab):
            guard isOpen, tab != .files || notch?.hasShelf == true else { break }
            self.tab = tab
            // A click on it, so where the files are may be looked up.
            if tab == .files, showsShelf { effects.append(.lookAtShelf) }
        case .timeUp(let isTimeUp):
            if isTimeUp, !self.isTimeUp, notch != nil { effects.append(.announce("Time is up")) }
            self.isTimeUp = isTimeUp
        case .dayChanged: if showsDay { buttonsSince = now }
        case .day(let action):
            // "Show my next events" shows no title, and with the switch off it is drawn while skymac works.
            let isAboutEvents = switch action { case .join: true; case .showEvents: isOn; default: false }
            guard isAboutEvents ? showsEvents : showsDay, mayPress(now) else { break }
            effects.append(.day(action))
            // Other buttons take their place.
            if case .start = action { buttonsSince = now }
            if action == .cancel { buttonsSince = now }
        case .dismissed: (isOpen, isPinned, isDragging, opensAt, closesAt) = (false, false, false, nil, nil)
        case .dragging(true):
            guard takesFiles else { break }
            (isDragging, isOpen, opensAt, closesAt, tab) = (true, true, nil, nil, .files)
        case .dragging(false):
            guard isDragging else { break }
            isDragging = false
            if isOpen, !isPinned, !isInside { closesAt = now + Self.closeDelay }
        // Clear and "AirDrop…" appear or move.
        case .shelfGrew: if showsShelf { buttonsSince = now }
        case .showFile(let id): if showsShelf, mayPress(now) { effects.append(.showFile(id)) }
        // As with a copy: the rows move up.
        case .removeFile(let id): if showsShelf, mayPress(now) { (effects, buttonsSince) = (effects + [.removeFile(id)], now) }
        case .clearShelf: if showsShelf, mayPress(now) { effects.append(.clearShelf) }
        case .airDrop: if showsShelf, mayPress(now) { effects.append(.airDrop) }
        case .keepClips: if showsClipboardList, mayPress(now) { effects.append(.keepClips) }
        case .pickClip(let id): if showsClipboardList, mayPress(now) { effects.append(.pickClip(id)) }
        // The rows move up under the pointer, or another button takes this one's place: the guard starts again.
        case .removeClip(let id): if showsClipboardList, mayPress(now) { (effects, buttonsSince) = (effects + [.removeClip(id)], now) }
        case .skipClip(let on): if showsClipboardList, mayPress(now) { (effects, buttonsSince) = (effects + [.skipClip(on)], now) }
        case .clearClips: if showsClipboardList, mayPress(now) { effects.append(.clearClips) }
        case .stop(let target): if target == self.target, mayPress(now) { effects.append(.stop(target)) }
        case .away(let app): away = app
        case .bring: if canBring, mayPress(now) { effects.append(.bring) }
        case .access(let access): self.access = access
        case .endAccess: if access != nil, mayPress(now) { effects.append(.endAccess) }
        case .showFiles: if access?.showsFiles == true, mayPress(now) { effects.append(.showFiles) }
        case .beside(let id, let number, let app):
            beside = (beside.filter { $0.id != id } + [Beside(id: id, number: number, app: app)]).sorted { $0.number < $1.number }
        case .besideEnded(let id): beside.removeAll { $0.id == id }
        case .endTask(let id): if beside.contains(where: { $0.id == id }), mayPress(now) { effects.append(.endTask(id)) }
        case .finish:
            guard target == .lesson, mayPress(now) else { break }
            // It was open for a while, or never: what they did until now belonged to the task.
            if turned.map({ now >= $0 + Self.turnLasts }) ?? true { effects += turn(now) }
            effects.append(.finish)
        }
        if isOpen, !wasOpen { effects += turn(now) }
        if let access, now >= access.until { self.access = nil }
        (accessLine, accessBrief) = (access?.line(at: now), access?.brief(at: now))
        accessTick = access.map { $0.until - Double($0.minutes(at: now) - 1) * 60 }
        // After a card or a full-screen app it comes back as a pill.
        if shape == .none { (isInside, isOpen, isPinned, isDragging, opensAt, closesAt) = (false, false, false, false, nil, nil) }
        // It always opens on Power, and something new that runs goes back there.
        if !isOpen || mood != nil && before.mood == nil || tab == .files && notch?.hasShelf != true { tab = .power }
        if tab != before.tab || target != before.target || away != before.away || access?.apps != before.apps || beside.map(\.id) != before.beside || isOpen && !before.isOpen || showsClipboardList && !before.list || showsShelf && !before.shelf { buttonsSince = now }
        // Pause turns into Resume, or they come back once a request is over.
        if showsRecording, !before.record || recorder.button != before.button || canTalk && !before.talk { buttonsSince = now }
        // The row came, or its buttons are for another app.
        if showsMusic, !before.music || player != before.player { buttonsSince = now }
        countTick = if showsRecording, case .paused(let left) = recorder.state, left > 0 { now + 1 } else { nil }
        return effects
    }

    private func mayPress(_ now: Date) -> Bool { buttonsSince.map { now >= $0 + Self.buttonGuard } ?? true }

    /// Only while watching. A lesson that is already being worked on has its end.
    private mutating func turn(_ now: Date) -> [Effect] {
        guard mood == .watching else { return [] }
        turned = now
        return [.turnedHere]
    }

    private mutating func expire(_ now: Date) -> [Effect] {
        var effects: [Effect] = []
        if let stepEnds, now >= stepEnds { (step, self.stepEnds) = (nil, nil) }
        for index in beside.indices where beside[index].stepEnds.map({ now >= $0 }) == true { (beside[index].step, beside[index].stepEnds) = (nil, nil) }
        if let opensAt, now >= opensAt {
            (isOpen, self.opensAt) = (true, nil)
            effects += turn(now)
        }
        if let closesAt, now >= closesAt { (isOpen, self.closesAt) = (false, nil) }
        if let speech, now >= speech.deadline {
            self.speech = nil
            startPeek(speech.deadline)
        }
        if let peekEnds, now >= peekEnds { forget() }
        return effects
    }

    private mutating func startPeek(_ now: Date) {
        let seconds =
            switch ending {
            case .stopped: Self.peekStopped
            case .failed: Self.peekFailed
            case .done, nil: Self.peekDone
            }
        peek = Peek(ends: now + seconds, limit: now + Self.peekLimit)
    }

    /// Longer while the pointer is on it, but never for good.
    private var peekEnds: Date? { peek.map { isInside && isOpen ? $0.limit : $0.ends } }

    /// All that belongs to one request.
    private mutating func forget() {
        (request, isRunning, tool, step, stepEnds, opened) = (nil, false, nil, nil, nil, nil)
        (ending, speech, wasSpoken, peek) = (nil, nil, false, nil)
    }

    // MARK: What follows from them

    var mood: Mood? {
        if isAsking { return .needsYou }
        if isListening { return .listening }
        if isRunning {
            if step != nil { return .acting }
            if [.say, .listen].contains(tool) { return .speaking }
            return [.recall, .study, .skill, .hub].contains(tool) ? .remembering : .thinking
        }
        if speech == nil, ending != nil, endingMood != .done { return endingMood }
        if lesson != nil { return .watching }
        if let speech { return speech.hasBegun ? .speaking : .thinking }
        return endingMood ?? besideMood
    }

    private var besideMood: Mood? { beside.isEmpty ? nil : beside.contains { $0.step != nil } ? .acting : .thinking }
    /// Nothing else goes on than the tasks beside.
    var isOnlyBeside: Bool { !beside.isEmpty && !isAsking && !isListening && !isRunning && speech == nil && ending == nil && lesson == nil }
    /// For the pill, which has room for one line.
    var besideLine: String? {
        guard let first = beside.first else { return nil }
        return beside.count > 1 ? "\(beside.count) tasks out of sight" : "Task \(first.number) out of sight\(first.app.map { " in \(Self.cut($0, 20))" } ?? "")"
    }

    private var endingMood: Mood? {
        switch ending {
        case .done: .done
        case .stopped: .stopped
        case .failed: .failed
        case nil: nil
        }
    }

    var shape: Shape {
        guard !isCovered, !isAsking, notch != nil || isOn && !isIdle else { return .none }
        if isOpen { return .open }
        if isOn && !isIdle { return mood.map { [.done, .stopped, .failed].contains($0) } == true ? .peek : .pill }
        // It has to be read, also where there would be a lip.
        if showsTimeUp { return .rest }
        return isCrowded || notch?.isSmall == true ? .lip : .rest
    }

    /// At the top edge. While menus reach there and something is shown about skymac, it is the pill below them instead.
    var isAtTop: Bool { notch != nil && !(isCrowded && (isOn && !isIdle || showsTimeUp && !isOpen)) }

    /// "Time is up", once nothing of skymac's is in the way, shown or not: work, Stop and a card come first.
    var showsTimeUp: Bool { isTimeUp && notch != nil && !isAsking && !isCovered && isIdle }
    /// What the closed notch may say of the day: "Time is up" waits its turn.
    func closed(_ day: ClosedDay?) -> ClosedDay? { day?.isTimeUp == true && !showsTimeUp ? nil : day }
    var showsDay: Bool { shape == .open && tab == .day }
    /// The titles of events: never while anything runs, as with the clipboard.
    var showsEvents: Bool { showsDay && mood == nil && beside.isEmpty && lesson == nil }
    /// Whether the timer's sound may be heard: not into an open microphone, nor over skymac's own words.
    var allowsSound: Bool { !isListening && speech == nil && tool != .say && tool != .listen }

    /// What a view may say. With the switch off nothing about what skymac does, only the shape and the power.
    var shown: Island {
        guard !isOn else { return self }
        var quiet = Island()
        (quiet.isOn, quiet.notch, quiet.isCrowded, quiet.isCovered, quiet.isAsking) = (false, notch, isCrowded, isCovered, isAsking)
        (quiet.isRecording, quiet.isOpen, quiet.isPinned, quiet.tab) = (isRecording, isOpen, isPinned, tab)
        (quiet.recorder, quiet.hidesTalk) = (recorder, !canTalk)
        // What it waits for is not in here, so it is asked now.
        quiet.isTimeUp = isTimeUp && isIdle
        return quiet
    }

    /// The first tab has its recording line and buttons. While skymac works it keeps to one line.
    var showsRecording: Bool { isAtTop && shape == .open && tab == .power && shown.mood == nil && shown.beside.isEmpty }
    /// The music row: never while skymac works, shown or not.
    var showsMusic: Bool { player != nil && isAtTop && shape == .open && tab == .power && mood == nil && beside.isEmpty && lesson == nil }
    /// Not while skymac works, listens or watches: Stop has that place.
    var canTalk: Bool { !hidesTalk && mood == nil && beside.isEmpty && lesson == nil }

    /// Never while anything runs, shown or not.
    var showsClipboardList: Bool { shape == .open && tab == .clipboard && mood == nil && beside.isEmpty && lesson == nil }

    /// Whether files may be put down: the shelf is on, no card is up, and skymac does not work. A request that is over does not count.
    /// Not on the pill below the menus, which has no tabs. "Time is up" below them does take them: it opens at the top.
    var takesFiles: Bool { notch?.hasShelf == true && !(isCrowded && isOn && !isIdle) && !isAsking && !isCovered && !canStop && beside.isEmpty && lesson == nil }
    var showsShelf: Bool { shape == .open && tab == .files && takesFiles }
    /// A shape that can hold words, which the screen history paints over.
    var hasWords: Bool { ![.none, .lip, .rest].contains(shape) }

    /// Nothing to show: nothing happens, and nothing is open.
    var isIdle: Bool { mood == nil && access == nil }

    /// When to send the next tick. Nil when nothing is due. Below a full-screen app only the end of
    /// a request counts, so that nobody goes on looking for a change of Space after it.
    var wake: Date? {
        guard isOn || notch != nil, !isAsking else { return nil }
        if isIdle { return isCovered ? nil : [opensAt, closesAt, countTick].compactMap(\.self).min() }
        let ends = [speech?.deadline, peekEnds]
        return (isCovered ? ends : ends + [stepEnds, opensAt, closesAt, accessTick, countTick] + beside.map(\.stepEnds)).compactMap(\.self).min()
    }

    // MARK: Words

    var word: String {
        switch mood {
        case .listening: "Listening"
        case .thinking: "Thinking"
        case .remembering: "Remembering"
        case .acting: "Working"
        case .needsYou: "Needs your OK"
        case .watching: isWatchingInVain ? "Not recording" : "Watching"
        case .speaking: tool == .listen ? "Asking" : "Speaking"
        case .done: isSilent ? "Done" : "Finished"
        case .stopped: "Stopped"
        case .failed: "Didn’t work"
        case nil: access == nil ? "" : "Idle"
        }
    }

    private var isSilent: Bool { if case .done(isSilent: true, _) = ending { true } else { false } }
    /// What was done without Claude.
    var says: String? { if case .done(_, let says) = ending { says } else { nil } }

    /// Where the request went. Nil while nothing was sent.
    var place: String? { isAboutRequest ? request?.place : nil }

    /// The request, or what is being shown.
    var subject: String? {
        if mood == .watching { return lesson?.name.map { "“\(Self.cut($0))”" } }
        return isAboutRequest ? request?.text : nil
    }

    private var isAboutRequest: Bool { ![.listening, .watching, .needsYou].contains(mood) }

    var canStop: Bool { ![nil, .needsYou, .done, .stopped, .failed].contains(mood) }
    var canFinish: Bool { mood == .watching }
    var canBring: Bool { away != nil && mood != nil && mood != .needsYou }
    /// While a command runs.
    var commandLine: String? { isRunning && tool == .shell ? "Running a command" : nil }
    var awayLine: String? { away.map { "Working out of sight in \(Self.cut($0))" } }
    var target: Target? {
        let tasks: Target? = beside.isEmpty ? nil : .tasks
        // Stop also ends the tasks while the last request's end is still shown.
        guard canStop else { return tasks }
        return isListening ? .microphone : canFinish ? .lesson : request.map { .request($0.id) } ?? tasks
    }
    var isWatchingInVain: Bool { mood == .watching && !isRecording }

    var line: String? {
        // Each task has its own.
        if isOnlyBeside { return nil }
        return switch mood {
        case .listening: tool == .listen ? "For Claude’s question. The microphone is open." : "The microphone is open."
        case .thinking where !isRunning: "Getting ready to speak."
        case .thinking, .remembering: toolLine
        case .acting: step.map(Self.line)
        case .watching: isWatchingInVain ? "Nothing is recorded right now. Start it in skymac’s menu." : "Show me, then choose Finish."
        case .speaking: isRunning ? toolLine : "Reading the answer aloud."
        case .done: says ?? (wasSpoken ? "The answer was read aloud." : nil)
        // A program outside skymac can end its own request.
        case .stopped: request?.place == Agent.outsidePlace ? "It was stopped." : "You stopped it."
        case .failed: failure
        case .needsYou, nil: nil
        }
    }

    private var toolLine: String {
        switch tool {
        case .look(let app): app.map { "Looking at \(Self.cut($0))." } ?? "Looking at the app in front."
        case .act: opened.map { "Waiting for \(Self.cut($0))." } ?? "Checking the screen."
        case .recall: "Looking in your screen history."
        case .study: "Going over what you showed."
        case .skill: "Reading a skill you taught."
        case .web: "Searching the web."
        case .hub: "Looking in the Agent Hub."
        case .say: "Telling you how it goes."
        case .listen: "Asking you something. Your answer goes to Claude."
        case .shell: "Running a command."
        case .other, nil: "Working out what to do."
        }
    }

    fileprivate static func line(_ step: StepNote) -> String {
        let (app, name) = (cut(step.app), step.name.map { "“\(cut($0))”" })
        return switch step.kind {
        case .press, .click: "Pressing \(name ?? "something") in \(app)."
        case .type: name.map { "Typing into \($0) in \(app)." } ?? "Typing in \(app)."
        case .keys: "Pressing keys in \(app)."
        case .scroll: "Scrolling in \(app)."
        case .open: "Opening \(app)."
        }
    }

    private var failure: String? {
        guard case .failed(let failure) = ending else { return nil }
        return switch failure {
        case .missing: "Claude Code isn’t installed."
        case .start: "Claude Code didn’t start."
        case .noAnswer: "Claude Code gave no answer."
        case .other: "The request ended early."
        case .said(let what): what
        }
    }

    private static func cut(_ text: String, _ limit: Int = 40) -> String { text.count > limit ? text.prefix(limit) + "…" : text }
}

extension Island.Tool {
    /// A tool as Claude calls it, or as skymac's own server does. What is searched for is not kept.
    init(_ name: String, _ arguments: [String: Any]) {
        self =
            switch name.replacing("mcp__skymac__", with: "") {
            case "look": .look((arguments["app"] as? String).flatMap { $0.isEmpty ? nil : $0 })
            case "act": .act
            case "recall": .recall
            case "learn" where arguments["finish"] as? Bool == true || arguments["from"] != nil: .study
            case "skill" where arguments["save"] == nil && arguments["forget"] == nil: .skill
            case "say": .say
            case "shell": .shell
            case "listen": .listen
            case "WebSearch": .web
            case "mcp__claude_ai_AgentPages__hub_read": .hub
            default: .other
            }
    }
}

extension Island.Failure {
    init(_ error: any Error) {
        self =
            switch error as? ClaudeCode.Problem {
            case .missing: .missing
            case .start: .start
            case .noAnswer: .noAnswer
            case nil: .other
            }
    }
}
