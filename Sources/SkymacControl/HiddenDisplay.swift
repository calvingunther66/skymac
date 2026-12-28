import AppKit
import FreefallClient
import RecorderShared
import SkymacCore

/// What skymac works in out of sight, while it does.
public struct HiddenWork: Equatable, Sendable {
    public let app: String
    public let bundleID: String
    public let pid: pid_t
    /// The hidden display. Nil for an app that is never shown, which has none.
    public let display: CGDirectDisplayID?
    /// Of that display, in global points. macOS moves it when another hidden display goes. Nil without one.
    public var bounds: CGRect?
}

struct HiddenRefusal: Error { let why: String }

struct HiddenScreen: Equatable {
    let id: CGDirectDisplayID
    let bounds: CGRect
    var isMirrored = false
    /// One of skymac's hidden displays.
    var isOurs = false
}

struct HiddenWindow {
    /// The accessibility element.
    let handle: AnyObject
    var frame: CGRect
    var isFullScreen = false
    var isMinimized = false
    /// Whose it is, for a window of another app.
    var pid: pid_t = 0
}

enum HiddenEvent: Equatable {
    /// Something about a window, an app or a screen, or half a second.
    case changed
    case activated(pid_t)
    /// Nobody can see the screen, memory is short or the display's helper ended: why.
    case gone(String)
    /// macOS says that memory is critically short.
    case short
    /// Time to see where the pointer is.
    case pointer
}

/// The Mac, as far as a hidden display goes. A test brings a pretended one. For the real one, what only reads is
/// in this file, and what acts is in Hands.swift.
@MainActor
protocol HiddenSystem: AnyObject {
    var pressure: Int { get }
    var freeLevel: Int { get }
    var mainDisplay: CGDirectDisplayID { get }
    /// The online ones.
    func screens() -> [HiddenScreen]
    /// Which of skymac's displays this one makes, from 1.
    var serial: UInt32 { get set }
    /// The display with that serial is there, whoever holds it.
    func isThere(_ serial: UInt32) -> Bool
    /// A display with the helper's identity and this serial is there.
    func isHiddenDisplayThere() -> Bool
    func startDisplay() async throws -> CGDirectDisplayID
    var isDisplayHeld: Bool { get }
    /// The helper hides that app before the display goes, should skymac be gone all at once.
    func entrust(_ pid: pid_t)
    func stopDisplay()
    /// Leaves it to the helper, which ends it once nothing of the entrusted app shows on it or the person turned to that app.
    func leaveDisplay()
    func isRunning(_ bundleID: String) -> Bool
    func startTime(_ pid: pid_t) -> Double?
    func isHidden(_ pid: pid_t) -> Bool
    var frontmost: pid_t? { get }
    /// Seconds since the person clicked or used Command-Tab. Moving the mouse or typing does not switch apps.
    var turnedAgo: Double { get }
    /// Whether that app is in front.
    func isFront(_ pid: pid_t) -> Bool
    /// By accessibility, also while the app is hidden.
    func windows(_ pid: pid_t) -> [HiddenWindow]
    /// A window of it shows a file or has text in it. Right after the start that is the person's, such as a draft that came back.
    func holdsWork(_ pid: pid_t) -> Bool
    /// The window list: those that show now, and all there are.
    func shown(_ pid: pid_t) -> [CGRect]
    func listed(_ pid: pid_t) -> [CGRect]
    /// Windows of other apps that show in there.
    func strays(on area: CGRect, except pid: pid_t) -> [HiddenWindow]
    var pointer: CGPoint { get }
    func watch(_ then: @escaping @MainActor (HiddenEvent) -> Void)
    func watchWindows(of pid: pid_t)
    /// Calls `then` whenever that app is unhidden or comes forward, for as long as skymac runs. `unwatch` leaves it.
    func watchShowing(_ pid: pid_t, _ then: @escaping @MainActor () -> Void)
    func unwatch()
    func wait(_ seconds: Double) async
    func pause(_ seconds: Double)

    // What acts. For the Mac, only Hands.swift has these.

    /// Hidden and without activating it.
    func open(_ app: URL) async throws -> pid_t
    /// The same, and without the windows that the person had open the last time.
    func openUnseen(_ app: URL) async throws -> pid_t
    func setHidden(_ pid: pid_t, _ isHidden: Bool)
    /// The app's main window, if it has none. That brings nothing forward.
    func giveMain(_ pid: pid_t)
    func move(_ window: HiddenWindow, to point: CGPoint)
    func bringForward(_ pid: pid_t)
    func warp(to point: CGPoint)
}

/// A pretended Mac with one display needs neither.
extension HiddenSystem {
    var serial: UInt32 { get { 1 } set {} }
    func isThere(_: UInt32) -> Bool { false }
    func isFront(_ pid: pid_t) -> Bool { frontmost == pid }
    var personTurned: Bool { turnedAgo <= 1 }
}

/// One app, worked in out of sight. The rule above all others: none of its windows may show on a display that the person
/// sees, not for a moment. There are two ways. On a display that nobody sees, the app is unhidden only once its windows are
/// confirmed there, and hidden before they go back. Never shown, it is started hidden and skymac never unhides it: it has
/// no display, and `serial` is nil.
@MainActor
public final class HiddenDisplay {
    /// Settings: the person's switch, and why skymac turned it off again.
    public static let key = "worksOutOfSight"
    public static let offBecauseKey = "worksOutOfSightOffBecause"
    /// The second switch, for apps that are on neither list, and what came into sight: a line for each, identifier and version.
    public static let uncheckedKey = "worksOutOfSightUnchecked"
    public static let cameIntoSightKey = "outOfSightCameIntoSight"
    /// Worked in on the hidden display.
    static let apps: Set = ["com.apple.calculator", "com.apple.TextEdit"]
    /// Never shown. Measured: no window of these comes on screen while the app has never been unhidden.
    static let neverShown: Set = [
        "com.apple.Dictionary", "com.apple.Chess", "com.apple.FontBook", "com.apple.grapher", "com.apple.ColorSyncUtility", "com.apple.Numbers",
        "com.apple.Pages", "com.apple.Keynote", "com.apple.Preview", "com.apple.clock", "com.apple.stocks", "com.apple.helpviewer",
        "com.apple.reminders", "com.apple.iCal", "com.apple.AddressBook", "com.apple.freeform", "com.apple.iBooksX", "com.apple.Music",
        "com.apple.weather", "com.apple.Maps", "com.apple.Console",
    ]
    /// Never worked in out of sight, also with the second switch: what runs scripts or changes this Mac.
    private static let never: Set = [
        "com.apple.shortcuts", "com.apple.automator", "com.apple.scripteditor2", "com.apple.systempreferences", "com.apple.systemsettings",
        "com.apple.finder", "com.apple.diskutility", "com.apple.migrateassistant", "com.apple.activitymonitor",
        "com.apple.screensharing", "com.apple.home", "com.apple.folderactionssetup", "com.apple.applescriptutility", "com.apple.directoryutility",
        "co.zeit.hyper", "org.tabby",
    ]
    /// The camera, the microphone or calls.
    private static let listens: Set = [
        "com.apple.facetime", "com.apple.mobilephone", "com.apple.photobooth", "com.apple.voicememos", "com.apple.screencontinuity",
        "com.apple.magnifier", "com.apple.quicktimeplayerx",
    ]
    /// skymac's test app, in a bundle that a test makes.
    static let fixtureID = "dev.skymac.fixture"
    /// Only a test names one.
    var fixture: URL?

    public var isAllowed: () -> Bool = { false }
    /// Where the second switch and what came into sight are kept. Without it, only the two lists count.
    public var defaults: UserDefaults?
    /// Where the note for after a crash is. It holds no titles.
    public var noteURL: URL?
    /// Work began, or ended and why.
    public var onChange: (HiddenWork?, String?) -> Void = { _, _ in }
    /// The checks failed twice in a row, so it is to be switched off.
    public var onGivenUp: (String) -> Void = { _ in }
    public private(set) var work: HiddenWork?
    // With several tasks, `Hands.prepare` sets these. See `Tasks.swift`.
    /// The serial for the next display. Nil if there is no free place.
    var seat: () -> UInt32? = { 1 }
    /// The least `freeLevel` to start.
    var needs: () -> Int = { 25 }
    /// Apps that other tasks work in. Their windows are not moved.
    var spared: () -> Set<pid_t> = { [] }
    /// Whether another app may be worked in, where no serial says so.
    var hasPlace: () -> Bool = { true }
    /// Whether this one is to go now that memory is critically short.
    var yields: () -> Bool = { true }
    /// A display of this one came or went, or was moved.
    var onScreens: () -> Void = {}
    /// The serial that was just let go of, and whether it was left to its helper.
    var onReleased: (UInt32, Bool) -> Void = { _, _ in }
    /// Where failed checks are counted, if not here: one count for all displays.
    weak var tally: HiddenDisplay?
    /// The order in which they started.
    var order = 0
    /// Of the display, while there is a run that has one.
    var serial: UInt32? { run?.serial }
    /// An app is worked in, or one is being started.
    var isUp: Bool { run != nil }
    var isNeverShown: Bool { run.map { $0.serial == nil } ?? false }
    var frontmost: pid_t? { system.frontmost }
    /// What skymac started without ever showing it. It may be worked in again while nothing has shown it. `isChecked`: it
    /// opened no document of the person's when it started.
    private var mine: [String: (pid: pid_t, started: Double, isChecked: Bool)] = [:]
    /// When skymac itself last brought something forward for the person. Kept by the `tally`.
    var opened: ContinuousClock.Instant?
    /// For the log: work in an app that is never shown ended, or that app is not used again.
    var note: (_ app: String, _ what: String) -> Void = { _, _ in }
    /// What was worked in and ended before the request did, and why. All of them, as each is still running hidden.
    private(set) var ended: [pid_t: String] = [:]
    /// A step in the hidden app is under way. An app that comes forward then, or soon after, is taken to do so because of it.
    var isStepping = false { didSet { if isStepping { began = .now } else { stepped = .now } } }
    var settle = Duration.seconds(2)
    private var stepped: ContinuousClock.Instant?
    /// When the latest step began, or the start of an app that is never shown.
    private var began: ContinuousClock.Instant?

    private final class Run {
        let name: String
        let bundleID: String
        let main: CGDirectDisplayID
        /// Nil for an app that is never shown.
        let serial: UInt32?
        /// The person's screens, without skymac's hidden ones.
        let screens: [HiddenScreen]
        /// Of an app that is never shown, as it is in the list of what came into sight.
        var version = ""
        /// The person may have asked to see it, so it is not held against the app.
        var isSpared = false
        var display: CGDirectDisplayID?
        var bounds = CGRect.null
        var pid: pid_t?
        var started = 0.0
        /// Where each window was first.
        var homes: [(handle: AnyObject, frame: CGRect)] = []
        var isPlaced = false
        init(_ name: String, _ bundleID: String, main: CGDirectDisplayID = 0, serial: UInt32? = nil, screens: [HiddenScreen] = []) {
            (self.name, self.bundleID, self.main, self.serial, self.screens) = (name, bundleID, main, serial, screens)
        }
    }

    private struct Note: Codable {
        let bundleID: String
        let pid: pid_t
        let started: Double
        let frames: [CGRect]
    }

    let system: any HiddenSystem
    private var run: Run?
    private var failures = 0
    private var pointer = CGPoint.zero

    init(system: any HiddenSystem) { self.system = system }

    /// Also while it starts.
    var pid: pid_t? { run?.pid }

    func isWorking(in bundleID: String) -> Bool { run?.bundleID == bundleID }

    // MARK: Start

    /// Throws why not, and then nothing shows. `goesOn`: whether the request that asked still may.
    func start(name: String, app url: URL, bundleID: String, goesOn: @escaping @MainActor () -> Bool) async throws -> pid_t {
        func refuse(_ why: String) -> HiddenRefusal { HiddenRefusal(why: why) }
        guard isAllowed() else { throw refuse("working out of sight is switched off. Only the person can turn it on, in skymac's Settings under Safety") }
        let way = try way(name: name, app: url, bundleID: bundleID)
        guard run == nil else { throw refuse("an app is already worked in out of sight, and there is only one such place") }
        guard system.pressure == 1, system.freeLevel >= needs() else { throw refuse("this Mac is short of memory") }
        if way == .neverShown { return try await startUnseen(name: name, app: url, bundleID: bundleID, goesOn: goesOn) }
        // One that just ended takes a moment to go.
        for _ in 0..<20 {
            if let serial = seat() {
                system.serial = serial
                if !system.isHiddenDisplayThere() { break }
            }
            await system.wait(0.05)
        }
        // Nothing waits from here until the run is set, so that no other task takes the same place.
        guard let serial = seat() else { throw refuse("there is no free place for another hidden display") }
        system.serial = serial
        guard !system.isHiddenDisplayThere() else { throw refuse("a hidden display is there already") }
        guard !system.isRunning(bundleID) else { throw refuse("\(name) is running already, and skymac does not move the person's windows") }
        let screens = system.screens()
        guard !screens.contains(where: \.isMirrored) else { throw refuse("the screens are mirrored") }
        guard run == nil, goesOn() else { throw refuse("this request is over") }

        let run = Run(name, bundleID, main: system.mainDisplay, serial: serial, screens: screens.filter { !$0.isOurs })
        self.run = run
        pointer = system.pointer
        system.watch { [weak self] in self?.handle($0) }
        do {
            return try await begin(run, url, goesOn: goesOn)
        } catch {
            if self.run === run { end(.failed) }
            throw error as? HiddenRefusal ?? refuse("it could not be started out of sight (\(error.localizedDescription))")
        }
    }

    private func begin(_ run: Run, _ url: URL, goesOn: @MainActor () -> Bool) async throws -> pid_t {
        func still() throws {
            guard self.run === run, goesOn() else { throw HiddenRefusal(why: run.pid.flatMap { ended[$0] } ?? "it was ended before it began") }
        }
        onScreens()
        let display = try await system.startDisplay()
        onScreens()
        try still()
        run.display = display
        for _ in 0..<100 where !isAsBefore(run) {
            await system.wait(0.05)
            try still()
        }
        guard isAsBefore(run), let bounds = system.screens().first(where: { $0.id == display })?.bounds else {
            throw failCheck("macOS did not leave the person's screens as they were")
        }
        run.bounds = bounds

        guard !system.isRunning(run.bundleID) else { throw HiddenRefusal(why: "\(run.name) is running already") }
        let asked = Date.now.timeIntervalSince1970
        let pid = try await system.open(url)
        let started = system.startTime(pid)
        // One that ran before is the person's, and stays as it is.
        guard let started, started > asked - 2 else { throw HiddenRefusal(why: "\(run.name) is running already") }
        guard self.run === run, goesOn() else {
            system.setHidden(pid, true)
            try still()
            return pid
        }
        (run.pid, run.started) = (pid, started)
        system.entrust(pid)
        system.watchWindows(of: pid)

        func unseen() throws {
            guard system.shown(pid).isEmpty else {
                system.setHidden(pid, true)
                throw HiddenRefusal(why: "\(run.name) did not start hidden")
            }
        }
        var windows: [HiddenWindow] = []
        for attempt in 0..<100 {
            try unseen()
            windows = system.windows(pid)
            if !windows.isEmpty { break }
            // TextEdit makes its first window only when it is opened once more.
            if attempt == 30, try await system.open(url) != pid { throw HiddenRefusal(why: "a second copy of \(run.name) started") }
            await system.wait(0.05)
            try still()
        }
        guard !windows.isEmpty else { throw HiddenRefusal(why: "\(run.name) opened no window") }
        try unseen()
        guard system.isHidden(pid) else {
            system.setHidden(pid, true)
            throw HiddenRefusal(why: "\(run.name) did not start hidden")
        }
        guard !system.holdsWork(pid) else { throw HiddenRefusal(why: "\(run.name) opened a document of the person's") }
        guard !windows.contains(where: { $0.isFullScreen || $0.isMinimized }) else { throw HiddenRefusal(why: "a window of \(run.name) is in full screen or minimised") }

        run.homes = windows.map { ($0.handle, $0.frame) }
        writeNote(run)
        // Another hidden display that comes or goes meanwhile moves this one. Then the app is hidden and placed once more.
        var again = 2
        placing: while true {
            let place = whereItIs(run)
            guard self.place(run) else {
                if again > 0, whereItIs(run) != place { again -= 1; continue }
                throw failCheck("the window could not be confirmed on the hidden display")
            }
            try unseen()
            system.setHidden(pid, false)
            for _ in 0..<40 {
                let shown = system.shown(pid)
                let hasMoved = whereItIs(run) != place
                guard !hasMoved, shown.allSatisfy({ isAway($0, run) }) else {
                    hide(pid)
                    guard again > 0, hasMoved else { throw failCheck("a window did not stay on the hidden display") }
                    again -= 1
                    try still()
                    continue placing
                }
                if !shown.isEmpty { break placing }
                await system.wait(0.05)
                try still()
            }
            break
        }
        guard !system.shown(pid).isEmpty else { throw failCheck("the window did not show on the hidden display") }
        // One that started hidden has none, and then no field of it can take the cursor.
        system.giveMain(pid)
        (tally ?? self).failures = 0
        let work = HiddenWork(app: run.name, bundleID: run.bundleID, pid: pid, display: display, bounds: run.bounds)
        self.work = work
        stepped = .now
        onChange(work, nil)
        return pid
    }

    // MARK: Which way

    enum Way { case display, neverShown }

    /// How that app is worked in out of sight, or why it is not.
    func way(name: String, app url: URL, bundleID: String) throws(HiddenRefusal) -> Way {
        if Self.apps.contains(bundleID) || bundleID == Self.fixtureID && url == fixture { return .display }
        if Self.neverShown.contains(bundleID) { return .neverShown }
        func no(_ why: String) -> HiddenRefusal { HiddenRefusal(why: why) }
        let (id, app) = (bundleID.lowercased(), AppContext(name: name, bundleID: bundleID))
        if Gate.isBrowser(app) { throw no("skymac does not work in a web browser out of sight") }
        if Gate.holdsSecrets(bundleID) { throw no("skymac does not work in a password manager or a password prompt out of sight") }
        if Gate.holdsTerminal(app) { throw no("skymac does not work in a terminal, or in an editor with one, out of sight") }
        if Self.never.contains(id) || Gate.startsAutomation(app) != nil {
            throw no("\(name) can run scripts, change this Mac or reach other devices, so skymac does not work in it out of sight")
        }
        let info = Self.info(of: url)
        let listens = info?["NSCameraUsageDescription"] != nil || info?["NSMicrophoneUsageDescription"] != nil
        if Self.listens.contains(id) || listens { throw no("\(name) can use the camera, the microphone or calls, so skymac does not work in it out of sight") }
        guard defaults?.bool(forKey: Self.uncheckedKey) == true else {
            throw no(
                "skymac has not checked \(name). Out of sight it works in Calculator, TextEdit and apps such as Dictionary, Preview, Numbers and Calendar. The person can let it try others in Settings under Safety")
        }
        return .neverShown
    }

    /// Read from the disk each time. An iPhone or iPad app has it in a wrapped bundle.
    private static func info(of app: URL) -> NSDictionary? {
        if let info = NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist")) { return info }
        let wrapper = app.appending(path: "Wrapper")
        let inside = (try? FileManager.default.contentsOfDirectory(atPath: wrapper.path))?.first { $0.hasSuffix(".app") }
        return inside.flatMap { NSDictionary(contentsOf: wrapper.appending(path: "\($0)/Info.plist")) }
    }

    private static func version(of app: URL) -> String {
        let info = info(of: app)
        return "\(info?["CFBundleShortVersionString"] as? String ?? "") \(info?["CFBundleVersion"] as? String ?? "")"
    }

    private var cameIntoSight: [String] { defaults?.string(forKey: Self.cameIntoSightKey)?.split(separator: "\n").map(String.init) ?? [] }

    /// That version of that app is not worked in again, and what runs of it is no longer skymac's.
    private func record(_ run: Run) {
        (tally ?? self).mine[run.bundleID] = nil
        let line = "\(run.bundleID) \(run.version)"
        guard !cameIntoSight.contains(line) else { return }
        defaults?.set((cameIntoSight + [line]).joined(separator: "\n"), forKey: Self.cameIntoSightKey)
        note(run.name, "a window came into sight, so this version is not used again")
    }

    // MARK: Never shown

    private func startUnseen(name: String, app url: URL, bundleID: String, goesOn: @escaping @MainActor () -> Bool) async throws -> pid_t {
        func refuse(_ why: String) -> HiddenRefusal { HiddenRefusal(why: why) }
        let version = Self.version(of: url)
        guard !cameIntoSight.contains("\(bundleID) \(version)") else {
            throw refuse("a window of \(name) once came into sight while skymac worked in it, so this version of it is not used again")
        }
        // One that skymac started, the same process, still hidden and with nothing shown.
        let own = (tally ?? self).mine[bundleID].flatMap { own in
            system.startTime(own.pid) == own.started && system.isHidden(own.pid) && system.shown(own.pid).isEmpty ? own : nil
        }
        guard own != nil || !system.isRunning(bundleID) else { throw refuse("\(name) is running already, and skymac does not take over the person's apps") }
        guard hasPlace() else { throw refuse("there is no free place for another task") }
        guard goesOn() else { throw refuse("this request is over") }

        let run = Run(name, bundleID)
        run.version = version
        self.run = run
        began = .now
        system.watch { [weak self] in self?.handle($0) }
        do {
            return try await beginUnseen(run, url, own: own, goesOn: goesOn)
        } catch {
            if self.run === run { end(.failed) }
            throw error as? HiddenRefusal ?? refuse("it could not be started out of sight (\(error.localizedDescription))")
        }
    }

    /// Nothing here unhides or activates it.
    private func beginUnseen(_ run: Run, _ url: URL, own: (pid: pid_t, started: Double, isChecked: Bool)?, goesOn: @MainActor () -> Bool) async throws -> pid_t {
        func still() throws {
            guard self.run === run, goesOn() else { throw HiddenRefusal(why: run.pid.flatMap { ended[$0] } ?? "it was ended before it began") }
        }
        let pid: pid_t
        if let own {
            (pid, run.pid, run.started) = (own.pid, own.pid, own.started)
        } else {
            let asked = Date.now.timeIntervalSince1970
            pid = try await system.openUnseen(url)
            // One that ran before is the person's, and stays as it is.
            guard let started = system.startTime(pid), started > asked - 2 else { throw HiddenRefusal(why: "\(run.name) is running already") }
            // It is skymac's from here, also if the start is ended.
            let (keeper, bundleID) = (tally ?? self, run.bundleID)
            keeper.mine[bundleID] = (pid, started, false)
            keeper.system.watchShowing(pid) { [weak keeper] in
                if keeper?.mine[bundleID]?.pid == pid { keeper?.mine[bundleID] = nil }
            }
            guard self.run === run, goesOn() else {
                system.setHidden(pid, true)
                try still()
                return pid
            }
            (run.pid, run.started) = (pid, started)
        }
        system.watchWindows(of: pid)

        func unseen(orHidden: Bool = false) throws {
            if !system.shown(pid).isEmpty || orHidden && !system.isHidden(pid) { surfaced(run, isFront: system.isFront(pid)) }
            try still()
        }
        // It may have none, and can then be given one by New.
        for _ in 0..<100 {
            try unseen()
            if !system.windows(pid).isEmpty { break }
            await system.wait(0.05)
            try still()
        }
        try unseen(orHidden: true)
        // Right after the start a document or a text is the person's. Later it is what skymac did there.
        guard own?.isChecked == true || !system.holdsWork(pid) else {
            (tally ?? self).mine[run.bundleID] = nil
            throw HiddenRefusal(why: "\(run.name) opened a document of the person's")
        }
        (tally ?? self).mine[run.bundleID]?.isChecked = true
        guard !system.windows(pid).contains(where: { $0.isFullScreen || $0.isMinimized }) else { throw HiddenRefusal(why: "a window of \(run.name) is in full screen or minimised") }
        system.giveMain(pid)
        try unseen(orHidden: true)

        ended[pid] = nil
        let work = HiddenWork(app: run.name, bundleID: run.bundleID, pid: pid, display: nil, bounds: nil)
        self.work = work
        stepped = .now
        onChange(work, nil)
        return pid
    }

    private var isSettled: Bool { !isStepping && (stepped.map { $0.duration(to: .now) >= settle } ?? true) }

    /// The person clicked or used Command-Tab just now, and not before the latest step began, as on the card for it.
    private var turnedSinceStep: Bool {
        guard system.personTurned else { return false }
        return began.map { .seconds(system.turnedAgo) <= $0.duration(to: .now) } ?? true
    }

    /// Something of an app that is never shown is in sight, or it is no longer hidden. It stays there only if the person surely
    /// turned to it. Otherwise it is hidden at once. It is not used again, unless the person may have asked for it: it came
    /// forward after a click of theirs, and no step was under way.
    private func surfaced(_ run: Run, isFront: Bool) {
        let mayBeAsked = isFront && !isStepping && turnedSinceStep
        if mayBeAsked, work != nil, isSettled { return end(.activated) }
        if mayBeAsked {
            run.isSpared = true
            (tally ?? self).mine[run.bundleID] = nil
        } else {
            record(run)
        }
        end(.lost("a window of \(run.name) came into sight"))
    }

    /// `sweep`, for an app that is never shown.
    private func look(_ run: Run) {
        guard let pid = run.pid else { return }
        // None of its windows counts as open. One that quits after its last window does so when a sheet comes up.
        guard system.startTime(pid) == run.started else { return end(.lost("the app quit, as some do when they open a sheet out of sight")) }
        let isFront = system.isFront(pid)
        // While it starts it may not yet say that it is hidden.
        if !system.shown(pid).isEmpty || work != nil && (isFront || !system.isHidden(pid)) { return surfaced(run, isFront: isFront) }
        if work != nil, system.windows(pid).contains(where: \.isMinimized) { return end(.lost("a window was minimised")) }
        if system.pressure >= 4, yields() { end(.lost("this Mac is short of memory")) }
    }

    /// After a step in an app that is never shown: a link or a button may bring another app forward, which cannot be known
    /// before. Why the work has ended, if it has.
    func lookAfterStep(front before: pid_t?) async -> String? {
        guard let run, run.serial == nil, let pid = run.pid else { return nil }
        // An app takes a moment to come forward.
        await system.wait(0.25)
        guard self.run === run else { return ended[pid] }
        if let now = system.frontmost, now != before, now != pid, now != getpid(), !turnedSinceStep {
            end(.lost("another app came forward"))
        } else {
            sweep()
        }
        return ended[pid]
    }

    private func failCheck(_ why: String) -> HiddenRefusal {
        let tally = tally ?? self
        tally.failures += 1
        if tally.failures >= 2 {
            tally.failures = 0
            tally.onGivenUp(why)
        }
        return HiddenRefusal(why: why)
    }

    // MARK: While it is up

    /// The person's screens are what they were, and the hidden one is there beside them. Other hidden ones may come and go.
    private func isAsBefore(_ run: Run) -> Bool {
        let now = system.screens()
        let others = now.filter { $0.id != run.display && !$0.isOurs }
        return system.mainDisplay == run.main && now.contains { $0.id == run.display } && !now.contains(where: \.isMirrored)
            && others.sorted { $0.id < $1.id }.map(\.bounds) == run.screens.sorted { $0.id < $1.id }.map(\.bounds)
    }

    /// Where its display is now. macOS moves it when another one comes or goes.
    private func whereItIs(_ run: Run) -> CGRect {
        if let bounds = system.screens().first(where: { $0.id == run.display })?.bounds { run.bounds = bounds }
        return run.bounds
    }

    /// On the hidden display and on no other.
    private func isAway(_ frame: CGRect, _ run: Run) -> Bool {
        run.bounds.intersects(frame) && !run.screens.contains { $0.bounds.intersects(frame) }
    }

    private func isAway(_ windows: [HiddenWindow], _ run: Run) -> Bool { windows.allSatisfy { $0.isMinimized || isAway($0.frame, run) } }

    /// Moves the windows of the hidden app there. True once accessibility and the window list both have them there.
    private func place(_ run: Run) -> Bool {
        guard let pid = run.pid else { return false }
        run.isPlaced = true
        for (index, window) in system.windows(pid).enumerated() where !isAway(window.frame, run) {
            if !run.homes.contains(where: { CFEqual($0.handle, window.handle) }) { run.homes.append((window.handle, window.frame)) }
            let step = CGFloat(40 + 30 * (index % 5))
            system.move(window, to: CGPoint(x: run.bounds.minX + step, y: run.bounds.minY + step))
        }
        for attempt in 0..<20 {
            if attempt > 0 { system.pause(0.05) }
            let windows = system.windows(pid)
            let listed = system.listed(pid)
            if !windows.isEmpty, isAway(windows, run),
                windows.allSatisfy({ window in listed.contains { Hands.isSame($0, window.frame) } })
            {
                return true
            }
        }
        return false
    }

    /// Hides it, and waits until nothing of it shows. macOS goes on drawing a sheet, so it does not wait long for that.
    private func hide(_ pid: pid_t) {
        for attempt in 0..<40 {
            if attempt % 10 == 0 { system.setHidden(pid, true) }
            if system.isHidden(pid), system.shown(pid).isEmpty || attempt > 12 { return }
            system.pause(0.025)
        }
    }

    private func handle(_ event: HiddenEvent) {
        guard let run else { return }
        switch event {
        case .changed: sweep()
        case .activated(let pid):
            if pid == run.pid { return run.serial == nil ? surfaced(run, isFront: true) : cameForward() }
            // Soon after a step it is taken to be because of it.
            if run.serial == nil, work != nil, !isSettled, pid != getpid(), !turnedSinceStep, !openedSinceStep { return end(.lost("another app came forward")) }
            sweep()
        case .gone(let why): end(.lost(why))
        case .short: if yields() { end(.lost("this Mac is short of memory")) }
        case .pointer:
            // Without a display the pointer is left alone, and this is when its windows are looked for.
            if run.serial == nil {
                if let pid = run.pid, !system.shown(pid).isEmpty { surfaced(run, isFront: system.isFront(pid)) }
                return
            }
            guard !run.bounds.isNull else { return }
            let now = system.pointer
            // A place on another hidden display is not one to send it back to.
            if run.bounds.contains(now) { system.warp(to: pointer) } else if run.screens.contains(where: { $0.bounds.contains(now) }) { pointer = now }
        }
    }

    /// Another request's open, or the person's own in the front, since the latest step here.
    private var openedSinceStep: Bool {
        guard !isStepping, let opened = (tally ?? self).opened, let stepped else { return false }
        return opened > stepped
    }

    /// In sight only if the person surely asked for it. If in doubt it ends hidden.
    private func cameForward() {
        end(work != nil && isSettled && system.personTurned ? .activated : .lost("the app came forward by itself"))
    }

    /// At every event, twice a second and before each step: all is as it has to be, or it goes home and ends.
    func sweep() {
        if let run, run.serial == nil { return look(run) }
        guard let run, run.display != nil, !run.bounds.isNull else { return }
        guard system.isDisplayHeld else { return end(.lost("the hidden display went away")) }
        guard isAsBefore(run) else { return end(.lost("the screens changed")) }
        // macOS moves a hidden display when another one goes. Its windows go by where it is now.
        if let bounds = system.screens().first(where: { $0.id == run.display })?.bounds, bounds != run.bounds {
            run.bounds = bounds
            work?.bounds = bounds
            onScreens()
        }
        // Short of memory: 1 is normal, 2 a warning and 4 critical. A small Mac is at 2 often, which only keeps new work from starting.
        guard system.pressure < 4 || !yields() else { return end(.lost("this Mac is short of memory")) }
        guard let pid = run.pid else { return }
        guard system.startTime(pid) == run.started else { return end(.lost("the app quit")) }
        if work != nil {
            if system.frontmost == pid { return cameForward() }
            // It would leave a thumbnail in the Dock, which is on the person's screen.
            if system.windows(pid).contains(where: \.isMinimized) { return end(.lost("a window was minimised")) }
            // A new window or a sheet may have opened in sight.
            if !system.shown(pid).allSatisfy({ isAway($0, run) }) || !isAway(system.windows(pid), run) {
                hide(pid)
                show(run, pid)
            }
        }
        guard self.run === run else { return }
        // macOS may open another app's window there.
        for window in system.strays(on: run.bounds, except: pid) where !spared().contains(window.pid) { system.move(window, to: onMain(run, window.frame).origin) }
        handle(.pointer)
    }

    /// Hidden before this. Shown only with all of its windows on the hidden display, or else it ends.
    private func show(_ run: Run, _ pid: pid_t) {
        guard system.windows(pid).isEmpty || place(run) else { return end(.lost("a window could not be kept on the hidden display")) }
        system.setHidden(pid, false)
        guard system.shown(pid).allSatisfy({ isAway($0, run) }) else { return end(.lost("a window could not be kept on the hidden display")) }
        system.giveMain(pid)
    }

    /// The frame, if it is on the main display, or else in its middle.
    private func onMain(_ run: Run, _ frame: CGRect) -> CGRect {
        guard let main = run.screens.first(where: { $0.id == run.main })?.bounds else { return frame }
        if main.contains(frame.origin) { return frame }
        let origin = CGPoint(x: main.minX + max((main.width - frame.width) / 2, 0), y: main.minY + max((main.height - frame.height) / 2, 30))
        return CGRect(origin: origin, size: frame.size)
    }

    // MARK: End

    enum Ending {
        /// The request is over, or Stop.
        case over
        /// Something that does not let it go on: why.
        case lost(String)
        /// The person turned to the app, so its windows come home in sight.
        case activated
        /// Bring it here.
        case bring
        /// It never began.
        case failed
    }

    /// Ends what runs, if anything does: the app is hidden, its windows go to where they were first, then the display goes.
    /// The app is never quit, and only shown if the person asked for it.
    func end(_ how: Ending = .over) {
        if case .over = how { ended = [:] }
        guard let run else { return }
        self.run = nil
        let wasWorking = work != nil
        work = nil
        system.unwatch()
        let pid = run.pid.flatMap { system.startTime($0) == run.started ? $0 : nil }
        // Something of it still shows there, and would jump to the person's screen with the display's end.
        var stays = false
        if let pid {
            if run.serial == nil {
                switch how {
                // The person sees it, so it is theirs now.
                case .activated, .bring: (tally ?? self).mine[run.bundleID] = nil
                default: if !run.isSpared, !system.shown(pid).isEmpty { record(run) }
                }
            }
            if case .activated = how {} else { hide(pid) }
            switch how {
            case .activated, .bring: break
            default: stays = run.serial != nil && system.isDisplayHeld && !system.shown(pid).isEmpty
            }
            if run.isPlaced, !stays {
                for window in system.windows(pid) {
                    let first = run.homes.first { CFEqual($0.handle, window.handle) }?.frame
                    system.move(window, to: onMain(run, first ?? window.frame).origin)
                }
            }
        }
        if let serial = run.serial {
            if stays { system.leaveDisplay() } else { system.stopDisplay() }
            onReleased(serial, stays)
            onScreens()
            if let noteURL = noteFile(serial) { try? FileManager.default.removeItem(at: noteURL) }
        }
        let why =
            switch how {
            case .over, .failed: "it ended"
            case .lost(let why): why
            case .activated: "the person turned to the app"
            case .bring: "the person chose Bring it here"
            }
        if case .bring = how, let pid {
            system.setHidden(pid, false)
            system.bringForward(pid)
        }
        switch how {
        case .over: break
        default: if let pid { ended[pid] = why }
        }
        if run.serial == nil, case .lost = how { note(run.name, why) }
        if wasWorking { onChange(nil, why) }
    }

    /// The person's "Bring it here".
    public func bringHere() { end(.bring) }

    /// The switch went off, as by Reset All.
    public func switchedOff() { end(.lost("working out of sight was switched off")) }

    // MARK: After a crash

    /// Each display has a note of its own.
    private func noteFile(_ serial: UInt32) -> URL? {
        guard let noteURL, serial > 1 else { return noteURL }
        return noteURL.deletingPathExtension().appendingPathExtension("\(serial).json")
    }

    private func writeNote(_ run: Run) {
        guard let serial = run.serial, let noteURL = noteFile(serial), let pid = run.pid else { return }
        let note = Note(bundleID: run.bundleID, pid: pid, started: run.started, frames: run.homes.map(\.frame))
        try? JSONEncoder().encode(note).write(to: noteURL, options: .atomic)
    }

    /// At the start of skymac: the display is gone with the last one, and macOS put the windows where it liked.
    /// Only the same process gets them back where they were. It is neither shown nor hidden.
    public func bringHomeAfterCrash() {
        for serial in 1...UInt32(Hands.mostTasks) {
            system.serial = serial
            // After a crash the display is gone. While it is there, the skymac that wrote the note still works in that app.
            guard !system.isHiddenDisplayThere(), let noteURL = noteFile(serial), let data = try? Data(contentsOf: noteURL) else { continue }
            defer { try? FileManager.default.removeItem(at: noteURL) }
            guard let note = try? JSONDecoder().decode(Note.self, from: data), system.startTime(note.pid) == note.started else { continue }
            for (window, frame) in zip(system.windows(note.pid), note.frames) { system.move(window, to: frame.origin) }
        }
    }
}

/// The real Mac, as far as reading it goes. `Hands` adds what acts.
@MainActor
class MacScreens {
    private var helper: Process?
    private var input: Pipe?
    private var then: (@MainActor (HiddenEvent) -> Void)?
    private var observers: [(NotificationCenter, any NSObjectProtocol)] = []
    private var showing: [any NSObjectProtocol] = []
    private var timers: [Timer] = []
    private var memory: (any DispatchSourceMemoryPressure)?
    private var windowObserver: AXObserver?

    /// In the app's bundle. A test names the one it built.
    var program = Bundle.main.bundleURL.appending(path: "Contents/Library/Helpers/skymac-display")

    private func number(_ name: String) -> Int {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname(name, &value, &size, nil, 0) == 0 ? Int(value) : -1
    }

    var pressure: Int { number("kern.memorystatus_vm_pressure_level") }
    var freeLevel: Int { number("kern.memorystatus_level") }
    var mainDisplay: CGDirectDisplayID { CGMainDisplayID() }

    private var online: [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        CGGetOnlineDisplayList(32, &ids, &count)
        return Array(ids.prefix(Int(count)))
    }

    func screens() -> [HiddenScreen] {
        online.map { HiddenScreen(id: $0, bounds: CGDisplayBounds($0), isMirrored: CGDisplayIsInMirrorSet($0) != 0, isOurs: SeenScreens.isHidden($0)) }
    }

    var serial: UInt32 = 1
    func isThere(_ serial: UInt32) -> Bool { online.contains { SeenScreens.isHidden($0) && CGDisplaySerialNumber($0) == serial } }
    func isHiddenDisplayThere() -> Bool { isThere(serial) }

    var isDisplayHeld: Bool { helper?.isRunning == true }

    func startDisplay() async throws -> CGDirectDisplayID {
        let helper = Process()
        let (input, output) = (Pipe(), Pipe())
        helper.executableURL = program
        helper.arguments = ["\(serial)"]
        helper.standardInput = input
        helper.standardOutput = output
        helper.standardError = FileHandle.nullDevice
        helper.terminationHandler = { [weak self] ended in
            let pid = ended.processIdentifier
            Task { @MainActor in
                if let self, self.helper?.processIdentifier == pid { self.then?(.gone("the hidden display's helper ended")) }
            }
        }
        try helper.run()
        // Writing to one that is gone must not end skymac.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        (self.helper, self.input) = (helper, input)
        // Without an answer it is ended, and the read ends with it.
        let late = Task.detached { [pid = helper.processIdentifier] in
            try await Task.sleep(for: .seconds(5))
            kill(pid, SIGTERM)
        }
        let reader = output.fileHandleForReading
        let data = await away { reader.availableData }
        late.cancel()
        let line = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = CGDirectDisplayID(line) { return id }
        throw HiddenRefusal(why: line.hasPrefix("error: ") ? String(line.dropFirst(7)) : "the hidden display did not come in time")
    }

    func entrust(_ pid: pid_t) { try? input?.fileHandleForWriting.write(contentsOf: Data("\(pid)\n".utf8)) }

    /// As if skymac were gone all at once. For the live test.
    func dropDisplay() { try? input?.fileHandleForWriting.close() }

    func leaveDisplay() {
        dropDisplay()
        (helper, input) = (nil, nil)
    }

    /// Its input closes, and it ends. What was entrusted to it is no longer its to hide.
    func stopDisplay() {
        entrust(0)
        try? input?.fileHandleForWriting.close()
        (helper, input) = (nil, nil)
    }

    func isRunning(_ bundleID: String) -> Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty }

    func startTime(_ pid: pid_t) -> Double? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0, Int32(info.kp_proc.p_stat) != SZOMB else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        return Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000
    }

    /// The app's own answer. NSRunningApplication only learns of it once the run loop turns.
    func isHidden(_ pid: pid_t) -> Bool {
        AXNode.application(pid: pid).attr(kAXHiddenAttribute) as? Bool ?? NSRunningApplication(processIdentifier: pid)?.isHidden ?? false
    }

    var frontmost: pid_t? { NSWorkspace.shared.frontmostApplication?.processIdentifier }

    private var isSwitching = false
    private var switched = -Double.infinity

    /// Command-Tab is over only when Command is let go, and only then does the app come forward. So it is looked for all the time.
    private func noteSwitching() {
        let isCommand = CGEventSource.flagsState(.hidSystemState).contains(.maskCommand)
        if isCommand, CGEventSource.keyState(.hidSystemState, key: 48) { isSwitching = true }
        if isSwitching { switched = ProcessInfo.processInfo.systemUptime }
        if !isCommand { isSwitching = false }
    }

    var turnedAgo: Double {
        noteSwitching()
        let clicks = [CGEventType.leftMouseDown, .leftMouseUp].map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }
        return min(clicks.min() ?? .infinity, ProcessInfo.processInfo.systemUptime - switched)
    }

    /// The app's own answer, as for `isHidden`: NSWorkspace can learn of it later than the window list shows the window.
    func isFront(_ pid: pid_t) -> Bool { AXNode.application(pid: pid).attr(kAXFrontmostAttribute) as? Bool ?? (frontmost == pid) }

    func windows(_ pid: pid_t) -> [HiddenWindow] {
        AXNode.application(pid: pid).windows.compactMap { node in
            node.frame.map {
                HiddenWindow(handle: node.element, frame: $0, isFullScreen: node.attr("AXFullScreen") as? Bool == true, isMinimized: node.attr(kAXMinimizedAttribute) as? Bool == true)
            }
        }
    }

    func holdsWork(_ pid: pid_t) -> Bool {
        func hasText(_ node: AXNode, _ depth: Int) -> Bool {
            if node.role == "AXTextArea" { return node.string(kAXValueAttribute)?.isEmpty == false }
            return depth < 4 && node.children.contains { hasText($0, depth + 1) }
        }
        return AXNode.application(pid: pid).windows.contains { $0.string(kAXDocumentAttribute)?.isEmpty == false || hasText($0, 0) }
    }

    private func list(_ options: CGWindowListOption) -> [(pid: pid_t, layer: Int, frame: CGRect)] {
        let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.compactMap { window in
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t, let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                let frame = CGRect(dictionaryRepresentation: bounds), window[kCGWindowAlpha as String] as? Double != 0, frame.width > 1, frame.height > 1
            else { return nil }
            return (pid, window[kCGWindowLayer as String] as? Int ?? 0, frame)
        }
    }

    func shown(_ pid: pid_t) -> [CGRect] { list([.optionOnScreenOnly]).filter { $0.pid == pid }.map(\.frame) }
    func listed(_ pid: pid_t) -> [CGRect] { list([.optionAll]).filter { $0.pid == pid }.map(\.frame) }

    func strays(on area: CGRect, except pid: pid_t) -> [HiddenWindow] {
        // Ordinary windows and dialogs. The wallpaper, the menu bar and the Dock are on other layers.
        list([.optionOnScreenOnly, .excludeDesktopElements])
            .filter { $0.pid != pid && $0.pid != getpid() && ($0.layer == 0 || $0.layer == 8) && area.contains($0.frame.origin) }
            .filter { !Self.isTheApps(NSRunningApplication(processIdentifier: $0.pid)?.bundleIdentifier, $0.frame, windows(pid).map(\.frame)) }
            .compactMap { stray in
                windows(stray.pid).first { Hands.isSame($0.frame, stray.frame) }.map {
                    var window = $0
                    window.pid = stray.pid
                    return window
                }
            }
    }

    /// A window that another process draws for the worked app, such as its Open panel. It stays there.
    static func isTheApps(_ owner: String?, _ frame: CGRect, _ its: [CGRect]) -> Bool {
        owner == "com.apple.appkit.xpc.openAndSavePanelService" || its.contains { $0.contains(frame) }
    }

    var pointer: CGPoint { CGEvent(source: nil)?.location ?? .zero }

    func watch(_ then: @escaping @MainActor (HiddenEvent) -> Void) {
        unwatch()
        self.then = then
        func on(_ center: NotificationCenter, _ name: Notification.Name, _ event: @escaping @Sendable (Notification) -> HiddenEvent) {
            let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let event = event(note)
                MainActor.assumeIsolated { self?.then?(event) }
            }
            observers.append((center, observer))
        }
        let workspace = NSWorkspace.shared.notificationCenter
        on(workspace, NSWorkspace.willSleepNotification) { _ in .gone("the Mac went to sleep") }
        on(workspace, NSWorkspace.screensDidSleepNotification) { _ in .gone("the screens went to sleep") }
        on(workspace, NSWorkspace.sessionDidResignActiveNotification) { _ in .gone("another user took over") }
        on(DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsLocked")) { _ in .gone("the screen was locked") }
        for name in [
            NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification, NSWorkspace.didUnhideApplicationNotification,
            NSWorkspace.activeSpaceDidChangeNotification,
        ] {
            on(workspace, name) { _ in .changed }
        }
        on(workspace, NSWorkspace.didActivateApplicationNotification) { note in
            (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication).map { .activated($0.processIdentifier) } ?? .changed
        }
        // Also the lid, and a screen that is plugged in or out.
        on(.default, NSApplication.didChangeScreenParametersNotification) { _ in .changed }
        let memory = DispatchSource.makeMemoryPressureSource(eventMask: .critical, queue: .main)
        memory.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.then?(.short) } }
        memory.resume()
        self.memory = memory
        for (seconds, event) in [(0.5, HiddenEvent.changed), (0.03, .pointer)] {
            let timer = Timer(timeInterval: seconds, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.noteSwitching()
                    self?.then?(event)
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            timers.append(timer)
        }
    }

    /// New windows and sheets are heard of at once.
    func watchWindows(of pid: pid_t) {
        var observer: AXObserver?
        let callback: AXObserverCallback = { _, _, _, me in
            guard let me else { return }
            MainActor.assumeIsolated { Unmanaged<MacScreens>.fromOpaque(me).takeUnretainedValue().then?(.changed) }
        }
        guard AXObserverCreate(pid, callback, &observer) == .success, let observer else { return }
        let app = AXNode.application(pid: pid).element
        for name in [kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification, kAXSheetCreatedNotification, kAXWindowMovedNotification, kAXWindowResizedNotification, kAXWindowMiniaturizedNotification] {
            AXObserverAddNotification(observer, app, name as CFString, Unmanaged.passUnretained(self).toOpaque())
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        windowObserver = observer
    }

    func watchShowing(_ pid: pid_t, _ then: @escaping @MainActor () -> Void) {
        for name in [NSWorkspace.didUnhideApplicationNotification, NSWorkspace.didActivateApplicationNotification] {
            showing.append(
                NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { note in
                    let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                    if app?.processIdentifier == pid { MainActor.assumeIsolated { then() } }
                })
        }
    }

    func unwatch() {
        then = nil
        for (center, observer) in observers { center.removeObserver(observer) }
        observers = []
        timers.forEach { $0.invalidate() }
        timers = []
        memory?.cancel()
        memory = nil
        if let windowObserver { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(windowObserver), .commonModes) }
        windowObserver = nil
    }

    func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
    func pause(_ seconds: Double) { usleep(useconds_t(seconds * 1_000_000)) }
}
