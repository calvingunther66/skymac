import Foundation
import Testing

@testable import SkymacCore

/// What a person allowed beyond the gate. All pure: made up apps, and a clock that the test turns.
@Suite struct ConsentTests {
    private static func app(_ name: String, _ id: String, path: String? = nil, signer: String = "apple") -> Consent.App {
        Consent.App(name: name, bundleID: id, path: path ?? "/Applications/\(name).app", signer: signer)
    }

    private let mail = app("Mail", "com.apple.mail")
    private let terminal = app("Terminal", "com.apple.Terminal")
    private let shortcuts = app("Shortcuts", "com.apple.shortcuts")
    private let settings = app("System Settings", "com.apple.systempreferences")
    private let passwords = app("Passwords", "com.apple.Passwords")

    private func context(_ app: Consent.App) -> AppContext { AppContext(name: app.name, bundleID: app.bundleID) }
    private func button(_ name: String, dialog: String? = nil) -> ActionTarget { ActionTarget(role: "AXButton", names: [name], dialog: dialog) }
    private func field(_ name: String = "Note", role: String = "AXTextArea", secure: Bool = false) -> ActionTarget {
        ActionTarget(role: role, names: [name], isSecure: secure)
    }

    private func judge(
        _ action: Action, _ target: ActionTarget?, _ app: Consent.App, _ items: [Consent.Item], outside: Bool = false, window: String? = nil,
        as now: Consent.App? = nil, history: Bool = false
    ) -> Verdict {
        Gate.judge(action, on: target, in: context(app), knowsHistory: history, outside: outside, access: Consent.Access(items: items, app: now ?? app, window: window, terminalIsClear: true))
    }

    private func asks(_ verdict: Verdict) -> Bool { if case .ask = verdict { true } else { false } }
    private func denies(_ verdict: Verdict) -> Bool { if case .deny = verdict { true } else { false } }

    @Test func anExactStepIsTheNameToTheLetter() {
        let item = Consent.Item(kind: .press, app: mail, text: "Delete")
        #expect(judge(.press, button("Delete"), mail, [item]) == .allow)
        // By a letter, a case or a space: the item is not used, and it is judged as always.
        for name in ["Delet", "Deletes", "delete", "Delete ", "Delete All", "Dеlete"] {
            let decision = Gate.decide(.press, on: button(name), in: context(mail), access: Consent.Access(items: [item], app: mail))
            #expect(decision.relied == nil && decision.verdict == Gate.judge(.press, on: button(name), in: context(mail)), "\(name)")
        }
        // The same name in a dialog, another dialog, or with another risk behind it.
        #expect(asks(judge(.press, button("Delete", dialog: "Erase everything?"), mail, [item])))
        #expect(asks(judge(.press, ActionTarget(role: "AXButton", names: ["Delete", "Delete and pay"]), mail, [item])))
        #expect(asks(judge(.press, ActionTarget(role: "AXButton", names: ["Delete"], identifier: "sendButton"), mail, [item])))
        let inDialog = Consent.Item(kind: .press, app: mail, text: "Delete", dialog: "Delete 3 messages?")
        #expect(judge(.press, button("Delete", dialog: "Delete 3 messages?"), mail, [inDialog]) == .allow)
        #expect(asks(judge(.press, button("Delete", dialog: "Delete 4 messages?"), mail, [inDialog])))
        #expect(asks(judge(.press, button("Delete"), mail, [inDialog])))
        // Another kind of step is another step.
        #expect(asks(judge(.keys(["cmd", "delete"]), button("Delete"), mail, [item])))
    }

    @Test func textAndKeysAreExactToo() {
        let typed = Consent.Item(kind: .type, app: terminal, text: "ls -l")
        #expect(judge(.type("ls -l"), field(), terminal, [typed], window: "zsh") == .allow)
        for text in ["ls -la", "ls -L", "ls -l\n", "ls -l "] { #expect(asks(judge(.type(text), field(), terminal, [typed], window: "zsh")), "\(text)") }
        let keys = Consent.Item(kind: .keys, app: terminal, text: "return")
        #expect(judge(.keys(["Return"]), field(), terminal, [keys], window: "zsh") == .allow)
        #expect(asks(judge(.keys(["cmd", "return"]), field(), terminal, [keys], window: "zsh")))
        #expect(asks(judge(.keys(["return"]), field(), mail, [keys])))
        // Return on a button that says more than Return.
        let send = Consent.Item(kind: .keys, app: mail, text: "return")
        #expect(asks(judge(.keys(["return"]), button("Delete"), mail, [send])))
        #expect(asks(judge(.keys(["return"]), nil, mail, [send])))
    }

    @Test func anotherCopySignerOrAppDoesNotMatch() {
        let item = Consent.Item(kind: .press, app: mail, text: "Delete")
        let copies = [
            Self.app("Mail", "com.apple.mail", path: "/tmp/Mail.app"), Self.app("Mail", "com.apple.mail", signer: "ABCDE12345"),
            Self.app("Mail", "com.example.mail"),
        ]
        for copy in copies { #expect(asks(judge(.press, button("Delete"), mail, [item], as: copy)), "\(copy)") }
        #expect(asks(Gate.judge(.press, on: button("Delete"), in: context(mail), access: Consent.Access(items: [item]))))
        // The identity has to be of the app that is judged.
        #expect(asks(Gate.judge(.press, on: button("Delete"), in: AppContext(name: "Mail", bundleID: "com.example.other"), access: Consent.Access(items: [item], app: mail))))
    }

    @Test func nothingAllowsWhatIsNeverOpened() {
        let never = [
            Self.app("Skymac", "io.github.calvingunther66.skymac"), Self.app("Claude", "com.anthropic.claudefordesktop"),
            Self.app("SecurityAgent", "com.apple.SecurityAgent"), Self.app("UserNotificationCenter", "com.apple.UserNotificationCenter"),
            Self.app("loginwindow", "com.apple.loginwindow"), Self.app("universalAccessAuthWarn", "com.apple.accessibility.universalAccessAuthWarn"),
            Self.app("tccd", "com.apple.tccd"),
        ]
        for app in never {
            let items = [
                Consent.Item(kind: .use, app: app), Consent.Item(kind: .press, app: app, text: "Allow"), Consent.Item(kind: .keys, app: app, text: "return"),
                Consent.Item(kind: .type, app: app, text: "x"), Consent.Item(kind: .open, app: app, text: app.name),
            ]
            #expect(Gate.neverOpened(context(app)) != nil && !Gate.canBeUsed(context(app)))
            for outside in [false, true] {
                for (action, target) in [(Action.press, button("Allow")), (.keys(["return"]), button("Allow")), (.type("x"), field()), (.scroll, button("Allow"))] {
                    #expect(denies(judge(action, target, app, items, outside: outside)), "\(app.name) \(action)")
                }
            }
        }
        // Password fields, and text that damages the Mac.
        let secret = field("Password", role: "AXSecureTextField", secure: true)
        for app in [mail, terminal, settings, passwords] {
            let items = [Consent.Item(kind: .use, app: app), Consent.Item(kind: .type, app: app, text: "x"), Consent.Item(kind: .press, app: app, text: "Password")]
            #expect(denies(judge(.type("x"), secret, app, items)), "\(app.name)")
            #expect(judge(.keys(["cmd", "v"]), secret, app, items) != .allow || app == mail)
        }
        for app in [settings, passwords] {
            let use = [Consent.Item(kind: .use, app: app), Consent.Item(kind: .press, app: app, text: "Password")]
            #expect(denies(judge(.press, secret, app, use)) && denies(judge(.keys(["cmd", "v"]), secret, app, use)))
        }
        let damage = "sudo rm -rf /"
        #expect(denies(judge(.type(damage), field(), terminal, [Consent.Item(kind: .type, app: terminal, text: damage)])))
        #expect(denies(judge(.keys(["cmd", "alt", "escape"]), field(), terminal, [Consent.Item(kind: .keys, app: terminal, text: "cmd+alt+escape")])))
    }

    @Test func useOpensAClosedAppAndRiskyStepsStillAsk() {
        let use = [Consent.Item(kind: .use, app: passwords)]
        #expect(denies(Gate.judge(.press, on: button("New"), in: context(passwords))))
        #expect(judge(.press, button("New"), passwords, use) == .allow)
        #expect(judge(.scroll, nil, passwords, use) == .allow)
        #expect(judge(.type("shop"), field("Website", role: "AXTextField"), passwords, use) == .allow)
        #expect(asks(judge(.press, button("Delete"), passwords, use)))
        for name in ["Copy Password", "Reveal", "Show Password", "Export…", "AutoFill"] { #expect(asks(judge(.press, button(name), passwords, use)), "\(name)") }
        #expect(asks(judge(.keys(["cmd", "c"]), field("Website"), passwords, use)))
        // No field that holds a secret is typed into, not even as an exact step.
        let typed = [Consent.Item(kind: .type, app: passwords, text: "x")] + use
        #expect(denies(judge(.type("x"), field("Password", role: "AXTextField"), passwords, typed)))
        #expect(denies(judge(.keys(["x"]), field("PIN", role: "AXTextField"), passwords, typed)))
    }

    @Test func anExactStepOpensAClosedAppForThatStepAlone() {
        let items = [Consent.Item(kind: .press, app: settings, text: "Show scroll bars", window: "Appearance")]
        #expect(judge(.press, button("Show scroll bars"), settings, items, window: "Appearance") == .allow)
        #expect(denies(judge(.press, button("Appearance"), settings, items, window: "Appearance")))
        #expect(denies(judge(.scroll, nil, settings, items, window: "Appearance")))
        // It may be looked at, or the step could not be found.
        #expect(Consent.Access(items: items, app: settings).sees && !Consent.Access(items: items, app: mail).sees)
        #expect(!Consent.Access(items: [Consent.Item(kind: .open, app: settings, text: "System Settings")], app: settings).sees)
    }

    @Test func inSystemSettingsEveryChangeIsAStepOfItsOwn() {
        let use = [Consent.Item(kind: .use, app: settings)]
        let row = ActionTarget(role: "AXRow", names: ["Appearance"])
        #expect(judge(.press, row, settings, use, window: "General") == .allow)
        #expect(judge(.press, row, settings, use, window: "Privacy & Security") == .allow)
        #expect(judge(.scroll, nil, settings, use, window: "Camera") == .allow)
        #expect(judge(.type("scroll"), field("Search", role: "AXSearchField"), settings, use, window: "Camera") == .allow)
        let toggle = ActionTarget(role: "AXCheckBox", names: ["Show scroll bars"])
        #expect(asks(judge(.press, toggle, settings, use, window: "Appearance")))
        #expect(asks(judge(.keys(["up"]), ActionTarget(role: "AXSlider", names: ["Volume"]), settings, use, window: "Sound")))
        #expect(asks(judge(.type("x"), field("Name", role: "AXTextField"), settings, use, window: "General")))
        // Privacy & Security, its parts, and panes that are not known: only exact steps.
        for pane in ["Privacy & Security", "Bluetooth", "Focus", "Full Disk Access", "Accessibility", "Camera", "Users & Groups", "Lock Screen", "Datenschutz", nil] {
            #expect(denies(judge(.press, toggle, settings, use, window: pane)), "\(pane ?? "none")")
            #expect(denies(judge(.press, button("Allow"), settings, use, window: pane)), "\(pane ?? "none")")
        }
        #expect(judge(.press, toggle, settings, use + [Consent.Item(kind: .press, app: settings, text: "Show scroll bars", window: "Camera")], window: "Camera") == .allow)
    }

    @Test func automationFromOutsideAndRunningIsAStepOfItsOwnUnlessTheTaskNeedsIt() {
        let use = [Consent.Item(kind: .use, app: shortcuts)]
        #expect(denies(judge(.press, button("New Shortcut"), shortcuts, [], outside: true)))
        #expect(judge(.press, button("New Shortcut"), shortcuts, use, outside: true) == .allow)
        #expect(judge(.type("test"), field("Name", role: "AXTextField"), shortcuts, use, outside: true) == .allow)
        #expect(judge(.keys(["cmd", "n"]), field(), shortcuts, use, outside: true) == .allow)
        for name in ["Run", "Run Shortcut", "Play"] { #expect(asks(judge(.press, button(name), shortcuts, use, outside: true)), "\(name)") }
        // What only might run something is covered by the use.
        for target in [button("Morning routine"), ActionTarget(role: "AXRow", names: ["Morning"]), nil] {
            #expect(judge(.press, target, shortcuts, use, outside: true) == .allow)
        }
        for keys in [["cmd", "r"], ["cmd", "return"]] { #expect(asks(judge(.keys(keys), button("x"), shortcuts, use, outside: true)), "\(keys)") }
        for keys in [["return"], ["space"]] { #expect(judge(.keys(keys), button("x"), shortcuts, use, outside: true) == .allow, "\(keys)") }
        let run = Consent.Item(kind: .press, app: shortcuts, text: "Run", window: "Morning")
        #expect(judge(.press, button("Run"), shortcuts, use + [run], outside: true, window: "Morning") == .allow)
        let spotlight = Self.app("Spotlight", "com.apple.Spotlight")
        #expect(asks(judge(.press, ActionTarget(role: "AXRow", names: ["Done"]), spotlight, [Consent.Item(kind: .use, app: spotlight)], outside: true)))
        // Opening it is part of using it, and nothing else is.
        let opens = context(shortcuts)
        let access = Consent.Access(items: use, opened: shortcuts)
        #expect(Gate.judge(.open("Shortcuts"), on: nil, in: opens, outside: true, opens: opens, access: access) == .allow)
        #expect(denies(Gate.judge(.open("Shortcuts"), on: nil, in: opens, outside: true, opens: opens)))
        let other = Consent.Access(items: use, opened: Self.app("Shortcuts", "com.apple.shortcuts", path: "/tmp/Shortcuts.app"))
        #expect(denies(Gate.judge(.open("Shortcuts"), on: nil, in: opens, outside: true, opens: opens, access: other)))
    }

    @Test func anExactStepNamesItsWindowWhereANameMeansMore() {
        for app in [settings, shortcuts] {
            let item = Consent.Item(kind: .press, app: app, text: "Terminal", window: "Notifications")
            #expect(judge(.press, button("Terminal"), app, [item], outside: true, window: "Notifications") == .allow, "\(app.name)")
            for window in ["Accessibility", "Notifications ", "", nil] {
                #expect(judge(.press, button("Terminal"), app, [item], outside: true, window: window) != .allow, "\(app.name) \(window ?? "none")")
            }
            // Without a window it matches nowhere.
            let bare = Consent.Item(kind: .press, app: app, text: "Terminal")
            #expect(judge(.press, button("Terminal"), app, [bare], outside: true, window: "Notifications") != .allow)
            #expect(item.words.contains("in “Notifications”, "))
        }
    }

    @Test func noTextIsTypedIntoATerminalWithoutItsOwnStepAndNoneWhileClaudeRuns() {
        #expect(!Gate.canBeUsed(context(terminal)))
        // Even a grant to use it, however it came to be, types nothing by itself.
        let use = [Consent.Item(kind: .use, app: terminal)]
        for text in ["git status", "yy", "11", "y"] { #expect(asks(judge(.type(text), field(), terminal, use, window: "zsh")), "\(text)") }
        let step = [Consent.Item(kind: .keys, app: terminal, text: "return"), Consent.Item(kind: .type, app: terminal, text: "git status")]
        #expect(judge(.type("git status"), field(), terminal, step, window: "zsh") == .allow)
        // A title that names Claude, none at all, and a Claude that no title speaks of.
        for window in ["✳ claude — 80×24", "~/x — Claude Code", nil] {
            #expect(asks(judge(.type("git status"), field(), terminal, step, window: window)), "\(window ?? "none")")
            #expect(asks(judge(.keys(["return"]), field(), terminal, step, window: window)), "\(window ?? "none")")
        }
        let busy = Consent.Access(items: step, app: terminal, window: "✳ Fix the build")
        #expect(asks(Gate.judge(.type("git status"), on: field(), in: context(terminal), access: busy)))
    }

    @Test func whatTheHistoryAndAPictureAddStaysOnTop() {
        let item = Consent.Item(kind: .type, app: mail, text: "x")
        var web = field()
        web.isInWebPage = true
        #expect(asks(judge(.type("x"), web, mail, [item], history: true)))
        let press = Consent.Item(kind: .press, app: passwords, text: "OK")
        #expect(asks(Gate.judge(.press, on: button("OK"), in: context(passwords), drawn: "Delete all", access: Consent.Access(items: [press], app: passwords))))
    }

    // MARK: What is kept

    private let start = Date(timeIntervalSince1970: 1_000_000)

    private func request(_ items: [Consent.Item], outside: Bool = false, at now: Date) -> Consent.Request {
        Consent.Request(why: "to test", isOutside: outside, items: items, until: now.addingTimeInterval(Consent.lasts))
    }

    @Test func theCountRunsOutAndUseIsNotCounted() {
        var consent = Consent()
        let items = [Consent.Item(kind: .press, app: mail, text: "Delete", times: 2), Consent.Item(kind: .use, app: passwords)]
        consent.answered(request(items, at: start), ticked: [0, 1], session: "a", now: start)
        let id = items[0].id
        consent.used(id)
        #expect(consent.items(session: "a", isOutside: false, now: start).first?.times == 1)
        consent.used(id)
        consent.used(items[1].id)
        #expect(consent.items(session: "a", isOutside: false, now: start).map(\.kind) == [.use])
        consent.end()
        #expect(consent.items(session: "a", isOutside: false, now: start).isEmpty)
    }

    @Test func aGrantIsForOneSessionAndOneWhoAsksAndForHalfAnHour() {
        var consent = Consent()
        let one = Consent.Item(kind: .use, app: passwords), two = Consent.Item(kind: .use, app: settings)
        consent.answered(request([one], at: start), ticked: [0], session: "a", now: start)
        consent.answered(request([two], outside: true, at: start), ticked: [0], session: "b", now: start)
        #expect(consent.items(session: "a", isOutside: false, now: start) == [one])
        #expect(consent.items(session: "b", isOutside: true, now: start) == [two])
        for (session, outside) in [("a", true), ("b", false), ("c", false), ("c", true)] {
            #expect(consent.items(session: session, isOutside: outside, now: start).isEmpty)
        }
        let last = start.addingTimeInterval(Consent.lasts - 1)
        #expect(consent.items(session: "a", isOutside: false, now: last) == [one])
        // Only the strong one from outside closes the ways in, and ending it does not open them sooner.
        #expect(consent.closesWaysIn(now: last) && !consent.closesWaysIn(now: last.addingTimeInterval(1)))
        var ended = consent
        ended.end()
        #expect(ended.closesWaysIn(now: last))
        #expect(consent.items(session: "a", isOutside: false, now: last.addingTimeInterval(1)).isEmpty)
        #expect(consent.expire(now: last.addingTimeInterval(1)).count == 2 && consent.grants.isEmpty)
    }

    @Test func noIsNoAndThreeCardsAreAll() throws {
        var consent = Consent()
        let delete = Consent.Item(kind: .press, app: mail, text: "Delete"), send = Consent.Item(kind: .press, app: mail, text: "Send")
        consent.asked(session: "a", isOutside: false)
        consent.answered(request([delete, send], at: start), ticked: [1], session: "a", now: start)
        // Not again, also not more often or written another way. Something else may be asked.
        for item in [delete, Consent.Item(kind: .press, app: mail, text: "delete", times: 9), Consent.Item(kind: .press, app: mail, text: "Delete", dialog: "x")] {
            #expect(throws: Consent.Refused.self) { try consent.toAsk([item], session: "a", isOutside: false, now: start).get() }
        }
        // What is open is not asked for again either, and an hour later the no still holds in this conversation.
        #expect(throws: Consent.Refused.self) { try consent.toAsk([send], session: "a", isOutside: false, now: start).get() }
        #expect(throws: Consent.Refused.self) { try consent.toAsk([delete], session: "a", isOutside: false, now: start + 3600).get() }
        #expect(try consent.toAsk([delete], session: "b", isOutside: false, now: start).get() == [delete])
        let other = Consent.Item(kind: .press, app: mail, text: "Archive")
        consent.asked(session: "a", isOutside: false)
        consent.asked(session: "a", isOutside: false)
        #expect(throws: Consent.Refused.self) { try consent.toAsk([other], session: "a", isOutside: false, now: start).get() }
    }

    @Test func outsideANewConnectionBringsNoNewCards() throws {
        var consent = Consent()
        let items = ["a", "b", "c"].map { Consent.Item(kind: .press, app: mail, text: $0) }
        for (index, item) in items.enumerated() {
            consent.asked(session: "\(index)", isOutside: true)
            consent.answered(request([item], outside: true, at: start), ticked: [], session: "\(index)", now: start)
        }
        let other = Consent.Item(kind: .press, app: mail, text: "d")
        #expect(throws: Consent.Refused.self) { try consent.toAsk([other], session: "new", isOutside: true, now: start).get() }
        #expect(try consent.toAsk([items[0]], session: "new", isOutside: true, now: start + Consent.lasts).get() == [items[0]])
    }

    @Test func anEndingWhileTheCardIsUpTakesItsAnswer() {
        var consent = Consent()
        consent.asked(session: "a", isOutside: true)
        consent.end { $0.session == "b" }
        #expect(consent.isWaiting)
        consent.end { $0.session == "a" }
        #expect(!consent.isWaiting)
    }

    @Test func strongThingsAndTheirWords() {
        for app in [shortcuts, settings, terminal, passwords] { #expect(Consent.Item(kind: .press, app: app, text: "x").isStrong, "\(app.name)") }
        #expect(!Consent.Item(kind: .press, app: mail, text: "Delete").isStrong)
        for what in ["~/x.command", "/tmp/x", "shortcuts://run-shortcut?name=x"] { #expect(Consent.Item(kind: .open, app: nil, text: what).isStrong, "\(what)") }
        #expect(!Consent.Item(kind: .open, app: nil, text: "https://example.com").isStrong)
        #expect(Consent.Item(kind: .press, app: mail, text: "Delete", times: 3).words == "In Mail, press “Delete”, 3 times")
        #expect(Consent.Item(kind: .type, app: terminal, text: "ls\n").words == "In Terminal, type “ls⏎”")
        #expect(Consent.Item(kind: .press, app: settings, text: "x").words == "In System Settings, look at it and press “x”")
    }
}
