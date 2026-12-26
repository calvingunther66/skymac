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
}

/// What a person is asked before a risky step.
public struct Question: Equatable, Sendable {
    public let app: String
    public let what: String
    public let why: String
    /// Shown in full, for something long that they agree to, such as a skill.
    public let detail: String?

    public init(app: String, what: String, why: String, detail: String? = nil) {
        (self.app, self.what, self.why, self.detail) = (app, what, why, detail)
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
    public typealias Approver = @MainActor (Question) async -> Bool

    private let executor = Executor(mode: .background)
    private let reader = ScreenReader()
    private let approve: Approver
    private let log: ActionLog
    private let tap = UserInputTap(clock: SessionClock())
    private var tapping = false
    /// Without the permission macOS would ask for another one here. A test puts its own in this place.
    lazy var startTap: @MainActor () -> Bool = { [tap] in AXPermission.trusted && tap.start() }

    /// The one request that may look and act. Nil between requests, and then nothing may.
    public private(set) var request: String?
    /// Set by Stop, and only cleared by a new request.
    public private(set) var isStopped = false
    public var onStop: () -> Void = {}
    /// Just before a press or typing: where, on what and in which app. For the pointer that shows it.
    public var onAim: @MainActor (CGRect, String, pid_t) async -> Void = { _, _, _ in }
    /// A step that may go ahead begins, and later ends: request, step, whether it is over. It only reports.
    public var onStep: @MainActor (String, StepNote, Bool) -> Void = { _, _, _ in }
    /// The brain has read the screen history in this conversation. See `Gate.judge`.
    public var knowsHistory = false

    public init(log: ActionLog, approve: @escaping Approver) {
        self.log = log
        self.approve = approve
        AXUIElementSetMessagingTimeout(AXNode.systemWide.element, 1)
        tap.onDecision = { [weak self] decision, _ in
            // Escape twice stops skymac only while it is at work, and otherwise belongs to the app in front.
            guard decision == .killAll, let self else { return }
            tap.resetKillSwitch()
            if request != nil { stop() }
        }
    }

    /// The tap does not hold on to what it calls, so it has to end first.
    isolated deinit { tap.stop() }

    // MARK: Requests

    /// The person asked for something: that alone lifts a Stop. Returns the request's id, which
    /// every step has to bring. A request that was still running may do nothing more.
    public func begin() -> String {
        let id = UUID().uuidString
        (request, isStopped) = (id, false)
        // An Escape from before does not count as the first of two.
        tap.resetKillSwitch()
        listen()
        return id
    }

    /// The request is done or given up. What it still has under way may do nothing more.
    public func end() { request = nil }

    /// Throws if this request may not go on. To be asked again after every wait.
    public func check(_ request: String?) throws(HandsError) {
        // An old request learns that it is over, also while a Stop holds.
        if let current = self.request, current != request { throw .over }
        if isStopped { throw .stopped }
        if request == nil || self.request == nil { throw .over }
    }

    /// Escape works from the start of a request, also before the first step and while a card is open.
    private func listen() {
        if !tapping { tapping = startTap() }
    }

    /// One press of Escape, as the tap hears it. For tests, which send no real keys.
    func hearEscape(at time: Double) { tap.handle(ObservedInput(kind: .keyDown, keyCode: Keys.escapeKeyCode, time: time)) }

    public func stop() {
        isStopped = true
        executor.releaseAll()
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

    public func look(at app: NSRunningApplication, limit: Int = 150) async throws(HandsError) -> Reading {
        guard AXPermission.trusted else { throw .needsAccessibility }
        if let why = Gate.offLimits(Self.context(app)) { throw .offLimits(why) }
        return await reader.read(app, limit: min(max(limit, 20), 400))
    }

    public func windowTitles(of app: NSRunningApplication) async -> [String] {
        let pid = app.processIdentifier
        return await away { AXNode.application(pid: pid).windows.map(\.title).filter { !$0.isEmpty } }
    }

    /// Nil if the whole window could not be read.
    func secureFrames(of app: NSRunningApplication) async -> [CGRect]? {
        let result = await WindowReader.read(app.processIdentifier, limit: 1300)
        guard !result.isLate, !result.isCut else { return nil }
        return result.items.filter { $0.entry.info.role == "AXSecureTextField" }.map {
            let frame = $0.entry.snapshot.frame
            return CGRect(x: frame[0], y: frame[1], width: frame[2], height: frame[3])
        }
    }

    static func context(_ app: NSRunningApplication) -> AppContext {
        AppContext(name: app.localizedName ?? "", bundleID: app.bundleIdentifier)
    }

    // MARK: Acting

    private struct Resolved {
        let action: Action
        let target: ActionTarget?
        /// For the card and the log. Typed text is not in the log.
        let says: String
        var frame: CGRect?
        /// For the island.
        var label: String?
        let perform: @MainActor () -> ExecOutcome
    }

    /// `request`: the id from `begin`. Only the request that is running now gets anything done.
    public func run(_ step: Step, in app: NSRunningApplication?, for request: String?) async -> StepResult {
        do { return try await attempt(step, in: app, for: request) } catch { return .failed(error.localizedDescription) }
    }

    private func attempt(_ step: Step, in app: NSRunningApplication?, for request: String?) async throws(HandsError) -> StepResult {
        try check(request)
        if case .wait(let seconds) = step {
            let end = ContinuousClock.now + .seconds(min(max(seconds, 0), 10))
            while ContinuousClock.now < end {
                try? await Task.sleep(until: min(end, .now + .milliseconds(200)), clock: .continuous)
                try check(request)
            }
            return .done("waited")
        }
        guard AXPermission.trusted else { throw .needsAccessibility }
        listen()
        if case .open(let what, let show) = step { return try await open(what, show: show, for: request) }
        guard let app, !app.isTerminated else { return .failed("that app is not running. Open it first.") }

        let resolved = try await resolve(step, in: app)
        try check(request)
        let context = Self.context(app)
        if let refusal = try await permit(resolved.action, resolved.target, context, says: resolved.says, for: request) { return refusal }
        if let busy = try await waitForPerson(in: app, for: request) { return busy }
        let note = Self.note(step, resolved.label, context)
        onStep(request ?? "", note, false)
        defer { onStep(request ?? "", note, true) }
        if let frame = resolved.frame { await onAim(frame, Self.name(resolved.target), app.processIdentifier) }

        // The person took time to answer, or typed: it must still be the same thing.
        let now = try await resolve(step, in: app)
        guard now.target == resolved.target, now.says == resolved.says else {
            return .failed("what is there has changed. Look again.")
        }
        executor.targetApp = app.bundleIdentifier ?? app.localizedName
        // Nothing may wait between this and the step.
        try check(request)
        let outcome = now.perform()
        return finish(outcome, resolved.says, context)
    }

    /// Nil when it may go ahead.
    private func permit(_ action: Action, _ target: ActionTarget?, _ app: AppContext, says: String, for request: String?) async throws(HandsError) -> StepResult? {
        switch Gate.judge(action, on: target, in: app, knowsHistory: knowsHistory) {
        case .allow: return nil
        case .deny(let why):
            log.write(app: app.name, step: says, verdict: "denied", detail: why)
            return .failed("not allowed: \(why). Do not try another way.")
        case .ask(let why):
            let yes = await approve(Question(app: app.name, what: says, why: why))
            log.write(app: app.name, step: says, verdict: yes ? "approved" : "declined", detail: why)
            // A yes is for the request that asked, and does not outlive it.
            try check(request)
            return yes ? nil : .failed("the person did not approve: \(says). Do not try another way. Tell them what is left.")
        }
    }

    private func finish(_ outcome: ExecOutcome, _ says: String, _ app: AppContext) -> StepResult {
        log.write(app: app.name, step: says, verdict: outcome.ok ? "done" : "failed", detail: outcome.error ?? outcome.via)
        if outcome.ok { return .done(says) }
        switch outcome.error {
        case "secure_field": return .failed("that is a password field, or the focus cannot be read. The person has to type there.")
        case "stale_target", "off_target_element": return .failed("that control has changed. Look again.")
        case "element_disabled": return .failed("that control is disabled.")
        case let error: return .failed("it did not work (\(error ?? "unknown")). Look again, or try another control.")
        }
    }

    // MARK: From a step to what is on the screen

    private func resolve(_ step: Step, in app: NSRunningApplication) async throws(HandsError) -> Resolved {
        let pid = app.processIdentifier
        switch step {
        case .press(let id):
            let item = try find(id, in: app)
            return press(item.node, item.snapshot)
        case .click(let point):
            // What is pressed is what was judged: the control under the point, not the point.
            let deepest = await away { AXNode.application(pid: pid).elementOrDeepest(at: point) }
            var hit = deepest
            for _ in 0..<5 {
                guard let node = hit, !node.isText, !AXNode.pressRoles.contains(node.role) else { break }
                hit = node.parent
            }
            if let node = hit, node.isText || AXNode.pressRoles.contains(node.role), let snapshot = ElementReader.snapshot(node) {
                return press(node, snapshot)
            }
            let (x, y, mapping) = try pixel(point)
            let under = deepest.map(ScreenReader.target)
            return Resolved(action: .press, target: under.flatMap { $0.names.isEmpty ? nil : $0 }, says: "click \(Self.name(under)) at \(Int(point.x)), \(Int(point.y))") {
                [executor] in executor.execute(.click(x: x, y: y, button: .left, count: 1), mapping: mapping)
            }
        case .type(let text, let id, let replacing):
            let app = AXNode.application(pid: app.processIdentifier)
            let node: AXNode
            if let id { node = try find(id, in: app.pid).node } else if let focused = app.focused { node = focused } else { throw .noFocus }
            guard node.isText || node.isSecure || id == nil else { throw .notAField }
            guard let snapshot = ElementReader.snapshot(node) else { throw .gone }
            let target = ScreenReader.target(node)
            let shown = text.count > 200 ? text.prefix(200) + "…" : text
            return Resolved(action: .type(text), target: target, says: "type “\(shown)” into \(Self.name(target))", frame: Self.frame(snapshot), label: Self.label(target, snapshot.name)) { [executor] in
                let mapping = Self.mapping(snapshot)
                if replacing {
                    let focus = executor.executeElement(.focusElement(n: 1), node: node, expected: snapshot, mapping: mapping)
                    guard focus.ok else { return focus }
                    let all = executor.execute(.press(keys: ["cmd", "a"]), mapping: mapping)
                    guard all.ok else { return all }
                }
                return executor.executeElement(.typeElement(n: 1, text: text), node: node, expected: snapshot, mapping: mapping)
            }
        case .keys(let keys):
            let focused = AXNode.application(pid: app.processIdentifier).focused
            let target = focused.map(ScreenReader.target)
            return Resolved(action: .keys(keys), target: target, says: "press \(keys.joined(separator: "+")) on \(Self.name(target))") { [executor] in
                executor.execute(.press(keys: keys), mapping: ScreenReader.pixels(of: Displays.main))
            }
        case .scroll(let id, let down, let right):
            var frame: CGRect?
            if let id { frame = try find(id, in: app).node.frame } else {
                let node = AXNode.application(pid: app.processIdentifier)
                frame = node.windows.first?.frame
            }
            guard let frame else { throw .gone }
            let (x, y, mapping) = try pixel(CGPoint(x: frame.midX, y: frame.midY))
            return Resolved(action: .scroll, target: nil, says: "scroll") { [executor] in
                executor.execute(.scroll(x: x, y: y, dx: right, dy: down), mapping: mapping)
            }
        case .open, .wait: throw .gone
        }
    }

    private func press(_ node: AXNode, _ snapshot: ElementSnapshot) -> Resolved {
        let target = ScreenReader.target(node)
        return Resolved(action: .press, target: target, says: "press \(Self.name(target))", frame: Self.frame(snapshot), label: Self.label(target, snapshot.name)) { [executor] in
            executor.executeElement(.pressElement(n: 1), node: node, expected: snapshot, mapping: Self.mapping(snapshot))
        }
    }

    private func find(_ id: String, in app: NSRunningApplication) throws(HandsError) -> ScreenReader.Known {
        try find(id, in: app.processIdentifier)
    }

    private func find(_ id: String, in pid: pid_t) throws(HandsError) -> ScreenReader.Known {
        guard let item = reader.element(id), item.node.pid == pid else { throw .unknown(id) }
        if ElementCheck.changed(item.snapshot, ElementReader.snapshot(item.node)) != nil { throw .gone }
        return item
    }

    private func pixel(_ point: CGPoint) throws(HandsError) -> (Int, Int, Mapping) {
        guard let display = Displays.containing(point) else { throw .offScreen }
        let mapping = ScreenReader.pixels(of: display)
        guard let pixel = mapping.toShot(point.x, point.y) else { throw .offScreen }
        return (pixel.x, pixel.y, mapping)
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
            case .open: .open
            }
        return StepNote(kind: kind, name: label, app: app.name)
    }

    private static func name(_ target: ActionTarget?) -> String {
        guard let name = target?.names.first else { return "something without a name" }
        return "“\(name.count > 80 ? name.prefix(80) + "…" : name)”"
    }

    // MARK: Opening

    private func open(_ what: String, show: Bool, for request: String?) async throws(HandsError) -> StepResult {
        let context = AppContext(name: what, bundleID: nil)
        if let refusal = try await permit(.open(what), nil, context, says: "open \(what)", for: request) { return refusal }
        executor.targetApp = nil
        // An app that is off limits stays so under any name.
        if let app = app(named: what), let why = Gate.offLimits(Self.context(app)) { return .failed("not allowed: \(why).") }
        executor.mode = show ? .drive : .background
        defer { executor.mode = .background }
        let note = StepNote(kind: .open, name: nil, app: place(what))
        onStep(request ?? "", note, false)
        defer { onStep(request ?? "", note, true) }
        // Nothing may come between this and the step.
        try check(request)
        return finish(executor.execute(.open(target: what), mapping: nil), "open \(what)", context)
    }

    /// The site of an address, or an app or folder that is there. Anything else can hold words that
    /// were typed or searched for.
    func place(_ what: String) -> String {
        let text = what.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parts = URLComponents(string: text), parts.scheme != nil, let host = parts.host, !host.isEmpty { return host }
        if text.contains(":") { return "a link" }
        // As the executor will look it up.
        return switch executor.resolveOpen(text) {
        case .app(let path): URL(filePath: path).deletingPathExtension().lastPathComponent
        case .folder(let path): URL(filePath: path).lastPathComponent
        case .link, nil: "something"
        }
    }

    // MARK: The person comes first

    /// Work in an app waits while the person is using that same app.
    private func waitForPerson(in app: NSRunningApplication, for request: String?) async throws(HandsError) -> StepResult? {
        for _ in 0..<40 {
            try check(request)
            let idle = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!)
            if Apps.frontmost?.processIdentifier != app.processIdentifier || idle > 0.8 { return nil }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return .failed("the person is using that app. Wait a little, then look again.")
    }
}

public enum HandsError: LocalizedError, Equatable {
    case needsAccessibility, gone, noFocus, notAField, offScreen, stopped, over
    case unknown(String)
    case offLimits(String)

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
        }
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
