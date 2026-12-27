import AppKit
import SkymacCore
import Testing

@testable import SkymacControl

/// A pretended Mac with several hidden displays. No display is made and no app is started.
@MainActor
final class PretendDesk {
    static let main = CGRect(x: 0, y: 0, width: 1440, height: 900)

    var mainDisplay: CGDirectDisplayID = 1
    var mainBounds = main
    var pressure = 1
    var freeLevel = 90
    /// The hidden displays that are there, by serial. They stand side by side, and move up when one goes.
    var online: [UInt32] = []
    /// What the helper says instead of making one.
    var refuses: Set<UInt32> = []
    /// A stopped display is still there until `take`, as macOS has it for a moment.
    var isLate = false
    /// No window moves.
    var isStuck = false
    /// Every act on the Mac, with the display that asked for it.
    var done: [String] = []
    var apps: [String: PretendApp] = [:]
    var strays: [(pid: pid_t, window: PretendWindow)] = []

    func bounds(of serial: UInt32) -> CGRect {
        CGRect(x: 1440 + 1280 * CGFloat(online.sorted().firstIndex(of: serial) ?? 0), y: 900, width: 1280, height: 800)
    }

    /// As macOS does: the windows move with their display.
    func take(_ serial: UInt32) {
        let before = online.map { ($0, bounds(of: $0)) }
        online.removeAll { $0 == serial }
        for (other, old) in before where online.contains(other) {
            let now = bounds(of: other)
            for window in apps.values.flatMap(\.windows) where old.contains(window.frame.origin) { window.frame.origin.x += now.minX - old.minX }
        }
    }
}

final class PretendWindow {
    var frame = CGRect(x: 200, y: 100, width: 300, height: 400)
}

final class PretendApp {
    let pid: pid_t
    let windows = [PretendWindow()]
    var isHidden = true
    var started = 0.0
    init(_ pid: pid_t) { self.pid = pid }
}

/// What acts for one of the displays.
@MainActor
final class PretendDisplay: HiddenSystem {
    let desk: PretendDesk
    var serial: UInt32 = 1
    var isDisplayHeld = false
    var then: (@MainActor (HiddenEvent) -> Void)?

    init(_ desk: PretendDesk) { self.desk = desk }

    private func app(_ pid: pid_t) -> PretendApp? { desk.apps.values.first { $0.pid == pid } }
    private func did(_ what: String) { desk.done.append("\(serial) \(what)") }

    var pressure: Int { desk.pressure }
    var freeLevel: Int { desk.freeLevel }
    var mainDisplay: CGDirectDisplayID { desk.mainDisplay }
    func screens() -> [HiddenScreen] {
        [HiddenScreen(id: 1, bounds: desk.mainBounds)] + desk.online.map { HiddenScreen(id: 100 + $0, bounds: desk.bounds(of: $0), isOurs: true) }
    }
    func isThere(_ serial: UInt32) -> Bool { desk.online.contains(serial) }
    func isHiddenDisplayThere() -> Bool { isThere(serial) }
    func startDisplay() async throws -> CGDirectDisplayID {
        did("display")
        await Task.yield()
        if desk.refuses.contains(serial) { throw HiddenRefusal(why: "macOS did not make the display") }
        desk.online.append(serial)
        isDisplayHeld = true
        return 100 + serial
    }
    func entrust(_: pid_t) {}
    func stopDisplay() {
        guard isDisplayHeld else { return }
        did("display gone")
        isDisplayHeld = false
        if !desk.isLate { desk.take(serial) }
    }
    func leaveDisplay() { isDisplayHeld = false }
    func isRunning(_ bundleID: String) -> Bool { desk.apps[bundleID] != nil }
    func startTime(_ pid: pid_t) -> Double? { app(pid)?.started }
    func isHidden(_ pid: pid_t) -> Bool { app(pid)?.isHidden ?? false }
    var frontmost: pid_t?
    var personTurned = false
    func windows(_ pid: pid_t) -> [HiddenWindow] { app(pid)?.windows.map { HiddenWindow(handle: $0, frame: $0.frame) } ?? [] }
    func holdsWork(_: pid_t) -> Bool { false }
    func shown(_ pid: pid_t) -> [CGRect] { app(pid).map { $0.isHidden ? [] : $0.windows.map(\.frame) } ?? [] }
    func listed(_ pid: pid_t) -> [CGRect] { app(pid)?.windows.map(\.frame) ?? [] }
    func strays(on area: CGRect, except pid: pid_t) -> [HiddenWindow] {
        desk.strays.filter { $0.pid != pid && area.contains($0.window.frame.origin) }.map {
            var window = HiddenWindow(handle: $0.window, frame: $0.window.frame)
            window.pid = $0.pid
            return window
        }
    }
    var pointer = CGPoint(x: 10, y: 10)
    func watch(_ then: @escaping @MainActor (HiddenEvent) -> Void) { self.then = then }
    func watchWindows(of _: pid_t) {}
    func unwatch() { then = nil }
    func wait(_: Double) async { await Task.yield() }
    func pause(_: Double) {}
    func open(_ url: URL) async throws -> pid_t {
        let id = Bundle(url: url)?.bundleIdentifier ?? url.lastPathComponent
        if desk.apps[id] == nil { desk.apps[id] = PretendApp(pid_t(5000 + desk.apps.count)) }
        did("open \(url.deletingPathExtension().lastPathComponent)")
        desk.apps[id]!.started = Date.now.timeIntervalSince1970
        return desk.apps[id]!.pid
    }
    func setHidden(_ pid: pid_t, _ isHidden: Bool) {
        app(pid)?.isHidden = isHidden
        did(isHidden ? "hide" : "unhide")
    }
    func giveMain(_: pid_t) {}
    func move(_ window: HiddenWindow, to point: CGPoint) {
        if !desk.isStuck { (window.handle as! PretendWindow).frame.origin = point }
        did(desk.mainBounds.contains(point) ? "move home" : "move away")
    }
    func bringForward(_: pid_t) { did("forward") }
    func warp(to point: CGPoint) { pointer = point }
}

/// Several tasks at once, against a pretended Mac. Nothing here acts: the only steps are to wait and to open out of sight.
@MainActor
@Suite final class ParallelTests {
    private let desk = PretendDesk()
    private var hands: Hands!
    private var questions: [Question] = []
    private var ended: [String] = []
    private var withdrawn = 0
    /// What a card does while it is up.
    private var onQuestion: (Question) async -> Bool = { _ in false }
    private let note = FileManager.default.temporaryDirectory.appending(path: "parallel-\(UUID().uuidString).json")
    private let over = StepResult.failed(HandsError.over.localizedDescription)
    private let stopped = StepResult.failed(HandsError.stopped.localizedDescription)

    init() {
        hands = Hands(log: ActionLog(nil)) { [weak self] question in
            self?.questions.append(question)
            return await self?.onQuestion(question) ?? false
        }
        hands.startTap = { false }
        hands.hidden = display()
        hands.makeDisplay = { [unowned self] in display() }
        hands.memory = { [desk] in (desk.pressure, desk.freeLevel) }
        hands.tasksAtOnce = { 4 }
        hands.onTaskEnd = { [weak self] id, _ in self?.ended.append(id) }
        hands.onWithdraw = { [weak self] in self?.withdrawn += 1 }
    }

    deinit {
        for suffix in ["json", "2.json", "3.json"] { try? FileManager.default.removeItem(at: note.deletingPathExtension().appendingPathExtension(suffix)) }
    }

    private func display() -> HiddenDisplay {
        let display = HiddenDisplay(system: PretendDisplay(desk))
        display.isAllowed = { true }
        display.settle = .zero
        display.noteURL = note
        return display
    }

    private func system(_ id: String?) -> PretendDisplay { hands.display(for: id).system as! PretendDisplay }

    private func beside(_ app: String? = nil, parent: String? = nil) throws -> String { try hands.beginBeside(app: app, parent: parent).get() }

    private func refusal(_ app: String? = nil, parent: String? = nil) -> String? {
        if case .failure(let refused) = hands.beginBeside(app: app, parent: parent) { return refused.why }
        return nil
    }

    private func wait(_ id: String?) async -> StepResult { await hands.run(.wait(seconds: 0), in: nil, for: id) }

    private func open(_ app: String, _ id: String) async -> StepResult { await hands.run(.openHidden(app), in: nil, for: id) }

    /// Both with their apps out of sight.
    private func two() async throws -> (String, String) {
        let (a, b) = (try beside("Calculator"), try beside("TextEdit"))
        #expect(await open("Calculator", a) == .done("open Calculator out of sight"))
        #expect(await open("TextEdit", b) == .done("open TextEdit out of sight"))
        return (a, b)
    }

    @Test func howManyFitAMac() {
        let gb = { (n: UInt64) in n << 30 }
        for (memory, tasks) in [(8, 1), (15, 1), (16, 2), (23, 2), (24, 3), (31, 3), (32, 4), (128, 4)] {
            #expect(Hands.automaticTasks(memory: gb(UInt64(memory))) == tasks, "\(memory)")
        }
        #expect(Hands.tasks(chosen: 0, memory: gb(8)) == 1 && Hands.tasks(chosen: 3, memory: gb(8)) == 3)
        #expect(Hands.tasks(chosen: 99, memory: gb(8)) == 4 && Hands.tasks(chosen: -1, memory: gb(16)) == 2)
    }

    @Test func placesAndMemoryBeforeAStart() throws {
        hands.tasksAtOnce = { 1 }
        let first = try beside()
        #expect(refusal()?.contains("no free place") == true)
        hands.endTask(first)
        hands.tasksAtOnce = { 4 }
        desk.pressure = 2
        #expect(refusal()?.contains("memory") == true)
        desk.pressure = 1
        // 25, and 10 more for every task that is up.
        (desk.freeLevel) = 24
        #expect(refusal() != nil)
        desk.freeLevel = 45
        _ = hands.begin()
        _ = try beside()
        _ = try beside()
        #expect(refusal()?.contains("memory") == true && hands.tasksBeside.map(\.number) == [2, 3])
        hands.hidden.isAllowed = { false }
        #expect(refusal()?.contains("switched off") == true)
    }

    @Test func fourTasksEachWithItsOwnId() async throws {
        let ids = try (0..<4).map { _ in try beside() }
        #expect(refusal()?.contains("no free place") == true && hands.request == nil)
        #expect(hands.tasksBeside.map(\.number) == [2, 3, 4, 5])
        for id in ids { #expect(await wait(id) == .done("waited")) }
        hands.endTask(ids[1])
        #expect(await wait(ids[1]) == over && ended == [ids[1]])
        for id in [ids[0], ids[2], ids[3]] { #expect(await wait(id) == .done("waited")) }
        #expect(ids.map { ObjectIdentifier(hands.reader(for: $0)) }.count == 4)
        #expect(Set([ids[0], ids[2], ids[3]].map { ObjectIdentifier(hands.reader(for: $0)) }).count == 3)
    }

    @Test func aTaskStartsNoTasksAndOnlyTheForegroundDoes() throws {
        let person = hands.begin(session: "talk")
        let task = try beside(parent: person)
        #expect(refusal(parent: task)?.contains("only the request in the foreground") == true)
        #expect(refusal(parent: "another") != nil)
        // The origin goes on, the consent does not.
        #expect(hands.isOutside(task) == false && hands.task(task)?.session == nil)
        hands.end()
        let outside = try #require(hands.beginOutside(session: "connection"))
        let (child, own) = (try beside(parent: outside), try beside())
        #expect(hands.isOutside(child) && hands.isOutside(own))
    }

    @Test func whatWasAllowedCountsOnlyInTheForeground() async throws {
        hands.mayAskConsent = { _ in true }
        _ = hands.begin(session: "talk")
        let task = try beside()
        let app = Consent.App(name: "Calculator", bundleID: "com.apple.calculator", path: "/x", signer: "apple")
        let request = Consent.Request(why: "to", isOutside: false, items: [Consent.Item(kind: .use, app: app)], until: .now.addingTimeInterval(600))
        hands.consent.asked(session: "talk", isOutside: false)
        _ = hands.consent.answered(request, ticked: [0], session: "talk", now: .now)
        #expect(!hands.allowed(for: hands.request).isEmpty && hands.allowed(for: task).isEmpty)
        #expect(await hands.askConsent("why", [], for: task) == .failed("asking for more is not offered here. Do not try another way."))
    }

    @Test func noTwoTasksShareAnApp() async throws {
        let calculator = try beside("Calculator")
        #expect(refusal("Calculator")?.contains("taken") == true)
        #expect(refusal("Mail")?.contains("only Calculator and TextEdit") == true)
        let other = try beside()
        #expect(await open("Calculator", other) == .failed("that app is taken by another task."))
        #expect(await open("TextEdit", calculator) == .failed("this task works in one app, and that is another."))
        let person = hands.begin()
        #expect(await hands.run(.openHidden("Calculator"), in: nil, for: person) == .failed("that app is taken by another task."))
        guard case .failed(let why) = await hands.run(.open("Calculator", show: false), in: nil, for: person) else { return #expect(Bool(false)) }
        #expect(why.contains("taken"))
        // Nothing opens in sight for a task beside.
        guard case .failed(let sight) = await hands.run(.open("Calculator", show: true), in: nil, for: other) else { return #expect(Bool(false)) }
        #expect(sight.contains("only out of sight") && desk.done.isEmpty)
    }

    /// This process stands for the app of one task.
    @Test func noWordOfOneTaskInAnother() async throws {
        let (a, b) = (try beside(), try beside())
        let app = NSRunningApplication.current
        desk.apps["com.apple.calculator"] = nil
        let person = hands.begin()
        hands.gone[app.processIdentifier] = "it was worked in by another task"
        #expect(hands.offLimits(app, for: person) == "that app is taken by another task")
        #expect(hands.offLimits(app, for: b)?.contains("only in its own app") == true)
        await #expect(throws: HandsError.self) { _ = try await self.hands.look(at: app, for: b) }
    }

    @Test func twoDisplaysSideBySideAndOneThatGoesMovesTheOther() async throws {
        let (a, b) = try await two()
        #expect(desk.online == [1, 2] && hands.tasksBeside.compactMap(\.pid).count == 2)
        let before = try #require(hands.display(for: b).work?.bounds)
        hands.endTask(a)
        #expect(desk.online == [2])
        hands.display(for: b).sweep()
        let after = try #require(hands.display(for: b).work?.bounds)
        #expect(after != before && ended == [a])
        #expect(await wait(b) == .done("waited"))
        // Every window of the one that ended is on the main display again.
        #expect(PretendDesk.main.contains(desk.apps["com.apple.calculator"]!.windows[0].frame.origin))
        #expect(after.contains(desk.apps["com.apple.TextEdit"]!.windows[0].frame.origin))
    }

    @Test func aWrongDisplayEndsOnlyItsTaskAndAChangedMainDisplayAll() async throws {
        let (a, b) = try await two()
        system(b).isDisplayHeld = false
        hands.display(for: a).sweep()
        hands.display(for: b).sweep()
        #expect(ended == [b] && hands.isBeside(a) && hands.display(for: a).work != nil)
        desk.online = [1]
        let c = try beside("TextEdit")
        desk.apps["com.apple.TextEdit"] = nil
        _ = await open("TextEdit", c)
        desk.mainBounds.size.width = 1280
        for id in [a, c] { hands.display(for: id).sweep() }
        #expect(Set(ended) == [a, b, c] && desk.online.isEmpty)
        #expect(desk.apps.values.allSatisfy { $0.isHidden })
    }

    @Test func aDisplayThatDoesNotComeFailsAlone() async throws {
        let (a, b) = (try beside("Calculator"), try beside("TextEdit"))
        desk.refuses = [2]
        #expect(await open("Calculator", a) == .done("open Calculator out of sight"))
        guard case .failed(let why) = await open("TextEdit", b) else { return #expect(Bool(false)) }
        #expect(why.contains("did not make") && ended.isEmpty && hands.display(for: a).work != nil)
    }

    @Test func twoStartsAtOnceGetTwoPlaces() async throws {
        let (a, b) = (try beside("Calculator"), try beside("TextEdit"))
        async let first = open("Calculator", a)
        async let second = open("TextEdit", b)
        let both = await [first, second]
        #expect(both == [.done("open Calculator out of sight"), .done("open TextEdit out of sight")])
        #expect(desk.online.sorted() == [1, 2])
    }

    @Test func aDisplayThatWasLeftTakesAPlaceAndItsSerialIsNotUsed() async throws {
        hands.tasksAtOnce = { 2 }
        desk.online = [1]
        let a = try beside("Calculator")
        #expect(refusal()?.contains("no free place") == true)
        #expect(await open("Calculator", a) == .done("open Calculator out of sight"))
        #expect(hands.display(for: a).serial == 2)
    }

    @Test func aStoppedDisplayThatGoesLateTakesNoPlace() async throws {
        hands.tasksAtOnce = { 2 }
        let task = try beside("TextEdit")
        #expect(await open("TextEdit", task) == .done("open TextEdit out of sight"))
        let person = hands.begin()
        #expect(await hands.run(.openHidden("Calculator"), in: nil, for: person) == .done("open Calculator out of sight"))
        desk.isLate = true
        _ = hands.begin()
        #expect(desk.online.sorted() == [1, 2] && hands.isBeside(task) && ended.isEmpty)
        // Its place is free, and its serial is not used while it is there.
        let next = try beside()
        desk.apps["com.apple.calculator"] = nil
        #expect(await open("Calculator", next) == .done("open Calculator out of sight"))
        #expect(hands.display(for: next).serial == 3)
    }

    @Test func failedChecksOfAllDisplaysAreCountedTogether() async throws {
        var givenUp: [String] = []
        hands.hidden.onGivenUp = { givenUp.append($0) }
        desk.isStuck = true
        for app in ["Calculator", "TextEdit"] {
            #expect(givenUp.isEmpty)
            let task = try beside(app)
            guard case .failed = await open(app, task) else { return #expect(Bool(false)) }
        }
        #expect(givenUp.count == 1)
    }

    @Test func aTaskThatEndedGetsNothingOfTheForegrounds() throws {
        let person = hands.begin()
        let task = try beside()
        hands.endTask(task)
        #expect(hands.reader(for: task) !== hands.reader(for: person) && hands.display(for: task) !== hands.hidden)
        #expect(hands.isOutside(task) && !hands.isOutside(person) && hands.hiddenApp(for: task) == nil)
    }

    @Test func nothingCopiedIsNothingToPaste() async throws {
        let board = NSPasteboard(name: NSPasteboard.Name("skymac-test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        hands.board = board
        func put(_ text: String) {
            board.clearContents()
            board.setString(text, forType: .string)
        }
        let a = try beside()
        put("theirs")
        // The copy changes nothing.
        #expect(hands.takeClipboard(.copy, hidden: true, for: a) == nil)
        let count = board.changeCount
        await hands.usedClipboard(.copy, for: a)
        #expect(hands.takeClipboard(.paste, hidden: true, for: a)?.contains("just copied") == true)
        #expect(hands.clipboard == nil && board.changeCount == count)
        // The person copies between the task's copy and its paste.
        #expect(hands.takeClipboard(.copy, hidden: true, for: a) == nil)
        put("copied by a")
        await hands.usedClipboard(.copy, for: a)
        put("a password")
        #expect(hands.takeClipboard(.paste, hidden: true, for: a)?.contains("just copied") == true)
        #expect(hands.clipboard == nil && board.string(forType: .string) == "a password")
    }

    @Test func theForegroundsOwnDisplayTakesAPlace() async throws {
        hands.tasksAtOnce = { 1 }
        let person = hands.begin()
        #expect(await hands.run(.openHidden("Calculator"), in: nil, for: person) == .done("open Calculator out of sight"))
        #expect(refusal()?.contains("no free place") == true)
    }

    @Test func windowsOfOtherTasksAreNotMovedToThePerson() async throws {
        let (a, b) = try await two()
        let theirs = desk.apps["com.apple.TextEdit"]!
        let stranger = PretendWindow()
        stranger.frame.origin = CGPoint(x: hands.display(for: a).work!.bounds.minX + 50, y: 950)
        desk.strays = [(theirs.pid, stranger)]
        desk.done = []
        hands.display(for: a).sweep()
        #expect(desk.done.isEmpty && !PretendDesk.main.contains(stranger.frame.origin))
        desk.strays = [(1, stranger)]
        hands.display(for: a).sweep()
        #expect(PretendDesk.main.contains(stranger.frame.origin) && hands.isBeside(b))
    }

    @Test func aWarningEndsNothingAndAtCriticalTheNewestGoesFirst() async throws {
        hands.shedAgain = .milliseconds(200)
        let (a, b) = try await two()
        func sweep() { for id in [a, b] where hands.isBeside(id) { hands.display(for: id).sweep() } }
        desk.pressure = 2
        sweep()
        #expect(ended.isEmpty)
        desk.pressure = 4
        sweep()
        system(a).then?(.short)
        #expect(ended == [b])
        try await Task.sleep(for: .milliseconds(250))
        system(a).then?(.short)
        #expect(ended == [b, a])
    }

    @Test func stopEndsEveryTaskInEveryState() async throws {
        let ends: [(String, () -> Void)] = [
            ("Stop", { [hands] in hands!.stop() }),
            ("Escape twice", { [hands] in
                hands!.hearEscape(at: 100)
                hands!.hearEscape(at: 100.2)
            }),
            ("lock", { [hands] in
                let center = NotificationCenter()
                hands!.watchEnds(center, center)
                center.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil)
            }),
            ("sleep", { [hands] in
                let center = NotificationCenter()
                hands!.watchEnds(center, center)
                center.post(name: NSWorkspace.willSleepNotification, object: nil)
            }),
        ]
        for (what, end) in ends {
            for foreground in [false, true] {
                (desk.apps, ended) = ([:], [])
                let person = foreground ? hands.begin() : nil
                let (a, b) = try await two()
                let c = try beside()
                end()
                for _ in 0..<50 where !hands.tasksBeside.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
                #expect(Set(ended) == [a, b, c] && desk.online.isEmpty && hands.isStopped, "\(what)")
                #expect(desk.apps.values.allSatisfy { $0.isHidden }, "\(what)")
                for id in [a, b, c, person].compactMap(\.self) { #expect(await wait(id) != .done("waited"), "\(what)") }
                #expect(refusal()?.contains("Stop") == true, "\(what)")
                hands.end()
                hands.liftStop()
                for center in [NotificationCenter()] { hands.watchEnds(center, center) }
            }
        }
    }

    @Test func thePersonsRequestLeavesTheirTasksAndEndsOutsideOnesOnlyWithoutAPlace() throws {
        let first = hands.begin()
        let own = try beside(parent: first)
        let theirs = try beside()
        _ = hands.begin()
        hands.end()
        #expect(hands.isBeside(own) && hands.isBeside(theirs) && ended.isEmpty)
        hands.tasksAtOnce = { 2 }
        _ = hands.begin()
        #expect(hands.isBeside(own) && !hands.isBeside(theirs))
    }

    @Test func aCardSaysWhichTaskAndItsAnswerAfterTheTaskEndedCountsForNothing() async throws {
        let (a, b) = (try beside(), try beside())
        onQuestion = { [unowned self] question in
            // While it waits, the others go on.
            #expect(await wait(b) == .done("waited"))
            #expect(hands.isAskingBeside)
            hands.endTask(a)
            return true
        }
        await #expect(throws: HandsError.self) { _ = try await self.hands.permit(.open("~/Downloads/x"), nil, AppContext(name: "x", bundleID: nil), says: "open", for: a) }
        #expect(questions.map(\.task) == [a] && withdrawn == 1 && hands.isBeside(b) && !hands.isAskingBeside)
    }

    @Test func stepsTakeTurnsAndTheForegroundGoesFirst() async throws {
        let turns = hands.turns
        var order: [String] = []
        var isHeld = false
        await turns.take(first: false)
        func step(_ name: String, first: Bool) -> Task<Void, Never> {
            Task {
                await turns.take(first: first)
                #expect(!isHeld, "two steps at once")
                isHeld = true
                order.append(name)
                await Task.yield()
                isHeld = false
                turns.give()
            }
        }
        let tasks = [step("a", first: false), step("b", first: false)]
        try await Task.sleep(for: .milliseconds(20))
        let person = step("person", first: true)
        try await Task.sleep(for: .milliseconds(20))
        #expect(order.isEmpty)
        turns.give()
        for task in tasks + [person] { await task.value }
        #expect(order == ["person", "a", "b"])
    }

    @Test func theClipboardIsLentAndPutBack() async throws {
        let board = NSPasteboard(name: NSPasteboard.Name("skymac-test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        hands.board = board
        func put(_ text: String) {
            board.clearContents()
            board.setString(text, forType: .string)
        }
        let (a, b) = (try beside(), try beside())
        let person = hands.begin()
        put("theirs")
        #expect(hands.takeClipboard(.paste, hidden: true, for: a)?.contains("just copied") == true)
        #expect(hands.takeClipboard(.copy, hidden: true, for: a) == nil)
        put("copied by a")
        await hands.usedClipboard(.copy, for: a)
        for id in [b, person] { #expect(hands.takeClipboard(.paste, hidden: true, for: id)?.contains("another task") == true) }
        #expect(hands.takeClipboard(.paste, hidden: true, for: a) == nil)
        await hands.usedClipboard(.paste, for: a)
        #expect(board.string(forType: .string) == "theirs" && hands.clipboard == nil)
        // Ended in the middle of a copy: put back too.
        #expect(hands.takeClipboard(.copy, hidden: true, for: b) == nil)
        put("copied by b")
        hands.endTask(b)
        #expect(board.string(forType: .string) == "theirs")
        // What the person copied meanwhile stays.
        #expect(hands.takeClipboard(.copy, hidden: true, for: a) == nil)
        await hands.usedClipboard(.copy, for: a)
        put("newer of theirs")
        hands.stop()
        #expect(board.string(forType: .string) == "newer of theirs")
    }

    @Test func whatCountsAsCopyAndPaste() {
        #expect(Hands.clipboardUse(keys: ["cmd+c"]) == .copy && Hands.clipboardUse(keys: ["cmd", "x"]) == .copy && Hands.clipboardUse(keys: ["cmd+v"]) == .paste)
        #expect(Hands.clipboardUse(keys: ["c"]) == nil && Hands.clipboardUse(keys: ["cmd+a"]) == nil)
        #expect(Hands.clipboardUse(shortcut: "V", name: "Einsetzen") == .paste && Hands.clipboardUse(shortcut: nil, name: "Paste and Match Style") == .paste)
        #expect(Hands.clipboardUse(shortcut: nil, name: "Copy") == .copy && Hands.clipboardUse(shortcut: nil, name: "Copyright") == nil)
    }

    @Test func aCrashWithThreeUpBringsAllWindowsHome() async throws {
        let fixture = FileManager.default.temporaryDirectory.appending(path: "parallel-\(UUID().uuidString)/SkymacFixture.app")
        try FileManager.default.createDirectory(at: fixture.appending(path: "Contents"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fixture.deletingLastPathComponent()) }
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": HiddenDisplay.fixtureID], format: .xml, options: 0).write(to: fixture.appending(path: "Contents/Info.plist"))
        hands.hidden.fixture = fixture
        _ = try await two()
        let c = try beside("SkymacFixture")
        _ = await open("SkymacFixture", c)
        #expect(desk.online.count == 3)
        // skymac and its displays are gone, and macOS put the windows where it liked.
        desk.online = []
        for app in desk.apps.values { app.windows[0].frame.origin = CGPoint(x: 700, y: 30) }
        display().bringHomeAfterCrash()
        #expect(desk.apps.values.allSatisfy { $0.windows[0].frame == PretendWindow().frame })
    }
}
