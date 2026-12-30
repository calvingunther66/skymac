import AppKit

/// What macOS says about the calendar.
enum CalendarAccess { case unasked, denied, granted }

/// An event as a calendar gives it.
struct DayEvent: Equatable, Sendable {
    var id, calendar: String
    var title: String
    var start, end: Date
    var isAllDay = false, isDeclined = false, isCancelled = false
    /// Where a link to a call may be: its url, location and notes.
    var texts: [String] = []
}

struct DayCalendar: Equatable, Identifiable, Sendable { let id, title: String }

/// Reads the calendar, and never writes. A test has a pretend one: only the real one can raise macOS's prompt.
@MainActor
protocol EventSource: AnyObject {
    /// Asking this raises nothing and opens nothing.
    var access: CalendarAccess { get }
    /// Raises macOS's prompt. Only their click leads here.
    func ask(_ done: @escaping @MainActor @Sendable () -> Void)
    func calendars() -> [DayCalendar]
    func events(from: Date, to: Date) -> [DayEvent]
    /// Something in the calendar changed.
    var onChange: () -> Void { get set }
}

/// One soft sound. No test plays it.
@MainActor
protocol Chime: AnyObject { func play() }

/// What the closed notch says of the timer or the next event, in place of the battery's percentage.
struct ClosedDay: Equatable {
    var text, spoken: String
    /// Marked as a timer, since a next event's time looks alike.
    var isRunning = false
    var isPaused = false
    var isTimeUp = false
    static let timeUp = ClosedDay(text: "Time is up", spoken: "Time is up", isTimeUp: true)
}

/// What the Day tab shows.
struct DayLook: Equatable {
    enum Timer: Equatable {
        /// With the minutes that − and + change.
        case idle(Int)
        case running(String, spoken: String)
        case paused(String, spoken: String)
        case over
    }

    struct Row: Equatable, Identifiable {
        let id, time, title: String
        /// "in 12 min", "now" or "tomorrow".
        var note: String?
        /// Of the link that Join opens.
        var host: String?
    }

    /// While skymac works, the titles are not in the view tree.
    enum Events: Equatable { case off, denied, hidden, list([Row]) }

    var timer = Timer.idle(10)
    var events = Events.off
}

/// The timer and the next events. Titles are held here, in memory, and go nowhere else than to the notch's view.
/// It wakes only for the next change, and not at all with no timer, no events and the tab shut.
@MainActor
final class DayWatch {
    static let endsKey = "timerEnds", soundKey = "timerSounds", eventsKey = "showsNextEvents", closedKey = "showsNextEventClosed", offKey = "calendarsOff"
    /// The most events shown, and how long before one the closed notch says its time.
    static let most = 3, soon = 600.0
    /// An end that is noticed later than this makes no sound: it was slept through.
    static let late = 60.0
    /// macOS has answered. The Notch page looks again.
    static let answered = Notification.Name("skymac.dayAnswered")

    /// What is kept of an event.
    private struct Kept { let id, title: String; let start, end: Date; let link: URL? }

    private(set) var timer: NotchTimer
    private(set) var minutes = 10
    private var events: [Kept] = []
    private var seenSince: Date?
    private var alarm: Foundation.Timer?
    private var observers: [(NotificationCenter, any NSObjectProtocol)] = []
    var onChange: () -> Void = {}
    /// macOS's question is up.
    private(set) var isAsking = false
    /// The screen is locked or asleep: nothing is seen.
    private let isAway: () -> Bool
    /// The Day tab is open: only then is it drawn anew each second.
    var isWatched = false {
        didSet {
            guard isWatched != oldValue else { return }
            // They may have allowed it in System Settings since the calendar was last read.
            if isWatched { read() }
            arm()
        }
    }

    /// The closed notch shows the time left, so it is drawn anew each second too. Not as a lip, nor in full screen.
    var isCounted = false { didSet { if isCounted != oldValue { arm() } } }

    private let source: any EventSource
    private let chime: any Chime
    private let open: (URL) -> Void
    /// Not while the microphone listens, skymac speaks or the screen is locked.
    private let canSound: () -> Bool
    private let defaults: UserDefaults
    private let now: () -> Date
    private let workspace, center: NotificationCenter

    init(
        source: any EventSource, chime: any Chime, open: @escaping (URL) -> Void, canSound: @escaping () -> Bool,
        isAway: @escaping () -> Bool, defaults: UserDefaults = .standard, now: @escaping () -> Date = { .now }, workspace: NotificationCenter, center: NotificationCenter = .default
    ) {
        (self.source, self.chime, self.open, self.canSound, self.isAway, self.defaults, self.now) = (source, chime, open, canSound, isAway, defaults, now)
        (self.workspace, self.center) = (workspace, center)
        timer = NotchTimer(stored: defaults.object(forKey: Self.endsKey), now: now())
        source.onChange = { [weak self] in self?.reload() }
        read()
        arm()
    }

    isolated deinit {
        alarm?.invalidate()
        for (center, observer) in observers { center.removeObserver(observer) }
    }

    // MARK: The timer

    var isOver: Bool { if case .over = timer { true } else { false } }

    private func set(_ new: NotchTimer) {
        (timer, seenSince) = (new, nil)
        if let stored = new.stored { defaults.set(stored, forKey: Self.endsKey) } else { defaults.removeObject(forKey: Self.endsKey) }
    }

    /// What their buttons do.
    func perform(_ action: Island.DayAction) {
        let now = now()
        switch action {
        case .start(let minutes): set(.running(now + Double(min(max(minutes, NotchTimer.range.lowerBound), NotchTimer.range.upperBound)) * 60))
        case .change(let by): minutes = min(max(minutes + by, NotchTimer.range.lowerBound), NotchTimer.range.upperBound)
        case .pause: if case .running(let end) = timer, end > now { set(.paused(end.timeIntervalSince(now))) }
        case .resume: if case .paused(let left) = timer { set(.running(now + left)) }
        case .addFive:
            switch timer {
            case .running(let end): set(.running(now + min(end.timeIntervalSince(now) + 300, NotchTimer.longest)))
            case .paused(let left): set(.paused(min(left + 300, NotchTimer.longest)))
            case .none, .over: break
            }
        case .cancel: set(.none)
        case .showEvents: return showEvents(true)
        case .join(let id): if let link = events.first(where: { $0.id == id })?.link { open(link) }
        }
        changed()
    }

    /// They clicked "Time is up" away.
    func dismiss() {
        guard isOver else { return }
        set(.none)
        changed()
    }

    /// "Time is up" is on the screen. Its ten minutes count from here, so that one that ended during sleep or behind a card is still said.
    func seen() {
        guard isOver, seenSince == nil, !isAway() else { return }
        seenSince = now()
        arm()
    }

    // MARK: The events

    var isWanted: Bool { defaults.bool(forKey: Self.eventsKey) }
    /// On, and macOS allows it. Only then is the calendar opened.
    private var isLive: Bool { isWanted && source.access == .granted }
    var access: CalendarAccess { source.access }
    private var off: Set<String> { Set((defaults.string(forKey: Self.offKey) ?? "").split(separator: "\n").map(String.init)) }

    /// Their click, on the Day tab or on the Notch page: nothing else asks macOS.
    func showEvents(_ on: Bool, done: @escaping @MainActor @Sendable () -> Void = {}) {
        defaults.set(on, forKey: Self.eventsKey)
        guard on, source.access == .unasked else {
            reload()
            return done()
        }
        guard !isAsking else { return done() }
        isAsking = true
        source.ask { [weak self] in
            if let self {
                isAsking = false
                reload()
                center.post(name: Self.answered, object: nil)
            }
            done()
        }
        changed()
    }

    /// For the Notch page's list. Empty unless the events are on and allowed.
    func calendars() -> [DayCalendar] { isLive ? source.calendars() : [] }

    /// Read again: the calendar, the day or the time zone changed, or a switch.
    func reload() {
        read()
        changed()
    }

    private func read() {
        guard isLive else { return events = [] }
        let start = Calendar.autoupdatingCurrent.startOfDay(for: now())
        let end = Calendar.autoupdatingCurrent.date(byAdding: .day, value: 2, to: start) ?? start + 2 * 86_400
        let off = off
        events = source.events(from: start, to: end)
            .filter { !$0.isAllDay && !$0.isDeclined && !$0.isCancelled && !off.contains($0.calendar) && $0.start < end }
            .sorted { ($0.start, $0.end) < ($1.start, $1.end) }
            .map { Kept(id: $0.id, title: $0.title, start: $0.start, end: $0.end, link: MeetingLink.find(in: $0.texts)) }
    }

    private var next: [Kept] {
        let now = now()
        return Array(events.filter { $0.end > now }.prefix(Self.most))
    }

    // MARK: What is shown

    /// Nil when there is nothing to say: then the battery has its place.
    var closed: ClosedDay? {
        if isOver { return .timeUp }
        let now = now()
        if let left = timer.left(at: now) {
            let isPaused = if case .paused = timer { true } else { false }
            return ClosedDay(text: NotchTimer.clock(left), spoken: NotchTimer.spoken(left) + (isPaused ? ", paused" : ""), isRunning: !isPaused, isPaused: isPaused)
        }
        guard defaults.bool(forKey: Self.closedKey), isWanted, let event = events.first(where: { $0.start > now && $0.start <= now + Self.soon }) else { return nil }
        // The time, never the title.
        let time = Self.time(event.start)
        return ClosedDay(text: time, spoken: "Next event at \(time)")
    }

    func look(isHidden: Bool) -> DayLook {
        let now = now()
        let face: DayLook.Timer =
            switch timer {
            case .none: .idle(minutes)
            case .over: .over
            case .running: .running(NotchTimer.clock(timer.left(at: now) ?? 0), spoken: NotchTimer.spoken(timer.left(at: now) ?? 0))
            case .paused(let left): .paused(NotchTimer.clock(left), spoken: NotchTimer.spoken(left) + ", paused")
            }
        guard isWanted, source.access != .unasked else { return DayLook(timer: face, events: .off) }
        guard source.access == .granted else { return DayLook(timer: face, events: .denied) }
        guard !isHidden else { return DayLook(timer: face, events: .hidden) }
        let rows = next.enumerated().map { index, event in
            let isLater = !Calendar.autoupdatingCurrent.isDate(event.start, inSameDayAs: now) && event.start > now
            return DayLook.Row(
                id: event.id, time: Self.time(event.start), title: event.title.split(whereSeparator: \.isNewline).joined(separator: " "),
                note: isLater ? "tomorrow" : index == 0 ? Self.until(event.start, from: now) : nil, host: event.link?.host()?.lowercased())
        }
        return DayLook(timer: face, events: .list(rows))
    }

    static func time(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }

    static func until(_ start: Date, from now: Date) -> String {
        let seconds = start.timeIntervalSince(now)
        if seconds <= 0 { return "now" }
        return seconds <= 90 * 60 ? "in \(Int((seconds / 60).rounded(.up))) min" : "in \(Int((seconds / 3600).rounded())) h"
    }

    // MARK: Waking

    /// The next moment something that is shown changes. Nil when nothing will.
    var due: Date? {
        let now = now()
        var due: [Date] = []
        switch timer {
        // Where the time left shows, each second. Elsewhere once a minute.
        case .running(let end):
            let step = isWatched || isCounted ? 1.0 : 60
            due.append(end - max((end.timeIntervalSince(now) / step).rounded(.up) - 1, 0) * step)
        case .over: if let seenSince { due.append(seenSince + NotchTimer.stays) }
        case .none, .paused: break
        }
        if isWatched, !next.isEmpty { due.append(Date(timeIntervalSinceReferenceDate: (now.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60 + 60)) }
        if defaults.bool(forKey: Self.closedKey), isWanted { due += events.flatMap { [$0.start - Self.soon, $0.start] }.filter { $0 > now } }
        return due.min()
    }

    var isArmed: Bool { alarm != nil }
    var isObserving: Bool { !observers.isEmpty }

    /// What is due happens now.
    func tick() {
        let now = now()
        if case .running(let end) = timer, now >= end {
            set(.over(end))
            if now.timeIntervalSince(end) < Self.late, defaults.object(forKey: Self.soundKey) as? Bool ?? true, canSound() { chime.play() }
        }
        if isOver, let seenSince, now >= seenSince + NotchTimer.stays { set(.none) }
        changed()
    }

    private func changed() {
        arm()
        onChange()
    }

    /// One timer, to the next change.
    private func arm() {
        observe()
        alarm?.invalidate()
        alarm = nil
        guard let due else { return }
        let wait = max(due.timeIntervalSince(now()), 0.05)
        let alarm = Foundation.Timer(timeInterval: wait, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        alarm.tolerance = isWatched || isCounted ? 0.1 : min(wait / 10, 2)
        RunLoop.main.add(alarm, forMode: .common)
        self.alarm = alarm
    }

    /// A timer of macOS stands still during sleep and does not follow the clock, so wake and a new time are looked at.
    private func observe() {
        let isNeeded = timer != .none || isLive
        guard isNeeded == observers.isEmpty else { return }
        guard isNeeded else {
            for (center, observer) in observers { center.removeObserver(observer) }
            return observers = []
        }
        let names: [(NotificationCenter, Notification.Name, Bool)] = [
            (workspace, NSWorkspace.didWakeNotification, false), (center, .NSSystemClockDidChange, false),
            (center, .NSCalendarDayChanged, true), (center, .NSSystemTimeZoneDidChange, true),
        ]
        observers = names.map { center, name, reads in
            (center, center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                let act: @MainActor @Sendable () -> Void = {
                    if reads { self?.read() }
                    self?.tick()
                }
                // The day's change comes on a thread of its own.
                if Thread.isMainThread { MainActor.assumeIsolated(act) } else { Task { @MainActor in act() } }
            })
        }
    }

    // MARK: Settings

    /// Reset All took the settings: the timer ends with them.
    func wasReset() {
        set(.none)
        minutes = 10
        reload()
    }
}
