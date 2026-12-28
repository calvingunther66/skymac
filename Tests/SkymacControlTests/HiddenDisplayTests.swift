import AppKit
import SkymacCore
import Testing

@testable import SkymacControl

/// A Mac that does as it is told and writes down what was done to it. No display is made and no app is started.
@MainActor
final class PretendScreens: HiddenSystem {
    static let main = HiddenScreen(id: 1, bounds: CGRect(x: 0, y: 0, width: 1440, height: 900))
    static let hidden = HiddenScreen(id: 9, bounds: CGRect(x: 1440, y: 900, width: 1280, height: 800))
    static let first = CGRect(x: 200, y: 100, width: 300, height: 400)

    final class Window { var frame: CGRect; var isMinimized = false; init(_ frame: CGRect) { self.frame = frame } }

    var done: [String] = []
    var pressure = 1
    var freeLevel = 60
    var mainDisplay: CGDirectDisplayID = 1
    var real = [main]
    var isDisplayHeld = false
    /// What the helper says instead of an id.
    var refuses: String?
    /// What making the display does to the person's screens.
    var onStart: () -> Void = {}
    var isThere = false
    var running: Set<String> = []
    var pid: pid_t = 4242
    var started: Double? = Date.now.timeIntervalSince1970
    var appWindows = [Window(first)]
    var isAppHidden = true
    var startsHidden = true
    /// Accessibility says yes to a move, and nothing moves.
    var isStuck = false
    var frontmost: pid_t?
    var personTurned = false
    /// How long ago that click was.
    var turned = 0.0
    var turnedAgo: Double { personTurned ? turned : .infinity }
    var others: [Window] = []
    var pointer = CGPoint(x: 10, y: 10)
    var then: (@MainActor (HiddenEvent) -> Void)?
    var onOpen: () -> Void = {}
    var onUnhide: () -> Void = {}

    /// Where the hidden one is. macOS moves it when another one comes or goes.
    var away = hidden
    func screens() -> [HiddenScreen] { isDisplayHeld ? real + [away] : real }
    func isHiddenDisplayThere() -> Bool { isThere }
    func startDisplay() async throws -> CGDirectDisplayID {
        if let refuses { throw HiddenRefusal(why: refuses) }
        done.append("display")
        isDisplayHeld = true
        onStart()
        return Self.hidden.id
    }
    /// The app that the helper would hide, and those that got a main window.
    var entrusted: pid_t?
    var mains: [pid_t] = []
    func entrust(_ pid: pid_t) { entrusted = pid }
    /// An app that is never shown gets one while it is hidden.
    var mainsHidden: [pid_t] = []
    func giveMain(_ pid: pid_t) { if isAppHidden { mainsHidden.append(pid) } else { mains.append(pid) } }
    func leaveDisplay() {
        done.append("display left")
        isDisplayHeld = false
    }
    func stopDisplay() {
        if isDisplayHeld { done.append("display gone") }
        isDisplayHeld = false
    }
    func isRunning(_ bundleID: String) -> Bool { running.contains(bundleID) }
    func startTime(_ pid: pid_t) -> Double? { pid == self.pid ? started : nil }
    func isHidden(_: pid_t) -> Bool { isAppHidden }
    func windows(_: pid_t) -> [HiddenWindow] { appWindows.map { HiddenWindow(handle: $0, frame: $0.frame, isMinimized: $0.isMinimized) } }
    var theirs = false
    func holdsWork(_: pid_t) -> Bool { theirs }
    /// macOS draws it also while the app is hidden.
    var sheet: CGRect?
    func shown(_: pid_t) -> [CGRect] { (isAppHidden ? [] : appWindows.map(\.frame)) + (sheet.map { [$0] } ?? []) }
    func listed(_: pid_t) -> [CGRect] { appWindows.map(\.frame) }
    func strays(on area: CGRect, except _: pid_t) -> [HiddenWindow] { others.filter { area.contains($0.frame.origin) }.map { HiddenWindow(handle: $0, frame: $0.frame) } }
    func watch(_ then: @escaping @MainActor (HiddenEvent) -> Void) { self.then = then }
    func watchWindows(of _: pid_t) {}
    /// What would hear that the app was unhidden or came forward, also with nothing at work.
    var showing: [pid_t: @MainActor () -> Void] = [:]
    func watchShowing(_ pid: pid_t, _ then: @escaping @MainActor () -> Void) { showing[pid] = then }
    func openUnseen(_ url: URL) async throws -> pid_t {
        done.append("unseen")
        return try await open(url)
    }
    func unwatch() { then = nil }
    func wait(_: Double) async {}
    func pause(_: Double) {}

    func open(_: URL) async throws -> pid_t {
        done.append("open")
        (isAppHidden, started) = (startsHidden, Date.now.timeIntervalSince1970)
        onOpen()
        return pid
    }
    func setHidden(_: pid_t, _ isHidden: Bool) {
        done.append(isHidden ? "hide" : "unhide")
        isAppHidden = isHidden
        if !isHidden { onUnhide() }
    }
    func move(_ window: HiddenWindow, to point: CGPoint) {
        let moved = window.handle as! Window
        if !isStuck { moved.frame.origin = point }
        done.append("\(others.contains { $0 === moved } ? "other " : "")\(away.bounds.contains(point) ? "move away" : "move home")")
    }
    func bringForward(_: pid_t) { done.append("forward") }
    func warp(to point: CGPoint) {
        pointer = point
        done.append("warp")
    }
}

/// Every line of what a hidden display may and may not do, against a pretended Mac.
@MainActor
@Suite final class HiddenDisplayTests {
    private let mac = PretendScreens()
    private let hidden: HiddenDisplay
    private let note = FileManager.default.temporaryDirectory.appending(path: "hidden-\(UUID().uuidString).json")
    private var changes: [String] = []
    private var gaveUp: [String] = []
    private let calculator = URL(filePath: "/System/Applications/Calculator.app")

    init() {
        hidden = HiddenDisplay(system: mac)
        hidden.isAllowed = { true }
        hidden.settle = .zero
        hidden.noteURL = note
        hidden.onChange = { [weak self] work, why in self?.changes.append(work?.app ?? why ?? "") }
        hidden.onGivenUp = { [weak self] in self?.gaveUp.append($0) }
    }

    deinit { try? FileManager.default.removeItem(at: note) }

    private func start(_ id: String = "com.apple.calculator", goesOn: @escaping @MainActor () -> Bool = { true }) async throws {
        _ = try await hidden.start(name: "Calculator", app: calculator, bundleID: id, goesOn: goesOn)
    }

    private func refusal(_ id: String = "com.apple.calculator") async -> String? {
        do {
            try await start(id)
            return nil
        } catch { return (error as? HiddenRefusal)?.why }
    }

    private var isHome: Bool { mac.appWindows.allSatisfy { PretendScreens.main.bounds.contains($0.frame.origin) } }

    /// What every ending has to leave: hidden first, then home, then no display.
    private func expectGoneHome(_ comment: Comment? = nil) {
        #expect(hidden.work == nil && hidden.pid == nil && !mac.isDisplayHeld && mac.then == nil, comment)
        #expect(mac.isAppHidden && isHome, comment)
        #expect(mac.appWindows[0].frame == PretendScreens.first, comment)
        #expect(Array(mac.done.suffix(3)) == ["hide", "move home", "display gone"], comment)
        #expect(!FileManager.default.fileExists(atPath: note.path), comment)
    }

    @Test func itIsUnhiddenOnlyOnceItIsConfirmedThere() async throws {
        try await start()
        #expect(mac.done == ["display", "open", "move away", "unhide"])
        #expect(hidden.work?.app == "Calculator" && hidden.work?.display == 9)
        #expect(changes == ["Calculator"])
        #expect(FileManager.default.fileExists(atPath: note.path))
    }

    @Test func theNoteHoldsNoTitles() async throws {
        try await start()
        let text = try String(contentsOf: note, encoding: .utf8)
        let object = try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        #expect(Set(object.keys) == ["bundleID", "pid", "started", "frames"])
    }

    @Test func aWindowThatDoesNotGoThereIsNeverShown() async {
        mac.isStuck = true
        #expect(await refusal()?.contains("confirmed") == true)
        #expect(!mac.done.contains("unhide") && mac.isAppHidden && !mac.isDisplayHeld)
    }

    /// Another task ended, so macOS moved this display just as the app was shown.
    @Test func whenItsDisplayMovesWhileItStartsItIsHiddenAndPlacedOnceMore() async throws {
        let moved = PretendScreens.hidden.bounds.offsetBy(dx: 0, dy: 900)
        mac.onUnhide = { [mac] in
            if mac.away.bounds != moved { mac.away = HiddenScreen(id: 9, bounds: moved) }
        }
        try await start()
        #expect(mac.done.filter { $0 != "hide" } == ["display", "open", "move away", "unhide", "move away", "unhide"] && mac.done.contains("hide"))
        #expect(hidden.work?.bounds == moved && moved.contains(mac.appWindows[0].frame.origin) && gaveUp.isEmpty)
    }

    /// It is not the display that moved, so it is not tried again.
    @Test func aWindowThatLeavesByItselfIsHiddenAndRefused() async {
        mac.onUnhide = { [mac] in mac.appWindows[0].frame = PretendScreens.first }
        #expect(await refusal()?.contains("did not stay") == true)
        #expect(mac.done.filter { $0 == "unhide" }.count == 1 && mac.isAppHidden)
    }

    /// The helper knows whom to hide before anything of it shows, and it has a main window once it does.
    @Test func theHelperKnowsTheAppAndItGetsAMainWindow() async throws {
        mac.onOpen = { [mac] in #expect(mac.entrusted == nil) }
        try await start()
        #expect(mac.entrusted == mac.pid && mac.mains == [mac.pid])
    }

    /// As TextEdit does.
    @Test func oneWithoutAWindowIsOpenedOnceMore() async throws {
        let window = mac.appWindows[0]
        mac.appWindows = []
        mac.onOpen = { [mac] in if mac.done.filter({ $0 == "open" }).count == 2 { mac.appWindows = [window] } }
        try await start()
        #expect(mac.done == ["display", "open", "open", "move away", "unhide"])
        hidden.end()
        mac.appWindows = []
        (mac.onOpen, mac.done) = ({}, [])
        #expect(await refusal()?.contains("opened no window") == true)
        #expect(mac.done.filter { $0 == "open" }.count == 2 && !mac.done.contains("unhide"))
    }

    @Test func aDocumentOfThePersonsIsNotWorkedIn() async {
        mac.theirs = true
        #expect(await refusal()?.contains("a document of the person's") == true)
        #expect(!mac.done.contains("unhide") && !mac.done.contains("move away") && mac.isAppHidden)
    }

    @Test func oneThatDoesNotStartHiddenIsHiddenAtOnceAndRefused() async {
        mac.startsHidden = false
        #expect(await refusal()?.contains("did not start hidden") == true)
        // Once when it is seen, and once more as it ends.
        #expect(mac.done == ["display", "open", "hide", "hide", "display gone"])
    }

    @Test func theRefusals() async throws {
        hidden.isAllowed = { false }
        #expect(await refusal()?.contains("switched off") == true)
        hidden.isAllowed = { true }
        #expect(await refusal("com.apple.mail")?.contains("has not checked") == true)
        // The test app counts only for a test that names it.
        #expect(await refusal(HiddenDisplay.fixtureID) != nil)
        mac.pressure = 2
        #expect(await refusal()?.contains("memory") == true)
        (mac.pressure, mac.freeLevel) = (1, 24)
        #expect(await refusal()?.contains("memory") == true)
        mac.freeLevel = 25
        mac.isThere = true
        #expect(await refusal()?.contains("there already") == true)
        mac.isThere = false
        mac.running = ["com.apple.calculator"]
        #expect(await refusal()?.contains("running already") == true)
        mac.running = []
        mac.real[0].isMirrored = true
        #expect(await refusal()?.contains("mirrored") == true)
        mac.real[0].isMirrored = false
        // Nothing was made or opened for any of them.
        #expect(mac.done.isEmpty)
        mac.refuses = "this version of macOS does not have what a hidden display needs"
        #expect(await refusal() == mac.refuses)
        #expect(mac.done.isEmpty)
    }

    @Test func onlyOneAppAtATime() async throws {
        try await start()
        let before = mac.done
        #expect(await refusal("com.apple.TextEdit")?.contains("already") == true)
        #expect(mac.done == before && hidden.work?.app == "Calculator")
    }

    @Test func changedScreensAreRefusedAndTwiceTurnItOff() async {
        mac.onStart = { [mac] in mac.mainDisplay = 9 }
        #expect(await refusal()?.contains("screens") == true)
        #expect(!mac.done.contains("open") && !mac.isDisplayHeld && gaveUp.isEmpty)
        mac.mainDisplay = 1
        mac.onStart = { [mac] in mac.real[0].isMirrored = true }
        #expect(await refusal() != nil)
        #expect(gaveUp.count == 1)
    }

    @Test func stopWhileItStartsLeavesNothingInSight() async throws {
        var goesOn = true
        mac.onOpen = { [hidden] in
            goesOn = false
            hidden.end()
        }
        await #expect(throws: HiddenRefusal.self) { try await self.start(goesOn: { goesOn }) }
        #expect(!mac.done.contains("unhide") && mac.isAppHidden && !mac.isDisplayHeld && hidden.work == nil)
    }

    @Test func everyEndingHidesThenGoesHomeThenTakesTheDisplay() async throws {
        let endings: [(String, (PretendScreens, HiddenDisplay) -> Void)] = [
            ("the request ends", { _, hidden in hidden.end() }),
            ("lock or sleep", { mac, _ in mac.then?(.gone("locked")) }),
            ("memory warning", { mac, _ in mac.then?(.gone("memory")) }),
            ("memory pressure", { mac, hidden in
                mac.pressure = 2
                hidden.sweep()
                #expect(hidden.work != nil, "a warning does not end it")
                mac.pressure = 4
                hidden.sweep()
            }),
            ("the screens change", { mac, _ in
                mac.real = [HiddenScreen(id: 1, bounds: CGRect(x: 0, y: 0, width: 1280, height: 900))]
                mac.then?(.changed)
            }),
            ("another screen is plugged in", { mac, _ in
                mac.real.append(HiddenScreen(id: 2, bounds: CGRect(x: -900, y: 0, width: 900, height: 900)))
                mac.then?(.changed)
            }),
            ("mirroring", { mac, _ in
                mac.real[0].isMirrored = true
                mac.then?(.changed)
            }),
            ("another main display", { mac, _ in
                mac.mainDisplay = 9
                mac.then?(.changed)
            }),
            ("switched off", { _, hidden in hidden.switchedOff() }),
            ("the app came forward by itself", { mac, _ in mac.then?(.activated(mac.pid)) }),
        ]
        for (what, end) in endings {
            (mac.pressure, mac.mainDisplay, mac.real, mac.done) = (1, 1, [PretendScreens.main], [])
            mac.appWindows = [.init(PretendScreens.first)]
            try await start()
            end(mac, hidden)
            expectGoneHome(Comment(rawValue: what))
            #expect(!mac.done.contains("forward"), Comment(rawValue: what))
        }
    }

    @Test func whenThePersonTurnsToItItsWindowsComeHomeInSight() async throws {
        try await start()
        mac.done = []
        mac.personTurned = true
        mac.then?(.activated(mac.pid))
        #expect(mac.done == ["move home", "display gone"] && !mac.isAppHidden && isHome)
        #expect(changes.last == "the person turned to the app")
    }

    @Test func bringItHereShowsItAndNothingElseDoes() async throws {
        try await start()
        mac.done = []
        hidden.bringHere()
        #expect(mac.done == ["hide", "move home", "display gone", "unhide", "forward"])
        #expect(hidden.ended[mac.pid] != nil)
    }

    @Test func aNewWindowInSightIsHiddenPlacedAndUnhidden() async throws {
        try await start()
        mac.done = []
        let sheet = PretendScreens.Window(CGRect(x: 50, y: 60, width: 200, height: 100))
        mac.appWindows.append(sheet)
        mac.then?(.changed)
        #expect(mac.done == ["hide", "move away", "unhide"])
        #expect(PretendScreens.hidden.bounds.contains(sheet.frame.origin) && hidden.work != nil)
        // At the end it goes where it was first.
        hidden.end()
        #expect(sheet.frame.origin == CGPoint(x: 50, y: 60))
        // One that cannot be moved ends it, hidden.
        mac.appWindows = [.init(PretendScreens.first)]
        try await start()
        mac.appWindows.append(sheet)
        mac.isStuck = true
        mac.done = []
        mac.then?(.changed)
        #expect(!mac.done.contains("unhide") && mac.isAppHidden && hidden.work == nil && !mac.isDisplayHeld)
    }

    /// The display does not go from under a sheet.
    @Test func aSheetStaysOutOfSight() async throws {
        try await start()
        mac.sheet = CGRect(x: 1500, y: 1000, width: 200, height: 100)
        mac.done = []
        hidden.end()
        #expect(mac.done.last == "display left" && !mac.done.contains("move home") && !mac.done.contains("display gone"))
        #expect(mac.isAppHidden && hidden.work == nil)
        // Brought here, all of it comes.
        mac.sheet = nil
        mac.appWindows = [.init(PretendScreens.first)]
        try await start()
        mac.sheet = CGRect(x: 1500, y: 1000, width: 200, height: 100)
        mac.done = []
        hidden.bringHere()
        #expect(mac.done.contains("move home") && Array(mac.done.suffix(3)) == ["display gone", "unhide", "forward"])
    }

    @Test func othersAndThePointerStayWithThePerson() async throws {
        try await start()
        let other = PretendScreens.Window(CGRect(x: 1500, y: 950, width: 300, height: 200))
        mac.others = [other]
        mac.done = []
        mac.then?(.changed)
        #expect(mac.done == ["other move home"] && PretendScreens.main.bounds.contains(other.frame.origin))
        mac.pointer = CGPoint(x: 700, y: 500)
        mac.then?(.pointer)
        mac.pointer = CGPoint(x: 1600, y: 1000)
        mac.then?(.pointer)
        #expect(mac.pointer == CGPoint(x: 700, y: 500) && mac.done.last == "warp")
    }

    @Test func afterACrashOnlyTheSameProcessIsBroughtHome() async throws {
        try await start()
        let saved = try Data(contentsOf: note)
        let next = HiddenDisplay(system: mac)
        next.noteURL = note
        // macOS put it somewhere.
        let elsewhere = CGRect(x: 700, y: 30, width: 300, height: 400)
        for (started, frame) in [(mac.started! + 5, elsewhere), (mac.started!, PretendScreens.first)] {
            try saved.write(to: note)
            let was = mac.started
            (mac.started, mac.done, mac.appWindows) = (started, [], [.init(elsewhere)])
            next.bringHomeAfterCrash()
            #expect(mac.appWindows[0].frame == frame)
            // It is neither shown nor hidden, and the note goes.
            #expect(mac.done == (frame == elsewhere ? [] : ["move home"]))
            #expect(!FileManager.default.fileExists(atPath: note.path))
            mac.started = was
        }
    }

    @Test func aNoteIsLeftAloneWhileItsDisplayIsThere() async throws {
        try await start()
        let other = HiddenDisplay(system: mac)
        other.noteURL = note
        (mac.isThere, mac.done) = (true, [])
        other.bringHomeAfterCrash()
        #expect(mac.done.isEmpty && FileManager.default.fileExists(atPath: note.path))
    }

    @Test func inDoubtItComesForwardUnseen() async throws {
        // No click or Command-Tab, a step under way, and one that just ran.
        let cases: [(String, Bool, () -> Void)] = [
            ("only the mouse moved or a key", false, {}),
            ("during a step", true, { [hidden] in hidden.isStepping = true }),
            ("just after a step", true, { [hidden] in
                hidden.settle = .seconds(60)
                hidden.isStepping = true
                hidden.isStepping = false
            }),
        ]
        for (what, turned, before) in cases {
            (mac.done, mac.appWindows) = ([], [.init(PretendScreens.first)])
            try await start()
            mac.personTurned = turned
            before()
            mac.then?(.activated(mac.pid))
            expectGoneHome(Comment(rawValue: what))
            (hidden.isStepping, hidden.settle) = (false, .zero)
        }
    }

    @Test func aMinimisedWindowEndsItHidden() async throws {
        try await start()
        mac.appWindows[0].isMinimized = true
        mac.then?(.changed)
        expectGoneHome()
    }

    @Test func whatCanLeaveTheWindowIsKnown() {
        for keys in [["cmd", "m"], ["command", "option", "M"], ["cmd+m"], ["cmd", "n"], ["cmd", "o"], ["cmd", "t"], ["cmd", ","], ["cmd", "shift", "c"], ["cmd", "shift", "s"], ["ctrl", "f2"], ["f5"], ["rightcmd", "n"], ["nonsense"], ["cmd", "q"], ["cmd", "w"], ["cmd", "ctrl", "f"]] {
            #expect(Hands.canLeaveWindow(keys: keys), "\(keys)")
        }
        for keys in [["m"], ["shift", "a"], ["return"], ["escape"], ["option", "left"], ["cmd", "a"], ["cmd+a"], ["cmd", "s"], ["cmd", "right"], ["cmd", "shift", "z"]] {
            #expect(!Hands.canLeaveWindow(keys: keys), "\(keys)")
        }
        func can(_ role: String, _ subrole: String = "", _ shortcut: String? = nil, _ modifiers: Int? = nil, bar: Bool = false) -> Bool {
            Hands.canLeaveWindow(role: role, subrole: subrole, shortcut: shortcut, modifiers: modifiers, isInMenuBar: bar)
        }
        #expect(can("AXButton", "AXMinimizeButton") && can("AXButton", "AXFullScreenButton") && can("AXColorWell") && can("AXMenuBarItem"))
        #expect(can("AXMenuItem", "", "N", 0, bar: true) && can("AXMenuItem", "", "C", 1, bar: true) && can("AXMenuItem", "", "", 0, bar: true) && can("AXMenuItem", bar: true))
        #expect(!can("AXMenuItem", "", "S", 0, bar: true) && !can("AXMenuItem", "", "Z", 1, bar: true) && !can("AXMenuItem"))
        #expect(!can("AXButton") && !can("AXButton", "AXCloseButton") && !can("AXTextArea"))
    }

    @Test func aWindowDrawnForTheAppStays() {
        let app = [CGRect(x: 1500, y: 950, width: 600, height: 500)]
        let elsewhere = CGRect(x: 2200, y: 950, width: 300, height: 200)
        #expect(MacScreens.isTheApps("com.apple.appkit.xpc.openAndSavePanelService", elsewhere, app))
        #expect(MacScreens.isTheApps(nil, CGRect(x: 1550, y: 1000, width: 300, height: 200), app))
        #expect(!MacScreens.isTheApps("com.apple.Notes", elsewhere, app))
    }

    /// Only reads. It is how a process is known again.
    @Test func aProcessIsKnownByWhenItStarted() throws {
        let mac = MacScreens()
        let started = try #require(mac.startTime(getpid()))
        #expect(started <= Date.now.timeIntervalSince1970 && started > Date.now.timeIntervalSince1970 - 3600)
        #expect(mac.startTime(getpid()) == started && mac.startTime(999_999) == nil)
    }

    // MARK: Through Hands

    private func hands(_ answer: @escaping @MainActor (Question) -> Bool = { _ in false }) -> Hands {
        let hands = Hands(log: ActionLog(nil)) { answer($0) ? .yes : .no }
        hands.startTap = { false }
        hands.hidden = hidden
        return hands
    }

    @Test func theRequestsEndingsReachIt() async throws {
        let hands = hands()
        let endings: [(String, (String) -> Void)] = [
            ("Stop", { _ in hands.stop() }),
            ("Escape twice", { _ in
                hands.hearEscape(at: 1)
                hands.hearEscape(at: 1.1)
            }),
            ("done", { _ in hands.end() }),
            ("a new request", { _ in _ = hands.begin() }),
        ]
        for (what, end) in endings {
            (mac.done, mac.appWindows) = ([], [.init(PretendScreens.first)])
            let request = hands.begin()
            try await start()
            end(request)
            expectGoneHome(Comment(rawValue: what))
            hands.end()
            hands.liftStop()
        }
    }

    /// This process stands for the hidden app: it is running, and nothing is done to it.
    @Test func noStepGoesOnOnceItHasEnded() async throws {
        let hands = hands()
        let app = NSRunningApplication.current
        mac.pid = app.processIdentifier
        for (what, end) in [("Bring it here", { [hidden] in hidden.bringHere() }), ("lost", { [mac] in mac.then?(.gone("locked")) })] {
            (mac.done, mac.appWindows) = ([], [.init(PretendScreens.first)])
            _ = hands.begin()
            try await start()
            #expect(try hands.stillAway(app), Comment(rawValue: what))
            end()
            #expect(throws: HandsError.self, Comment(rawValue: what)) { _ = try hands.stillAway(app) }
            hands.end()
        }
    }

    @Test func theHiddenAppIsNotOpenedInSight() async throws {
        let hands = hands()
        let app = NSRunningApplication.current
        mac.pid = app.processIdentifier
        // No such app is installed, so without the refusal nothing would be opened either.
        let name = "NoSuchApp-skymac-test"
        hands.shownByOpening = { $0 == name ? app : nil }
        let request = hands.begin()
        try await start()
        for lost in [false, true] {
            if lost { mac.then?(.gone("locked")) }
            guard case .failed(let why) = try await hands.open(name, show: false, doubt: nil, for: request) else { return #expect(Bool(false)) }
            #expect(why.contains("out of sight"), "\(why)")
        }
    }

    @Test func anEarlierAppOfTheRequestIsRemembered() async throws {
        try await start()
        mac.then?(.gone("locked"))
        mac.pid = 4243
        mac.appWindows = [.init(PretendScreens.first)]
        try await start()
        #expect(hidden.ended[4242] != nil)
        hidden.end()
        #expect(hidden.ended.isEmpty)
    }

    @Test func aCardSaysItIsOutOfSightAndShowsThePicture() async throws {
        var questions: [Question] = []
        let hands = hands {
            questions.append($0)
            return false
        }
        let image = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())
        hands.photograph = { _, _, _ in MaskedPicture(image: image, area: CGRect(x: 0, y: 0, width: 4, height: 4)) }
        let request = hands.begin()
        _ = try await hands.permit(.open("~/Downloads/x"), nil, AppContext(name: "x", bundleID: nil), says: "open", outOfSight: .current, for: request)
        #expect(questions.first?.isOutOfSight == true && questions.first?.picture?.isEmpty == false)
    }

    @Test func theGateJudgesItLikeAnyOpenAndOffLimitsStaysSo() async throws {
        var questions: [Question] = []
        let hands = hands {
            questions.append($0)
            return false
        }
        let request = hands.begin()
        // What asks in sight asks out of sight.
        guard case .failed = try await hands.openHidden("~/Downloads/x", for: request) else { return #expect(Bool(false)) }
        guard case .failed = try await hands.open("~/Downloads/x", show: false, doubt: nil, for: request) else { return #expect(Bool(false)) }
        #expect(questions.map(\.why) == ["it opens a file or folder", "it opens a file or folder"])
        for name in ["Passwords", "System Settings"] {
            guard case .failed(let why) = try await hands.openHidden(name, for: request) else { return #expect(Bool(false), "\(name)") }
            #expect(why.hasPrefix("not allowed"), "\(name): \(why)")
        }
        // From outside, what starts automation stays refused.
        hands.end()
        let outside = try #require(hands.beginOutside())
        guard case .failed(let why) = try await hands.openHidden("Shortcuts", for: outside) else { return #expect(Bool(false)) }
        #expect(why.hasPrefix("not allowed"))
        #expect(mac.done.isEmpty)
    }

    @Test func itIsLoggedShownAndRefusedNotDoneInSight() async throws {
        let hands = hands()
        var notes: [StepNote] = []
        hands.onStep = { _, note, isOver in if !isOver { notes.append(note) } }
        var request = hands.begin()
        #expect(try await hands.openHidden("Calculator", for: request) == .done("open Calculator out of sight"))
        #expect(notes.map(\.app) == ["Calculator"] && notes[0].isOutOfSight && notes[0].kind == .open)
        hands.end()
        request = hands.begin()
        hidden.isAllowed = { false }
        guard case .failed(let why) = try await hands.openHidden("Calculator", for: request) else { return #expect(Bool(false)) }
        #expect(why.contains("switched off") && why.contains("not opened in sight"))
    }
}
