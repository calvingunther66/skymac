import AppKit
import SkymacCore

/// Several tasks at once. One is in the foreground, as ever. Beside it others work only out of sight, each in an app that no
/// other has, on a display of its own or without ever showing it. Acting stays one step at a time.
extension Hands {
    /// Settings, "Tasks at once": 1 to 4, or nothing for the number that fits this Mac.
    public static let tasksKey = "tasksAtOnce"
    public nonisolated static let mostTasks = 4

    public nonisolated static func automaticTasks(memory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Int {
        switch memory >> 30 {
        case ..<16: 1
        case ..<24: 2
        case ..<32: 3
        default: 4
        }
    }

    public nonisolated static func tasks(chosen: Int, memory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Int {
        chosen < 1 ? automaticTasks(memory: memory) : min(chosen, mostTasks)
    }

    /// A task beside the foreground one, for who shows them.
    public struct Beside: Equatable, Sendable {
        public let id: String
        public let number: Int
        /// The process it works in out of sight, once it does.
        public let pid: pid_t?
        public let bundleID: String?
        public let isOutside: Bool
        /// The name of its app, from the disk.
        public let app: String?
    }

    public struct NoTask: Error, Equatable {
        public let why: String
        public init(why: String) { self.why = why }
    }

    public var tasksBeside: [Beside] {
        beside.values.sorted { $0.number < $1.number }.map { Beside(id: $0.id, number: $0.number, pid: $0.pid, bundleID: $0.bundleID, isOutside: $0.isOutside, app: $0.appName) }
    }

    public func isBeside(_ request: String?) -> Bool { request.map { beside[$0] != nil } ?? false }

    /// The task with that id, if it is up.
    func task(_ request: String?) -> Work? { request == nil ? nil : work?.id == request ? work : request.flatMap { beside[$0] } }

    /// The question that is with the person is from a task beside.
    public var isAskingBeside: Bool { isBeside(cardUp) }

    /// Whose question is on the screen. Questions are shown in the order asked.
    private var cardUp: String? { askingFor.first.flatMap { isQueued($0) ? nil : $0 } }

    /// Whether that request came from outside. One that is over counts as from outside, which may do less.
    public func isOutside(_ request: String?) -> Bool { task(request)?.isOutside ?? (request == nil ? isOutside : true) }

    // What is the foreground's is for its id and for none. A task that has ended gets none of it, only one that holds nothing.
    private func isForeground(_ request: String?) -> Bool { request == nil || request == self.request }
    func reader(for request: String?) -> ScreenReader { isForeground(request) ? reader : task(request)?.reader ?? ScreenReader() }
    func display(for request: String?) -> HiddenDisplay { isForeground(request) ? hidden : task(request)?.display ?? makeDisplay() }

    /// The app that request works in out of sight.
    public func hiddenApp(for request: String?) -> NSRunningApplication? {
        display(for: request).pid.flatMap { NSRunningApplication(processIdentifier: $0) }
    }

    // MARK: Begin and end

    /// A task beside the others. `parent`: the foreground request that starts it, which hands on its origin and no more than
    /// its rights. Nil for one that a connection from outside asked for. A task beside the others starts none.
    public func beginBeside(app name: String? = nil, parent: String?) -> Result<String, NoTask> {
        func no(_ why: String) -> Result<String, NoTask> { .failure(NoTask(why: why)) }
        if let parent {
            guard parent == request, (try? check(parent)) != nil else { return no("only the request in the foreground starts tasks") }
        }
        guard !isStopped else { return no("the person pressed Stop") }
        guard hidden.isAllowed() else { return no("working out of sight is switched off. Only the person can turn it on, in skymac's Settings under Safety") }
        var (bundleID, appName): (String?, String?)
        if let name {
            guard let url = appURL(name.trimmingCharacters(in: .whitespacesAndNewlines)), let id = Bundle(url: url)?.bundleIdentifier
            else { return no("that is not an app on this Mac that can be worked in out of sight") }
            let title = url.deletingPathExtension().lastPathComponent
            do { _ = try hidden.way(name: title, app: url, bundleID: id) } catch { return no(error.why) }
            guard !isTaken(id) else { return no("that app is taken by another task") }
            (bundleID, appName) = (id, title)
        }
        guard placesUsed(except: nil) < tasksAllowed else { return no("there is no free place for another task. \(tasksAllowed) at once, out of sight") }
        let up = beside.count + (work == nil ? 0 : 1)
        let (pressure, level) = memory()
        guard pressure == 1, level >= 25 + 10 * up else { return no("this Mac is short of memory") }
        let id = UUID().uuidString
        let parent = parent == nil ? nil : work
        let task = Work(id: id, isOutside: parent?.isOutside ?? true, knowsHistory: parent?.knowsHistory ?? false)
        task.number = (2...).first { number in !beside.values.contains { $0.number == number } }!
        (task.bundleID, task.appName) = (bundleID, appName)
        task.reader = ScreenReader()
        let display = makeDisplay()
        display.isAllowed = { [weak self] in self?.hidden.isAllowed() ?? false }
        display.tally = hidden
        display.noteURL = hidden.noteURL
        display.fixture = hidden.fixture
        display.defaults = hidden.defaults
        // Its display ending for any reason is the end of the task, and of no other.
        display.onChange = { [weak self] work, why in if work == nil { self?.endTask(id, why: why ?? "it ended") } }
        task.display = display
        // An Escape from before does not count as the first of two.
        if request == nil, beside.isEmpty { tap.resetKillSwitch() }
        beside[id] = task
        listen()
        return .success(id)
    }

    /// That task is done, was ended or cannot go on. The others do.
    public func endTask(_ id: String, why: String = "it was ended") {
        guard let task = beside.removeValue(forKey: id) else { return }
        let asked = cardUp == id
        if let pid = task.pid ?? task.display?.pid { gone[pid] = "it was worked in by another task" }
        task.display?.end()
        letPagesGo(task)
        // Its card counts for nothing any more.
        if asked { onWithdraw() }
        onTaskEnd(id, why)
    }

    /// Stop, a lock and sleep end them all.
    public func endTasks(why: String, where ends: (_ isOutside: Bool) -> Bool = { _ in true }) {
        for task in beside.values.filter({ ends($0.isOutside) }).sorted(by: { $0.number > $1.number }) { endTask(task.id, why: why) }
    }

    /// The person's "Bring it here" for one task: they see its app, and the task ends.
    public func bringHere(task id: String) { beside[id]?.display?.bringHere() }

    /// Nobody sits here any more. With one task that is as ever. With more, all of them end.
    func lockedOut() {
        if !beside.isEmpty { stop() }
    }

    // MARK: Places and apps

    var tasksAllowed: Int { min(max(tasksAtOnce(), 1), Self.mostTasks) }

    private var displays: [HiddenDisplay] { [hidden] + beside.values.compactMap(\.display) }

    /// Displays that were left to their helper, for a sheet. Each takes a place until it is gone.
    private var leftDisplays: [UInt32] {
        let held = Set(displays.compactMap(\.serial))
        going = going.filter { hidden.system.isThere($0) }
        return (1...UInt32(Self.mostTasks)).filter { !held.contains($0) && !going.contains($0) && hidden.system.isThere($0) }
    }

    /// Places for work out of sight that are spoken for, not counting what is `except`'s own.
    func placesUsed(except: HiddenDisplay?) -> Int {
        beside.values.count { $0.display !== except } + (hidden !== except && hidden.isUp ? 1 : 0) + leftDisplays.count
    }

    /// Whether that app is worked in without ever being shown, so it has no display.
    func isNeverShown(_ pid: pid_t) -> Bool { displays.contains { $0.pid == pid && $0.isNeverShown } }

    /// Before a display starts: which other tasks' apps it leaves alone, which serial it may have, and how much memory there has to be.
    func prepare(_ display: HiddenDisplay, for request: String?) {
        display.seat = { [weak self, weak display] in
            guard let self, let display, placesUsed(except: display) < tasksAllowed else { return nil }
            let held = Set(displays.filter { $0 !== display }.compactMap(\.serial))
            return (1...UInt32(Self.mostTasks)).first { !held.contains($0) && !display.system.isThere($0) }
        }
        display.hasPlace = { [weak self, weak display] in
            guard let self, let display else { return false }
            return placesUsed(except: display) < tasksAllowed
        }
        display.note = { [weak self] app, what in self?.log.write(app: app, step: "work out of sight", verdict: "ended", detail: what) }
        display.needs = { [weak self] in
            guard let self else { return 25 }
            let up = beside.count + (work == nil ? 0 : 1)
            return 25 + 10 * max(up - 1, 0)
        }
        display.spared = { [weak self, weak display] in
            guard let self else { return [] }
            var pids = Set(gone.keys)
            for other in displays where other !== display { pids.formUnion(other.ended.keys); if let pid = other.pid { pids.insert(pid) } }
            return pids
        }
        display.yields = { [weak self, weak display] in
            guard let self, let display else { return true }
            return yields(display)
        }
        display.onScreens = { [weak self] in self?.screensChanged = .now }
        display.onReleased = { [weak self] serial, isLeft in
            if isLeft { self?.going.remove(serial) } else { self?.going.insert(serial) }
        }
        startCount += 1
        display.order = startCount
    }

    /// Short of memory: the newest one goes first, and the next only if it is still short a few seconds later.
    private func yields(_ display: HiddenDisplay) -> Bool {
        guard displays.filter(\.isUp).max(by: { $0.order < $1.order }) === display else { return false }
        if let shed, shed.duration(to: .now) < shedAgain { return false }
        shed = .now
        return true
    }

    /// Whether a task has that app, or means to.
    func isTaken(_ bundleID: String, except request: String? = nil) -> Bool {
        if work?.id != request || request == nil, hidden.isWorking(in: bundleID) || work?.bundleID == bundleID { return true }
        return beside.values.contains { $0.id != request && $0.bundleID == bundleID }
    }

    /// Why that request may not look at or act in that app: another task has it, or a task beside the others is elsewhere than in its own.
    func taken(_ app: NSRunningApplication, for request: String?) -> String? {
        let pid = app.processIdentifier
        if let own = request.flatMap({ beside[$0] }) {
            return own.display?.pid == pid ? nil : "this task works only in its own app out of sight. What needs another app waits for the person's own request"
        }
        let theirs = beside.values.contains { $0.display?.pid == pid || $0.display?.ended[pid] != nil || $0.bundleID != nil && $0.bundleID == app.bundleIdentifier }
        return theirs || gone[pid] != nil ? "that app is taken by another task" : nil
    }

    /// Whether this app is out of sight for some task, or was until just now.
    func isHiddenApp(_ app: NSRunningApplication) -> Bool {
        let pid = app.processIdentifier
        return gone[pid] != nil || displays.contains { $0.pid == pid || $0.ended[pid] != nil }
    }

    // MARK: One step at a time

    /// Before a step: its turn, and while a display came or went a moment ago, until that is calm.
    func takeTurn(for request: String?) async {
        await turns.take(first: request == self.request)
        while !beside.isEmpty, let changed = screensChanged, changed.duration(to: .now) < .milliseconds(300) {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }
}

/// Acting is one at a time for all tasks, so that keys and presses never mix. The foreground one goes first.
@MainActor
final class Turns {
    private var isTaken = false
    private var waiting: [(isFirst: Bool, go: CheckedContinuation<Void, Never>)] = []

    func take(first: Bool) async {
        guard isTaken else { return isTaken = true }
        await withCheckedContinuation { waiting.append((first, $0)) }
    }

    func give() {
        guard !waiting.isEmpty else { return isTaken = false }
        waiting.remove(at: waiting.firstIndex(where: \.isFirst) ?? 0).go.resume()
    }
}
