import Foundation

/// What a person let a brain do beyond the gate, for a while: the items they ticked, how often, and until when. Also
/// what they said no to. Pure, so it can be tested without a screen. It lives in memory only. Only `Hands` holds one,
/// and only `Gate` turns an item of it into a yes.
public struct Consent: Sendable {
    /// An app as it was when they were asked: its id, where it is and who signed it. A copy elsewhere, or one that
    /// someone else signed, is another app.
    public struct App: Hashable, Sendable {
        /// From the app itself, never from a brain.
        public let name: String
        public let bundleID: String
        public let path: String
        /// "apple", or the team of the one who signed it.
        public let signer: String

        public init(name: String, bundleID: String, path: String, signer: String) {
            (self.name, self.bundleID, self.path, self.signer) = (name, bundleID, path, signer)
        }
        public static func == (a: Self, b: Self) -> Bool { a.bundleID == b.bundleID && a.path == b.path && a.signer == b.signer }
        public func hash(into hasher: inout Hasher) {
            hasher.combine(bundleID)
            hasher.combine(path)
            hasher.combine(signer)
        }
    }

    public enum Kind: String, Sendable, CaseIterable { case use, press, keys, type, open, shell }

    /// What a brain asks for, in its own words.
    public struct Wish: Equatable, Sendable {
        public var kind: Kind
        public var app: String
        /// The control's name, the keys, the text, or what to open. Nothing for `use`.
        public var text: String
        /// The words of the dialog that the control is in, if it is in one.
        public var dialog: String?
        /// The title of the window that the control is in. System Settings and automation apps need it.
        public var window: String?
        public var times: Int
        /// For `use`: the kinds of question that the task needs spared.
        public var may: Set<Gate.Risk>

        public init(kind: Kind, app: String = "", text: String = "", dialog: String? = nil, window: String? = nil, times: Int = 1, may: Set<Gate.Risk> = []) {
            (self.kind, self.app, self.text, self.dialog, self.window, self.times, self.may) = (kind, app, text, dialog, window, times, may)
        }
    }

    public struct Item: Identifiable, Equatable, Sendable {
        public let id = UUID()
        public let kind: Kind
        /// Nil for `shell`, which is in no app, and for `open` of what is no installed app.
        public let app: App?
        public let text: String
        public let dialog: String?
        /// The window that the step is bound to, if it is.
        public let window: String?
        /// How often it may still be done. It means nothing for `use` and `shell`.
        public internal(set) var times: Int
        /// Touch ID or the password follows the click.
        public let isStrong: Bool
        /// Only for `use`, and never one of `Gate.Risk.never`. `unclear` goes with every `use`, so it is not listed.
        public let may: Set<Gate.Risk>

        public init(kind: Kind, app: App?, text: String = "", dialog: String? = nil, window: String? = nil, times: Int = 1, may: Set<Gate.Risk> = []) {
            (self.kind, self.app, self.text, self.dialog, self.window, self.times) = (kind, app, text, dialog, window, times)
            self.may = kind == .use ? may.subtracting(Gate.Risk.never.union([.unclear])) : []
            isStrong = app.map { Gate.isStrong(AppContext(name: $0.name, bundleID: $0.bundleID)) } == true || kind == .open && !Gate.isWeb(text)
        }

        /// In skymac's words, for the card, the island and the log. What a brain wrote is only in quotation marks.
        public var words: String { title + (also.map { ". \($0)" } ?? "") }

        /// What a `use` covers beyond the steps that nobody can tell about.
        public var also: String? {
            if kind == .shell { return "They can’t reach your files, your apps or the network." }
            let parts = Gate.Risk.allCases.filter(may.contains).map(\.also)
            return parts.isEmpty ? nil : "Also: " + parts.joined(separator: ", ")
        }

        /// The words without `also`.
        public var title: String {
            let name = app?.name ?? ""
            let shown = Self.oneLine(text)
            let often = times == 1 ? "" : ", \(times) times"
            // One item stays one line, whatever a brain put in it.
            let inDialog = dialog.map { " in the dialog “\(Self.oneLine($0))”" } ?? ""
            let inWindow = window.map { "in “\(Self.oneLine($0))”, " } ?? ""
            // A step in an app that is otherwise closed needs a look at it.
            let looks = app.map { Gate.isClosed(AppContext(name: $0.name, bundleID: $0.bundleID), outside: true) } == true ? "look at it and " : ""
            return switch kind {
            case .use: "Work in \(name) without asking for each step" + (looks.isEmpty ? "" : ", and look at what is in it")
            case .press: "In \(name), \(inWindow)\(looks)press “\(shown)”\(inDialog)\(often)"
            case .keys: "In \(name), \(inWindow)\(looks)press the keys \(shown)\(inDialog)\(often)"
            case .type: "In \(name), \(inWindow)\(looks)type “\(shown)”\(inDialog)\(often)"
            case .open: "Open “\(shown)”\(app.map { " (\($0.name))" } ?? "")\(often)"
            case .shell: "Run commands in an empty folder of its own, without the internet"
            }
        }

        private static func oneLine(_ text: String) -> String {
            text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).joined(separator: "⏎").replacing("\t", with: "⇥")
        }

        /// What a no is remembered by. How often and in which dialog make no difference. `may` is compared apart.
        var sameAs: String {
            let flat = text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return "\(kind.rawValue)\u{1F}\(app?.bundleID.lowercased() ?? "")\u{1F}\(flat)"
        }
    }

    /// What a card asks.
    public struct Request: Identifiable, Equatable, Sendable {
        public let id = UUID()
        /// The brain's own sentence. The card shows it apart, marked as its words.
        public let why: String
        public let isOutside: Bool
        public let items: [Item]
        /// Until when a yes holds.
        public let until: Date
        public var isStrong: Bool { items.contains(where: \.isStrong) }

        public init(why: String, isOutside: Bool, items: [Item], until: Date) { (self.why, self.isOutside, self.items, self.until) = (why, isOutside, items, until) }
    }

    /// The yes to one card.
    public struct Grant: Identifiable, Sendable {
        public let id = UUID()
        /// skymac's conversation, or the connection of a program outside.
        public let session: String
        public let isOutside: Bool
        public let until: Date
        /// What is used up goes.
        public internal(set) var items: [Item]
    }

    public enum Ending: String, Sendable { case conversation, connection, stopped, locked, quit, button, time, off, fence, usedUp = "used up" }

    public static let lasts = 30 * 60.0
    public static let mostItems = 8, mostTimes = 20, mostCards = 3

    public private(set) var grants: [Grant] = []
    /// What got a no, by who asked: with which `may`, and since when.
    private var noes: [String: [String: [(may: Set<Gate.Risk>, since: Date)]]] = [:]
    private var cards: [String: Int] = [:]
    /// Cards to programs outside that got nothing. They count for every connection, or a new one would bring new cards.
    private var refused: [Date] = []
    /// Until when the ways in that count as the person stay closed. Nothing makes it sooner: a shortcut that a program
    /// outside started can still run after the last item is used, after End and after the connection.
    private var waysClosedUntil = Date.distantPast
    /// Whose card is up. An ending that would end their grant takes this too, so that a late answer counts for nothing.
    private var waiting: Grant?
    public var isWaiting: Bool { waiting != nil }

    public init() {}

    // MARK: Asking

    private static func who(_ session: String, _ isOutside: Bool) -> String { isOutside ? "outside" : "own \(session)" }

    /// The items that may still be asked for, or why none may. Outside, a no holds for half an hour for every connection.
    public func toAsk(_ items: [Item], session: String, isOutside: Bool, now: Date) -> Result<[Item], Refused> {
        let who = Self.who(session, isOutside)
        let open = self.items(session: session, isOutside: isOutside, now: now)
        let fresh = items.filter { item in
            // The same or more than what got a no.
            if noes[who]?[item.sameAs]?.contains(where: { $0.may.isSubset(of: item.may) && (!isOutside || now.timeIntervalSince($0.since) < Self.lasts) }) == true { return false }
            let same = open.filter { $0.kind == item.kind && $0.app == item.app && $0.text == item.text && $0.dialog == item.dialog && $0.window == item.window && $0.times >= item.times }
            return same.isEmpty || !item.may.isSubset(of: same.reduce(into: []) { $0.formUnion($1.may) })
        }
        if fresh.isEmpty {
            return .failure(Refused(why: "the person said no to that already, or it is open already"))
        }
        if cards["\(isOutside) \(session)", default: 0] >= Self.mostCards || isOutside && refused.count(where: { now.timeIntervalSince($0) < Self.lasts }) >= Self.mostCards {
            return .failure(Refused(why: "the person was asked \(Self.mostCards) times already"))
        }
        return .success(fresh)
    }

    public struct Refused: Error, Equatable {
        public let why: String
        public init(why: String) { self.why = why }
    }

    /// A card goes up.
    public mutating func asked(session: String, isOutside: Bool) {
        cards["\(isOutside) \(session)", default: 0] += 1
        waiting = Grant(session: session, isOutside: isOutside, until: .distantFuture, items: [])
    }

    /// The approval card that can give a grant is up. Whatever ends one like it also ends this wait.
    public mutating func waits(session: String, isOutside: Bool) { waiting = Grant(session: session, isOutside: isOutside, until: .distantFuture, items: []) }
    public mutating func stopsWaiting() { waiting = nil }

    /// `ticked`: what they allowed, by place in the request. All else counts as no, as does no answer. Nil if nothing was allowed.
    @discardableResult public mutating func answered(_ request: Request, ticked: Set<Int>, session: String, now: Date) -> Grant? {
        waiting = nil
        let who = Self.who(session, request.isOutside)
        let yes = request.items.enumerated().filter { ticked.contains($0.offset) }.map(\.element)
        for (index, item) in request.items.enumerated() where !ticked.contains(index) { noes[who, default: [:]][item.sameAs, default: []].append((item.may, now)) }
        guard !yes.isEmpty, now < request.until else {
            if request.isOutside { refused.append(now) }
            return nil
        }
        let grant = Grant(session: session, isOutside: request.isOutside, until: request.until, items: yes)
        grants.append(grant)
        if request.isOutside, yes.contains(where: \.isStrong) { waysClosedUntil = max(waysClosedUntil, request.until) }
        return grant
    }

    // MARK: What is open

    /// A program outside was given something strong, and its time is not over.
    public func closesWaysIn(now: Date) -> Bool { now < waysClosedUntil }

    public func open(now: Date) -> [Grant] { grants.filter { now < $0.until && !$0.items.isEmpty } }

    /// Only of this session, and only for the same one who asked.
    public func items(session: String, isOutside: Bool, now: Date) -> [Item] {
        grants.filter { $0.session == session && $0.isOutside == isOutside && now < $0.until }.flatMap(\.items)
    }

    /// One of its times is gone. `use` is not counted.
    public mutating func used(_ item: UUID) {
        for g in grants.indices {
            guard let i = grants[g].items.firstIndex(where: { $0.id == item }), grants[g].items[i].kind != .use, grants[g].items[i].kind != .shell else { continue }
            grants[g].items[i].times -= 1
            if grants[g].items[i].times <= 0 { grants[g].items.remove(at: i) }
        }
    }

    // MARK: Ending

    /// Returns those that ended.
    @discardableResult public mutating func end(where ends: (Grant) -> Bool = { _ in true }) -> [Grant] {
        if waiting.map(ends) == true { waiting = nil }
        let gone = grants.filter(ends)
        grants.removeAll(where: ends)
        return gone
    }

    /// Takes the items of one kind out of a grant, and returns it with those alone. The rest of it stays.
    public mutating func drop(_ kind: Kind, of grant: UUID) -> Grant? {
        guard let g = grants.firstIndex(where: { $0.id == grant }) else { return nil }
        var gone = grants[g]
        gone.items.removeAll { $0.kind != kind }
        grants[g].items.removeAll { $0.kind == kind }
        return gone.items.isEmpty ? nil : gone
    }

    /// Those whose time is over. A card that is open stays good.
    public mutating func expire(now: Date) -> [Grant] {
        let gone = grants.filter { now >= $0.until }
        grants.removeAll { now >= $0.until }
        return gone
    }

    // MARK: Matching

    /// What of a grant bears on one step: the items, the app as it is now, and the app that an open would start.
    public struct Access: Sendable {
        public var items: [Item]
        public var app: App?
        public var opened: App?
        /// The title of the window of the step: the pane of System Settings, or what a terminal runs.
        public var window: String?
        /// It is sure that no Claude gets what is typed into that window of a terminal. Without that a grant counts for nothing there.
        public var terminalIsClear: Bool

        public init(items: [Item], app: App? = nil, opened: App? = nil, window: String? = nil, terminalIsClear: Bool = false) {
            (self.items, self.app, self.opened, self.window, self.terminalIsClear) = (items, app, opened, window, terminalIsClear)
        }

        /// What lets the whole app be used, with all that two of them may together. The item is one that covers `kinds` alone, if one does.
        func use(of app: App?, for kinds: Set<Gate.Risk>) -> (item: Item, may: Set<Gate.Risk>)? {
            guard let app else { return nil }
            let uses = items.filter { $0.kind == .use && $0.app == app }
            guard let item = uses.first(where: { kinds.isSubset(of: $0.may.union([.unclear])) }) ?? uses.first else { return nil }
            return (item, uses.reduce(into: []) { $0.formUnion($1.may) })
        }
        /// Whether the app may be looked at.
        public var sees: Bool { app.map { app in items.contains { $0.kind != .open && $0.app == app } } ?? false }

        /// The exact step that this is, judged by what was read just before it. A name, a dialog or a text that changed is another step.
        func step(_ action: Action, on target: ActionTarget?) -> Item? {
            if target?.isSecure == true { return nil }
            return items.first { item in
                guard item.times > 0 else { return false }
                if case .open(let what) = action { return item.kind == .open && item.text == what && item.app == opened }
                guard let app, item.app == app, let target, target.dialog == item.dialog else { return false }
                // Where one name means another thing in another window, the window is part of the step.
                guard item.window.map({ $0 == window }) ?? !Gate.bindsWindow(AppContext(name: app.name, bundleID: app.bundleID)) else { return false }
                switch action {
                case .press:
                    // Its first name is the one that was asked for. No other may speak of a further risk.
                    return item.kind == .press && target.names.first == item.text
                        && (target.names + [target.identifier ?? ""] + target.around).allSatisfy { Words($0).risk(beyond: [Words(item.text)]) == nil }
                case .type(let text): return item.kind == .type && text == item.text
                case .keys(let keys):
                    // Return on a button that says Delete is not just Return.
                    return item.kind == .keys && Gate.combo(keys) == Gate.combo(item.text.split(separator: "+").map(String.init))
                        && (target.isText || target.names.allSatisfy { Words($0).risk == nil })
                case .scroll, .open: return false
                }
            }
        }
    }
}
