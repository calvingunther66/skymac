import Foundation
import Testing

@testable import SkymacCore

/// One yes for a whole task: the kinds of a question, and what a `use` with `may` spares. All pure.
@Suite struct TaskTests {
    private static func app(_ name: String, _ id: String) -> Consent.App { Consent.App(name: name, bundleID: id, path: "/Applications/\(name).app", signer: "apple") }
    private let mail = app("Mail", "com.apple.mail"), notes = app("Notes", "com.apple.Notes"), shortcuts = app("Shortcuts", "com.apple.shortcuts")
    private let safari = app("Safari", "com.apple.Safari")
    private let settings = app("System Settings", "com.apple.systempreferences"), passwords = app("Passwords", "com.apple.Passwords")

    private func context(_ app: Consent.App) -> AppContext { AppContext(name: app.name, bundleID: app.bundleID) }
    private func button(_ name: String, dialog: String? = nil, identifier: String? = nil, around: [String] = []) -> ActionTarget {
        ActionTarget(role: "AXButton", names: [name], identifier: identifier, dialog: dialog, around: around)
    }
    private func field(_ name: String = "Name", role: String = "AXTextField", dialog: String? = nil) -> ActionTarget { ActionTarget(role: role, names: [name], dialog: dialog) }

    private func decide(
        _ action: Action, _ target: ActionTarget?, _ app: Consent.App, may: Set<Gate.Risk>? = [], drawn: String? = nil, outside: Bool = false,
        history: Bool = false, window: String? = "General"
    ) -> Gate.Decision {
        // A grant made as an item would not hold them. Set past that, the gate must still leave them out.
        let items = may.map { [Consent.Item(kind: .use, app: app, may: $0)] } ?? []
        return Gate.decide(action, on: target, in: context(app), knowsHistory: history, drawn: drawn, outside: outside, access: Consent.Access(items: items, app: app, window: window))
    }

    private func asks(_ decision: Gate.Decision) -> Bool { if case .ask = decision.verdict { true } else { false } }

    @Test func everyKindThatAppliesIsFoundAndAllMustBeCovered() {
        let cases: [(Action, ActionTarget?, Consent.App, Set<Gate.Risk>)] = [
            (.press, button("Send and delete"), mail, [.send, .delete]),
            (.press, button("Delete", dialog: "Send it and pay?"), mail, [.delete, .send, .spend]),
            (.press, button("OK", identifier: "sendButton", around: ["Trash"]), mail, [.send, .delete]),
            (.press, button("Delete", identifier: "install"), mail, [.delete, .change]),
            (.press, button("", dialog: "Buy it?"), mail, [.unclear, .spend]),
            (.press, button("OK", dialog: "Are you sure?"), mail, [.unclear]),
            (.press, button("Submit", dialog: "Enter your card number and pay"), mail, [.send, .spend, .secret]),
            (.press, nil, mail, [.unclear]),
            (.keys(["cmd", "return"]), button("Delete"), mail, [.send, .delete]),
            // In somebody's mail, in its app or in a browser, a key alone can send or delete.
            (.keys(["cmd", "shift", "d"]), field(), mail, [.unclear, .delete, .send]),
            (.keys(["e"]), button("x"), mail, [.unclear, .delete, .send]),
            (.keys(["e"]), nil, safari, [.unclear, .delete, .send]),
            (.keys(["shift", "3"]), button("x"), safari, [.unclear, .delete, .send]),
            (.keys(["cmd", "shift", "x"]), field(), safari, [.unclear, .delete, .send]),
            (.keys(["e"]), ActionTarget(role: "AXGroup", names: ["Inbox"], isInWebPage: true), notes, [.unclear, .delete, .send]),
            (.keys(["cmd", "q"]), field(), notes, [.change]),
            (.keys(["cmd", "delete"]), field(), notes, [.delete]),
            (.keys(["e"]), button("x"), notes, [.unclear]),
            (.type("a\n"), field("Card number"), notes, [.secret, .send]),
            (.open("~/notes"), nil, notes, [.file]),
        ]
        for (action, target, app, kinds) in cases {
            let all = decide(action, target, app, may: nil)
            #expect(asks(all) && all.kinds == kinds, "\(action) \(target?.names ?? []) \(all.kinds)")
            // With all of them in `may` it goes, unless one of them is never covered. Without any one it asks.
            guard case .open = action else {
                #expect(asks(decide(action, target, app, may: kinds)) == !kinds.isDisjoint(with: Gate.Risk.never), "\(action) \(kinds)")
                for one in kinds where one != .unclear { #expect(asks(decide(action, target, app, may: kinds.subtracting([one]))), "\(action) without \(one)") }
                continue
            }
        }
    }

    @Test func nothingThatIsNeverCoveredCanBeListed() {
        let all = Set(Gate.Risk.allCases)
        #expect(Gate.Risk.never == [.spend, .secret, .terminal, .history])
        #expect(Consent.Item(kind: .use, app: mail, may: all).may == all.subtracting(Gate.Risk.never.union([.unclear])))
        #expect(asks(decide(.press, button("Pay"), mail, may: all)))
        #expect(asks(decide(.type("x"), field("Password"), mail, may: all)))
        #expect(asks(decide(.keys(["return"]), ActionTarget(role: "AXSecureTextField", names: [], isSecure: true), mail, may: all)))
        var web = field("Note", role: "AXTextArea")
        web.isInWebPage = true
        let history = decide(.type("x\n"), web, mail, may: all, history: true)
        #expect(asks(history) && history.kinds == [.send, .history])
        #expect(asks(decide(.press, button("Copy"), passwords, may: all)))
        #expect(decide(.press, button("Copy"), passwords, may: all).kinds == [.secret])
        #expect(decide(.press, button("Delete"), passwords, may: [.delete]).verdict == .allow)
        #expect(asks(decide(.press, button("Delete"), passwords)))
        // What is refused stays refused.
        if case .deny = decide(.type("sudo ls"), field(), notes, may: all).verdict {} else { Issue.record("damaging text") }
        if case .deny = decide(.keys(["cmd", "alt", "escape"]), field(), notes, may: all).verdict {} else { Issue.record("Force Quit") }
    }

    @Test func inAPasswordManagerWhatMayTakeASecretOutIsNeverSpared() {
        let unnamed = ActionTarget(role: "AXButton", names: []), all = Set(Gate.Risk.allCases)
        let cases: [(Action, ActionTarget?, String?)] = [
            (.press, unnamed, nil), (.press, unnamed, "Copy"), (.press, unnamed, "Show"), (.press, button("OK"), "Reveal"), (.press, nil, nil),
            (.press, ActionTarget(role: "AXStaticText", names: ["••••••••"]), nil), (.keys(["return"]), button("Copy"), nil), (.keys(["space"]), button("Show"), nil),
            (.keys(["return"]), unnamed, nil), (.keys(["cmd", "return"]), unnamed, nil), (.keys(["return"]), nil, nil), (.keys(["e"]), button("x"), nil),
            (.keys(["cmd", "r"]), field(), nil),
        ]
        for (action, target, drawn) in cases {
            let decision = decide(action, target, passwords, may: all, drawn: drawn)
            #expect(asks(decision) && decision.kinds.contains(.secret), "\(action) \(target?.names ?? []) \(drawn ?? "")")
        }
        #expect(decide(.press, button("New Item"), passwords).verdict == .allow)
        #expect(decide(.keys(["return"]), button("New Item"), passwords).verdict == .allow)
    }

    @Test func inAPasswordManagerADialogThatOnlyWarnsIsNeverSpared() {
        for words in ["This cannot be undone.", "This action is permanent.", "Your changes will be lost.", "Are you sure?"] {
            for (action, target) in [(Action.press, button("OK", dialog: words)), (.keys(["return"]), field(dialog: words))] {
                let decision = decide(action, target, passwords, may: [.delete])
                if case .keys = action, words == "Are you sure?" { continue }
                #expect(asks(decision) && decision.kinds.contains(.secret), "\(action) \(words)")
            }
            #expect(decide(.press, button("Cancel", dialog: words), passwords, may: [.delete]).verdict == .allow)
        }
    }

    @Test func returnInAFieldForPaymentOrSignInDetailsIsNeverSpared() {
        for name in ["Security code", "Card number"] {
            var web = field(name)
            web.isInWebPage = true
            var inDialog = web
            inDialog.dialog = "Checkout"
            for (target, keys) in [(web, ["return"]), (web, ["cmd", "return"]), (inDialog, ["return"]), (field(name), ["return"])] {
                let decision = decide(.keys(keys), target, mail, may: Set(Gate.Risk.allCases))
                #expect(asks(decision) && decision.kinds.contains(.secret), "\(name) \(keys) \(decision.kinds)")
            }
        }
    }

    @Test func whatMayRunInAnEditorsTerminalIsNeverSpared() {
        let code = Self.app("Code", "com.microsoft.VSCode"), all = Set(Gate.Risk.allCases)
        var area = field("Editor", role: "AXTextArea")
        area.isInWebPage = true
        for (action, target) in [(Action.type("ls\n"), area), (.keys(["return"]), area), (.keys(["ctrl", "m"]), area), (.keys(["return"]), nil)] {
            let decision = decide(action, target, code, may: all)
            #expect(asks(decision) && decision.kinds.contains(.terminal), "\(action) \(decision.kinds)")
        }
        // Where it says so itself, in any app.
        let labelled = decide(.keys(["1"]), button("Terminal 1, zsh"), mail, may: all)
        #expect(asks(labelled) && labelled.kinds.contains(.terminal))
        #expect(decide(.press, button("Delete"), code, may: [.delete]).verdict == .allow)
    }

    @Test func aDrawnRiskCountsByItsKind() {
        let unnamed = ActionTarget(role: "AXButton", names: [])
        #expect(decide(.press, unnamed, mail).verdict == .allow)
        #expect(asks(decide(.press, unnamed, mail, drawn: "Delete all")))
        #expect(decide(.press, unnamed, mail, may: [.delete], drawn: "Delete all").verdict == .allow)
        #expect(asks(decide(.press, unnamed, mail, may: [.delete], drawn: "Delete and pay")))
        #expect(asks(decide(.press, button("OK"), mail, drawn: "Send")))
        #expect(decide(.press, button("OK"), mail, may: [.send], drawn: "Send").verdict == .allow)
        // Around a place with nothing under it, too.
        #expect(asks(decide(.press, nil, mail, drawn: "Buy now")))
        #expect(asks(decide(.press, unnamed, shortcuts, drawn: "Run", outside: true)))
        #expect(decide(.press, unnamed, shortcuts, may: [.run], drawn: "Run", outside: true).verdict == .allow)
    }

    @Test func inSystemSettingsSettingsCoversChangesInKnownPanesOnly() {
        let toggle = ActionTarget(role: "AXCheckBox", names: ["Show scroll bars"])
        #expect(asks(decide(.press, toggle, settings, window: "Appearance")))
        #expect(decide(.press, toggle, settings, may: [.settings], window: "Appearance").verdict == .allow)
        #expect(asks(decide(.press, button("Delete"), settings, may: [.settings], window: "General")))
        #expect(asks(decide(.press, button("Delete"), settings, may: [.delete], window: "General")))
        #expect(decide(.press, button("Delete"), settings, may: [.delete, .settings], window: "General").verdict == .allow)
        for pane in ["Privacy & Security", "Camera", "Bluetooth", nil] {
            if case .deny = decide(.press, toggle, settings, may: Set(Gate.Risk.allCases), window: pane).verdict {} else { Issue.record("\(pane ?? "none")") }
        }
    }

    @Test func inALauncherAndWhereRunningIsSpokenOfItTakesRun() {
        let spotlight = Self.app("Spotlight", "com.apple.Spotlight")
        for (action, target) in [(Action.press, ActionTarget(role: "AXRow", names: ["Morning"])), (.keys(["return"]), field("Search", role: "AXSearchField"))] {
            let decision = decide(action, target, spotlight, outside: true)
            #expect(asks(decision) && decision.kinds.contains(.run), "\(action)")
            #expect(decide(action, target, spotlight, may: [.run], outside: true).verdict == .allow)
        }
        for (action, target) in [
            (Action.press, button("Play")), (.press, button("x", identifier: "runButton")), (.keys(["cmd", "r"]), field()), (.keys(["return"]), field("Run script")),
            (.type("a\n"), field("Run script", role: "AXTextArea")), (.press, button("OK", dialog: "Run this shortcut?")),
        ] {
            let decision = decide(action, target, shortcuts, outside: true)
            #expect(asks(decision) && decision.kinds == [.run], "\(action) \(target.names) \(decision.kinds)")
        }
        for (action, target) in [(Action.press, button("Edit")), (.keys(["return"]), field()), (.press, ActionTarget(role: "AXImage", names: ["picture"]))] {
            let decision = decide(action, target, shortcuts, may: nil, outside: true)
            if case .deny = decision.verdict {} else { Issue.record("closed without a grant") }
            #expect(decide(action, target, shortcuts, outside: true).verdict == .allow, "\(action)")
        }
    }

    @Test func inAnAppThatIsOpenItOnlySparesQuestions() {
        #expect(decide(.press, button("OK"), mail).relied == nil)
        let spared = decide(.press, button("Delete"), mail, may: [.delete])
        #expect(spared.verdict == .allow && spared.relied != nil && spared.needs == [.delete])
        #expect(Gate.canBeUsed(context(mail)) && Gate.canBeUsed(context(notes)) && !Gate.canBeUsed(AppContext(name: "Terminal", bundleID: "com.apple.Terminal")))
    }

    // MARK: What is kept

    private let start = Date(timeIntervalSince1970: 1_000_000)

    private func request(_ items: [Consent.Item]) -> Consent.Request { Consent.Request(why: "w", isOutside: false, items: items, until: start + Consent.lasts) }
    private func use(_ may: Set<Gate.Risk>) -> Consent.Item { Consent.Item(kind: .use, app: shortcuts, may: may) }

    @Test func aNoIsNoToTheSameOrMoreAndNotToLess() {
        var consent = Consent()
        consent.answered(request([use([.delete])]), ticked: [], session: "a", now: start)
        func mayAsk(_ may: Set<Gate.Risk>) -> Bool { (try? consent.toAsk([use(may)], session: "a", isOutside: false, now: start).get()) != nil }
        #expect(!mayAsk([.delete]) && !mayAsk([.delete, .run]) && mayAsk([]) && mayAsk([.run]))
        consent.answered(request([use([])]), ticked: [], session: "a", now: start)
        #expect(!mayAsk([]) && !mayAsk([.run]))
        // `unclear` goes with every use, so listing it is no other request.
        #expect(!mayAsk([.unclear]))
    }

    @Test func twoGrantsForOneAppAddUpAndMoreCanBeAskedFor() {
        var consent = Consent()
        consent.answered(request([use([.delete])]), ticked: [0], session: "a", now: start)
        func mayAsk(_ may: Set<Gate.Risk>) -> Bool { (try? consent.toAsk([use(may)], session: "a", isOutside: false, now: start).get()) != nil }
        #expect(!mayAsk([]) && !mayAsk([.delete]) && mayAsk([.run]))
        consent.answered(request([use([.run])]), ticked: [0], session: "a", now: start)
        #expect(!mayAsk([.run, .delete]))
        let items = consent.items(session: "a", isOutside: false, now: start)
        let both = Gate.decide(.press, on: button("Run and delete"), in: context(shortcuts), outside: true, access: Consent.Access(items: items, app: shortcuts))
        #expect(both.verdict == .allow && both.needs.contains(.delete))
        // A second conversation gets nothing.
        #expect(consent.items(session: "b", isOutside: false, now: start).isEmpty)
    }

    @Test func theWordsSayWhatItCovers() {
        let item = use([.run, .delete])
        #expect(item.title == "Work in Shortcuts without asking for each step, and look at what is in it" && item.also == "Also: delete things, run shortcuts and scripts")
        #expect(use([]).also == nil && use([]).words == use([]).title)
        #expect(Consent.Item(kind: .use, app: passwords).title.hasSuffix(", and look at what is in it"))
        #expect(Consent.Item(kind: .use, app: mail).title == "Work in Mail without asking for each step")
    }
}
