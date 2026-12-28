import AppKit
import SkymacCore
import Testing

@testable import SkymacControl

/// `Hands` and what the person allowed. No app is started, no card is shown and nothing is typed: the card, Touch ID,
/// the apps and the clock are all pretended.
@MainActor
@Suite(.serialized) final class HandsConsentTests {
    private let hands: Hands
    private var cards: [Consent.Request] = []
    private var questions: [Question] = []
    /// What is clicked on the approval card, and what happens while it is up.
    private var answer = Hands.Answer.no
    private var whileAsked: () -> Void = {}
    private var events: [Hands.ConsentEvent] = []
    /// What the person ticks. Nil is all.
    private var ticks: Set<Int>?
    private var proofs = 0
    private var isProven = true
    private var time = Date(timeIntervalSince1970: 2_000_000)
    private var front = "com.apple.Passwords"
    private let workspace = NotificationCenter(), everywhere = NotificationCenter()

    private static let apps = [
        "Passwords": "com.apple.Passwords", "Mail": "com.apple.mail", "Shortcuts": "com.apple.shortcuts", "Skymac": "io.github.calvingunther66.skymac",
        "System Settings": "com.apple.systempreferences", "Terminal": "com.apple.Terminal", "Claude": "com.anthropic.claudefordesktop",
    ]
    private static func app(_ name: String, signer: String = "apple") -> Consent.App {
        Consent.App(name: name, bundleID: apps[name]!, path: "/Applications/\(name).app", signer: signer)
    }
    private var signer = "apple"
    private var title: String? = "General"
    private var isClear = true
    private var terminalAsks = 0

    init() {
        var ask: Hands.Approver = { _ in false }
        hands = Hands(log: ActionLog(nil)) { await ask($0) }
        ask = { [weak self] in
            self?.questions.append($0)
            self?.whileAsked()
            return self?.answer ?? .no
        }
        hands.startTap = { true }
        hands.mayAskConsent = { _ in true }
        hands.consenter = { [weak self] request in
            guard let self else { return [] }
            cards.append(request)
            return ticks ?? Set(request.items.indices)
        }
        hands.prove = { [weak self] _ in
            self?.proofs += 1
            return self?.isProven ?? false
        }
        hands.now = { [weak self] in self?.time ?? .now }
        hands.installed = { name in Self.apps[name] == nil ? nil : Self.app(name) }
        hands.identify = { [weak self] _ in
            guard let self, let name = Self.apps.first(where: { $0.value == self.front })?.key else { return nil }
            return Self.app(name, signer: signer)
        }
        hands.opened = { name in Self.apps[name] == nil ? nil : Self.app(name) }
        hands.titleOfWindow = { [weak self] _ in self?.title }
        hands.terminalIsClear = { [weak self] _, _ in self?.isClear ?? false }
        hands.askForTerminal = { [weak self] in self?.terminalAsks += 1 }
        hands.watchEnds(workspace, everywhere)
    }

    private func wish(_ kind: Consent.Kind, _ app: String = "Passwords", _ text: String = "", times: Int = 1) -> Consent.Wish {
        Consent.Wish(kind: kind, app: app, text: text, times: times)
    }

    private func ask(_ wishes: [Consent.Wish], _ request: String) async -> String {
        switch await hands.askConsent("to try it", wishes, for: request) {
        case .done(let text): text
        case .failed(let text): "failed: " + text
        }
    }

    /// Whether the running request may look at the app that the pretended identity says.
    private func sees(_ app: String, for request: String?) -> Bool {
        front = Self.apps[app]!
        return hands.access(to: .current, opening: nil, for: request)?.sees == true
    }

    private func context(_ name: String) -> AppContext { AppContext(name: name, bundleID: Self.apps[name]) }
    private func button(_ name: String) -> ActionTarget { ActionTarget(role: "AXButton", names: [name]) }

    /// One press, judged, logged and taken up as a step is, without one being made.
    private func press(_ name: String, in app: String = "Passwords", for request: String, pass: Hands.Pass = Hands.Pass()) async throws -> StepResult? {
        front = Self.apps[app]!
        let refusal = try await hands.permit(.press, button(name), context(app), says: "press \(name)", running: .current, pass: pass, for: request)
        if refusal == nil { #expect(spend(pass, app)) }
        return refusal
    }

    private func spend(_ pass: Hands.Pass, _ app: String) -> Bool { hands.spend(pass, in: .current, context(app)) }

    @Test func untilSomebodyAnswersItIsNo() async throws {
        let plain = Hands(log: ActionLog(nil)) { _ in false }
        plain.startTap = { true }
        let id = plain.begin(session: "a")
        #expect(await plain.askConsent("why", [wish(.use)], for: id) == .failed("asking for more is not offered here. Do not try another way."))
        plain.mayAskConsent = { _ in true }
        plain.installed = hands.installed
        guard case .failed(let why) = await plain.askConsent("why", [wish(.use)], for: id) else { return #expect(Bool(false)) }
        #expect(why.hasPrefix("the person did not allow it") && plain.openGrants.isEmpty)
        // Ticked and strong, and nothing to prove it with: also no.
        plain.consenter = { _ in [0] }
        guard case .failed = await plain.askConsent("why", [wish(.use, "System Settings")], for: id) else { return #expect(Bool(false)) }
        #expect(plain.openGrants.isEmpty)
    }

    @Test func aRefusalSaysItCanBeAllowedAndThenItIs() async throws {
        let id = hands.begin(session: "a")
        let refused = try await press("New", for: id)
        #expect(refused == .failed("not allowed: password managers are off limits. The person can allow this: ask with consent, once, for all that this task needs."))
        #expect(await ask([wish(.use)], id).contains("Work in Passwords"))
        #expect(cards.count == 1 && proofs == 1 && cards[0].until == time.addingTimeInterval(1800))
        #expect(try await press("New", for: id) == nil)
        #expect(sees("Passwords", for: id))
        // A risky step in it still has its own card.
        #expect(try await press("Delete", for: id) != nil)
        #expect(questions.count == 1)
    }

    @Test func theCountAndUnticked() async throws {
        let id = hands.begin(session: "a")
        ticks = [0]
        let text = await ask([wish(.press, "Mail", "Delete", times: 2), wish(.press, "Mail", "Send")], id)
        #expect(text.contains("In Mail, press “Delete”, 2 times") && text.contains("Not allowed"))
        #expect(proofs == 0)
        for _ in 0..<2 { #expect(try await press("Delete", in: "Mail", for: id) == nil) }
        #expect(questions.isEmpty && hands.openGrants.isEmpty)
        #expect(try await press("Delete", in: "Mail", for: id) != nil)
        #expect(try await press("Send", in: "Mail", for: id) != nil)
        #expect(questions.count == 2)
        #expect(await ask([wish(.press, "Mail", "Send")], id).contains("said no"))
        #expect(cards.count == 1)
    }

    @Test func anotherSessionOutsideOrSignatureGetsNothing() async throws {
        var id = hands.begin(session: "a")
        _ = await ask([wish(.use)], id)
        signer = "ABCDE12345"
        #expect(try await press("New", for: id) != nil)
        #expect(!sees("Passwords", for: id))
        signer = "apple"
        for session in ["b", nil] {
            id = hands.begin(session: session)
            #expect(try await press("New", for: id) != nil, "\(session ?? "none")")
        }
        hands.end()
        id = try #require(hands.beginOutside(session: "a"))
        #expect(try await press("New", for: id) != nil)
        hands.end()
        id = hands.begin(session: "a")
        #expect(try await press("New", for: id) == nil)
        // An old request gets nothing.
        let old = id
        _ = hands.begin(session: "a")
        #expect(try await press("New", for: old) != nil)
        #expect(!sees("Passwords", for: old) && !sees("Passwords", for: nil))
    }

    @Test func twoSessionsAtOnce() async throws {
        var id = hands.begin(session: "a")
        _ = await ask([wish(.use)], id)
        id = try #require({ hands.end(); return hands.beginOutside(session: "b") }())
        _ = await ask([wish(.use, "System Settings")], id)
        #expect(hands.openGrants.count == 2)
        #expect(try await press("New", for: id) != nil)
        // What the one holds, the other does not.
        #expect(!sees("Passwords", for: id) && sees("System Settings", for: id))
        hands.endConsent(session: "b", isOutside: true, .connection)
        #expect(hands.openGrants.map(\.session) == ["a"])
        id = hands.begin(session: "a")
        #expect(try await press("New", for: id) == nil)
    }

    @Test func eachEndingEndsIt() async throws {
        let endings: [(String, () -> Void)] = [
            ("Stop", { [hands] in hands.stop() }), ("End", { [hands] in hands.endConsent() }),
            ("sleep", { [workspace] in workspace.post(name: NSWorkspace.willSleepNotification, object: nil) }),
            ("screens", { [workspace] in workspace.post(name: NSWorkspace.screensDidSleepNotification, object: nil) }),
            ("switch", { [workspace] in workspace.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil) }),
            ("lock", { [everywhere] in everywhere.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil) }),
            ("saver", { [everywhere] in everywhere.post(name: Notification.Name("com.apple.screensaver.didstart"), object: nil) }),
            ("time", { [self] in time += Consent.lasts }),
        ]
        for (name, end) in endings {
            let id = hands.begin(session: name)
            _ = await ask([wish(.use)], id)
            #expect(try await press("New", for: id) == nil, "\(name)")
            let pass = Hands.Pass()
            _ = try await press("New", for: id, pass: pass)
            #expect(pass.item != nil && spend(pass, "Passwords"))
            end()
            try await Task.sleep(for: .milliseconds(50))
            // What was let through no longer goes ahead, and nothing new does.
            #expect(!spend(pass, "Passwords"), "\(name)")
            let next = hands.begin(session: name)
            #expect(try await press("New", for: next) != nil, "\(name)")
            #expect(hands.openGrants.isEmpty, "\(name)")
        }
    }

    @Test func escapeTwiceWithNothingAtWorkEndsIt() async throws {
        let id = hands.begin(session: "a")
        _ = await ask([wish(.use)], id)
        hands.end()
        hands.hearEscape(at: 100)
        hands.hearEscape(at: 100.4)
        try await Task.sleep(for: .milliseconds(100))
        #expect(hands.openGrants.isEmpty && !hands.isStopped)
    }

    @Test func aCardThatIsAnsweredLateCountsForNothing() async throws {
        for end in ["Stop", "lock", "end of the request", "a new request"] {
            let id = hands.begin(session: end)
            hands.consenter = { [hands, everywhere] _ in
                switch end {
                case "Stop": hands.stop()
                case "lock": everywhere.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil)
                case "end of the request": hands.end()
                default: _ = hands.begin(session: end)
                }
                try? await Task.sleep(for: .milliseconds(50))
                return [0]
            }
            #expect(await ask([wish(.use)], id).hasPrefix("failed"), "\(end)")
            #expect(hands.openGrants.isEmpty, "\(end)")
        }
    }

    @Test func aCardThatCountsForNothingIsWithdrawn() async throws {
        var withdrawn = 0
        hands.onWithdraw = { withdrawn += 1 }
        for end in ["lock", "switch", "end", "another session"] {
            let id = hands.begin(session: end)
            var during = 0
            hands.consenter = { [hands, everywhere] _ in
                switch end {
                case "lock": everywhere.post(name: Notification.Name("com.apple.screenIsLocked"), object: nil)
                case "switch": hands.endConsent(.off)
                case "end": hands.endConsent()
                default: hands.endConsent(session: "not this one", isOutside: false, .conversation)
                }
                try? await Task.sleep(for: .milliseconds(50))
                during = withdrawn
                return []
            }
            withdrawn = 0
            _ = await ask([wish(.use)], id)
            #expect(during == (end == "another session" ? 0 : 1), "\(end)")
        }
    }

    @Test func threeCardsASession() async throws {
        let id = hands.begin(session: "a")
        ticks = []
        for name in ["a", "b", "c", "d"] { _ = await ask([wish(.press, "Mail", name)], id) }
        #expect(cards.count == 3)
    }

    @Test func whatIsNeverAskedFor() async throws {
        let id = hands.begin(session: "a")
        for name in ["Skymac", "Claude"] {
            for kind in Consent.Kind.allCases where kind != .open {
                #expect(await ask([wish(kind, name, kind == .use ? "" : "return")], id).contains("for the person"), "\(name) \(kind)")
            }
            #expect(await ask([wish(.open, "", name)], id).contains("for the person"), "\(name)")
        }
        for link in ["claude://new?q=x", "Claude-CLI://open?q=x"] { #expect(await ask([wish(.open, "", link)], id).contains("for the person"), "\(link)") }
        #expect(await ask([wish(.use, "Terminal")], id).contains("is a terminal"))
        #expect(await ask([wish(.press, "System Settings", "Terminal")], id).contains("needs window"))
        #expect(await ask([wish(.open, "", "skymac://ask?q=x")], id).contains("for the person"))
        let wrong = [
            wish(.use, "Nothing"), wish(.press, "Mail"), wish(.press, "Mail", "a\u{202E}b"),
            wish(.press, "Mail", "x", times: 0), wish(.press, "Mail", "x", times: 21), wish(.type, "Terminal", "sudo ls"), wish(.keys, "Mail", "cmd+alt+escape"),
            wish(.keys, "Mail", "a+b"),
        ]
        for one in wrong { #expect(await ask([one], id).hasPrefix("failed: nothing was asked"), "\(one)") }
        #expect(await ask([], id).hasPrefix("failed"))
        #expect(await ask(Array(repeating: wish(.use), count: 9), id).hasPrefix("failed"))
        #expect(await hands.askConsent(" ", [wish(.use)], for: id) == .failed("why must be one short sentence."))
        #expect(cards.isEmpty)
    }

    @Test func automationFromOutside() async throws {
        let id = try #require(hands.beginOutside(session: "c"))
        #expect(try await press("New Shortcut", in: "Shortcuts", for: id) != nil)
        _ = await ask([wish(.use, "Shortcuts")], id)
        #expect(proofs == 1)
        #expect(try await press("New Shortcut", in: "Shortcuts", for: id) == nil)
        #expect(questions.isEmpty)
        #expect(try await press("Run", in: "Shortcuts", for: id) != nil)
        #expect(questions.count == 1)
        // Opening it, which was refused.
        #expect(try await hands.permit(.open("Shortcuts"), nil, AppContext(name: "Shortcuts", bundleID: nil), says: "open", for: id) == nil)
    }

    @Test func aCountedStepIsUsedUpOnlyWhenItIsMade() async throws {
        let id = hands.begin(session: "a")
        _ = await ask([wish(.press, "Mail", "Delete")], id)
        front = Self.apps["Mail"]!
        // Two are let through by the gate, and then something stops the first before it is made.
        let (one, two) = (Hands.Pass(), Hands.Pass())
        for pass in [one, two] {
            #expect(try await hands.permit(.press, button("Delete"), context("Mail"), says: "press", running: .current, pass: pass, for: id) == nil)
        }
        #expect(hands.openGrants.first?.items.first?.times == 1)
        // Only one of them gets it.
        #expect(spend(two, "Mail"))
        #expect(!spend(one, "Mail"))
        #expect(hands.openGrants.isEmpty)
    }

    @Test func inATerminalTheWindowAndWhatRunsAreLookedAtAgain() async throws {
        let id = hands.begin(session: "a")
        title = "zsh"
        _ = await ask([wish(.type, "Terminal", "ls", times: 5)], id)
        front = Self.apps["Terminal"]!
        func type(_ pass: Hands.Pass) async throws -> StepResult? {
            let field = ActionTarget(role: "AXTextArea", names: ["shell"])
            return try await hands.permit(.type("ls"), field, context("Terminal"), says: "type", running: .current, pass: pass, for: id)
        }
        let pass = Hands.Pass()
        #expect(try await type(pass) == nil)
        #expect(pass.item != nil && questions.isEmpty)
        title = "another tab"
        #expect(!spend(pass, "Terminal"))
        title = "zsh"
        isClear = false
        #expect(!spend(pass, "Terminal"))
        // And with a Claude running, the step asks as always.
        #expect(try await type(Hands.Pass()) != nil)
        isClear = true
        title = nil
        #expect(try await type(Hands.Pass()) != nil)
        #expect(questions.count == 2 && hands.openGrants.first?.items.first?.times == 5)
    }

    @Test func theWaysInStayClosedUntilTheGrantWouldHaveRunOut() async throws {
        let id = try #require(hands.beginOutside(session: "c"))
        _ = await ask([wish(.press, "Passwords", "OK")], id)
        #expect(hands.closesWaysIn)
        #expect(try await press("OK", for: id) == nil)
        #expect(hands.openGrants.isEmpty && hands.closesWaysIn)
        hands.endConsent()
        hands.stop()
        time += Consent.lasts - 1
        #expect(hands.closesWaysIn)
        time += 1
        #expect(!hands.closesWaysIn)
    }

    @Test func noCardWhileAnotherQuestionIsUpAndThatIsNoNo() async throws {
        let id = hands.begin(session: "a")
        hands.isAskingElse = { true }
        #expect(await ask([wish(.use)], id).contains("asked something else"))
        #expect(cards.isEmpty)
        hands.isAskingElse = { false }
        #expect(await ask([wish(.use)], id).contains("Work in Passwords"))
    }

    @Test func macOSIsAskedAboutTerminalOnlyOnceSomethingInItWasAllowed() async throws {
        _ = await ask([wish(.press, "Mail", "Delete")], hands.begin(session: "a"))
        #expect(terminalAsks == 0)
        ticks = []
        _ = await ask([wish(.type, "Terminal", "ls")], hands.begin(session: "b"))
        #expect(terminalAsks == 0)
        ticks = nil
        _ = await ask([wish(.type, "Terminal", "ls\n")], hands.begin(session: "c"))
        #expect(terminalAsks == 1)
        // The Mac was locked meanwhile, and then nothing is open any more.
        hands.askForTerminal = { [weak self] in self?.hands.endConsent(.locked) }
        #expect(await ask([wish(.type, "Terminal", "ls")], hands.begin(session: "d")).contains("has ended"))
    }

    @Test func linesForATerminalAreAskedForOneByOne() async throws {
        let id = hands.begin(session: "a")
        #expect(await ask([wish(.type, "Terminal", "tmux a\n2\n")], id).contains("each line"))
        #expect(await ask([wish(.type, "Terminal", "ls\r\n2")], id).contains("nothing was asked"))
        #expect(await ask([wish(.type, "Mail", "one\ntwo")], id).contains("Allowed"))
        #expect(await ask([wish(.type, "Terminal", "ls\n")], id).contains("Allowed"))
    }

    // MARK: One yes for a task

    private func field(_ name: String) -> ActionTarget { ActionTarget(role: "AXTextField", names: [name]) }

    /// What a brain did in Shortcuts in the first live check, where nearly every step had its card.
    private func liveCheck(may: Set<Gate.Risk>) async throws -> [String] {
        let id = try #require(hands.beginOutside(session: "c"))
        _ = await ask([Consent.Wish(kind: .use, app: "Shortcuts", may: may)], id)
        front = Self.apps["Shortcuts"]!
        let steps: [(Action, ActionTarget)] = [
            (.press, button("New Shortcut")), (.press, button("Edit")), (.type("Test"), field("Shortcut Name")), (.keys(["return"]), field("Shortcut Name")),
            (.keys(["down"]), field("Search Actions")), (.keys(["return"]), ActionTarget(role: "AXRow", names: ["Show Notification"])), (.press, button("Run")),
        ]
        var asked: [String] = []
        for (index, (action, target)) in steps.enumerated() {
            let (before, pass) = (questions.count, Hands.Pass())
            _ = try await hands.permit(action, target, context("Shortcuts"), says: "step \(index)", running: .current, pass: pass, for: id)
            if questions.count > before { asked.append(target.names[0]) } else { #expect(spend(pass, "Shortcuts")) }
        }
        return asked
    }

    @Test func theLiveCheckWithRunAsksNothing() async throws {
        #expect(try await liveCheck(may: [.run]) == [])
        #expect(cards.count == 1 && proofs == 1)
    }

    @Test func theLiveCheckWithoutRunAsksOnlyForRun() async throws {
        #expect(try await liveCheck(may: []) == ["Run"])
    }

    @Test func mayIsRefusedWhereItCannotHold() async throws {
        let id = hands.begin(session: "a")
        for kind in Gate.Risk.never {
            #expect(await ask([Consent.Wish(kind: .use, app: "Mail", may: [kind])], id).contains("may cannot hold \(kind.rawValue)"))
        }
        #expect(await ask([Consent.Wish(kind: .press, app: "Mail", text: "x", may: [.delete])], id).contains("may goes with use only"))
        #expect(cards.isEmpty)
    }

    /// A press in an app that is asked about, with the card answered as told.
    private func forTask(_ name: String, in app: String, for request: String, doubt: Doubt? = nil, pass: Hands.Pass = Hands.Pass()) async throws -> StepResult? {
        front = Self.apps[app]!
        answer = .forTask
        defer { answer = .no }
        return try await hands.permit(.press, button(name), context(app), says: "press \(name)", doubt: doubt, running: .current, pass: pass, for: request)
    }

    @Test func allowForThisTaskLetsTheStepThroughAndAddsItsKindsAlone() async throws {
        hands.onConsent = { [weak self] in self?.events.append($0) }
        let id = hands.begin(session: "a")
        let pass = Hands.Pass()
        #expect(try await forTask("Delete", in: "Mail", for: id, pass: pass) == nil)
        #expect(questions.first?.offer?.hasPrefix("Also other steps in Mail that may delete something, and ones skymac cannot identify, such as unknown shortcuts and Are you sure buttons, until ") == true)
        #expect(spend(pass, "Mail"))
        // Mail takes no Touch ID, and no card of the other kind was shown.
        #expect(proofs == 0 && cards.isEmpty)
        let item = try #require(hands.openGrants.first?.items.first)
        #expect(item.kind == .use && item.may == [.delete] && hands.openGrants.count == 1)
        #expect(events.contains { if case .answered(_, let items) = $0 { items == [item] } else { false } })
        #expect(try await press("Delete all", in: "Mail", for: id) == nil && questions.count == 1)
        guard case .failed(let why) = try await press("Send", in: "Mail", for: id) else { return #expect(Bool(false)) }
        #expect(why.contains("Kind: send") && questions.count == 2)
        // Another conversation gets nothing.
        let other = hands.begin(session: "b")
        #expect(try await press("Delete", in: "Mail", for: other) != nil)
    }

    @Test func forThisTaskTakesTouchIDOnceAndRefusedIsNo() async throws {
        let id = try #require(hands.beginOutside(session: "c"))
        _ = await ask([wish(.use, "Shortcuts")], id)
        #expect(proofs == 1)
        // A grant for that app already took it.
        #expect(try await forTask("Run", in: "Shortcuts", for: id) == nil)
        #expect(proofs == 1 && hands.openGrants.count == 2)
        #expect(try await press("Run", in: "Shortcuts", for: id) == nil)
        hands.endConsent()
        // With none open, it follows the click.
        let next = try #require({ hands.end(); return hands.begin(session: "d") }())
        #expect(try await forTask("Delete", in: "Shortcuts", for: next) == nil)
        #expect(proofs == 2 && hands.openGrants.count == 1)
    }

    @Test func aRefusedTouchIDAfterTheClickGivesNeitherTheStepNorAGrant() async throws {
        isProven = false
        let id = hands.begin(session: "a")
        front = Self.apps["Shortcuts"]!
        answer = .forTask
        // The person's own Claude has Shortcuts open to it: a press that asks, and an app that takes Touch ID.
        let result = try await hands.permit(.press, button("Delete"), context("Shortcuts"), says: "press Delete", running: .current, for: id)
        #expect(result != nil && proofs == 1 && hands.openGrants.isEmpty)
    }

    @Test func forThisTaskIsNotOfferedWhereItMustNotBe() async throws {
        var id = hands.begin(session: "a")
        // A kind that nothing covers, a doubt of another model, a terminal, and asking turned off.
        _ = try await forTask("Pay", in: "Mail", for: id)
        _ = try await forTask("Delete and pay", in: "Mail", for: id)
        _ = try await forTask("Delete", in: "Mail", for: id, doubt: Doubt(why: "not sure", who: "Gemma"))
        _ = try await forTask("Delete", in: "Terminal", for: id)
        hands.mayAskConsent = { _ in false }
        _ = try await forTask("Delete", in: "Mail", for: id)
        hands.mayAskConsent = { _ in true }
        // Out of sight, and with no session.
        front = Self.apps["Mail"]!
        answer = .forTask
        _ = try await hands.permit(.press, button("Delete"), context("Mail"), says: "press", running: .current, consents: false, for: id)
        id = hands.begin()
        _ = try await forTask("Delete", in: "Mail", for: id)
        #expect(questions.count == 7 && questions.allSatisfy { $0.offer == nil } && hands.openGrants.isEmpty)
    }

    @Test func anExactStepInAClosedAppIsNotOfferedAsTheUseOfIt() async throws {
        let id = hands.begin(session: "a")
        _ = await ask([wish(.press, "Passwords", "Delete")], id)
        front = Self.apps["Passwords"]!
        answer = .forTask
        // What is read on it adds a question to the step that they ticked.
        let result = try await hands.permit(.press, button("Delete"), context("Passwords"), says: "press Delete", drawn: "Send", running: .current, for: id)
        #expect(result != nil && questions.count == 1 && questions.first?.offer == nil && hands.openGrants.count == 1)
    }

    @Test func whatBecameOfForThisTaskIsToldAfterTouchID() async throws {
        var told: [Bool] = []
        hands.onForTask = { told.append($0) }
        let id = hands.begin(session: "a")
        isProven = false
        _ = try await forTask("Delete", in: "Shortcuts", for: id)
        isProven = true
        _ = try await forTask("Delete", in: "Mail", for: id)
        #expect(told == [false, true])
    }

    @Test func theHintNamesOnlyWhatCanBeAskedFor() {
        _ = hands.begin(session: "a")
        #expect(hands.hint(context("Mail"), kinds: [.spend], running: .current) == "")
        #expect(hands.hint(context("Mail"), kinds: [.send, .secret], running: .current) == "")
        #expect(hands.hint(context("Mail"), kinds: [.send, .unclear], running: .current) == " (Kind: send. No use of Mail that is open covers this.)")
        #expect(hands.hint(context("Mail"), kinds: [.unclear], running: .current) == " (No use of Mail that is open covers this.)")
    }

    @Test func forThisTaskAnsweredToAnUnofferedCardIsNo() async throws {
        let id = hands.begin(session: "a")
        #expect(try await forTask("Pay", in: "Mail", for: id) != nil)
        #expect(hands.openGrants.isEmpty)
    }

    @Test func whatEndsAGrantWhileTheCardIsUpTakesItsOffer() async throws {
        var withdrawn = 0
        hands.onWithdraw = { withdrawn += 1 }
        let id = hands.begin(session: "a")
        whileAsked = { [workspace] in workspace.post(name: NSWorkspace.willSleepNotification, object: nil) }
        #expect(try await forTask("Delete", in: "Mail", for: id) != nil)
        #expect(withdrawn == 1 && hands.openGrants.isEmpty)
    }

    /// In one window, a shell alone has to wait for what is typed.
    @Test func aWindowIsClearOnlyWithAShellInFrontAndNothingDoubtfulBehind() {
        let login = Terminals.Program(name: "login", words: nil)
        let front = Terminals.Program(name: "zsh", words: ["/bin/zsh", "-zsh"], isInFront: true)
        let behind = Terminals.Program(name: "zsh", words: ["/bin/zsh", "-zsh"])
        func program(_ name: String, _ words: [String]? = nil, isInFront: Bool = true) -> Terminals.Program {
            Terminals.Program(name: name, words: words ?? ["/usr/bin/" + name, name], isInFront: isInFront)
        }
        func isClear(_ programs: [Terminals.Program], beside names: Set<String> = ["launchd", "zsh"]) -> Bool { Terminals.isClear(programs, beside: names) }
        #expect(isClear([login, front]) && isClear([login, front, program("caffeinate", isInFront: false)]))
        #expect(isClear([program("bash", ["/bin/bash", "bash", "--login", "-i"])]))
        #expect(!isClear([]) && !isClear([login, behind]))
        for name in ["2.1.0", "script", "expect", "vim", "python3", "ssh", "sudo"] { #expect(!isClear([login, behind, program(name)]), "\(name)") }
        // A script can read what is typed.
        for words in [["/bin/bash", "bash", "relay.sh"], ["/bin/sh", "sh", "-c", "read line"]] { #expect(!isClear([login, behind, program("bash", words)])) }
        // Keys can be sent on to its terminals from anywhere.
        for name in ["tmux", "screen"] { #expect(!isClear([login, front], beside: ["launchd", name]), "\(name)") }
        // Claude, stopped with Control-Z, or as what a script runs.
        #expect(!isClear([login, front, program("node", ["/x/node", "/x/claude-code/cli.js"], isInFront: false)]))
        #expect(!isClear([front, program("ssh", isInFront: false)]))
        #expect(!isClear([Terminals.Program(name: "zsh", words: nil, isInFront: true)]))
    }

    /// A real shell on a terminal of its own, with no window: what macOS says of it is read right.
    @Test func aRealShellIsToldFromWhatItRuns() async throws {
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(filePath: "/usr/bin/script")
        process.arguments = ["-q", "/dev/null", "/bin/zsh", "-f", "-i"]
        (process.standardInput, process.standardOutput, process.standardError) = (input, output, output)
        try process.run()
        defer { process.terminate() }
        func type(_ line: String) { input.fileHandleForWriting.write(Data((line + "\n").utf8)) }
        type("tty")
        var said = ""
        while said.firstMatch(of: /\/dev\/ttys[0-9]+\s/) == nil, let more = try output.fileHandleForReading.read(upToCount: 1) , !more.isEmpty { said += String(decoding: more, as: UTF8.self) }
        let path = String(try #require(said.firstMatch(of: /\/dev\/ttys[0-9]+/)).output)
        var about = stat()
        #expect(lstat(path, &about) == 0)
        func inFront() -> [String] { Terminals.programs(on: about.st_rdev)?.filter(\.isInFront).map(\.name) ?? [] }
        func until(_ names: [String]) async throws {
            for _ in 0..<100 where inFront() != names { try await Task.sleep(for: .milliseconds(50)) }
            #expect(inFront() == names)
        }
        try await until(["zsh"])
        type("sleep 30")
        try await until(["sleep"])
    }

    @Test func nothingIsSureOfATerminalWithClaudeOrWhatHidesIt() {
        #expect(Terminals.isClear("zsh", words: ["/bin/zsh", "-zsh"]) && Terminals.isClear("login", words: nil))
        #expect(!Terminals.isClear("2.1.0", words: ["/Users/x/.local/bin/claude", "claude"]))
        #expect(!Terminals.isClear("node", words: ["/usr/local/bin/node", "node", "/x/@anthropic-ai/claude-code/cli.js"]))
        #expect(!Terminals.isClear("ssh", words: ["/usr/bin/ssh", "ssh", "pi"]))
        #expect(!Terminals.isClear("zsh", words: nil))
        #expect(Terminals.words(getpid())?.isEmpty == false)
    }

    @Test func thePasswordManagersNamesStayOutOfTheLog() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "skymac-\(UUID().uuidString.prefix(8)).log")
        defer { try? FileManager.default.removeItem(at: file) }
        let log = ActionLog(file)
        let logged = Hands(log: log) { _ in false }
        let id = logged.begin(session: "a")
        _ = try await logged.permit(.press, button("Delete"), context("Passwords"), says: "press HUNTER2", told: "that step in Passwords", for: id)
        // Nor the words of a dialog, asked about or refused.
        let dialog = ActionTarget(role: "AXButton", names: ["OK"], dialog: "Delete the item HUNTER3 permanently?")
        _ = try await logged.permit(.press, dialog, context("Passwords"), says: "press", told: "that step in Passwords", for: id)
        let open = logged
        open.mayAskConsent = { _ in true }
        open.installed = hands.installed
        open.consenter = { _ in [0] }
        open.prove = { _ in true }
        open.identify = { _ in Self.app("Passwords") }
        open.titleOfWindow = { _ in "General" }
        _ = await open.askConsent("why", [wish(.use)], for: id)
        _ = try await open.permit(.press, dialog, context("Passwords"), says: "press", told: "that step in Passwords", running: .current, for: id)
        log.flush()
        let written = try String(contentsOf: file, encoding: .utf8)
        #expect(written.contains("the dialog says something") && !written.contains("HUNTER"))
    }
}
