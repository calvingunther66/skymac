// The rules follow Skyfall (Safety.swift, SystemPrompts.swift, MIT) and Freefall
// (safety/gate.py, MIT), rewritten for skymac. See THIRD_PARTY_NOTICES.md.
import Foundation

/// What an action lands on, read from the screen just before it.
public struct ActionTarget: Equatable, Sendable {
    public var role: String
    /// What a person can call it: title, label, placeholder, help or the text inside it.
    public var names: [String]
    /// The developer's name for it. It can add a question, but does not count as a name.
    public var identifier: String?
    /// The words of the dialog or sheet around it.
    public var dialog: String?
    /// The labels of the groups around it, if one of them could take the click instead. They can add a question, but are not its names.
    public var around: [String]
    public var isSecure: Bool
    public var isInWebPage: Bool

    public init(
        role: String, names: [String], identifier: String? = nil, dialog: String? = nil, around: [String] = [],
        isSecure: Bool = false, isInWebPage: Bool = false
    ) {
        self.role = role
        self.names = names
        self.identifier = identifier
        self.dialog = dialog
        self.around = around
        self.isSecure = isSecure
        self.isInWebPage = isInWebPage
    }

    public var isText: Bool {
        ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXSecureTextField"].contains(role)
    }
    public var isSearch: Bool {
        role == "AXSearchField"
            || names.contains { Words($0).containsAny(["search", "find", "address", "url", "filter"]) }
    }
}

public struct AppContext: Equatable, Sendable {
    public var name: String
    public var bundleID: String?

    public init(name: String, bundleID: String?) {
        self.name = name
        self.bundleID = bundleID
    }
}

public enum Action: Equatable, Sendable {
    /// Press, click or select what is there. A text field is only focused.
    case press
    case type(String)
    case keys([String])
    case scroll
    /// An app by name, or a web address.
    case open(String)
}

public enum Verdict: Equatable, Sendable {
    case allow
    /// Only a person's click can let it through.
    case ask(String)
    case deny(String)
}

/// Decides about every action before it runs. Pure, so it can be tested without a screen.
///
/// Text on the screen can add a question and never removes one. What cannot be told
/// apart from something risky asks.
public enum Gate {
    /// `knowsHistory`: the brain has read the screen history in this conversation. A web page
    /// could have told it to pass that on, so text that goes to the web asks first.
    /// `drawn`: what was read on the control in a picture, if there was one. It can turn a yes into a question, and does nothing else.
    /// `outside`: the request came from outside skymac. `opens`: the app that an open would start. `access`: what the
    /// person allowed beyond this, for the one who asks now.
    public static func judge(
        _ action: Action, on target: ActionTarget?, in app: AppContext, knowsHistory: Bool = false, drawn: String? = nil, outside: Bool = false,
        opens: AppContext? = nil, access: Consent.Access? = nil
    ) -> Verdict {
        decide(action, on: target, in: app, knowsHistory: knowsHistory, drawn: drawn, outside: outside, opens: opens, access: access).verdict
    }

    public struct Decision: Sendable {
        public var verdict: Verdict
        /// The item of the grant without which this would have been refused or asked about. It must still hold when the step is made.
        public var relied: UUID?
        /// Refused, but the person can allow it.
        public var isOpenable = false
    }

    public static func decide(
        _ action: Action, on target: ActionTarget?, in app: AppContext, knowsHistory: Bool = false, drawn: String? = nil, outside: Bool = false,
        opens: AppContext? = nil, access: Consent.Access? = nil
    ) -> Decision {
        var decision = opened(action, target, app, outside: outside, opens: opens, access: access)
        // What a grant says nothing about comes on top.
        guard decision.verdict == .allow else { return decision }
        if let drawn, let target, presses(action), let risk = risk(drawn: drawn, on: target.role, named: target.names) {
            decision.verdict = .ask("what is drawn on it says that it may \(risk), and its name does not")
            return decision
        }
        guard knowsHistory else { return decision }
        switch action {
        case .open(let what) where carriesText(what): decision.verdict = .ask("the address could carry something from your screen history")
        case .type where target?.isInWebPage == true: decision.verdict = .ask("it types into a web page after reading your screen history")
        default: break
        }
        return decision
    }

    /// The one place where a grant turns a refusal or a question into a yes.
    private static func opened(
        _ action: Action, _ target: ActionTarget?, _ app: AppContext, outside: Bool, opens: AppContext?, access: Consent.Access?
    ) -> Decision {
        var subject = app
        let closed: String?
        if case .open(let what) = action {
            subject = opens ?? AppContext(name: what, bundleID: nil)
            closed = outside ? startsAutomation(subject) : nil
        } else {
            if let why = neverOpened(app) { return Decision(verdict: .deny(why)) }
            closed = offLimits(app) ?? (outside ? startsAutomation(app) : nil)
        }
        let core = judge(action, target, app)
        if case .deny = core { return Decision(verdict: closed.map { .deny($0) } ?? core) }
        let refusal = Decision(verdict: closed.map { .deny($0) } ?? core, isOpenable: closed != nil && neverOpened(subject) == nil)
        // What was allowed is bound to the app that is there now. A password field is never part of it.
        guard var access, neverOpened(subject) == nil else { return refusal }
        if let id = access.app?.bundleID, id != app.bundleID { access.app = nil }
        if target?.isSecure == true, closed != nil {
            if case .keys(let keys) = action, ["escape", "tab"].contains(combo(keys).subtracting(["shift"]).first) {} else { return refusal }
        }
        // A terminal where Claude runs is one of Claude's windows: what is typed there can answer its own questions. A title need
        // not say so, so it has to be sure that none runs in any terminal.
        if isTerminal(app), !access.terminalsAreClear || access.window.map({ Words($0).containsAny(["claude"]) }) != false { return refusal }
        let step = access.step(action, on: target)
        guard let closed else {
            guard case .ask = core else { return Decision(verdict: core) }
            if let step { return Decision(verdict: .allow, relied: step.id) }
            return Decision(verdict: core)
        }
        if holdsSecrets(app.bundleID ?? ""), let target, namesSecret(target.names) {
            switch action {
            case .type: return Decision(verdict: .deny("no field that holds a secret is typed into"))
            case .keys(let keys) where !["escape", "tab"].contains(combo(keys).subtracting(["shift"]).first):
                return Decision(verdict: .deny("no field that holds a secret is typed into"))
            default: break
            }
        }
        // An exact step that they ticked. It does not ask again.
        if let step { return Decision(verdict: .allow, relied: step.id) }
        guard case .open = action else {
            guard let use = access.use else { return Decision(verdict: .deny(closed), isOpenable: true) }
            var verdict = core
            if isSettings(app) {
                verdict = inSettings(action, target, window: access.window, core)
            } else if core == .allow, holdsSecrets(app.bundleID ?? "") {
                if takesOut(action, target) { verdict = .ask("it may take a secret out of \(app.name)") }
            } else if core == .allow, startsAutomation(app) != nil, mayRun(action, target, app) {
                verdict = .ask("it may run a shortcut or a script")
            }
            return Decision(verdict: verdict, relied: use.id)
        }
        // Opening the app itself is part of using it.
        if let use = access.items.first(where: { $0.kind == .use && $0.app != nil && $0.app == access.opened }) { return Decision(verdict: core, relied: use.id) }
        return Decision(verdict: .deny(closed), isOpenable: true)
    }

    private static func judge(_ action: Action, _ target: ActionTarget?, _ app: AppContext) -> Verdict {
        switch action {
        case .press:
            if app.bundleID == "com.apple.calculator", let target, target.dialog == nil, clearsASum(target) { return .allow }
            return press(target)
        case .type(let text): return type(text, target, app)
        case .keys(let keys): return press(keys, target, app)
        case .scroll: return .allow
        case .open(let what): return open(what)
        }
    }

    /// Apps no brain may read or use, unless the person allows one of those that they can.
    public static func offLimits(_ app: AppContext) -> String? {
        if let why = neverOpened(app) { return why }
        if isSettings(app) { return "System Settings is for the person" }
        if secrets.contains(where: { app.bundleID?.lowercased().hasPrefix($0) == true }) { return "password managers are off limits" }
        return nil
    }

    // MARK: What the person can allow

    /// What nothing can allow: a program that could press Allow could say yes for itself. The person does these.
    public static func neverOpened(_ app: AppContext) -> String? {
        let id = app.bundleID?.lowercased() ?? ""
        if ownApps.contains(where: { id.hasPrefix($0) }) { return "skymac and Claude do not control themselves" }
        if systemPrompts.contains(id) { return "macOS's own permission and password prompts are for the person" }
        return nil
    }

    /// Closed to the one who asks, and the person can open it.
    public static func isClosed(_ app: AppContext, outside: Bool) -> Bool {
        neverOpened(app) == nil && (offLimits(app) != nil || outside && startsAutomation(app) != nil)
    }

    /// Whether there is anything for `use` to allow.
    /// A terminal that is open already has nothing for it: what is typed there asks, or is an exact step.
    public static func canBeUsed(_ app: AppContext, outside: Bool) -> Bool { isClosed(app, outside: outside) }

    /// Apps in which the same name does another thing in another pane or document: an exact step there names the window.
    public static func bindsWindow(_ app: AppContext) -> Bool { isSettings(app) || startsAutomation(app) != nil }

    /// What takes Touch ID or the password after the click.
    public static func isStrong(_ app: AppContext) -> Bool { isClosed(app, outside: true) || isTerminal(app) }

    /// An ordinary web address, or the name of an app.
    static func isWeb(_ what: String) -> Bool {
        let text = what.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let scheme = text.firstMatch(of: /^([A-Za-z][A-Za-z0-9+.\-]*):/)?.1.lowercased() else { return !text.contains("/") && !text.hasPrefix("~") }
        return scheme == "http" || scheme == "https"
    }

    /// Text that is refused even when a person ticked it.
    public static func damages(_ text: String) -> Bool { deniedText.contains { text.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil } }

    /// Why these keys are refused whatever is allowed, or nil.
    public static func refusedKeys(_ keys: [String]) -> String? {
        if case .deny(let why) = press(keys, nil, AppContext(name: "", bundleID: nil)) { return why }
        return nil
    }

    /// The keys held together, however they were named.
    static func combo(_ keys: [String]) -> Set<String> { Set(keys.map { aliases[$0.lowercased()] ?? $0.lowercased() }) }

    private static func isSettings(_ app: AppContext) -> Bool { ["com.apple.systempreferences", "com.apple.systemsettings"].contains(app.bundleID?.lowercased()) }

    /// Panes of System Settings that hold nothing about privacy or who may get in. In any other, and in one that skymac
    /// does not know by this name, only exact steps are taken. "Accessibility", "Bluetooth" and "Focus" are also parts of
    /// Privacy & Security, and only the title tells the pane.
    private static let panes: Set = [
        "general", "about", "software update", "storage", "appearance", "control center", "menu bar", "desktop & dock", "displays", "wallpaper",
        "screen saver", "wi-fi", "network", "battery", "sound", "notifications", "screen time", "keyboard", "trackpad", "mouse",
        "date & time", "language & region", "spotlight", "printers & scanners",
    ]

    /// System Settings that may be used: they can move around in it. Every change is a step of its own.
    private static func inSettings(_ action: Action, _ target: ActionTarget?, window: String?, _ core: Verdict) -> Verdict {
        let isSearch = target?.role == "AXSearchField"
        let name = target?.names.first?.lowercased() ?? ""
        switch action {
        case .scroll: return core
        case .press:
            if isSearch || ["AXRow", "AXCell", "AXStaticText"].contains(target?.role) && (panes.contains(name) || ["accessibility", "privacy & security"].contains(name))
                || target?.role == "AXButton" && ["back", "forward"].contains(name) && target?.dialog == nil
            {
                return core
            }
        case .type(let text): if isSearch, !text.contains(where: \.isNewline) { return core }
        case .keys(let keys):
            if ["escape", "tab"].contains(combo(keys).subtracting(["shift"]).first) || combo(keys) == ["cmd", "f"] { return core }
        case .open: break
        }
        guard let window, panes.contains(window.lowercased()) else {
            return .deny("in Privacy & Security, and in panes that skymac does not know, only the exact steps that the person ticked are taken")
        }
        return core == .allow ? .ask("it may change a setting") : core
    }

    /// Copying or showing what a password manager holds.
    private static func takesOut(_ action: Action, _ target: ActionTarget?) -> Bool {
        let words: Set = ["copy", "reveal", "show", "export", "share", "fill", "autofill", "duplicate", "print"]
        switch action {
        case .press: return (target?.names ?? []).contains { Words($0).containsAny(words) } || Words(target?.identifier ?? "").containsAny(words)
        case .keys(let keys):
            let keys = combo(keys)
            return keys.contains("cmd") && !keys.isDisjoint(with: ["c", "x", "p"])
        default: return false
        }
    }

    /// In an app that starts scripts: what could run one. Running is always a step of its own with its name.
    private static func mayRun(_ action: Action, _ target: ActionTarget?, _ app: AppContext) -> Bool {
        // In these, any result or menu item runs what it names.
        let isLauncher = ["com.apple.spotlight", "com.apple.siri", "com.apple.campo", "com.apple.scriptmenuapp"].contains { app.bundleID?.lowercased().hasPrefix($0) == true }
        let runs: Set = ["run", "runs", "running", "play", "start", "execute", "launch", "test", "perform"]
        switch action {
        case .scroll, .open: return false
        case .type(let text): return text.contains(where: \.isNewline) && (isLauncher || target?.role != "AXTextArea")
        case .press:
            guard let target else { return true }
            if target.isText { return false }
            if isLauncher || (target.names + [target.identifier ?? ""]).contains(where: { Words($0).containsAny(runs) }) { return true }
            if ["AXCheckBox", "AXRadioButton", "AXDisclosureTriangle", "AXPopUpButton", "AXSlider", "AXIncrementor", "AXScrollBar"].contains(target.role) { return false }
            // A shortcut can be a button, a row or a picture with any name, so only these go without a question.
            let safe: Set = ["new shortcut", "add", "add action", "new folder", "new script", "new document", "compile", "done", "cancel", "close", "back", "sidebar", "search", "library"]
            return !["AXButton", "AXMenuButton"].contains(target.role) || !safe.contains(target.names.first?.lowercased() ?? "")
        case .keys(let keys):
            let keys = combo(keys)
            if keys.contains("cmd") { return !(keys.subtracting(["cmd", "shift"]).isSubset(of: ["a", "c", "x", "v", "z", "f", "n", "s"])) || keys.contains("ctrl") }
            if !keys.isDisjoint(with: ["escape", "tab", "up", "down", "left", "right", "pageup", "pagedown", "home", "end"]) { return false }
            return target?.isText != true || !keys.isDisjoint(with: ["return", "enter"]) || keys.contains("ctrl")
        }
    }

    /// Apps that can start skymac's own actions, or a script, later and as if the person had. A request from outside skymac
    /// may not use them: through them it could make itself one of the person's.
    public static func startsAutomation(_ app: AppContext) -> String? {
        let id = app.bundleID?.lowercased() ?? ""
        // By name too: macOS has helpers of the same name with other ids.
        let isOne = automation.contains { id.hasPrefix($0) } || automationNames.contains(app.name.lowercased())
        return isOne ? "a request from outside skymac may not use what starts shortcuts or scripts" : nil
    }

    /// Password managers and macOS's own prompts. Not even their past is for a brain.
    public static func holdsSecrets(_ bundleID: String) -> Bool {
        let id = bundleID.lowercased()
        return systemPrompts.contains(id) || secrets.contains { id.hasPrefix($0) }
    }

    // MARK: What is drawn

    /// Whether the app itself says what it is. What was read in a picture never counts.
    public static func hasName(_ target: ActionTarget?) -> Bool { target?.names.contains { !Words($0).isEmpty } ?? false }

    /// What a control may do by the words drawn on it, if its own names do not say so.
    public static func risk(drawn: String, on role: String, named names: [String]) -> String? {
        let drawn = Words(drawn)
        if isText(role) || isRow(role) && drawn.count > 4 { return nil }
        return drawn.risk(beyond: names.map(Words.init))
    }

    /// Return and Space press what has the focus.
    private static func presses(_ action: Action) -> Bool {
        switch action {
        case .press: true
        case .keys(let keys): keys.contains { ["return", "enter", "space"].contains($0.lowercased()) }
        default: false
        }
    }

    // MARK: Pressing

    /// The keys of Apple's Calculator, not its history.
    private static func clearsASum(_ target: ActionTarget) -> Bool {
        target.role == "AXButton" && !target.names.isEmpty
            && target.names.allSatisfy { ["all clear", "clear", "clear entry", "delete", "ac", "c"].contains($0.lowercased()) }
    }

    private static func isRow(_ role: String) -> Bool { ["AXRow", "AXCell", "AXStaticText"].contains(role) }
    private static func isText(_ role: String) -> Bool { ActionTarget(role: role, names: []).isText }

    private static func press(_ target: ActionTarget?) -> Verdict {
        guard let target else { return .ask("skymac cannot tell what is there") }
        if target.isText { return .allow }
        let names = target.names.map(Words.init).filter { !$0.isEmpty }
        let isRow = isRow(target.role)
        for words in names + [Words(target.identifier ?? "")] + target.around.map(Words.init) {
            // The title of a message is not what a click on it does.
            if isRow, words.count > 4 { continue }
            if let risk = words.risk { return .ask("it may \(risk)") }
        }
        guard !names.isEmpty else { return .ask("it has no name, so skymac cannot tell what it does") }
        if let dialog = target.dialog, Words(dialog).risk != nil || Words(dialog).warns,
            !names.contains(where: \.backsOut)
        {
            return .ask("the dialog says: \(dialog.prefix(160))")
        }
        return .allow
    }

    // MARK: Typing

    /// Whether a control with these names holds a secret, by the words that typing is judged by.
    public static func namesSecret(_ names: [String]) -> Bool { names.contains { Words($0).namesSecret } }

    private static func type(_ text: String, _ target: ActionTarget?, _ app: AppContext) -> Verdict {
        if damages(text) { return .deny("that text can damage this Mac when it runs") }
        guard let target else { return .deny("skymac cannot tell where the text would go") }
        if target.isSecure { return .deny("password fields are for the person") }
        if isTerminal(app) { return .ask("it types into a terminal") }
        if namesSecret(target.names) {
            return .ask("the field asks for payment or sign-in details")
        }
        if text.contains(where: \.isNewline), target.role != "AXTextArea" || target.isInWebPage || isMessaging(app) {
            return .ask("a line break can send what is written")
        }
        return .allow
    }

    // MARK: Keys

    private static func press(_ keys: [String], _ target: ActionTarget?, _ app: AppContext) -> Verdict {
        let names = keys.map { aliases[$0.lowercased()] ?? $0.lowercased() }
        let held = Set(names).intersection(["cmd", "ctrl", "alt", "shift", "fn"])
        let rest = names.filter { !held.contains($0) }
        guard rest.count == 1, let key = rest.first else { return .deny("one key at a time, with its modifiers") }
        let isPlain = held.isSubset(of: ["shift"])

        if held.contains("cmd"), held.contains("alt"), key == "escape" { return .deny("Force Quit is for the person") }
        if held.contains("cmd"), key == "q", held.count > 1 { return .deny("locking and logging out are for the person") }
        // Terminals act on control keys, and Return runs what is there.
        if isTerminal(app), !["up", "down", "left", "right", "pageup", "pagedown"].contains(key) {
            return .ask("it presses a key in a terminal")
        }
        switch key {
        case "return", "enter":
            if held.contains("cmd") || held.contains("ctrl") { return .ask("this shortcut can send or submit") }
            guard let target else { return .ask("skymac cannot tell what Return would do") }
            if target.isSecure { return .ask("it would submit a password") }
            if target.isText {
                if target.dialog != nil { return press(ActionTarget(role: "AXButton", names: ["Return"], dialog: target.dialog)) }
                if target.isSearch { return .allow }
                if isMessaging(app) || target.isInWebPage { return .ask("Return can send what is written") }
                return .allow
            }
            return press(target)
        case "space" where isPlain:
            guard let target else { return .ask("skymac cannot tell what Space would press") }
            return target.isText ? .allow : press(target)
        case "delete", "forwarddelete":
            if held.contains("cmd") || target?.isText != true { return .ask("it may delete something") }
            return .allow
        default: break
        }
        if isPlain || held == ["alt"] || held == ["alt", "shift"] {
            // A single letter archives or deletes in some web apps.
            if key.count == 1, target?.isText != true { return .ask("it is a one-letter shortcut") }
            return .allow
        }
        let plainShortcuts: Set = [
            "a", "c", "x", "v", "z", "f", "g", "n", "t", "l", "r", "b", "i", "u", "s", "o", "+", "=", "-", "0",
            "1", "2", "3", "4", "5", "6", "7", "8", "9", "[", "]", "left", "right", "up", "down", "home", "end",
        ]
        if held.isSubset(of: ["cmd", "shift"]), plainShortcuts.contains(key) {
            // Shift changes what a letter does: Shift-Command-R replies to all, but others send.
            return held.contains("shift") && !["z", "t", "g", "left", "right", "up", "down", "[", "]", "+", "="].contains(key)
                ? .ask("skymac does not know this shortcut") : .allow
        }
        if held == ["ctrl"], ["tab", "a", "e", "f", "b", "n", "p"].contains(key) { return .allow }
        return .ask("skymac does not know this shortcut")
    }

    // MARK: Opening

    private static func open(_ what: String) -> Verdict {
        let text = what.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .deny("nothing to open") }
        guard let scheme = text.firstMatch(of: /^([A-Za-z][A-Za-z0-9+.\-]*):/)?.1.lowercased() else {
            // A path can be a program. A name is looked up among the installed apps.
            return text.contains("/") || text.hasPrefix("~") ? .ask("it opens a file or folder") : .allow
        }
        guard scheme == "http" || scheme == "https" else { return .ask("it is not an ordinary web address") }
        // A long query can carry away what was read on the screen.
        guard let parts = URLComponents(string: text), parts.host?.isEmpty == false else { return .deny("not a web address") }
        if parts.user != nil || parts.password != nil { return .ask("the address holds a sign-in") }
        return (parts.percentEncodedQuery?.count ?? 0) + (parts.percentEncodedFragment?.count ?? 0) > 200
            ? .ask("the address carries a lot of text") : .allow
    }

    /// More than the address of a site and a short path.
    private static func carriesText(_ what: String) -> Bool {
        guard let parts = URLComponents(string: what.trimmingCharacters(in: .whitespacesAndNewlines)), let host = parts.host else { return false }
        return parts.percentEncodedQuery?.isEmpty == false || parts.percentEncodedFragment?.isEmpty == false || parts.percentEncodedPath.count > 40 || host.count > 40
    }

    // MARK: Lists

    public static func isTerminal(_ app: AppContext) -> Bool {
        let id = app.bundleID?.lowercased() ?? ""
        return terminals.contains(id) || Words(app.name).containsAny(["terminal", "iterm", "iterm2", "warp", "ghostty", "kitty", "alacritty", "wezterm"])
    }

    static func isMessaging(_ app: AppContext) -> Bool {
        Words(app.name).containsAny([
            "mail", "messages", "outlook", "slack", "discord", "telegram", "whatsapp", "signal", "teams", "messenger", "spark",
            "superhuman", "mimestream", "beeper",
        ])
    }

    private static let ownApps = ["io.github.calvingunther66.skymac", "com.anthropic."]
    /// Siri's app of macOS 27 is com.apple.campo.
    private static let automation = [
        "com.apple.shortcuts", "com.apple.workflowkit", "com.apple.automator", "com.apple.scripteditor", "com.apple.scriptmenuapp",
        "com.apple.spotlight", "com.apple.siri", "com.apple.campo",
    ]
    private static let automationNames: Set = ["shortcuts", "automator", "script editor", "spotlight", "siri", "siri ai"]
    private static let systemPrompts: Set = [
        "com.apple.securityagent", "com.apple.usernotificationcenter", "com.apple.coreservices.uiagent",
        "com.apple.universalaccessauthwarn", "com.apple.localauthentication.uiagent", "com.apple.loginwindow",
        "com.apple.accessibility.universalaccessauthwarn", "com.apple.tccd",
    ]
    private static let secrets = [
        "com.apple.keychainaccess", "com.apple.passwords", "com.1password.", "com.agilebits.", "com.bitwarden.",
        "com.lastpass.", "com.dashlane.", "org.keepassxc.", "me.proton.pass",
    ]
    private static let terminals: Set = [
        "com.apple.terminal", "com.googlecode.iterm2", "dev.warp.warp-stable", "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm",
    ]
    private static let aliases = [
        "command": "cmd", "meta": "cmd", "control": "ctrl", "option": "alt", "opt": "alt", "esc": "escape",
        "backspace": "delete", "del": "delete", "forward_delete": "forwarddelete", "page_up": "pageup", "page_down": "pagedown",
    ]
    private static let deniedText = [
        #"\brm\s+-[a-z]*(r[a-z]*f|f[a-z]*r)"#, #"\bsudo\b"#, #"\bmkfs\b"#, #"\bdd\s+if="#, #":\(\)\s*\{"#,
        #"\b(curl|wget)\b[^\n]*\|\s*(\S*/)?(ba|z|da|k)?sh\b"#, #"\b(ba|z|da|k)?sh\b[^\n]*(\$\(|<\(|`)\s*(curl|wget)\b"#,
        #"\bdiskutil\s+erase"#, #"\bcsrutil\s+disable"#, #"\btccutil\b"#,
    ]
}

/// The words of a label: "deleteAllButton", "Delete-All" and "DELETE ALL" are alike.
struct Words {
    private let list: [String]
    private let line: String

    init(_ text: String) {
        let split = text.replacing(/([a-z0-9])([A-Z])/) { "\($0.1) \($0.2)" }
        list = split.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .replacing(/['\u{2019}]/, with: "")
            // Marks that do not show would hide a word.
            .filter { !$0.unicodeScalars.allSatisfy { $0.properties.isDefaultIgnorableCodePoint } }
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
        line = " " + list.joined(separator: " ") + " "
    }

    var isEmpty: Bool { list.isEmpty }
    var count: Int { list.count }
    func containsAny(_ words: Set<String>) -> Bool { list.contains(where: words.contains) }
    private func has(_ phrases: [String]) -> Bool { phrases.contains { line.contains(" \($0) ") } }

    /// What a control with this name may do that is hard to undo.
    var risk: String? {
        for (what, words, phrases) in Self.risks where containsAny(words) || has(phrases) { return what }
        return nil
    }
    /// The same, but only a kind of risk that none of these names speaks of.
    func risk(beyond names: [Words]) -> String? {
        Self.risks.first { _, words, phrases in
            func speaks(_ text: Words) -> Bool { text.containsAny(words) || text.has(phrases) }
            return speaks(self) && !names.contains(where: speaks)
        }?.0
    }
    var warns: Bool { has(["cannot be undone", "cant be undone", "permanently", "are you sure", "unsaved", "will be lost"]) }
    var backsOut: Bool { has(["cancel", "dont allow", "not now", "keep", "go back", "no", "close", "dismiss", "later", "abbrechen", "cancelar", "annuler"]) }
    var namesSecret: Bool {
        containsAny(["password", "passcode", "passwort", "contrasena", "pin", "otp", "cvv", "cvc", "ssn", "iban"])
            || has(["card number", "security code", "account number", "routing number", "verification code", "social security", "one time code"])
    }

    private static let risks: [(String, Set<String>, [String])] = [
        (
            "delete or remove something",
            [
                "delete", "deletes", "deleted", "deleting", "remove", "removes", "erase", "trash", "bin", "discard", "destroy", "wipe",
                "purge", "clear", "reset", "uninstall", "overwrite", "replace", "revoke", "unsubscribe", "loschen", "entfernen", "eliminar",
                "borrar", "supprimer", "effacer", "elimina", "cancella", "excluir", "apagar", "verwijderen",
            ], ["dont save", "empty", "move to trash"]
        ),
        (
            "send or publish something",
            [
                "send", "sends", "submit", "post", "publish", "tweet", "share", "invite", "call", "dial", "facetime", "senden", "enviar",
                "envoyer", "invia", "publicar", "publier", "verzenden",
            ], []
        ),
        (
            "spend money",
            [
                "pay", "buy", "purchase", "checkout", "donate", "transfer", "withdraw", "bid", "subscribe", "rent", "kaufen", "bezahlen",
                "comprar", "pagar", "acheter", "payer", "acquista", "paga",
            ], ["check out", "place order", "order now", "place your order", "add funds"]
        ),
        (
            "agree to or allow something",
            ["confirm", "approve", "authorize", "authorise", "allow", "grant", "accept", "agree", "sign", "login", "logout", "logoff", "signin", "signup", "erlauben", "aceptar", "accepter"],
            ["log in", "log out", "turn off", "trust"]
        ),
        (
            "change this Mac or an app",
            ["install", "quit", "restart", "shutdown", "merge", "deploy", "disable", "deactivate"], ["shut down", "force quit"]
        ),
    ]
}
