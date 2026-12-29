import AppKit
import FreefallClient
import FreefallCore
import SkymacCore

/// One thing a brain may ask for.
public enum Step: Equatable, Sendable {
    case press(id: String)
    /// Global points, with the origin at the top left of the main display.
    case click(CGPoint)
    /// Into a field, or where the cursor is.
    case type(String, id: String?, replacing: Bool)
    case keys([String])
    /// Lines down and right, over a control or the middle of the window.
    case scroll(id: String?, down: Int, right: Int)
    case wait(seconds: Double)
    case open(String, show: Bool)
    /// An app to be worked in out of sight. See `HiddenDisplay`.
    case openHidden(String)
}

/// What a person is asked before a risky step.
public struct Question: Equatable, Sendable {
    public let app: String
    public let what: String
    public let why: String
    /// Shown in full, for something long that they agree to, such as a skill.
    public let detail: String?
    /// What a picture shows there. It comes from the screen, so it is shown as a quotation and is not part of skymac's own sentences.
    public let drawn: Drawing?
    /// Who wants to do it: skymac itself, for a request that needed no model.
    public var who = "Claude"
    /// The owner's own model, if it is the one that wants it.
    public var model: String?
    /// The id of the task beside the others that asks. Nil for the foreground one.
    public var task: String?
    /// Which task asks, such as "Task 2, Calculator". Nil while only one runs.
    public var from: String?
    /// It is out of sight, so the person cannot see what is asked about.
    public var isOutOfSight = false
    /// Out of sight by never having been shown, and not on the hidden display.
    public var isNeverShown = false
    /// Why there is no picture of it, where it is out of sight.
    public var noPicture: PictureError?
    /// What it says can hold a secret, so it is not said aloud.
    public var isPrivate = false
    /// Set where the card may offer "Allow for This Task": what that covers, in words.
    public var offer: String?
    /// Then: the window, as a JPEG with password fields black. Nil if none could be taken.
    public var picture: Data?

    public struct Drawing: Equatable, Sendable {
        /// On one line and short.
        public let text: String
        /// Around a place, and not on a control.
        public let isAround: Bool

        /// Nil if there is nothing to show.
        public init?(_ text: String, isAround: Bool) {
            (self.text, self.isAround) = (Drawn.line(text, limit: 80), isAround)
            if self.text.isEmpty { return nil }
        }
    }

    public init(app: String, what: String, why: String, detail: String? = nil, drawn: Drawing? = nil) {
        (self.app, self.what, self.why, self.detail, self.drawn) = (app, what, why, detail, drawn)
    }
}

/// A reason to ask that the gate cannot know: no rule could confirm what a model of the owner's picked.
public struct Doubt: Equatable, Sendable {
    public let why: String
    /// Who wants to take the step, for the card and the log.
    public let who: String

    public init(why: String, who: String) { (self.why, self.who) = (why, who) }

    /// It can only add a question: what is allowed is asked about, a question gets both reasons, and what is denied stays so.
    func added(to verdict: Verdict) -> Verdict {
        switch verdict {
        case .allow: .ask(why)
        case .ask(let other): .ask("\(other), and \(why)")
        case .deny: verdict
        }
    }
}

/// A step, in words for the person. What is typed and which keys are pressed stay out of it.
public struct StepNote: Equatable, Sendable {
    public enum Kind: Sendable { case press, click, type, keys, scroll, open }
    public let kind: Kind
    /// The control's own label. Nil if its words can be content.
    public let name: String?
    /// For `open`: what is opened.
    public let app: String
    /// For `open`: `app` is the site of an address, not an app or a folder.
    public var isAddress = false
    /// On the hidden display.
    public var isOutOfSight = false
}

public enum StepResult: Equatable, Sendable {
    case done(String)
    /// Refused, declined, stopped or failed, with what to do next.
    case failed(String)
}

/// The only code in skymac that can act on the Mac.
///
/// The executor is private, and `run` is the only way to it: every step is resolved to what
/// is on the screen now, judged by the gate, and asked about if the gate says so. Brains
/// propose steps. They have no way round this.
@MainActor
public final class Hands {
    /// What the person clicked. `true` is a yes to this one step, and `false` is no.
    public enum Answer: Sendable, Equatable, ExpressibleByBooleanLiteral {
        case no, yes
        /// This step, and the rest of its kinds in this app. Only where `Question.offer` says so.
        case forTask

        public init(booleanLiteral yes: Bool) { self = yes ? .yes : .no }
    }
    public typealias Approver = @MainActor (Question) async -> Answer

    private let executor = Executor(mode: .background)
    let reader = ScreenReader()
    var words = WordReader()
    /// The one app that may be worked in out of sight. It ends with the request.
    public lazy var hidden = HiddenDisplay(system: MacSystem())
    private let approve: Approver
    let log: ActionLog
    let tap = UserInputTap(clock: SessionClock())
    private var tapping = false
    /// Without the permission macOS would ask for another one here. A test puts its own in this place.
    lazy var startTap: @MainActor () -> Bool = { [tap] in AXPermission.trusted && tap.start() }

    /// The task in the foreground. Nil between requests.
    var work: Work?
    public var request: String? { work?.id }
    /// The tasks beside it, by id. See `Tasks.swift`.
    var beside: [String: Work] = [:]
    /// The apps of tasks beside that ended, and why they are still left alone.
    var gone: [pid_t: String] = [:]
    /// Settings, "Tasks at once".
    public var tasksAtOnce: () -> Int = { Hands.automaticTasks() }
    /// A task beside the others ended, however it did: its id and why.
    public var onTaskEnd: (String, String) -> Void = { _, _ in }
    /// The hidden display of a new task beside. A test puts its own in this place.
    lazy var makeDisplay: @MainActor () -> HiddenDisplay = { HiddenDisplay(system: MacSystem()) }
    /// The pressure and the free level, before a task beside. A test puts its own in this place.
    lazy var memory: @MainActor () -> (pressure: Int, level: Int) = { [unowned self] in (hidden.system.pressure, hidden.system.freeLevel) }
    let turns = Turns()
    var startCount = 0
    var shed: ContinuousClock.Instant?
    var shedAgain = Duration.seconds(3)
    var screensChanged: ContinuousClock.Instant?
    /// The requests whose question is with the person, in the order asked.
    var askingFor: [String] = []
    /// Whether that task's question still waits for its turn, so that no card of its is up. See `Questions`.
    public var isQueued: @MainActor (String) -> Bool = { _ in false }
    /// Serials of displays that skymac stopped, until macOS has taken them off. They take no place.
    var going: Set<UInt32> = []
    /// Where the app of that name is. A test puts its own in this place.
    lazy var appURL: @MainActor (String) -> URL? = { [weak self] name in
        guard let self else { return nil }
        if let fixture = hidden.fixture, name == "SkymacFixture" { return fixture }
        // By its name alone, Music is the folder.
        if case .app(let path) = executor.resolveOpen(name.lowercased().hasSuffix(".app") ? name : name + ".app") { return URL(filePath: path) }
        // Numbers can be installed as “Numbers Creator Studio”.
        guard !name.isEmpty else { return nil }
        return HiddenDisplay.neverShown.sorted().lazy.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            .first { $0.lastPathComponent.lowercased().hasPrefix(name.lowercased() + " ") }
    }
    /// The app that is worked in out of sight.
    public var hiddenApp: NSRunningApplication? { hidden.pid.flatMap { NSRunningApplication(processIdentifier: $0) } }
    /// Set by Stop, and only cleared by the person: a new request of theirs, or letting outside go on.
    public private(set) var isStopped = false { didSet { if isStopped != oldValue { onHold(isStopped) } } }
    /// A Stop holds now, or no longer.
    public var onHold: @MainActor (Bool) -> Void = { _ in }
    /// The request that runs came from outside skymac.
    public var isOutside: Bool { work?.isOutside ?? false }
    public var onStop: () -> Void = {}
    /// Where the running request belongs. See `Work.session`.
    public var session: String? { work?.session }
    /// What the person allowed beyond the gate. Only `HandsConsent.swift` and what is here change it.
    public internal(set) var consent = Consent()
    /// The card. Until there is one, nobody answers, which is no.
    public var consenter: Consenter = { _ in [] }
    /// Touch ID or the password, after the click, for what is strong. Until it is set, it is no.
    public var prove: @MainActor (Consent.Request) async -> Bool = { _ in false }
    /// The person's switch. See `Agent`.
    public var mayAskConsent: @MainActor (_ isOutside: Bool) -> Bool = { _ in false }
    /// What was asked, answered, used and ended. It only reports.
    public var onConsent: @MainActor (ConsentEvent) -> Void = { _ in }
    /// A card that is up counts for nothing any more, so it goes.
    public var onWithdraw: @MainActor () -> Void = {}
    /// What became of an Allow for This Task: a refused Touch ID makes it a no.
    public var onForTask: @MainActor (Bool) -> Void = { _ in }
    /// The window of the last field that was typed into in a terminal, and for which request. See `unnamed`.
    var typedInto: (request: String?, window: CGWindowID)?
    // What is asked of macOS about windows and steps. A test puts its own in these places.
    lazy var trusted: @MainActor () -> Bool = { AXPermission.trusted }
    lazy var describe: @MainActor (NSRunningApplication) -> AppContext = { Hands.context($0) }
    lazy var isFirstCopy: @MainActor (NSRunningApplication) -> Bool = { app in
        (app.bundleIdentifier ?? app.localizedName).flatMap { Apps.find($0) }?.processIdentifier == app.processIdentifier
    }
    lazy var resolving: @MainActor (Step, NSRunningApplication, Bool, String?) async throws(HandsError) -> Resolved = {
        [unowned self] (step, app, isBlind, request) async throws(HandsError) -> Resolved in try await resolve(step, in: app, isBlind: isBlind, for: request)
    }
    lazy var windows: @MainActor (NSRunningApplication) -> [Pane] = { Hands.standardWindows(of: $0) }
    lazy var focusedPane: @MainActor (NSRunningApplication) -> Pane? = { Terminals.focusedWindow(of: $0).map { Pane($0) } }
    lazy var paneAround: @MainActor (Spot?) -> Pane? = { Hands.window(around: $0).map { Pane($0) } }
    /// It changes which window of that app is in front, and not which app.
    lazy var makeMain: @MainActor (Pane) -> Void = { pane in
        if let node = pane.node { AXUIElementSetAttributeValue(node.element, kAXMainAttribute as CFString, kCFBooleanTrue) }
    }
    /// Only for an app that is never shown. There the main window cannot be chosen, but one can be put before the others, which shows nothing.
    lazy var raise: @MainActor (Pane) -> Void = { pane in
        if let node = pane.node { AXUIElementPerformAction(node.element, kAXRaiseAction as CFString) }
    }
    /// What runs in the terminal that a window of Terminal shows. Nil if that cannot be told.
    lazy var programs: @MainActor (NSRunningApplication, Pane) -> [Terminals.Program]? = { app, pane in
        guard app.bundleIdentifier == "com.apple.Terminal", let device = Terminals.device(of: pane.number, in: app.processIdentifier) else { return nil }
        return Terminals.programs(on: device)
    }
    lazy var shownFields: @MainActor (NSRunningApplication) -> [String] = { [unowned self] in textFields(of: $0) }
    /// Whether a key was pressed just now, in any app.
    lazy var isTyping: @MainActor () -> Bool = { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown) <= 0.8 }
    /// Where the folders of commands are. Nil, and there are none. See `HandsShell.swift`.
    public var shellFolder: URL?
    var shell = ShellState()
    /// A command begins, with nil, and has ended: the request, the command and how it went. It only reports.
    public var onCommand: @MainActor (String, String, CommandRun?) -> Void = { _, _, _ in }
    /// `isCommandRunning` changed.
    public var onCommandRunning: @MainActor () -> Void = {}
    // What starts a command and what tries the fence. A test puts its own in these places.
    lazy var runFenced: @MainActor (Fence.Job, Fence.Handle) async -> Fence.Outcome = { job, handle in await Hands.onThread { Fence.run(job, handle) } }
    lazy var checkFence: @MainActor (_ folder: String, _ developer: String) async -> Bool? = { folder, developer in
        await Hands.onThread { Fence.check(folder: folder, developer: developer) }
    }
    lazy var developer: @MainActor () async -> String = { await Fence.developer() }
    /// What an open by that name or path would open. A test puts its own in this place.
    lazy var resolved: @MainActor (String) -> OpenTarget? = { [weak self] in self?.executor.resolveOpen($0) }
    var isAskingConsent = false
    var expiry: Task<Void, Never>?
    var ends: [(NotificationCenter, any NSObjectProtocol)] = []
    lazy var now: @MainActor () -> Date = { .now }
    /// The running app as it is signed. A test puts its own in this place.
    lazy var identify: @MainActor (NSRunningApplication) -> Consent.App? = { app in
        app.bundleURL.flatMap { Self.identity(at: $0, signer: Signature.signer(running: app.processIdentifier)) }
    }
    /// The app that an open by that name or path would start. A test puts its own in this place.
    lazy var opened: @MainActor (String) -> Consent.App? = { [weak self] what in
        guard case .app(let path) = self?.executor.resolveOpen(what.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        let url = URL(filePath: path)
        return Self.identity(at: url, signer: Signature.signer(at: url))
    }
    /// An app by its name, installed or running. A test puts its own in this place.
    lazy var installed: @MainActor (String) -> Consent.App? = { [weak self] name in
        if let app = self?.opened(name) { return app }
        return Apps.find(name).flatMap { self?.identify($0) }
    }
    lazy var titleOfWindow: @MainActor (NSRunningApplication) -> String? = { app in
        let node = AXNode.application(pid: app.processIdentifier)
        if let front = node.attr(kAXFocusedWindowAttribute), CFGetTypeID(front) == AXUIElementGetTypeID() { return AXNode(front as! AXUIElement).title }
        return node.windows.first?.title
    }
    /// Whether it is sure that no Claude gets what is typed into that window of a terminal. A test puts its own in this place.
    lazy var terminalIsClear: @MainActor (NSRunningApplication, AXNode?) -> Bool = { Terminals.areClear() || Terminals.isClear($0, $1) }
    /// Has macOS ask whether skymac may ask Terminal what a window shows, if that is of use now. A test puts its own in this place.
    public lazy var askForTerminal: @MainActor () async -> Void = { if !Terminals.areClear() { await Terminals.askForTerminal() } }
    /// Another card, or macOS's question, waits for them.
    public var isAskingElse: @MainActor () -> Bool = { false }

    /// Just before a press or typing: where, on what and in which app. For the pointer that shows it.
    public var onAim: @MainActor (CGRect, String, pid_t) async -> Void = { _, _, _ in }
    /// A step that may go ahead begins, and later ends: request, step, whether it is over. It only reports.
    public var onStep: @MainActor (String, StepNote, Bool) -> Void = { _, _, _ in }
    /// A step that may not be taken: request, kind, app or what was to be opened, and why. It only reports.
    public var onRefusal: @MainActor (String, StepNote.Kind, String, String) -> Void = { _, _, _, _ in }
    /// The brain has read the screen history in the person's conversation, which outlasts a request. A request from outside does not take it up.
    public var knowsHistory = false {
        didSet { if !isOutside { work?.knowsHistory = knowsHistory } }
    }
    /// Whether the person is using that app now. A test puts its own in this place.
    lazy var isInUse: @MainActor (NSRunningApplication) -> Bool = {
        Apps.frontmost?.processIdentifier == $0.processIdentifier
            && CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!) <= 0.8
    }

    /// The running app that an open by this name would show. A test puts its own in this place.
    lazy var shownByOpening: @MainActor (String) -> NSRunningApplication? = { [weak self] in self?.app(named: $0) }

    /// The app that a link opens in. A test puts its own in this place.
    lazy var handler: @MainActor (URL) -> URL? = { [weak self] in self?.executor.defaultHandler($0) }

    /// Where pictures come from. A test puts its own in this place.
    lazy var photograph: @MainActor (NSRunningApplication, Spot, String?) async throws -> MaskedPicture = { [weak self] app, spot, request in
        guard let self else { throw HandsError.over }
        return try await masked(app, spot, for: request)
    }
    /// Asked before Vision is loaded for one. A test puts its own in this place, too.
    lazy var mayPhotograph: @MainActor (NSRunningApplication, String?) throws -> Void = { [weak self] in try self?.allowPicture(of: $0, for: $1) }
    private var fronts: (any NSObjectProtocol)?
    /// Where it was turned off, and when. The app may take a moment.
    private var putBack: [pid_t: ContinuousClock.Instant] = [:]
    /// The latest such change. Each one waits for the one before.
    private var waking: Task<Void, Never>?

    public init(log: ActionLog, approve: @escaping Approver) {
        self.log = log
        self.approve = approve
        AXUIElementSetMessagingTimeout(AXNode.systemWide.element, 1)
        tap.onDecision = { [weak self] decision, _ in
            // Escape twice stops skymac only while it is at work, and otherwise belongs to the app in front.
            guard decision == .killAll, let self else { return }
            tap.resetKillSwitch()
            // With nothing at work, what was allowed still ends.
            if request != nil || !beside.isEmpty { stop() } else if !consent.grants.isEmpty { endConsent(.stopped) }
        }
        fronts = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated {
                guard let self else { return }
                for task in [self.work].compactMap(\.self) + Array(self.beside.values) { task.woken.removeAll { $0.processIdentifier == pid } }
            }
        }
        watchEnds(NSWorkspace.shared.notificationCenter, DistributedNotificationCenter.default())
    }

    /// The tap does not hold on to what it calls, so it has to end first.
    isolated deinit {
        tap.stop()
        expiry?.cancel()
        for (center, observer) in ends { center.removeObserver(observer) }
        if let fronts { NSWorkspace.shared.notificationCenter.removeObserver(fronts) }
    }

    // MARK: Requests

    /// The person asked for something: that alone lifts a Stop. Returns the request's id, which
    /// every step has to bring. A request that was still running may do nothing more.
    public func begin(session: String? = nil) -> String {
        shell.running?.cancel()
        hidden.end()
        letPagesGo(work)
        gone = [:]
        // Their own tasks beside go on. Those from outside give way if no place is free.
        if !beside.isEmpty, placesUsed(except: nil) >= tasksAllowed { endTasks(why: "the person asked for something, and there was no free place") { $0 } }
        let id = UUID().uuidString
        isStopped = false
        work = Work(id: id, isOutside: false, session: session, knowsHistory: knowsHistory)
        // An Escape from before does not count as the first of two.
        tap.resetKillSwitch()
        listen()
        return id
    }

    /// A request from outside skymac. Nil while another runs or a Stop holds: it replaces nothing and lifts no Stop.
    public func beginOutside(session: String? = nil) -> String? {
        guard request == nil, !isStopped else { return nil }
        hidden.end()
        letPagesGo(work)
        gone = [:]
        let id = UUID().uuidString
        work = Work(id: id, isOutside: true, session: session)
        tap.resetKillSwitch()
        listen()
        return id
    }

    /// The running request is part of that conversation or connection: it may use what was allowed there.
    public func join(_ session: String) { work?.session = session }

    /// The person lets outside go on after a Stop. Nothing while a request runs.
    public func liftStop() { if request == nil { isStopped = false } }

    /// The request is done or given up. What it still has under way may do nothing more.
    public func end() {
        shell.running?.cancel()
        let done = work
        work = nil
        hidden.end()
        letPagesGo(done)
    }

    /// Throws if this request may not go on. To be asked again after every wait.
    public func check(_ request: String?) throws(HandsError) {
        if let request, beside[request] != nil {
            if isStopped { throw .stopped }
            return
        }
        // An old request learns that it is over, also while a Stop holds.
        if let current = self.request, current != request { throw .over }
        if isStopped { throw .stopped }
        if request == nil || self.request == nil { throw .over }
    }

    /// Escape works from the start of a request, also before the first step and while a card is open.
    func listen() {
        if !tapping { tapping = startTap() }
    }

    /// One press of Escape, as the tap hears it. For tests, which send no real keys.
    func hearEscape(at time: Double) { tap.handle(ObservedInput(kind: .keyDown, keyCode: Keys.escapeKeyCode, time: time)) }

    public func stop() {
        isStopped = true
        shell.running?.cancel()
        executor.releaseAll()
        endTasks(why: "the person pressed Stop")
        hidden.end()
        letPagesGo(work)
        endConsent(.stopped)
        onStop()
    }

    // MARK: Looking

    /// The app a brain named, or the one in front. Nil if it is not running.
    public func app(named name: String?) -> NSRunningApplication? {
        guard let name, !name.isEmpty else { return Apps.frontmost }
        return Apps.find(name)
            ?? NSWorkspace.shared.runningApplications.first {
                $0.activationPolicy == .regular && ($0.localizedName ?? "").localizedCaseInsensitiveContains(name)
            }
    }

    /// Only the running `request` may ask an app for its web page. Without one, what is there is read.
    public func look(at app: NSRunningApplication, limit: Int = 150, for request: String? = nil) async throws(HandsError) -> Reading {
        try await read(app, limit: min(max(limit, 20), 400), for: request)
    }

    /// Seconds that a rule may look for a control. After that the request is for Claude, which should not wait longer.
    nonisolated static let quickly = 1.0

    /// `quickly`: for a rule. It reads only the window in front, but all of that, and gives up soon.
    func read(_ app: NSRunningApplication, limit: Int, for request: String?, quickly: Bool = false) async throws(HandsError) -> Reading {
        guard AXPermission.trusted else { throw .needsAccessibility }
        if let why = offLimits(app, for: request) { throw .offLimits(why) }
        await waking?.value
        let last = ContinuousClock.now + .seconds(Self.quickly)
        let hides = Gate.holdsSecrets(app.bundleIdentifier ?? "")
        func read() async -> Reading {
            let reader = reader(for: request)
            guard quickly else { return await reader.read(app, limit: limit, hidesSecrets: hides) }
            return await reader.read(app, limit: limit, seconds: max(ContinuousClock.now.duration(to: last) / .seconds(1), 0), inFront: true, hidesSecrets: hides)
        }
        var reading = await read()
        // Something changed in the middle of it.
        if quickly, reading.hasUnread, !reading.isLate { reading = await read() }
        if let since = putBack.removeValue(forKey: app.processIdentifier) {
            // It can still show its page, and is about to lose it.
            while reading.hasPage, ContinuousClock.now < since + .seconds(1), !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                reading = await read()
            }
        }
        // What was allowed can have ended while it was read.
        if let why = offLimits(app, for: request) { throw .offLimits(why) }
        guard reading.hasWindow, !reading.hasPage, await engine(of: app) != nil else { return reading }
        if await askForPage(app, for: request) {
            let end = quickly ? last : .now + .seconds(2)
            var before = -1
            // Until it is there and no longer grows.
            while ContinuousClock.now < end, !(reading.hasPage && reading.lines.count == before), !Task.isCancelled, (try? check(request)) != nil {
                before = reading.lines.count
                try? await Task.sleep(for: .milliseconds(100))
                reading = await read()
            }
        }
        reading.isPageMissing = !reading.hasPage
        return reading
    }

    /// Looks for what a step should have brought, for about 3 s or until it is there. It reads and touches nothing.
    /// Throws as soon as the request may not go on.
    public func sees(_ expected: Expected, in app: NSRunningApplication, for request: String?) async throws(HandsError) -> Bool {
        guard AXPermission.trusted else { throw .needsAccessibility }
        if let why = offLimits(app, for: request) { throw .offLimits(why) }
        if Gate.holdsSecrets(app.bundleIdentifier ?? "") { throw .offLimits("skymac does not wait for text in a password manager") }
        let pid = app.processIdentifier
        let hasEngine = await engine(of: app) != nil
        let end = ContinuousClock.now + .seconds(3)
        var wasMet = false
        while !app.isTerminated {
            // A slow app may take all of the time for one reading. The request can end in the middle of it.
            var sight: ScreenReader.Sight?
            let left = ContinuousClock.now.duration(to: end) / .seconds(1)
            Task { sight = await ScreenReader.glance(pid, seconds: max(left, 0.3), all: expected.gone != nil) }
            while sight == nil { try await pause(0.02, for: request) }
            try check(request)
            guard var sight else { break }
            if hasEngine, !sight.hasPage {
                // Nothing is known of what a sleeping page shows.
                sight.isWhole = false
                _ = await askForPage(app, for: request)
            }
            let isMet = expected.isMet(by: sight)
            // What is gone has to be gone twice. It may only not be there yet, or be drawn anew.
            if isMet, expected.gone == nil || wasMet { return true }
            guard ContinuousClock.now < end else { break }
            wasMet = isMet
            try await pause(isMet ? 0.2 : 0.15, for: request)
        }
        return false
    }

    /// Whether it is so already, before the step. Then seeing it afterwards says nothing about the step.
    public func isAlready(_ expected: Expected, in app: NSRunningApplication, for request: String?) async throws(HandsError) -> Bool {
        try check(request)
        guard AXPermission.trusted else { throw .needsAccessibility }
        if let why = offLimits(app, for: request) { throw .offLimits(why) }
        if Gate.holdsSecrets(app.bundleIdentifier ?? "") { return false }
        guard try await hasPage(app, for: request) else { return false }
        let sight = await ScreenReader.glance(app.processIdentifier, seconds: 1, all: expected.gone != nil)
        try check(request)
        return expected.isMet(by: sight)
    }

    func pause(_ seconds: Double, for request: String?) async throws(HandsError) {
        try check(request)
        do { try await Task.sleep(for: .seconds(seconds)) } catch { throw .over }
        try check(request)
    }

    // MARK: Web pages

    private func engine(of app: NSRunningApplication) async -> PageEngine? {
        let bundle = app.bundleURL
        return await away { PageEngine.of(bundle) }
    }

    /// False if the app is made for web pages and none can be read, also after asking for it.
    private func hasPage(_ app: NSRunningApplication, for request: String?) async throws(HandsError) -> Bool {
        // What is off limits is refused by the gate, and is not looked at here.
        guard Gate.offLimits(Self.context(app)) == nil, await engine(of: app) != nil else { return true }

        return try await look(at: app, for: request).hasPage
    }

    nonisolated private static let pageSetting = "AXManualAccessibility"

    /// Chromium describes a page only once something asks for it. This asks, for the one app that the running request
    /// looks at or works in. It is the only thing done to an app without a step. A setting is put back when the request ends.
    /// True if it asked just now.
    private func askForPage(_ app: NSRunningApplication, for request: String?) async -> Bool {
        let pid = app.processIdentifier
        guard (try? check(request)) != nil, Gate.offLimits(Self.context(app)) == nil, task(request)?.asked.contains(pid) == false, let engine = await engine(of: app),
            (try? check(request)) != nil, task(request)?.asked.insert(pid).inserted == true
        else { return false }
        // Google Chrome needs only this: a question about the app itself, not about its windows. It changes no setting,
        // so there is nothing to put back. `AXEnhancedUserInterface` would do it too, but changes how windows move.
        _ = await away { AXNode.application(pid: pid).role }
        guard engine == .electron else { return true }
        await waking?.value
        // If someone else turned it on, they count on it. If the app does not say, that may be so too.
        let was = await away { AXNode.application(pid: pid).attr(Self.pageSetting) as? Bool }
        guard was != true, (try? check(request)) != nil else { return true }
        if was == false, Apps.frontmost?.processIdentifier != pid { task(request)?.woken.append(app) }
        await setPage(true, [app], for: request).value
        return true
    }

    /// The setting that Electron made for this.
    private func setPage(_ isOn: Bool, _ apps: [NSRunningApplication], for request: String? = nil) -> Task<Void, Never> {
        let before = waking
        let task = Task {
            await before?.value
            for app in apps where !app.isTerminated && (!isOn || (try? check(request)) != nil) {
                let pid = app.processIdentifier
                let isSet = await away {
                    let app = AXNode.application(pid: pid)
                    return app.set(Self.pageSetting, isOn ? kCFBooleanTrue : kCFBooleanFalse) || app.attr(Self.pageSetting) as? Bool == isOn
                }
                if isOn, !isSet { task(request)?.woken.removeAll { $0.processIdentifier == pid } }
            }
        }
        waking = task
        return task
    }

    /// A page's description costs its app memory. What was read in pictures goes too.
    func letPagesGo(_ task: Work?) {
        (task?.reader ?? reader).forgetDrawn()
        let woken = task?.woken ?? []
        task?.asked = []
        task?.woken = []
        task?.unread = []
        guard !woken.isEmpty else { return }
        _ = setPage(false, woken)
        for app in woken { putBack[app.processIdentifier] = .now }
    }

    public func windowTitles(of app: NSRunningApplication) async -> [String] {
        let pid = app.processIdentifier
        return await away { AXNode.application(pid: pid).windows.map(\.title).filter { !$0.isEmpty } }
    }

    /// Nil if the whole window could not be read.
    func secureFrames(of app: NSRunningApplication) async -> [CGRect]? {
        var result = await WindowReader.read(app.processIdentifier, limit: 1300, all: true)
        // Something may have changed in the middle of it.
        if result.hasUnread, !result.isLate { result = await WindowReader.read(app.processIdentifier, limit: 1300, all: true) }
        guard !result.isLate, !result.isCut, !result.hasUnread else { return nil }
        return result.items.filter { $0.entry.info.role == "AXSecureTextField" }.map {
            let frame = $0.entry.snapshot.frame
            return CGRect(x: frame[0], y: frame[1], width: frame[2], height: frame[3])
        }
    }

    static func context(_ app: NSRunningApplication) -> AppContext {
        AppContext(name: app.localizedName ?? "", bundleID: app.bundleIdentifier)
    }

    // MARK: Acting

    struct Resolved {
        let action: Action
        let target: ActionTarget?
        /// For the card and the log. Typed text is not in the log.
        let says: String
        var frame: CGRect?
        /// For the island.
        var label: String?
        /// Where a picture could say more about it.
        var spot: Spot?
        /// The field that is typed into. Nothing is read of it in a picture, but it says which window the step is in.
        var field: AXNode?
        /// What has to be waited for before the step, such as the cursor in the field.
        var ready: (@MainActor () async throws(HandsError) -> ExecOutcome)?
        /// The step itself. Nothing waits in it.
        let perform: @MainActor () throws(HandsError) -> ExecOutcome
        var within: Spot? { spot ?? field.map { .control($0, .null) } }
    }

    /// `request`: the id from `begin`. Only the request that is running now gets anything done.
    /// `doubt`: a reason to ask, whatever the gate says. A wait has nothing to ask about.
    /// `seen`: the control of a `.press` as it was shown to whoever picked it. It has to be so still.
    public func run(_ step: Step, in app: NSRunningApplication?, for request: String?, doubt: Doubt? = nil, seen: Reading.Control? = nil) async -> StepResult {
        do { return try await attempt(step, in: app, for: request, doubt: doubt, seen: seen) } catch { return .failed(error.localizedDescription) }
    }

    /// Reads the window anew, as for a rule.
    private func isStill(_ seen: Reading.Control, in app: NSRunningApplication, for request: String?) async throws(HandsError) -> Bool {
        let now = try await read(app, limit: 1300, for: request, quickly: true)
        try check(request)
        return Self.isSame(seen, in: now)
    }

    private func attempt(_ step: Step, in app: NSRunningApplication?, for request: String?, doubt: Doubt?, seen: Reading.Control?) async throws(HandsError) -> StepResult {
        try check(request)
        if case .wait(let seconds) = step {
            let end = ContinuousClock.now + .seconds(min(max(seconds, 0), 10))
            while ContinuousClock.now < end {
                try? await Task.sleep(until: min(end, .now + .milliseconds(200)), clock: .continuous)
                try check(request)
            }
            return .done("waited")
        }
        if case .open = step, isBeside(request) {
            return .failed("a task beside the others works only out of sight. Open its app with hidden, or leave this for the person's own request.")
        }
        guard trusted() else { throw .needsAccessibility }
        listen()
        if case .open(let what, let show) = step { return try await open(what, show: show, doubt: doubt, for: request) }
        if case .openHidden(let what) = step { return try await openHidden(what, doubt: doubt, for: request) }
        guard let app, !app.isTerminated else { return .failed("that app is not running. Open it first.") }
        if let why = taken(app, for: request) { throw .offLimits(why) }
        let away = try stillAway(app, for: request)
        let unseen = away && display(for: request).isNeverShown
        // Its windows are on no screen, so no place in them can be aimed at.
        if unseen {
            switch step {
            case .click, .scroll: return .failed(Self.needsScreen)
            default: break
            }
        }

        // In a page that sleeps, nothing says what has the cursor or what is at a place.
        let isBlind =
            switch step {
            case .keys, .click, .type(_, nil, _): try await !hasPage(app, for: request)
            default: false
            }
        if let seen, !(try await isStill(seen, in: app, for: request)) { return .failed("what is there has changed. Look again.") }
        let context = describe(app)
        let isTerminal = Gate.isTerminal(context)
        if isTerminal, let why = unnamed(step, in: app, for: request) { return .failed(why) }
        let resolved = try await resolving(step, app, isBlind, request)
        try check(request)
        if away, !unseen, Self.canLeaveWindow(step, resolved.spot) { return .failed(Self.staysInWindow) }
        if unseen, let why = Self.refusedUnseen(step, resolved.within, app: context.name) { return .failed(why) }
        // The window of a terminal that this goes to. Where a Claude surely runs, that is the end of it, whatever was allowed.
        var aim: Pane?
        if isTerminal, Gate.types(resolved.action, on: resolved.target) {
            aim = paneAround(resolved.within) ?? focusedPane(app)
            if let pane = aim {
                if runsClaude(pane, in: app) { return deny(resolved, context, for: request) }
                if !hasFocus(pane, in: app) {
                    // Only a named field says which window was meant.
                    guard case .type(_, .some, _) = step else { return .failed("that window does not have the focus, so nothing was typed. Look again.") }
                    if let why = try await bringForward(pane, in: app, away: away, for: request) { return .failed(why) }
                }
            } else if !windows(app).isEmpty || !Self.opensAWindow(resolved.action) {
                // Accessibility that does not answer looks like no window. Only the keys that open one need none.
                return .failed("which window would get it cannot be told, so nothing was typed. Look again.")
            }
        }
        let card = aim.map { Self.says(resolved.action, resolved.says, in: $0) }
        // A risk that a look saw drawn on it, and that its name does not say. Without a picture at hand none is taken for this.
        var drawn: Seen? = if case .control(let node, _) = resolved.spot { reader(for: request).drawn(on: node, resolved.target).map { Seen($0) } } else { nil }
        var wasAsked = false
        // What has no name may be spared its question by a `use`. What is drawn on it counts by its kind, so it is read first.
        if drawn == nil, !away, Gate.presses(resolved.action), resolved.target?.isText != true, !Gate.hasName(resolved.target),
            allowed(for: request).contains(where: { $0.kind == .use }), let spot = resolved.spot
        {
            drawn = await read(spot, in: app, for: request)
            try check(request)
            wasAsked = drawn != nil
        }
        // In a password manager, a name can be the secret itself. The card shows it to the person, and nothing else gets it.
        let hides = Gate.holdsSecrets(context.bundleID ?? "")
        let told = hides ? "that step in \(context.name)" : resolved.says
        let pass = Pass()
        let refusal = try await permit(resolved.action, resolved.target, context, says: card ?? resolved.says, told: told, drawn: drawn?.text, doubt: doubt, outOfSight: away ? app : nil, running: app, spot: resolved.within, consents: !away, pass: pass, for: request) { [self] in
            wasAsked = true
            guard let spot = resolved.spot else { return nil }
            if resolved.action == .press || drawn != nil, !Gate.hasName(resolved.target) { drawn = await read(spot, in: app, for: request) }
            var isAround = false
            if case .place = spot { isAround = true }
            return drawn.flatMap { Question.Drawing($0.text, isAround: isAround) }
        }
        if case .failed(let why) = refusal, let aim { return .failed("\(why) That was for \(aim.name).") }
        if let refusal { return refusal }
        if let busy = try await waitForPerson(in: app, for: request) { return busy }
        var note = Self.note(step, hides ? nil : resolved.label, context)
        note.isOutOfSight = away
        onStep(request ?? "", note, false)
        defer { onStep(request ?? "", note, true) }
        // No pointer is drawn for what nobody can see.
        if !away, let frame = resolved.frame { await onAim(frame, Self.name(resolved.target), app.processIdentifier) }
        // They may have turned to this app in the meantime.
        if let busy = try await waitForPerson(in: app, for: request) { return busy }

        // They said yes to what was drawn there. That can change while the control and its place stay the same. Two readings can differ by a
        // letter, and that is no change. If it cannot be read this time, nothing is known against it, and what is compared below decides.
        if wasAsked, let before = drawn {
            let here = try await resolving(step, app, isBlind, request)
            if let spot = here.spot, let seen = await read(spot, in: app, asInLook: Gate.hasName(here.target), for: request), seen.isChange(from: before, at: spot, here.target) {
                if case .control(let node, _) = spot { reader(for: request).keep(seen.text, on: node, role: here.target?.role ?? "") }
                return .failed("what is drawn there has changed. Look again.")
            }
            if let busy = try await waitForPerson(in: app, for: request) { return busy }
        }

        // One task at a time acts, from here until its step is made.
        await takeTurn(for: request)
        defer { turns.give() }
        // With other tasks the turn can take a while, and they may have turned to this app meanwhile.
        if !beside.isEmpty, isInUse(app) { return .failed("the person is using that app. Wait a little, then look again.") }
        // The person took time to answer, or typed: it must still be the same thing.
        if let seen, !(try await isStill(seen, in: app, for: request)) { return .failed("what is there has changed. Look again.") }
        let now = try await resolving(step, app, isBlind, request)
        guard now.target == resolved.target, now.says == resolved.says else {
            return .failed("what is there has changed. Look again.")
        }
        executor.targetApp = app.bundleIdentifier ?? app.localizedName
        // The executor finds the app by that name, so what is meant for a second copy would go to the first.
        guard isFirstCopy(app) else {
            return .failed("a second copy of that app is running, and skymac cannot tell them apart. Tell the person.")
        }
        try check(request)
        let display = display(for: request)
        if away {
            _ = try stillAway(app, for: request)
            if !unseen, Self.canLeaveWindow(step, now.spot) { return .failed(Self.staysInWindow) }
            if unseen, let why = Self.refusedUnseen(step, now.within, app: context.name) { return .failed(why) }
            if let request, isBeside(request), Self.usesClipboard(step, now.spot) { return .failed(Self.clipboardIsTheirs) }
        }
        if away { display.isStepping = true }
        defer { if away { display.isStepping = false } }
        let front = unseen ? display.frontmost : nil
        if let ready = now.ready {
            var outcome = try await ready()
            // A window behind may not give its field the cursor. In a terminal it was brought forward before it was judged.
            if ["no_focus", "ax_focus_failed"].contains(outcome.error), !isTerminal, let pane = paneAround(now.within), !hasFocus(pane, in: app) {
                if let why = try await bringForward(pane, in: app, away: away, for: request) { return .failed(why) }
                outcome = try await ready()
            }
            guard outcome.ok else { return finish(outcome, told, context) }
        }
        // Nothing may wait between this and the step.
        try check(request)
        if away { _ = try stillAway(app, for: request) }
        if let aim {
            guard let pane = focusedPane(app), pane.number == aim.number, hasFocus(aim, in: app) else {
                return .failed("another window has the focus now, so nothing was typed. Look again.")
            }
            if runsClaude(pane, in: app) { return deny(now, context, for: request) }
            guard pane.name == aim.name else { return .failed("what is there has changed. Look again.") }
        }
        // Here, so that nothing that stops the step costs them one of its times.
        guard spend(pass, in: app, context, at: now.within) else { return .failed(Self.accessGone) }
        // That can take a moment.
        if let aim, !hasFocus(aim, in: app) { return .failed("another window has the focus now, so nothing was typed. Look again.") }
        var outcome = try now.perform()
        if let aim {
            let stayed = hasFocus(aim, in: app)
            if outcome.ok, !stayed { outcome = ExecOutcome(ok: false, error: "moved", via: outcome.via) }
            if !outcome.ok { typedInto = nil } else if case .type = resolved.action { typedInto = (request, aim.number) }
        }
        let result = finish(outcome, told, context, reply: card)
        if unseen, let why = await display.lookAfterStep(front: front) {
            return .failed("the step was made, and then the work out of sight in that app ended: \(why). Do not go on there. Tell the person.")
        }
        // A press without one of its own is a click by place.
        if unseen, outcome.error == "no window of that app is there" { return .failed(Self.needsScreen) }
        if case .done(let text) = result { return .done(text + pass.hint) }
        return result
    }

    private func deny(_ resolved: Resolved, _ app: AppContext, for request: String?) -> StepResult {
        log.write(app: app.name, step: resolved.says, verdict: "denied", detail: Self.claudeThere)
        refuse(resolved.action, app, Self.claudeThere, for: request)
        return .failed("not allowed: \(Self.claudeThere). Do not try another way.")
    }

    /// macOS opens a new window on the person's screen, and shows a hidden app again for it. Moving it away afterwards is too late.
    nonisolated static let staysInWindow = "that can open a window or minimise one, and macOS would do that on the person's screen. It is not done out of sight. Stay in the window that is open."

    /// With Command, these open no window in Calculator or TextEdit. Save opens a sheet, which stays at its window.
    nonisolated private static let inWindow: Set = ["a", "b", "c", "f", "g", "i", "s", "u", "v", "x", "z", "=", "+", "-", "1", "2", "3", "left", "right", "up", "down", "delete"]

    /// Without Command, Control or Fn, keys only write, choose or move the cursor. A key that is not known counts as one that can.
    nonisolated static func canLeaveWindow(keys: [String]) -> Bool {
        let parsed = keys.map(Keys.parseCombo)
        guard !parsed.contains(nil) else { return true }
        let keys = parsed.compactMap(\.self).flatMap(\.self)
        let held = Set(keys.filter(Keys.isModifier).map { $0.hasPrefix("right") ? String($0.dropFirst(5)) : $0 })
        let others = keys.filter { !Keys.isModifier($0) }
        if held.isDisjoint(with: ["cmd", "control", "fn"]) { return others.contains { $0 == "help" || $0.wholeMatch(of: /f[0-9]+/) != nil } }
        return !(held == ["cmd"] && others.allSatisfy(inWindow.contains) || held == ["cmd", "shift"] && others == ["z"])
    }

    /// By what it is and by its shortcut, as its name is in the person's language. `modifiers`: 0 is Command alone, 1 with Shift.
    nonisolated static func canLeaveWindow(role: String, subrole: String, shortcut: String?, modifiers: Int?, isInMenuBar: Bool) -> Bool {
        if ["AXMinimizeButton", "AXFullScreenButton", "AXZoomButton"].contains(subrole) || ["AXColorWell", "AXMenuBarItem"].contains(role) { return true }
        guard role == "AXMenuItem", isInMenuBar else { return false }
        guard let shortcut = shortcut?.lowercased(), !shortcut.isEmpty else { return true }
        return !(modifiers == 0 && inWindow.contains(shortcut) || modifiers == 1 && shortcut == "z")
    }

    private static func canLeaveWindow(_ step: Step, _ spot: Spot?) -> Bool {
        if case .keys(let keys) = step { return canLeaveWindow(keys: keys) }
        guard case .control(let node, _) = spot else { return false }
        var (next, isInMenuBar) = (node.role == "AXMenuItem" ? node.parent : nil, false)
        for _ in 0..<12 {
            guard let here = next else { break }
            if here.role == "AXMenuBar" { isInMenuBar = true }
            next = here.parent
        }
        return canLeaveWindow(role: node.role, subrole: node.subrole, shortcut: node.string("AXMenuItemCmdChar"), modifiers: node.attr("AXMenuItemCmdModifiers") as? Int, isInMenuBar: isInMenuBar)
    }

    /// The item of a grant that a step relies on, the window as it was judged and the kinds that the grant covers. All have to
    /// be so still when the step is made.
    final class Pass {
        var (item, window): (UUID?, String?)
        var needs: Set<Gate.Risk> = []
        /// What the reply adds about a kind that nothing covers.
        var hint = ""
    }

    /// Nil when it may go ahead. `drawn`: see `Gate.judge`. `look` is only called if the person is asked, and says what to show them of the picture.
    /// `told`: the step as the brain and the log have it, if not as the card does. `running`: the app that is acted on.
    /// `consents`: false out of sight, where what was allowed counts for nothing.
    func permit(
        _ action: Action, _ target: ActionTarget?, _ app: AppContext, says: String, told: String? = nil, drawn: String? = nil, doubt: Doubt? = nil,
        outOfSight: NSRunningApplication? = nil, running: NSRunningApplication? = nil, spot: Spot? = nil, consents: Bool = true, pass: Pass? = nil, for request: String?,
        look: @MainActor () async -> Question.Drawing? = { nil }
    ) async throws(HandsError) -> StepResult? {
        // What the person's conversation has read says nothing about one from outside, which cannot read the history.
        var opens: AppContext?
        var opening: Consent.App?
        if case .open(let what) = action {
            opens = openedContext(what)
            if consents, !allowed(for: request).isEmpty { opening = opened(what) }
        }
        let access = consents ? access(to: running, opening: opening, at: spot, for: request) : nil
        let isOutside = isOutside(request)
        let knows = task(request)?.knowsHistory ?? knowsHistory
        let decision = Gate.decide(action, on: target, in: app, knowsHistory: knows, drawn: drawn, outside: isOutside, opens: opens, access: access)
        var verdict = decision.verdict
        if let doubt { verdict = doubt.added(to: verdict) }
        let told = told ?? says
        // It is taken up only when the step is made. See `spend`.
        func goAhead() {
            pass?.item = decision.relied
            pass?.window = access?.window
            pass?.needs = decision.needs
        }
        // In a password manager, a dialog's words can hold a secret, so the log does not get them.
        func logged(_ why: String) -> String {
            guard Gate.holdsSecrets(app.bundleID ?? ""), let quote = why.range(of: "the dialog says") else { return why }
            return why[..<quote.upperBound] + " something"
        }
        // The log names a model that wanted the step.
        let by = doubt.map { ", wanted by \($0.who)" } ?? ""
        switch verdict {
        case .allow:
            goAhead()
            return nil
        case .deny(let why):
            log.write(app: app.name, step: told, verdict: "denied", detail: logged(why) + by)
            refuse(action, app, why, for: request)
            let offers = consents && decision.isOpenable && offers(opens ?? app, for: request)
            return .failed("not allowed: \(why). \(offers ? Self.offer : "Do not try another way.")")
        case .ask(let why):
            let shown = await look()
            // The request can end while the picture is read.
            try check(request)
            var question = Question(app: app.name, what: says, why: why, drawn: shown)
            // What the picture just showed counts by its kind too.
            let kinds = drawn != nil || shown == nil ? decision.kinds
                : Gate.decide(action, on: target, in: app, knowsHistory: knows, drawn: shown?.text, outside: isOutside, opens: opens, access: access).kinds
            let offer = consents && doubt == nil ? taskOffer(action, target, app, kinds: kinds, drawn: drawn ?? shown?.text, running: running, spot: spot, for: request) : nil
            question.offer = offer?.line
            question.model = doubt?.who
            question.task = isBeside(request) ? request : nil
            question.isPrivate = Gate.holdsSecrets(app.bundleID ?? "")
            if let outOfSight {
                question.isOutOfSight = true
                question.isNeverShown = display(for: request).isNeverShown
                // Without a screen, the largest window can be one that was closed. The step's own window is the one to show.
                var shows = Spot.largestWindow
                if question.isNeverShown, case .control(let node, _) = spot { shows = .window(of: node) }
                do {
                    let picture = try await photograph(outOfSight, shows, request)
                    question.picture = NSBitmapImageRep(cgImage: picture.image).representation(using: .jpeg, properties: [.compressionFactor: 0.7])
                } catch { question.noPicture = error as? PictureError }
                try check(request)
            }
            // Whatever ends a grant while the card is up takes its offer too, and the card with it.
            if offer != nil {
                listen()
                consent.waits(session: session ?? "", isOutside: isOutside)
            }
            askingFor.append(request ?? "")
            let answer = await approve(question)
            if let index = askingFor.firstIndex(of: request ?? "") { askingFor.remove(at: index) }
            var yes = answer == .yes
            if answer == .forTask, let offer { yes = await grant(offer, for: request) }
            if answer == .forTask, offer != nil { onForTask(yes) }
            if offer != nil { consent.stopsWaiting() }
            log.write(app: app.name, step: told, verdict: yes ? "approved" : "declined", detail: logged(why) + by)
            // A yes is for the request that asked, and does not outlive it.
            try check(request)
            if yes { goAhead() }
            if answer == .forTask, yes, let offer {
                pass?.item = offer.item.id
                pass?.window = offer.window
                pass?.needs = offer.item.may
            }
            let hint = consents && doubt == nil && answer != .forTask ? hint(app, kinds: kinds, running: running) : ""
            pass?.hint = hint
            return yes ? nil : .failed("the person did not approve: \(told). Do not try another way. Tell them what is left.\(hint)")
        }
    }

    /// Why the running request may not look at that app.
    func offLimits(_ app: AppContext, for request: String? = nil) -> String? { Gate.offLimits(app) ?? (isOutside(request) ? Gate.startsAutomation(app) : nil) }

    /// What is opened, looked up as the executor will, since it may not be running yet.
    private func openedContext(_ what: String) -> AppContext {
        let path: String? =
            switch executor.resolveOpen(what.trimmingCharacters(in: .whitespacesAndNewlines)) {
            case .app(let path), .folder(let path): path
            case .link, nil: nil
            }
        let id = path.flatMap { Bundle(url: URL(filePath: $0))?.bundleIdentifier }
        return AppContext(name: what, bundleID: id)
    }

    /// Reports only. What is to be opened can be a whole address, so only its place goes out.
    private func refuse(_ action: Action, _ app: AppContext, _ why: String, for request: String?) {
        let (kind, name): (StepNote.Kind, String) =
            switch action {
            case .press: (.press, app.name)
            case .type: (.type, app.name)
            case .keys: (.keys, app.name)
            case .scroll: (.scroll, app.name)
            case .open(let what): (.open, place(what))
            }
        onRefusal(request ?? "", kind, name, why)
    }

    /// `reply`: the step as the brain is told of it, if not as the log has it.
    private func finish(_ outcome: ExecOutcome, _ says: String, _ app: AppContext, reply: String? = nil) -> StepResult {
        log.write(app: app.name, step: says, verdict: outcome.ok ? "done" : "failed", detail: outcome.error ?? outcome.via)
        let says = reply ?? says
        if outcome.ok { return .done(outcome.via == "ax-select" && says.hasPrefix("press ") ? "selected the row of " + says.dropFirst("press ".count) : says) }
        switch outcome.error {
        case "secure_field": return .failed("that is a password field, or the focus cannot be read. The person has to type there.")
        case "stale_target", "off_target_element": return .failed("that control has changed. Look again.")
        case "element_disabled": return .failed("that control is disabled.")
        case "another_control": return .failed("another control is in the middle of it. Press that one by its own id, if it is the right one.")
        case "ax_focus_failed": return .failed("that control did not say that it took it. Look before you try again.")
        case "no_focus": return .failed("the cursor did not go to that field, so nothing was typed. Look again.")
        case "moved": return .failed("the window with the focus changed, so what was typed may have gone elsewhere. Look before you do anything else.")
        case let error: return .failed("it did not work (\(error ?? "unknown")). Look again, or try another control.")
        }
    }

    // MARK: From a step to what is on the screen

    /// Where the cursor is. If the page cannot be read, that is somewhere unknown in it, unless it is a field.
    private static func target(_ focused: AXNode, isBlind: Bool) -> ActionTarget {
        var target = ScreenReader.target(focused)
        if isBlind, !target.isText, !target.isSecure { (target.names, target.isInWebPage) = ([], true) }
        return target
    }

    private static let containers: Set = [
        "AXApplication", "AXWindow", "AXSheet", "AXPopover", "AXDrawer", "AXGroup", "AXSplitGroup", "AXTabGroup", "AXRadioGroup", "AXScrollArea", "AXLayoutArea",
        "AXWebArea", "AXToolbar", "AXList", "AXTable", "AXOutline", "AXBrowser", "AXGrid", "AXUnknown", "",
    ]

    /// Whether this is around a place, and not what is there.
    private static func isAround(_ node: AXNode) -> Bool {
        let role = node.role
        return containers.contains(role) || role != "AXStaticText" && !node.children.isEmpty
    }

    /// It or what is around it, if that is a field or takes a press. A click goes there.
    private static func pressable(_ node: AXNode?) -> AXNode? {
        var next = node
        for _ in 0..<12 {
            guard let here = next, !["AXWebArea", "AXWindow", "AXApplication"].contains(here.role) else { return nil }
            if here.isText || here.isPressable { return here }
            next = here.parent
        }
        return nil
    }

    private func resolve(_ step: Step, in app: NSRunningApplication, isBlind: Bool, for request: String?) async throws(HandsError) -> Resolved {
        let pid = app.processIdentifier
        switch step {
        case .press(let id):
            let item = try find(id, in: app, for: request)
            return press(item.node, item.snapshot)
        case .click(let point):
            // What is pressed is what was judged: the control under the point, not the point.
            let deepest = await away { AXNode.application(pid: pid).elementOrDeepest(at: point) }
            if let node = Self.pressable(deepest), let snapshot = ElementReader.snapshot(node) { return press(node, snapshot) }
            guard Displays.containing(point) != nil else { throw .offScreen }
            // A window, a page or a group is around the place and not at it, so its name does not say what is there.
            let under = deepest.flatMap { isBlind || Self.isAround($0) ? nil : ScreenReader.target($0) }
            return Resolved(action: .press, target: under.flatMap { $0.names.isEmpty ? nil : $0 }, says: "click \(Self.name(under)) at \(Int(point.x)), \(Int(point.y))", spot: .place(point)) {
                Self.send([.mouseMoved, .leftMouseDown, .leftMouseUp], at: point, to: pid)
            }
        case .type(let text, let id, let replacing):
            let app = AXNode.application(pid: app.processIdentifier)
            let node: AXNode
            if let id { node = try find(id, in: app.pid, for: request).node } else if let focused = app.focused { node = focused } else { throw .noFocus }
            guard node.isText || node.isSecure || id == nil else { throw .notAField }
            guard let snapshot = ElementReader.snapshot(node) else { throw .gone }
            let target = Self.target(node, isBlind: isBlind)
            let shown = text.count > 200 ? text.prefix(200) + "…" : text
            func cursor() async throws(HandsError) -> ExecOutcome { try await focus(node, snapshot, for: request) }
            var ready: (@MainActor () async throws(HandsError) -> ExecOutcome)?
            if id != nil { ready = cursor }
            return Resolved(action: .type(text), target: target, says: "type “\(shown)” into \(Self.name(target))", frame: Self.frame(snapshot), label: Self.label(target, snapshot.name), field: node, ready: ready) { [self] () throws(HandsError) in
                var snapshot = snapshot
                if id != nil {
                    // The field may have scrolled into view.
                    guard let now = ElementReader.snapshot(node), now.role == snapshot.role, now.name == snapshot.name else { throw .gone }
                    snapshot = now
                }
                let mapping = Self.mapping(snapshot)
                if replacing {
                    let all = executor.execute(.press(keys: ["cmd", "a"]), mapping: mapping)
                    guard all.ok else { return all }
                }
                if id != nil { return executor.executeElement(.typeElement(n: 1, text: text), node: node, expected: snapshot, mapping: mapping, axOnly: true) }
                // Without a field the executor would take the one it used last. Keys go to what has the cursor.
                executor.preferAX = node.isText
                defer { executor.preferAX = true }
                return executor.execute(.type(text: text), mapping: mapping)
            }
        case .keys(let keys):
            let focused = AXNode.application(pid: app.processIdentifier).focused
            let target = focused.map { Self.target($0, isBlind: isBlind) }
            return Resolved(action: .keys(keys), target: target, says: "press \(keys.joined(separator: "+")) on \(Self.name(target))", spot: focused.map { .control($0, $0.frame ?? .null) }) { [executor] in
                executor.execute(.press(keys: keys), mapping: ScreenReader.pixels(of: Displays.main))
            }
        case .scroll(let id, let down, let right):
            var frame: CGRect?
            if let id { frame = try find(id, in: app, for: request).node.frame } else {
                let node = AXNode.application(pid: app.processIdentifier)
                frame = node.windows.first?.frame
            }
            guard let frame else { throw .gone }
            let middle = CGPoint(x: frame.midX, y: frame.midY)
            guard Displays.containing(middle) != nil else { throw .offScreen }
            return Resolved(action: .scroll, target: nil, says: "scroll") {
                Self.send([.scrollWheel], at: middle, to: pid, down: down, right: right)
            }
        case .open, .openHidden, .wait: throw .gone
        }
    }

    private func press(_ node: AXNode, _ snapshot: ElementSnapshot) -> Resolved {
        // A click on a text in a control presses the control, so that is what is judged and pressed.
        if let around = Self.pressable(node), !CFEqual(around.element, node.element), let its = ElementReader.snapshot(around) { return press(around, its) }
        let target = ScreenReader.target(node)
        // An item of a menu that is not open has no place to point at.
        let isShut = snapshot.role == "AXMenuItem" && Self.frame(snapshot).isEmpty
        return Resolved(action: .press, target: target, says: "press \(Self.name(target))", frame: isShut ? nil : Self.frame(snapshot), label: Self.label(target, snapshot.name), spot: .control(node, Self.frame(snapshot))) { [executor] in
            // A row or a text has no press of its own. A row can be selected, which is what a click does. Anything else gets a click.
            if !node.isText, !node.actions.contains(kAXPressAction) {
                guard snapshot.enabled else { return ExecOutcome(ok: false, error: "element_disabled", via: "none") }
                if Self.select(node) { return ExecOutcome(ok: true, via: "ax-select") }
                let frame = Self.frame(snapshot)
                let middle = CGPoint(x: frame.midX, y: frame.midY)
                guard Self.isAlone(node, at: middle) else { return ExecOutcome(ok: false, error: "another_control", via: "none") }
                return Self.send([.mouseMoved, .leftMouseDown, .leftMouseUp], at: middle, to: snapshot.pid)
            }
            // Its own click after a press that failed names no window. It would do nothing and still count as done.
            return executor.executeElement(.pressElement(n: 1), node: node, expected: snapshot, mapping: nil, axOnly: true)
        }
    }

    /// Puts the cursor in a field and waits until it is there. Chromium says yes at once and does it a moment later,
    /// and what is typed goes to the field that has the cursor.
    private func focus(_ node: AXNode, _ snapshot: ElementSnapshot, for request: String?) async throws(HandsError) -> ExecOutcome {
        let outcome = executor.executeElement(.focusElement(n: 1), node: node, expected: snapshot, mapping: nil, axOnly: true)
        guard outcome.ok else { return outcome }
        let app = AXNode.application(pid: node.pid)
        for _ in 0..<25 {
            if let focused = app.focused, CFEqual(focused.element, node.element) { return outcome }
            try await pause(0.02, for: request)
        }
        return ExecOutcome(ok: false, error: "no_focus", via: "none")
    }

    /// Selects the row that this is, or whose text or cell it is. A list in the background ignores the first click, so a click
    /// would do nothing. Anything else in a row, such as a picture, may do something of its own.
    private static func select(_ node: AXNode) -> Bool {
        guard ["AXRow", "AXCell", "AXStaticText"].contains(node.role) else { return false }
        var next: AXNode? = node
        for _ in 0..<5 {
            guard let here = next, !here.isText, !AXNode.pressRoles.contains(here.role) else { return false }
            if here.role == "AXRow" {
                return here.set(kAXSelectedAttribute, kCFBooleanTrue) && here.attr(kAXSelectedAttribute) as? Bool == true
            }
            next = here.parent
        }
        return false
    }

    /// Whether a click there goes to what was judged, and not to another control in it, over it or around it.
    private static func isAlone(_ node: AXNode, at point: CGPoint) -> Bool {
        var next = AXNode.application(pid: node.pid).elementOrDeepest(at: point)
        var isFound = false
        for _ in 0..<200 {
            guard let here = next else { return false }
            if ["AXWindow", "AXApplication"].contains(here.role) { return isFound }
            if CFEqual(here.element, node.element) { isFound = true } else if here.isText || here.isSecure || here.isPressable { return false }
            next = here.parent
        }
        return false
    }

    private func find(_ id: String, in app: NSRunningApplication, for request: String?) throws(HandsError) -> ScreenReader.Known {
        try find(id, in: app.processIdentifier, for: request)
    }

    private func find(_ id: String, in pid: pid_t, for request: String?) throws(HandsError) -> ScreenReader.Known {
        guard let item = reader(for: request).element(id), item.node.pid == pid else { throw .unknown(id) }
        if ElementCheck.changed(item.snapshot, ElementReader.snapshot(item.node)) != nil { throw .gone }
        return item
    }

    /// Sends a click or a scroll to the window of that app under a place. The real pointer and the focus stay where they are.
    ///
    /// Freefall's own such events name no window. macOS 27.4 delivers them all the same, and then the app has
    /// nowhere to put them: nothing happens, without an error. AppKit's events carry the window and the place in it.
    private static func send(_ kinds: [CGEventType], at point: CGPoint, to pid: pid_t, down: Int = 0, right: Int = 0) -> ExecOutcome {
        let failed = ExecOutcome(ok: false, error: "no window of that app is there", via: "none")
        guard let target = window(of: pid, at: point), let height = NSScreen.screens.first?.frame.height else { return failed }
        // The place in the window from its top left, turned over as AppKit counts from the bottom of the main display.
        let place = NSPoint(x: point.x - target.frame.minX, y: height - (point.y - target.frame.minY))
        let events = kinds.compactMap { kind in
            NSEvent.mouseEvent(
                with: kind == .scrollWheel ? .mouseMoved : NSEvent.EventType(rawValue: UInt(kind.rawValue))!, location: place, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.number, context: nil, eventNumber: 0,
                clickCount: kind == .mouseMoved || kind == .scrollWheel ? 0 : 1, pressure: kind == .leftMouseDown ? 1 : 0)?.cgEvent
        }
        guard events.count == kinds.count else { return failed }
        InjectedInput.shared.begin()
        defer { InjectedInput.shared.end() }
        for (kind, event) in zip(kinds, events) {
            if kind == .scrollWheel {
                event.type = .scrollWheel
                for (lines, line, exact, points) in [
                    (down, CGEventField.scrollWheelEventDeltaAxis1, CGEventField.scrollWheelEventFixedPtDeltaAxis1, CGEventField.scrollWheelEventPointDeltaAxis1),
                    (right, .scrollWheelEventDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis2, .scrollWheelEventPointDeltaAxis2),
                ] {
                    let lines = -min(max(lines, -200), 200)
                    event.setIntegerValueField(line, value: Int64(lines))
                    event.setIntegerValueField(points, value: Int64(lines * 10))
                    event.setDoubleValueField(exact, value: Double(lines))
                }
            }
            // So that it can never pass for the person's own click.
            event.setIntegerValueField(.eventSourceUserData, value: Freefall.eventTag)
            event.postToPid(pid)
        }
        return ExecOutcome(ok: true, via: "window-events")
    }

    /// The first window of that app under a place, from the front.
    static func window(of pid: pid_t, at point: CGPoint) -> (number: Int, frame: CGRect)? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for window in windows where window[kCGWindowOwnerPID as String] as? pid_t == pid {
            guard let number = window[kCGWindowNumber as String] as? Int, let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                let frame = CGRect(dictionaryRepresentation: bounds), frame.contains(point)
            else { continue }
            return (number, frame)
        }
        return nil
    }

    private static func frame(_ snapshot: ElementSnapshot) -> CGRect {
        CGRect(x: snapshot.frame[0], y: snapshot.frame[1], width: snapshot.frame[2], height: snapshot.frame[3])
    }

    private static func mapping(_ snapshot: ElementSnapshot) -> Mapping {
        let middle = CGPoint(x: snapshot.frame[0] + snapshot.frame[2] / 2, y: snapshot.frame[1] + snapshot.frame[3] / 2)
        return ScreenReader.pixels(of: Displays.containing(middle) ?? Displays.main)
    }

    /// Not the words of a row, a link or anything that is named by the text inside it: those can be a
    /// message, or what was just typed into a search.
    static func label(_ target: ActionTarget, _ snapshotName: String) -> String? {
        guard let name = target.names.first else { return nil }
        if target.isText { return name }
        // Its title and its label come first there.
        let own = snapshotName.split(separator: "\u{1F}", omittingEmptySubsequences: false).prefix(2)
        return target.role != "AXLink" && AXNode.pressRoles.contains(target.role) && own.contains { $0 == name } ? name : nil
    }

    private static func note(_ step: Step, _ label: String?, _ app: AppContext) -> StepNote {
        let kind: StepNote.Kind =
            switch step {
            case .press: .press
            case .click: .click
            case .type: .type
            case .keys: .keys
            case .scroll, .wait: .scroll
            case .open, .openHidden: .open
            }
        return StepNote(kind: kind, name: label, app: app.name)
    }

    private static func name(_ target: ActionTarget?) -> String {
        guard let name = target?.names.first else { return "something without a name" }
        return "“\(name.count > 80 ? name.prefix(80) + "…" : name)”"
    }

    // MARK: Opening

    func open(_ what: String, show: Bool, doubt: Doubt?, for request: String?) async throws(HandsError) -> StepResult {
        let context = AppContext(name: what, bundleID: nil)
        // Before anything is asked: no yes and no consent covers it.
        if opensCommandFiles(what) {
            refuse(.open(what), context, Self.commandFiles, for: request)
            return .failed("not allowed: \(Self.commandFiles)")
        }
        let pass = Pass()
        if let refusal = try await permit(.open(what), nil, context, says: "open \(what)", doubt: doubt, pass: pass, for: request) { return refusal }
        await takeTurn(for: request)
        defer { turns.give() }
        executor.targetApp = nil
        if let why = refusedShowing(what) { return .failed(why) }
        // An app that is off limits stays so under any name.
        // Unless it is the very app that they allowed to be opened.
        if let app = app(named: what), let why = offLimits(app, for: request), pass.item == nil || identify(app) != opened(what) {
            refuse(.open(what), context, why, for: request)
            return .failed("not allowed: \(why).")
        }
        executor.mode = show ? .drive : .background
        defer { executor.mode = .background }
        let note = StepNote(kind: .open, name: nil, app: place(what), isAddress: Self.site(what) != nil)
        onStep(request ?? "", note, false)
        defer { onStep(request ?? "", note, true) }
        // Nothing may come between this and the step.
        try check(request)
        guard spend(pass, in: nil, context) else { return .failed(Self.accessGone) }
        // What comes forward now does so for this, and not for a step out of sight.
        if show { hidden.opened = .now }
        return finish(executor.execute(.open(target: what), mapping: nil), "open \(what)", context)
    }

    /// A visible open would bring what is worked in out of sight onto the person's screen. Why it is not made.
    func refusedShowing(_ what: String) -> String? {
        var found = shownByOpening(what)
        // A link opens in the app that handles it, which would show that one.
        let name = what.trimmingCharacters(in: .whitespacesAndNewlines)
        var opening: URL?
        if let link = try? OpenTarget.linkURL(name) { opening = handler(link) }
        else if case .app(let path) = executor.resolveOpen(name) { opening = URL(filePath: path) }
        if let id = opening.flatMap({ Bundle(url: $0)?.bundleIdentifier }) {
            if beside.values.contains(where: { $0.bundleID == id }) { return "that app is taken by another task." }
            found = NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: isHiddenApp) ?? found
        }
        if let url = appURL(name), let id = Bundle(url: url)?.bundleIdentifier, beside.values.contains(where: { $0.bundleID == id }) {
            return "that app is taken by another task."
        }
        if let found, isHiddenApp(found) {
            return "that app is being worked in out of sight, or was until just now. Only the person brings it into view. Tell them."
        }
        return nil
    }

    // MARK: Out of sight

    /// Before each step: true if the app is on the hidden display and all there is as it has to be. Throws once that has ended.
    func stillAway(_ app: NSRunningApplication, for request: String? = nil) throws(HandsError) -> Bool {
        let hidden = display(for: request)
        let pid = app.processIdentifier
        let was = hidden.pid == pid
        if was { hidden.sweep() }
        if let why = hidden.ended[pid] { throw .noLongerAway(why) }
        return was && hidden.pid == pid
    }

    /// Judged and logged like any open. Where it cannot be done out of sight, it is not done at all.
    func openHidden(_ what: String, doubt: Doubt? = nil, for request: String?) async throws(HandsError) -> StepResult {
        if opensCommandFiles(what) {
            refuse(.open(what), AppContext(name: what, bundleID: nil), Self.commandFiles, for: request)
            return .failed("not allowed: \(Self.commandFiles)")
        }
        let says = "open \(what) out of sight"
        if let refusal = try await permit(.open(what), nil, AppContext(name: what, bundleID: nil), says: says, doubt: doubt, consents: false, for: request) { return refusal }
        let name = what.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = appURL(name), let id = Bundle(url: url)?.bundleIdentifier else { return .failed("that is not an app on this Mac that can be worked in out of sight.") }
        let title = url.deletingPathExtension().lastPathComponent
        let context = AppContext(name: title, bundleID: id)
        if let why = offLimits(context, for: request) {
            refuse(.open(what), context, why, for: request)
            return .failed("not allowed: \(why).")
        }
        guard let task = task(request) else { throw .over }
        if isBeside(request), let own = task.bundleID, own != id { return .failed("this task works in one app, and that is another.") }
        guard !isTaken(id, except: request) else { return .failed("that app is taken by another task.") }
        // Reserved from here, so that no other task starts it meanwhile.
        let had = task.bundleID
        (task.bundleID, task.appName) = (id, title)
        let display = display(for: request)
        prepare(display, for: request)
        var note = StepNote(kind: .open, name: nil, app: title)
        note.isOutOfSight = true
        onStep(request ?? "", note, false)
        defer { onStep(request ?? "", note, true) }
        try check(request)
        do {
            task.pid = try await display.start(name: title, app: url, bundleID: id) { [weak self] in (try? self?.check(request)) != nil }
            // One that a task of this request had before is this one's now.
            if let pid = task.pid { gone[pid] = nil }
        } catch {
            task.bundleID = had
            try check(request)
            let why = (error as? HiddenRefusal)?.why ?? error.localizedDescription
            log.write(app: title, step: says, verdict: "failed", detail: why)
            return .failed("\(why). It was not opened in sight instead, and do not do that unless the person asks for it.")
        }
        log.write(app: title, step: says, verdict: "done", detail: display.isNeverShown ? "never shown" : "hidden display")
        return .done(says)
    }

    private static func site(_ what: String) -> String? {
        guard let parts = URLComponents(string: what.trimmingCharacters(in: .whitespacesAndNewlines)), parts.scheme != nil, let host = parts.host, !host.isEmpty
        else { return nil }
        return host
    }

    /// The site of an address, or an app or folder that is there. Anything else can hold words that
    /// were typed or searched for.
    func place(_ what: String) -> String {
        let text = what.trimmingCharacters(in: .whitespacesAndNewlines)
        if let host = Self.site(text) { return host }
        if text.contains(":") { return "a link" }
        // As the executor will look it up.
        return switch executor.resolveOpen(text) {
        case .app(let path): URL(filePath: path).deletingPathExtension().lastPathComponent
        case .folder(let path): URL(filePath: path).lastPathComponent
        case .link, nil: "something"
        }
    }

    // MARK: An app that is never shown

    /// macOS keeps its windows off the screen, also new ones and sheets. So New, Open and Settings are judged like any step. These are not done.
    nonisolated static let showsIt = "that would minimise or resize its window, hide or show apps, or open the Help menu. It is not done out of sight."
    /// Measured on 2026-12-28: Dictionary quit when its Print sheet came up hidden, and macOS asked on the real screen whether another app
    /// may look for devices on the network.
    nonisolated static let printsIt = "that would open Print or Page Setup, which is not done out of sight: macOS may ask the person something on their screen, and the app may quit. Tell the person what is left to print."
    nonisolated static let needsScreen = "its window is never on a screen, so there is no clicking by place, scrolling or dragging. Use the list of controls: press, or type into a field."
    nonisolated static let leavesByLink = "that opens a link in another app, which would come forward. It is not done out of sight. Tell the person the address instead."
    nonisolated static let opensAMenu = "that would open a menu, which is not done out of sight. Use the command's keyboard shortcut, or a control in the window."

    nonisolated static func showsIt(keys: [String]) -> Bool {
        let parsed = keys.map(Keys.parseCombo)
        guard !parsed.contains(nil) else { return true }
        let pressed = Set(parsed.compactMap(\.self).flatMap(\.self).map { $0.hasPrefix("right") && $0 != "right" ? String($0.dropFirst(5)) : $0 })
        if pressed.contains("fn") || pressed.contains("help") { return true }
        guard pressed.contains("cmd") else { return false }
        return !pressed.isDisjoint(with: ["m", "h"]) || pressed.contains("control") && pressed.contains("f") || pressed.contains("shift") && pressed.contains("/")
    }

    /// Print and Page Setup, by the shortcut.
    nonisolated static func printsIt(keys: [String]) -> Bool {
        let pressed = Set(keys.compactMap(Keys.parseCombo).flatMap(\.self).map { $0 == "rightcmd" ? "cmd" : $0 })
        return pressed.isSuperset(of: ["cmd", "p"])
    }

    /// The same for a menu item or a button, by selector, shortcut or English name.
    nonisolated static func printsIt(identifier: String, title: String, shortcut: String?, modifiers: Int) -> Bool {
        if ["print:", "printDocument:", "runPageLayout:"].contains(identifier) { return true }
        if modifiers & 8 == 0, shortcut?.lowercased() == "p" { return true }
        return ["print", "page setup"].contains(title.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".… ")))
    }

    /// A menu item, by the selector that AppKit names it after, its shortcut and its English name. `modifiers`: 2 is Option,
    /// 4 is Control, and 8 means no Command.
    nonisolated static func showsIt(subrole: String, identifier: String, title: String, shortcut: String?, modifiers: Int, app: String) -> Bool {
        if ["AXMinimizeButton", "AXFullScreenButton", "AXZoomButton"].contains(subrole) { return true }
        let selectors = ["performMiniaturize:", "miniaturizeAll:", "performZoom:", "zoomAll:", "toggleFullScreen:", "hide:", "hideOtherApplications:", "unhideAllApplications:", "arrangeInFront:", "showHelp:"]
        if selectors.contains(identifier) { return true }
        if modifiers & 8 == 0, let key = shortcut?.lowercased(), key == "m" || key == "h" || key == "f" && modifiers & 4 != 0 { return true }
        let names = ["minimize", "minimise", "minimize all", "zoom", "zoom all", "enter full screen", "exit full screen", "show all", "hide others", "hide \(app.lowercased())", "bring all to front"]
        return names.contains(title.lowercased())
    }

    /// Another app opens it. A link stays only if its kind is known to, and other controls carry addresses of many kinds.
    nonisolated static func isOutward(_ url: URL?, isLink: Bool = false) -> Bool {
        guard let scheme = url?.scheme?.lowercased() else { return false }
        if isLink { return !["file", "x-dictionary", "help"].contains(scheme) }
        return ["http", "https", "mailto", "tel", "facetime", "facetime-audio", "sms", "imessage", "shortcuts"].contains(scheme)
    }

    /// What is asked of a control, and of each thing around it.
    struct Part {
        var role = ""
        var subrole = ""
        var url: URL?
        var identifier = ""
        var title = ""
        var shortcut: String?
        var modifiers = 0
        var isInHelpMenu = false
    }

    /// Why this step is not taken in an app that is never shown. `chain`: the control that it goes to, then what is around it.
    nonisolated static func refusedUnseen(_ step: Step, on chain: [Part], app: String) -> String? {
        // Nil for a press.
        var keys: Set<String>?
        switch step {
        case .press: break
        case .keys(let pressed):
            if showsIt(keys: pressed) { return showsIt }
            if printsIt(keys: pressed) { return printsIt }
            keys = Set(pressed.compactMap(Keys.parseCombo).flatMap(\.self))
        // Without a field it goes to what has the cursor, and a space or a new line presses what is no field.
        case .type(let text, nil, _) where !AXNode.textRoles.contains(chain.first?.role ?? ""):
            keys = Set((text.contains(" ") ? ["space"] : []) + (text.contains(where: \.isNewline) ? ["return"] : []))
        default: return nil
        }
        guard let node = chain.first else { return nil }
        let presses = keys.map { !$0.isDisjoint(with: ["return", "space"]) } ?? true
        let arrows = keys.map { !$0.isDisjoint(with: ["up", "down"]) } ?? false
        // Nothing measured says that the menu of such a control stays off the screen. In a combo box, keys other than arrows write.
        let hasMenu = chain.contains { ["AXPopUpButton", "AXMenuButton", "AXColorWell"].contains($0.role) && (presses || arrows) }
            || chain.contains { $0.role == "AXComboBox" && (keys == nil || arrows) }
        if hasMenu { return opensAMenu }
        guard presses else { return nil }
        // A text in a link is pressed as the link is.
        if chain.contains(where: { isOutward($0.url, isLink: $0.role == "AXLink") }) { return leavesByLink }
        if node.role == "AXMenuBarItem" { return opensAMenu }
        if printsIt(identifier: node.identifier, title: node.title, shortcut: node.shortcut, modifiers: node.modifiers) { return printsIt }
        if showsIt(subrole: node.subrole, identifier: node.identifier, title: node.title, shortcut: node.shortcut, modifiers: node.modifiers, app: app) { return showsIt }
        return node.role == "AXMenuItem" && node.isInHelpMenu ? showsIt : nil
    }

    private static func refusedUnseen(_ step: Step, _ spot: Spot?, app: String) -> String? {
        var chain: [Part] = []
        if case .control(let node, _) = spot {
            var next: AXNode? = node
            for _ in 0..<12 {
                guard let here = next, !["AXWebArea", "AXWindow", "AXApplication", "AXMenuBar"].contains(here.role) else { break }
                var part = Part(role: here.role, url: here.attr(kAXURLAttribute) as? URL)
                if chain.isEmpty {
                    (part.subrole, part.identifier, part.title) = (here.subrole, here.identifier, here.title)
                    (part.shortcut, part.modifiers) = (here.string("AXMenuItemCmdChar"), here.attr("AXMenuItemCmdModifiers") as? Int ?? 0)
                    part.isInHelpMenu = part.role == "AXMenuItem" && isInHelpMenu(here)
                }
                chain.append(part)
                next = here.parent
            }
        }
        return refusedUnseen(step, on: chain, app: app)
    }

    /// The last menu of the bar, if it is the app's Help menu.
    private static func isInHelpMenu(_ item: AXNode) -> Bool {
        var next = item.parent
        for _ in 0..<12 {
            guard let here = next else { return false }
            if here.role == "AXMenuBarItem" {
                guard let last = here.parent?.children.last, CFEqual(last.element, here.element) else { return false }
                return here.title == "Help" || here.children.contains { $0.children.contains { $0.identifier == "showHelp:" } }
            }
            next = here.parent
        }
        return false
    }

    // MARK: The clipboard

    /// It is one for all, and macOS does not say who put something there. So a task beside the others never uses it: it could read what the
    /// person copied, or take its place.
    nonisolated static let clipboardIsTheirs = "the clipboard is the person's, who works beside this task. Read the text with look, and type it."

    /// Whether this step copies, cuts or pastes, by its keys, or by the shortcut, the name or what macOS calls the item that is pressed.
    private static func usesClipboard(_ step: Step, _ spot: Spot?) -> Bool {
        if case .keys(let keys) = step { return usesClipboard(keys: keys) }
        guard case .control(let node, _) = spot, ["AXMenuItem", "AXButton"].contains(node.role) else { return false }
        return usesClipboard(shortcut: node.string("AXMenuItemCmdChar"), names: [node.title, node.string("AXDescription") ?? "", node.string("AXIdentifier") ?? ""])
    }

    nonisolated static func usesClipboard(keys: [String]) -> Bool {
        let pressed = keys.compactMap(Keys.parseCombo).flatMap(\.self)
        return pressed.contains { $0.hasSuffix("cmd") } && !Set(pressed).isDisjoint(with: ["c", "x", "v"])
    }

    nonisolated static func usesClipboard(shortcut: String?, names: [String]) -> Bool {
        ["c", "x", "v"].contains(shortcut?.lowercased()) || names.contains { name in
            ["copy", "cut", "paste"].contains(String(name.lowercased().prefix(while: \.isLetter)))
        }
    }

    // MARK: The person comes first

    /// Work in an app waits while the person is using that same app.
    func waitForPerson(in app: NSRunningApplication, for request: String?) async throws(HandsError) -> StepResult? {
        for _ in 0..<40 {
            try check(request)
            if !isInUse(app) { return nil }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return .failed("the person is using that app. Wait a little, then look again.")
    }
}

public enum HandsError: LocalizedError, Equatable {
    case needsAccessibility, gone, noFocus, notAField, offScreen, stopped, over
    case unknown(String)
    case offLimits(String)
    case noLongerAway(String)

    public var errorDescription: String? {
        switch self {
        case .needsAccessibility: "skymac needs Accessibility permission. Ask the person to turn it on in System Settings."
        case .gone: "that control has changed or is gone. Look again."
        case .noFocus: "nothing has the cursor. Name a field."
        case .notAField: "that is not a text field."
        case .offScreen: "that point is not on a display."
        case .stopped: "stopped: the person pressed Stop. Do not go on. Wait for a new request."
        case .over: "this request is over: the person asked for something else, or it has ended. Do not go on."
        case .unknown(let id): "there is no \(id) in that app. Look again and use an id from the result."
        case .offLimits(let why): "not allowed: \(why)."
        case .noLongerAway(let why): "the work out of sight in that app has ended: \(why). Do not go on there. Tell the person."
        }
    }
}

/// What acts for `HiddenDisplay`. Only that calls it, and only for the app that it started itself,
/// or for another app's window that macOS put where nobody can see it.
private final class MacSystem: MacScreens, HiddenSystem {
    func open(_ app: URL) async throws -> pid_t { try await open(app, []) }

    /// With this argument an app does not reopen the person's windows, and what macOS saved of them stays.
    func openUnseen(_ app: URL) async throws -> pid_t { try await open(app, ["-ApplePersistenceIgnoreState", "YES"]) }

    private func open(_ app: URL, _ arguments: [String]) async throws -> pid_t {
        let how = NSWorkspace.OpenConfiguration()
        (how.activates, how.hides, how.addsToRecentItems) = (false, true, false)
        // Without a document TextEdit begins with its Open panel. This makes it an empty one, for this start alone.
        how.arguments = ["-NSShowAppCentricOpenPanelInsteadOfUntitledFile", "NO"] + arguments
        return try await NSWorkspace.shared.openApplication(at: app, configuration: how).processIdentifier
    }

    /// Unhiding this way does not activate it.
    func setHidden(_ pid: pid_t, _ isHidden: Bool) {
        AXUIElementSetAttributeValue(AXNode.application(pid: pid).element, kAXHiddenAttribute as CFString, isHidden ? kCFBooleanTrue : kCFBooleanFalse)
    }

    func giveMain(_ pid: pid_t) {
        let app = AXNode.application(pid: pid)
        guard app.attr(kAXMainWindowAttribute) == nil, let window = app.windows.first else { return }
        AXUIElementSetAttributeValue(window.element, kAXMainAttribute as CFString, kCFBooleanTrue)
    }

    func move(_ window: HiddenWindow, to point: CGPoint) {
        var point = point
        guard let value = AXValueCreate(.cgPoint, &point) else { return }
        AXUIElementSetAttributeValue(window.handle as! AXUIElement, kAXPositionAttribute as CFString, value)
    }

    func bringForward(_ pid: pid_t) { NSRunningApplication(processIdentifier: pid)?.activate() }

    func warp(to point: CGPoint) {
        CGWarpMouseCursorPosition(point)
        CGAssociateMouseAndMouseCursorPosition(1)
    }
}

/// True for a click a person made with a mouse or trackpad, and not one any program sent.
public enum RealClick {
    public static func made(_ event: NSEvent?) -> Bool {
        guard let event, [.leftMouseUp, .leftMouseDown].contains(event.type), let cg = event.cgEvent else { return false }
        return !InjectedInput.isOurs(cg) && cg.getIntegerValueField(.eventSourceUnixProcessID) == 0
            && cg.getIntegerValueField(.eventSourceStateID) == Int64(CGEventSourceStateID.hidSystemState.rawValue)
    }
}

// MARK: Commands

extension Hands {
    /// The one way to a command: the person's own running request, not stopped, and a grant of theirs. Commands run one
    /// at a time, in the grant's folder and in macOS's fence, and only once that fence was seen to hold. `.failed` if
    /// none ran to its own end.
    public func shell(_ command: String, seconds: Int = 60, for request: String?) async -> StepResult {
        do { return try await commanding(command, seconds, request) } catch { return .failed(error.localizedDescription) }
    }

    private func commanding(_ command: String, _ seconds: Int, _ request: String?) async throws(HandsError) -> StepResult {
        try check(request)
        guard let request, request == self.request, !isOutside, !isBeside(request) else {
            return .failed("commands are only for the person's own request. Do not try another way.")
        }
        guard (1...Self.mostCommand).contains(command.count), !command.contains("\0") else { return .failed("a command is 1 to \(Self.mostCommand) characters.") }
        guard (1...Self.mostSeconds).contains(seconds) else { return .failed("seconds is 1 to \(Self.mostSeconds).") }
        let ask = "ask with consent first, kind shell, once for the whole task."
        guard shellGrant != nil else { return .failed(ask) }
        while shell.running != nil { try await pause(0.05, for: request) }
        guard let grant = shellGrant else { return .failed(ask) }
        // From here on, whatever ends the grant ends this.
        let handle = Fence.Handle()
        if shell.grant != grant.id { (shell.grant, shell.count) = (grant.id, 0) }
        shell.running = handle
        onCommandRunning()
        defer {
            shell.running = nil
            onCommandRunning()
        }
        listen()
        var holds: Bool { shellGrant?.id == grant.id && !handle.isCancelled && self.request == request }
        guard let folder = folder(of: grant.id) else { return .failed("the folder for commands could not be made. Nothing was run.") }
        let developer = await developer()
        guard holds else { return .failed(Self.commandEnded) }
        if !shell.checked.contains(grant.id) {
            let held = await checkFence(folder, developer)
            guard holds else { return .failed(Self.commandEnded) }
            guard let held else {
                log.write(app: "", step: "command", verdict: "not run", detail: "the fence could not be tried")
                return .failed("macOS's fence could not be tried to the end, so nothing was run. The Mac may be short of memory or busy. Try again later, or tell the person.")
            }
            guard held else {
                log.write(app: "", step: "command", verdict: "not run", detail: "the fence did not hold")
                endCommands(of: grant.id)
                return .failed("macOS did not hold the fence, so nothing was run, and the access to commands has ended. Do not try another way. Tell the person.")
            }
            shell.checked.insert(grant.id)
        }
        onCommand(request, command, nil)
        let outcome = await runFenced(Fence.Job(command: command, folder: folder, developer: developer, seconds: Double(seconds)), handle)
        // The folder was used now.
        utimes(folder, nil)
        let run = CommandRun(
            code: outcome.code, ending: outcome.ending.rawValue, seconds: outcome.seconds, out: Self.printed(outcome.out), error: Self.printed(outcome.error))
        if outcome.ending != .notRun { shell.count += 1 }
        // Counts, a code and a time, and nothing of the command.
        let code = run.code.map { "exit \($0), " } ?? ""
        log.write(app: "", step: "command", verdict: run.ending, detail: "\(code)\(Int(run.seconds.rounded())) s, \(shell.count) so far")
        onCommand(request, command, run)
        // A use is noted in the request that runs, so not for one that was replaced.
        if self.request == request, let item = shellGrant?.items.first(where: { $0.kind == .shell }), shellGrant?.id == grant.id { onConsent(.used(item)) }
        guard holds, outcome.ending != .access else { return .failed(Self.commandEnded) }
        if outcome.ending == .notRun { return .failed("the command could not be started. Nothing was run.") }
        return .done(Self.reply(run, seconds: seconds))
    }

    static let commandEnded = "access to commands ended, so the command was ended or not run."
}
