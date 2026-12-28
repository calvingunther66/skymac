import AppKit
import FreefallClient
import SkymacCore
import Testing

@testable import SkymacControl

/// Terminals with several windows. The windows, what runs in them, the card and the step are all pretended: nothing is
/// looked at, shown, typed or changed.
@MainActor
@Suite(.serialized) final class WindowsTests {
    private let hands: Hands
    private let file = FileManager.default.temporaryDirectory.appending(path: "skymac-\(UUID().uuidString.prefix(8)).log")
    private var app = AppContext(name: "Terminal", bundleID: "com.apple.Terminal")
    private var titles: [CGWindowID: String] = [1: "work", 2: "notes"]
    private var front: CGWindowID = 1
    /// Windows with a program on their terminal.
    private var running: [CGWindowID: [String]] = [:]
    /// The window of each field, by its id.
    private let fields: [String: CGWindowID] = ["e1": 1, "e2": 2]
    private var comesForward = true
    private var inUse = false
    private var typing = false
    private var made: [CGWindowID] = []
    private var typed: [CGWindowID] = []
    private var questions: [Question] = []
    private var answer = Hands.Answer.yes
    private var whileAsked: () -> Void = {}
    private var whileTyped: () -> Void = {}
    private var whileCursor: () -> Void = {}
    private var cursorFails = 0
    private var cursorError = "no_focus"

    init() {
        var ask: Hands.Approver = { _ in false }
        hands = Hands(log: ActionLog(file)) { await ask($0) }
        ask = { [weak self] in
            self?.questions.append($0)
            self?.whileAsked()
            return self?.answer ?? .no
        }
        hands.startTap = { true }
        hands.trusted = { true }
        hands.describe = { [weak self] _ in self?.app ?? AppContext(name: "", bundleID: nil) }
        hands.isFirstCopy = { _ in true }
        hands.isInUse = { [weak self] _ in self?.inUse ?? true }
        hands.isTyping = { [weak self] in self?.typing ?? true }
        hands.windows = { [weak self] _ in self.map { me in me.titles.keys.sorted().map { me.pane($0)! } } ?? [] }
        hands.focusedPane = { [weak self] _ in self.flatMap { $0.pane($0.front) } }
        // A control's window stands in the place of the control.
        hands.paneAround = { [weak self] spot in
            guard case .control(_, let frame) = spot else { return nil }
            return self?.pane(CGWindowID(frame.minX))
        }
        hands.makeMain = { [weak self] pane in
            self?.made.append(pane.number)
            if self?.comesForward == true { self?.front = pane.number }
        }
        hands.programs = { [weak self] _, pane in
            [Terminals.Program(name: "zsh", words: ["/bin/zsh", "-zsh"], isInFront: true)]
                + (self?.running[pane.number].map { [Terminals.Program(name: $0[0], words: $0)] } ?? [])
        }
        hands.shownFields = { _ in ["e1 in the window “work”", "e2 in the window “notes”"] }
        hands.resolving = { [weak self] step, _, _, _ throws(HandsError) in
            guard let self else { throw .over }
            return resolve(step)
        }
    }

    deinit { try? FileManager.default.removeItem(at: file) }

    /// Only stands for the app of a step: everything that would be asked of it is pretended. A test's own process is none.
    private var finder: NSRunningApplication { NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder")[0] }

    private func pane(_ number: CGWindowID) -> Pane? { titles[number].map { Pane(number: number, title: $0) } }

    /// What a step is, as `Hands` would read it, with a step that only notes the window that got it.
    private func resolve(_ step: Step) -> Hands.Resolved {
        let node = AXNode(AXUIElementCreateApplication(getpid()))
        func spot(_ window: CGWindowID) -> Spot { .control(node, CGRect(x: Double(window), y: 0, width: 1, height: 1)) }
        let perform: @MainActor () throws(HandsError) -> ExecOutcome = { [weak self] in
            guard let self else { return ExecOutcome(ok: false, via: "test") }
            typed.append(front)
            whileTyped()
            return ExecOutcome(ok: true, via: "test")
        }
        let shell = ActionTarget(role: "AXTextArea", names: ["shell"])
        switch step {
        case .type(let text, let id, _):
            let window = id.flatMap { fields[$0] } ?? front
            var ready: (@MainActor () async throws(HandsError) -> ExecOutcome)?
            if id != nil { ready = { [weak self] () async throws(HandsError) -> ExecOutcome in self?.cursor(window) ?? ExecOutcome(ok: false, via: "test") } }
            return Hands.Resolved(action: .type(text), target: shell, says: "type “\(text)” into “shell”", spot: spot(window), ready: ready, perform: perform)
        case .keys(let keys):
            return Hands.Resolved(action: .keys(keys), target: shell, says: "press \(keys.joined(separator: "+")) on “shell”", spot: spot(front), perform: perform)
        case .press(let name):
            return Hands.Resolved(action: .press, target: ActionTarget(role: "AXMenuItem", names: [name]), says: "press “\(name)”", perform: perform)
        default:
            return Hands.Resolved(action: .scroll, target: nil, says: "scroll", perform: perform)
        }
    }

    private func cursor(_ window: CGWindowID) -> ExecOutcome {
        whileCursor()
        cursorFails -= 1
        return cursorFails >= 0 ? ExecOutcome(ok: false, error: cursorError, via: "none") : ExecOutcome(ok: true, via: "test")
    }

    private func take(_ step: Step, _ request: String) async -> String {
        switch await hands.run(step, in: finder, for: request) {
        case .done(let text): return text
        case .failed(let text): return "failed: " + text
        }
    }

    private func type(_ id: String?, _ request: String, _ text: String = "ls") async -> String { await take(.type(text, id: id, replacing: false), request) }

    @Test func whereAClaudeSurelyRunsNothingIsTypedAndNothingIsAsked() async {
        let id = hands.begin(session: "a")
        for how in ["title", "program"] {
            titles = [1: how == "title" ? "✳ Claude Code" : "work"]
            running = how == "program" ? [1: ["2.1.0", "/x/claude"]] : [:]
            for step in [Step.type("2", id: "e1", replacing: false), .type("2", id: nil, replacing: false), .keys(["return"]), .keys(["down"]), .keys(["cmd", "v"]), .press(id: "Paste")] {
                #expect(await take(step, id).hasPrefix("failed: not allowed: a Claude runs in that window"), "\(how) \(step)")
            }
        }
        #expect(typed.isEmpty && questions.isEmpty && made.isEmpty)
        // Looking about in it is no typing.
        #expect(await take(.scroll(id: nil, down: 1, right: 0), id) == "scroll")
    }

    @Test func whatIsNotSurelyClaudeIsAskedAbout() async {
        let id = hands.begin(session: "a")
        titles = [1: "work"]
        running = [1: ["ssh", "pi"]]
        #expect(await type("e1", id) == "type “ls” in the window “work”")
        #expect(questions.count == 1 && typed == [1])
    }

    @Test func neitherAGrantNorAllowOpensAWindowWithClaude() async {
        let id = hands.begin(session: "a")
        titles = [1: "work"]
        hands.mayAskConsent = { _ in true }
        hands.installed = { _ in Consent.App(name: "Terminal", bundleID: "com.apple.Terminal", path: "/x", signer: "apple") }
        hands.identify = { _ in Consent.App(name: "Terminal", bundleID: "com.apple.Terminal", path: "/x", signer: "apple") }
        hands.titleOfWindow = { [weak self] _ in self?.titles[1] }
        hands.consenter = { Set($0.items.indices) }
        hands.prove = { _ in true }
        hands.askForTerminal = {}
        var isClear = true
        hands.terminalIsClear = { _, _ in isClear }
        _ = await hands.askConsent("to try it", [Consent.Wish(kind: .type, app: "Terminal", text: "ls", times: 3)], for: id)
        #expect(await type("e1", id) == "type “ls” in the window “work”")
        #expect(questions.isEmpty)
        running = [1: ["claude"]]
        #expect(await type("e1", id).hasPrefix("failed: not allowed"))
        #expect(hands.openGrants.first?.items.first?.times == 2)
        // One that started while the card was up.
        running = [:]
        isClear = false
        whileAsked = { [weak self] in self?.running = [1: ["claude"]] }
        #expect(await type("e1", id).hasPrefix("failed: not allowed"))
        #expect(questions.count == 1 && typed == [1])
    }

    @Test func withSeveralWindowsAStepNamesItsField() async {
        let id = hands.begin(session: "a")
        let refused = await type(nil, id)
        #expect(refused == "failed: this terminal has several windows, so nothing was typed. Name the field with into: e1 in the window “work”, e2 in the window “notes”.")
        #expect(await take(.keys(["return"]), id).hasPrefix("failed: this terminal has several windows"))
        hands.shownFields = { _ in [] }
        #expect(await type(nil, id).hasSuffix("Look first, then name the field with into."))
        #expect(typed.isEmpty && questions.isEmpty)
        // Keys follow the last field that was typed into, while its window has the focus.
        #expect(await type("e1", id) == "type “ls” in the window “work”")
        #expect(await take(.keys(["return"]), id) == "press return in the window “work”")
        #expect(await take(.keys(["return"]), id) == "press return in the window “work”")
        front = 2
        #expect(await take(.keys(["return"]), id).hasPrefix("failed: this terminal has several windows"))
        front = 1
        // Not for another request.
        #expect(await take(.keys(["return"]), hands.begin(session: "a")).hasPrefix("failed: this terminal"))
        #expect(typed == [1, 1, 1])
        // With one window there is no other that it could mean.
        titles = [1: "work"]
        #expect(await type(nil, hands.begin(session: "a")) == "type “ls” in the window “work”")
    }

    @Test func aNamedFieldInAWindowBehindBringsThatWindowForwardAndIsJudgedThere() async {
        let id = hands.begin(session: "a")
        hands.mayAskConsent = { _ in true }
        hands.installed = { _ in Consent.App(name: "Terminal", bundleID: "com.apple.Terminal", path: "/x", signer: "apple") }
        hands.identify = { _ in Consent.App(name: "Terminal", bundleID: "com.apple.Terminal", path: "/x", signer: "apple") }
        hands.titleOfWindow = { [weak self] _ in self.flatMap { $0.titles[$0.front] } }
        hands.consenter = { Set($0.items.indices) }
        hands.prove = { _ in true }
        hands.askForTerminal = {}
        hands.terminalIsClear = { [weak self] _, _ in self?.front == 2 }
        _ = await hands.askConsent("to try it", [Consent.Wish(kind: .type, app: "Terminal", text: "ls", times: 1)], for: id)
        // The window of the grant is read at the control, which the pretended one has no window for.
        #expect(await type("e2", id) == "type “ls” in the window “notes”")
        #expect(made == [2] && typed == [2] && questions.isEmpty && hands.openGrants.isEmpty)
    }

    @Test func noWindowIsBroughtForwardOverThePersonAndNotOutOfSight() async throws {
        let id = hands.begin(session: "a")
        inUse = true
        #expect(await type("e2", id).contains("the person is using that app"))
        inUse = false
        typing = true
        #expect(await type("e2", id).contains("the person is typing"))
        typing = false
        running = [2: ["claude"]]
        #expect(await type("e2", id).hasPrefix("failed: not allowed"))
        #expect(try await hands.bringForward(pane(2)!, in: finder, away: true, for: id)?.contains("out of sight") == true)
        #expect(made.isEmpty)
        running = [:]
        comesForward = false
        #expect(await type("e2", id) == "failed: that window did not get the focus, so nothing was typed. Look again.")
        #expect(made == [2] && typed.isEmpty && questions.isEmpty)
    }

    @Test func aWindowThatLosesTheFocusOrChangesGetsNothing() async {
        let id = hands.begin(session: "a")
        titles = [1: "work", 2: "notes"]
        whileAsked = { [weak self] in self?.front = 2 }
        #expect(await type("e1", id).hasPrefix("failed: another window has the focus now, so nothing was typed"))
        front = 1
        whileAsked = { [weak self] in self?.titles[1] = "python3" }
        #expect(await type("e1", id).hasPrefix("failed: what is there has changed"))
        titles[1] = "work"
        whileAsked = {}
        whileCursor = { [weak self] in self?.front = 2 }
        #expect(await type("e1", id).hasPrefix("failed: another window has the focus now"))
        #expect(typed.isEmpty)
        front = 1
        whileCursor = {}
        whileTyped = { [weak self] in self?.front = 2 }
        #expect(await type("e1", id).contains("may have gone elsewhere"))
        // And keys do not follow it.
        front = 1
        #expect(await take(.keys(["return"]), id).hasPrefix("failed: this terminal"))
    }

    @Test func theCardAndTheReplyNameTheWindowAndTheLogDoesNot() async throws {
        let id = hands.begin(session: "a")
        titles = [1: "cd /secret \n" + String(repeating: "x", count: 100)]
        let reply = await type("e1", id)
        let what = try #require(questions.first?.what)
        #expect(what.hasPrefix("type “ls” in the window “cd /secret xxx") && what.hasSuffix("x…”") && what.count < 120 && !what.contains("\n"))
        #expect(reply == what)
        answer = .no
        #expect(await type("e1", id).hasSuffix("That was for \(pane(1)!.name)."))
        hands.log.flush()
        let written = try String(contentsOf: file, encoding: .utf8)
        #expect(written.contains("type 2 characters into") && !written.contains("secret"))
    }

    @Test func inAnyAppAFieldBehindThatGetsNoCursorIsBroughtForwardFirst() async {
        let id = hands.begin(session: "a")
        app = AppContext(name: "Notes", bundleID: "com.apple.Notes")
        cursorFails = 1
        #expect(await type("e2", id) == "type “ls” into “shell”")
        #expect(made == [2] && typed == [2])
        // The same where the app refuses to give it the focus.
        (front, made, typed, cursorFails, cursorError) = (1, [], [], 1, "ax_focus_failed")
        #expect(await type("e2", id) == "type “ls” into “shell”")
        #expect(made == [2] && typed == [2])
        cursorError = "no_focus"
        // Not while they type, and a window in front is left as it is.
        (front, typing, cursorFails) = (1, true, 1)
        #expect(await type("e2", id).contains("the person is typing"))
        (typing, cursorFails) = (false, 1)
        #expect(await type("e1", id).hasPrefix("failed: the cursor did not go"))
        #expect(made == [2] && typed == [2])
    }

    @Test func withNoWindowToBeToldOnlyCommandNIsSent() async {
        let id = hands.begin(session: "a")
        titles = [:]
        for step in [Step.type("ls", id: nil, replacing: false), .type("ls", id: "e1", replacing: false), .keys(["return"]), .keys(["down"]), .keys(["cmd", "v"]), .press(id: "Paste")] {
            #expect(await take(step, id).hasPrefix("failed: which window would get it cannot be told"), "\(step)")
        }
        #expect(typed.isEmpty && questions.isEmpty)
        #expect(await take(.keys(["cmd", "n"]), id) == "press cmd+n on “shell”")
        #expect(typed.count == 1)
    }

    @Test func aClaudeIsToldByNameOrByWhatStartedIt() {
        #expect(Terminals.isClaude("2.1.0", words: ["/x/claude"]) && Terminals.isClaude("claude", words: nil))
        #expect(!Terminals.isClaude("ssh", words: ["/usr/bin/ssh", "ssh", "pi"]) && !Terminals.isClaude("login", words: nil))
    }
}
