import AppKit
import FreefallClient
import SkymacCore

/// Asking the person to open something that the gate keeps closed, and ending that again. What they allowed is held by
/// `Hands` alone, and `Gate` alone makes a yes of it. See `Consent`.
extension Hands {
    /// The card. It returns the places of the items that they ticked and allowed with a real click. Empty is no.
    public typealias Consenter = @MainActor (Consent.Request) async -> Set<Int>

    public enum ConsentEvent: Sendable {
        case asked(Consent.Request)
        /// The items that are now open. Empty if they said no.
        case answered(Consent.Request, [Consent.Item])
        case used(Consent.Item)
        case ended([Consent.Grant], Consent.Ending)
    }

    /// What is added to a refusal that they can lift.
    static let offer = "The person can allow this: ask with consent, once, for all that this task needs."

    // MARK: Asking

    /// For the brain of the running request. It says in the person's words what was opened, or why nothing was.
    public func askConsent(_ why: String, _ wishes: [Consent.Wish], for request: String?) async -> StepResult {
        do { return try await asking(why, wishes, for: request) } catch { return .failed(error.localizedDescription) }
    }

    private func asking(_ why: String, _ wishes: [Consent.Wish], for request: String?) async throws(HandsError) -> StepResult {
        try check(request)
        // What is allowed belongs to the foreground request alone, and commands to the person's own.
        guard request == self.request, let session, mayAskConsent(isOutside), !(isOutside && wishes.contains { $0.kind == .shell }) else {
            return .failed("asking for more is not offered here. Do not try another way.")
        }
        let why = why.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !why.isEmpty, why.count <= 200, Self.shows(why) else { return .failed("why must be one short sentence.") }
        guard (1...Consent.mostItems).contains(wishes.count) else { return .failed("ask for 1 to \(Consent.mostItems) items.") }
        var items: [Consent.Item] = []
        for wish in wishes {
            switch await item(wish) {
            case .success(let item): items.append(item)
            case .failure(let refused): return .failed("nothing was asked: \(refused.why).")
            }
            try check(request)
        }
        guard !isAskingConsent, !consent.isWaiting else { return .failed("the person is being asked already.") }
        // The card would not be shown, and that is not their no.
        guard !isAskingElse() else { return .failed("the person is being asked something else. Nothing was asked. Ask again after that.") }
        let ask: [Consent.Item]
        switch consent.toAsk(items, session: session, isOutside: isOutside, now: now()) {
        case .success(let fresh): ask = fresh
        case .failure(let refused): return .failed("not asked: \(refused.why). Do not ask again, and do not try another way.")
        }
        let card = Consent.Request(why: why, isOutside: isOutside, items: ask, until: now().addingTimeInterval(Consent.lasts))
        listen()
        consent.asked(session: session, isOutside: isOutside)
        note("asked", ask)
        onConsent(.asked(card))
        isAskingConsent = true
        defer { isAskingConsent = false }
        var ticked = await consenter(card).filter(ask.indices.contains)
        // Stop, a lock or the end of the conversation came in between, and then their answer is for nothing.
        var holds: Bool { consent.isWaiting && (try? check(request)) != nil && session == self.session }
        if holds, ticked.contains(where: { ask[$0].isStrong }), !(await prove(card)) { ticked = [] }
        if !holds { ticked = [] }
        let grant = consent.answered(card, ticked: ticked, session: session, now: now())
        consentChanged()
        let allowed = grant?.items ?? []
        let refused = ask.filter { item in !allowed.contains { $0.id == item.id } }
        if !allowed.isEmpty { note("ticked", allowed) }
        if !refused.isEmpty { note("refused", refused) }
        onConsent(.answered(card, allowed))
        // Right after their click, so that it is plain what macOS asks this for.
        if allowed.contains(where: { $0.kind != .open && $0.app?.bundleID == "com.apple.Terminal" }) { await askForTerminal() }
        try check(request)
        // A lock can end it all while macOS asks.
        guard allowed.isEmpty || self.allowed(for: request).contains(where: { item in allowed.contains { $0.id == item.id } }) else { return .failed(Self.accessGone) }
        guard !allowed.isEmpty else { return .failed("the person did not allow it. Do not ask again for the same, and do not try another way. Tell them what is left.") }
        var text = "Allowed until \(card.until.formatted(date: .omitted, time: .shortened)), only this:\n" + allowed.map { "- \($0.words)" }.joined(separator: "\n")
        if !refused.isEmpty { text += "\nNot allowed, do not ask again:\n" + refused.map { "- \($0.words)" }.joined(separator: "\n") }
        return .done(text)
    }

    /// Nothing in it that would not show on a card as it is.
    private static func shows(_ text: String) -> Bool {
        !text.unicodeScalars.contains { $0 != "\n" && $0 != "\t" && ($0.properties.generalCategory == .control || $0.properties.isDefaultIgnorableCodePoint) }
    }

    /// What a brain named, as what it is on this Mac.
    private func item(_ wish: Consent.Wish) async -> Result<Consent.Item, Consent.Refused> {
        func no(_ why: String) -> Result<Consent.Item, Consent.Refused> { .failure(Consent.Refused(why: why)) }
        let theirs = "skymac's and Claude's own windows, macOS's permission and password prompts, the login window and password fields are for the person. Nothing can allow them"
        let text = wish.kind == .type ? wish.text : wish.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let dialog = wish.dialog.flatMap { $0.isEmpty ? nil : $0 }
        if wish.kind == .shell {
            if !wish.app.isEmpty, let app = installed(wish.app), Gate.neverOpened(AppContext(name: app.name, bundleID: app.bundleID)) != nil { return no(theirs) }
            guard wish.app.isEmpty, wish.text.isEmpty, wish.may.isEmpty, wish.times == 1, dialog == nil, (wish.window ?? "").isEmpty else {
                return no("shell takes no app, no text, no may, no times, no dialog and no window")
            }
            return .success(Consent.Item(kind: .shell, app: nil))
        }
        guard Self.shows(text), Self.shows(dialog ?? ""), text.count <= (wish.kind == .type ? 500 : 200), (dialog?.count ?? 0) <= 2000 else {
            return no("a text of an item is too long or holds characters that do not show")
        }
        guard (1...Consent.mostTimes).contains(wish.times) else { return no("times must be 1 to \(Consent.mostTimes)") }
        guard wish.kind == .use || !text.isEmpty else { return no("\(wish.kind.rawValue) needs a text") }
        if wish.kind != .use, !wish.may.isEmpty { return no("may goes with use only") }
        let never = Gate.Risk.allCases.filter(wish.may.intersection(Gate.Risk.never).contains)
        if !never.isEmpty { return no("may cannot hold \(never.map(\.rawValue).joined(separator: ", ")): those are asked about each time, or are exact steps") }
        if wish.kind == .open {
            if opensCommandFiles(text) { return no(Self.commandFiles) }
            if ["skymac:", "claude:", "claude-cli:"].contains(where: text.lowercased().hasPrefix) { return no(theirs) }
            let app = opened(text)
            if let app, Gate.neverOpened(AppContext(name: app.name, bundleID: app.bundleID)) != nil { return no(theirs) }
            return .success(Consent.Item(kind: .open, app: app, text: text, times: wish.times))
        }
        guard !wish.app.isEmpty, let app = installed(wish.app) else { return no("there is no app called that whose signature can be checked") }
        let context = AppContext(name: app.name, bundleID: app.bundleID)
        if Gate.neverOpened(context) != nil { return no(theirs) }
        let window = wish.window.flatMap { $0.isEmpty ? nil : $0 }
        guard Self.shows(window ?? ""), (window?.count ?? 0) <= 200 else { return no("a window title is too long or holds characters that do not show") }
        if wish.kind != .use, window == nil, Gate.bindsWindow(context) { return no("a step in \(app.name) needs window: the title of its window, exactly as look shows it. Or ask for use of it with may, once, for the whole task") }
        switch wish.kind {
        case .use:
            guard Gate.canBeUsed(context) else { return no("\(app.name) is a terminal: ask for each line as an exact step") }
            return .success(Consent.Item(kind: .use, app: app, may: wish.may))
        case .type:
            if Gate.damages(text) { return no("that text can damage this Mac when it runs") }
            // What the first line starts would get the next one.
            if Gate.isTerminal(context), text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).dropFirst().contains(where: { !$0.isEmpty }) {
                return no("in a terminal, ask for each line as an item of its own")
            }
        case .keys: if let why = Gate.refusedKeys(text.split(separator: "+").map(String.init)) { return no(why) }
        case .press, .open, .shell: break
        }
        return .success(Consent.Item(kind: wish.kind, app: app, text: text, dialog: dialog, window: window, times: wish.times))
    }

    // MARK: Allow for This Task

    /// What that button of the approval card would give.
    struct TaskOffer {
        let card: Consent.Request
        let item: Consent.Item
        let session: String
        /// The window of the step as it was asked about.
        let window: String?
        /// What it covers, for the card.
        let line: String
    }

    /// Nil where it may not be offered: asking is off, no session, a kind that nothing covers, or an app that no `use` is
    /// for. It is offered only if the gate, with that grant, would let this very step through.
    func taskOffer(
        _ action: Action, _ target: ActionTarget?, _ app: AppContext, kinds: Set<Gate.Risk>, drawn: String?, running: NSRunningApplication?, spot: Spot?, for request: String?
    ) -> TaskOffer? {
        if case .open = action { return nil }
        // A task beside gets no grants.
        guard request == self.request, let session, (try? check(request)) != nil, mayAskConsent(isOutside), !consent.isWaiting, !isAskingConsent,
            !kinds.isEmpty, kinds.isDisjoint(with: Gate.Risk.never), Gate.canBeUsed(app),
            let running, let identity = identify(running), identity.bundleID == app.bundleID,
            // In a closed app an exact step must not grow into the use of all of it.
            !Gate.isClosed(app, outside: isOutside) || allowed(for: request).contains(where: { $0.kind == .use && $0.app == identity })
        else { return nil }
        let item = Consent.Item(kind: .use, app: identity, may: kinds.subtracting([.unclear]))
        let window = windowTitle(of: running, at: spot)
        let access = Consent.Access(items: allowed(for: request) + [item], app: identity, window: window)
        guard Gate.decide(action, on: target, in: app, knowsHistory: task(request)?.knowsHistory ?? knowsHistory, drawn: drawn, outside: isOutside, access: access).verdict == .allow
        else { return nil }
        let until = now().addingTimeInterval(Consent.lasts)
        let does = Gate.Risk.allCases.filter(item.may.contains).map(\.does).joined(separator: " or ")
        // In a password manager what cannot be told is still asked about, so an offer there names what it may.
        let cannot = "skymac cannot identify, such as unknown shortcuts and Are you sure buttons"
        let unclear = Gate.holdsSecrets(identity.bundleID) ? "" : ", and ones \(cannot)"
        let others = does.isEmpty ? "that \(cannot)" : "that may \(does)\(unclear)"
        return TaskOffer(
            card: Consent.Request(why: "to go on with this task", isOutside: isOutside, items: [item], until: until), item: item, session: session, window: window,
            line: "Also other steps in \(identity.name) \(others), until \(until.formatted(date: .omitted, time: .shortened))")
    }

    /// They clicked it. Touch ID follows for an app that takes it, unless an open grant for that app already did. False,
    /// and neither the step nor a grant, if that is refused or if what would end a grant came in between.
    func grant(_ offer: TaskOffer, for request: String?) async -> Bool {
        var holds: Bool { consent.isWaiting && (try? check(request)) != nil && offer.session == session && mayAskConsent(isOutside) }
        guard holds else { return false }
        var isProven = true
        if offer.item.isStrong, !allowed(for: request).contains(where: { $0.isStrong && $0.app == offer.item.app }) { isProven = await prove(offer.card) }
        guard holds else { return false }
        // A refused Touch ID is a no, as on the other card.
        let grant = consent.answered(offer.card, ticked: isProven ? [0] : [], session: offer.session, now: now())
        note("asked", [offer.item])
        note(grant == nil ? "refused" : "allowed", [offer.item])
        onConsent(.asked(offer.card))
        onConsent(.answered(offer.card, grant?.items ?? []))
        consentChanged()
        return grant != nil
    }

    /// What the reply to a brain adds about a step that was asked about, so that it can ask for that kind.
    func hint(_ app: AppContext, kinds: Set<Gate.Risk>, running: NSRunningApplication?) -> String {
        // Only what can be asked for is named. With a kind that nothing covers, no `use` would help.
        guard session != nil, mayAskConsent(isOutside), running != nil, Gate.canBeUsed(app), !kinds.isEmpty, kinds.isDisjoint(with: Gate.Risk.never) else { return "" }
        let names = Gate.Risk.allCases.filter { $0 != .unclear && kinds.contains($0) }.map(\.rawValue).joined(separator: ", ")
        return " (\(names.isEmpty ? "" : "Kind: \(names). ")No use of \(app.name) that is open covers this.)"
    }

    // MARK: Which app it is

    /// The app in that folder, with its own name, if who signed it can be told.
    static func identity(at url: URL, signer: String?) -> Consent.App? {
        let url = url.resolvingSymlinksInPath()
        guard let signer, let id = Bundle(url: url)?.bundleIdentifier else { return nil }
        let name = FileManager.default.displayName(atPath: url.path)
        return Consent.App(name: name.hasSuffix(".app") ? String(name.dropLast(4)) : name, bundleID: id, path: url.path, signer: signer)
    }

    // MARK: What is open

    /// The items for the running request. Nothing without one, or for another session or another one who asks.
    func allowed(for request: String?) -> [Consent.Item] {
        guard request == self.request, let session, (try? check(request)) != nil else { return [] }
        return consent.items(session: session, isOutside: isOutside, now: now())
    }

    static let accessGone = "the extra access for this has ended or is used up, or the window is not the one it was allowed in. Look again."

    /// Takes up what a step relies on, at the last moment before it is made. False, and the step is not made, if that ended
    /// or is used up, if its kinds are not covered any more, if the window changed, or if a Claude may now get what is typed
    /// there. Nothing waits in here.
    func spend(_ pass: Pass, in running: NSRunningApplication?, _ app: AppContext, at spot: Spot? = nil) -> Bool {
        guard let item = pass.item else { return true }
        let held = allowed(for: request)
        guard let used = held.first(where: { $0.id == item }) else { return false }
        let may = held.filter { $0.kind == .use && $0.app == used.app }.reduce(into: Set([Gate.Risk.unclear])) { $0.formUnion($1.may) }
        guard pass.needs.isSubset(of: may) else { return false }
        if let running, Gate.isTerminal(app) || Gate.bindsWindow(app) {
            guard windowTitle(of: running, at: spot) == pass.window else { return false }
            if Gate.isTerminal(app), !terminalIsClear(running, window(of: running, at: spot)) { return false }
        }
        use(item, app: app.name)
        return true
    }

    /// The window that the step is in, which need not be the one in front. A place without a control is in no known one.
    private func windowTitle(of app: NSRunningApplication, at spot: Spot?) -> String? {
        if case .place = spot { return nil }
        return Self.window(around: spot).map(\.title) ?? titleOfWindow(app)
    }

    private func window(of app: NSRunningApplication, at spot: Spot?) -> AXNode? {
        if case .place = spot { return nil }
        return Self.window(around: spot) ?? Terminals.focusedWindow(of: app)
    }

    static func window(around spot: Spot?) -> AXNode? {
        guard case .control(let node, _) = spot, let window = node.attr(kAXWindowAttribute), CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        return AXNode(window as! AXUIElement)
    }

    /// What a grant says about one step. Nil if nothing is open, and then nothing is looked up.
    func access(to app: NSRunningApplication?, opening: Consent.App?, at spot: Spot? = nil, for request: String?) -> Consent.Access? {
        let items = allowed(for: request)
        guard !items.isEmpty else { return nil }
        let identity = app.flatMap { identify($0) }
        let isTerminal = identity.map { Gate.isTerminal(AppContext(name: $0.name, bundleID: $0.bundleID)) } ?? false
        return Consent.Access(
            items: items, app: identity, opened: opening, window: app.flatMap { windowTitle(of: $0, at: spot) },
            terminalIsClear: isTerminal && app.map { terminalIsClear($0, window(of: $0, at: spot)) } == true)
    }

    /// Whether shortcuts and links may not start anything, since a program outside was given something strong.
    public var closesWaysIn: Bool { consent.closesWaysIn(now: now()) }

    /// Why the running request may not look at that app. A grant for it, for the app as it is signed now, lifts that.
    func offLimits(_ app: NSRunningApplication, for request: String?) -> String? {
        if let why = taken(app, for: request) { return why }
        let context = Self.context(app)
        guard let why = offLimits(context, for: request) else { return nil }
        guard Gate.neverOpened(context) == nil else { return why }
        if access(to: app, opening: nil, for: request)?.sees == true { return nil }
        return offers(context, for: request) ? "\(why). \(Self.offer.dropLast())" : why
    }

    /// Whether to say that the person could allow it.
    func offers(_ app: AppContext, for request: String?) -> Bool {
        request == self.request && session != nil && (try? check(request)) != nil && mayAskConsent(isOutside) && Gate.isClosed(app, outside: isOutside)
    }

    // MARK: Ending

    /// What is open now, for the island and the Now page: what, for whom and until when.
    public var openGrants: [Consent.Grant] { consent.open(now: now()) }

    /// The person's End, Stop and all the rest that ends every one.
    public func endConsent(_ why: Consent.Ending = .button) { endConsent(why) { _ in true } }

    /// That conversation or connection is over.
    public func endConsent(session: String, isOutside: Bool, _ why: Consent.Ending) { endConsent(why) { $0.session == session && $0.isOutside == isOutside } }

    public func endConsent(_ why: Consent.Ending, where ends: (Consent.Grant) -> Bool) {
        // Also with nothing open: a card that is up is answered for nothing.
        let wasWaiting = consent.isWaiting
        let gone = consent.end(where: ends)
        // Then it goes too. After a lock it may not wait on the screen.
        if wasWaiting, !consent.isWaiting { onWithdraw() }
        ended(gone, why)
    }

    /// The access to commands of one grant ends, and the rest of what was ticked with it stays.
    func endCommands(of grant: UUID) {
        ended(consent.drop(.shell, of: grant).map { [$0] } ?? [], .fence)
    }

    private func ended(_ gone: [Consent.Grant], _ why: Consent.Ending) {
        let open = gone.filter { !$0.items.isEmpty }
        endShell(open)
        consentChanged()
        guard !open.isEmpty else { return }
        note("ended", open.flatMap(\.items), why.rawValue)
        onConsent(.ended(open, why))
    }

    /// An item was relied on, and the step goes ahead.
    func use(_ id: UUID, app: String) {
        guard let before = consent.grants.first(where: { $0.items.contains { $0.id == id } }), let item = before.items.first(where: { $0.id == id }) else { return }
        consent.used(id)
        log.write(app: app, step: "extra access", verdict: "used", detail: Self.logged(item))
        onConsent(.used(item))
        if consent.grants.contains(where: { $0.id == before.id && $0.items.isEmpty }) {
            log.write(app: app, step: "extra access", verdict: "ended", detail: Consent.Ending.usedUp.rawValue)
            onConsent(.ended([before], .usedUp))
        }
        consentChanged()
    }

    /// Kinds and app names. What would be typed stays out of the log.
    private func note(_ verdict: String, _ items: [Consent.Item], _ detail: String = "") {
        for item in items {
            log.write(app: item.app?.name ?? "", step: "extra access", verdict: verdict, detail: detail.isEmpty ? Self.logged(item) : "\(Self.logged(item)), \(detail)")
        }
    }

    /// The kind of item, and what else a `use` covers.
    private static func logged(_ item: Consent.Item) -> String {
        ([item.kind.rawValue] + item.may.map(\.rawValue).sorted()).joined(separator: " ")
    }

    /// Ends what is too old, and wakes again when the next is.
    func consentChanged() {
        expiry?.cancel()
        expiry = nil
        let old = consent.expire(now: now())
        if !old.isEmpty { ended(old, .time) }
        guard let next = consent.grants.map(\.until).min() else { return }
        let wait = max(next.timeIntervalSince(now()), 0.01)
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            if !Task.isCancelled { self?.consentChanged() }
        }
    }

    /// Nobody sits here any more, or somebody else does. A test brings its own, and tells no other app.
    func watchEnds(_ workspace: NotificationCenter, _ everywhere: NotificationCenter) {
        for (center, observer) in ends { center.removeObserver(observer) }
        let names: [(NotificationCenter, Notification.Name)] = [
            (workspace, NSWorkspace.willSleepNotification), (workspace, NSWorkspace.screensDidSleepNotification), (workspace, NSWorkspace.sessionDidResignActiveNotification),
            (everywhere, Notification.Name("com.apple.screenIsLocked")), (everywhere, Notification.Name("com.apple.screensaver.didstart")),
        ]
        ends = names.map { center, name in
            (center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.endConsent(.locked)
                    self?.lockedOut()
                }
            })
        }
    }
}
