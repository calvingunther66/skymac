import AppKit
import SkymacControl
import SkymacCore
import SkymacModel

/// What the models on this side are shown and asked, the owner's own and Apple's, beside the rules and Claude. A model never acts: what it picks goes to `Hands`
/// like any step, and everything that is sent to one is made here, from a `Reading` that `Hands` gave out.
@MainActor
final class Models {
    let hub: ModelHub
    /// The request that Claude works on, which is the goal of a plan session.
    private var goal: String?
    private var plans: [(id: String, session: PlanSession)] = []
    /// The window of the last screen that the plan sessions got.
    private var window = CGRect.zero
    /// Choose questions that nobody waits for.
    private var shadows: [UUID: Task<Void, Never>] = [:]
    /// The models that are being asked to choose.
    private var asking: [String] = []
    /// Those that had a session open while the screen history was read. For as long as skymac runs, since it cannot know what they remember.
    private var sawHistory: Set<String> = []

    /// Nil where it is not to be asked, as in most tests.
    private let apple: AppleModel?
    /// The question that Apple's model has.
    private var appleAsked: Task<ModelAnswer, Never>?

    init(_ hub: ModelHub, apple: AppleModel? = nil) { (self.hub, self.apple) = (hub, apple) }

    // MARK: What is sent

    /// The most controls of one screen.
    private static let mostElements = 400

    /// Nil if there is no window to place anything in. `lines` is what Claude is shown, and a model gets no more.
    static func screen(_ reading: Reading, app: String, options: Bool) -> ModelScreen? {
        let window = reading.window
        guard window.width > 0, window.height > 0 else { return nil }
        var seen: Set<String> = []
        let controls = reading.controls.filter { $0.line != nil && seen.insert($0.id).inserted }.prefix(mostElements)
        func short(_ text: String, _ most: Int) -> String { String(text.unicodeScalars.prefix(most)) }
        let elements = controls.map { control in
            ModelElement(
                id: control.id, role: control.kind, name: short(control.names.first ?? "", 120),
                // A password that is shown is an ordinary field to macOS. Its name still says what it holds.
                value: control.role == "AXSecureTextField" || Gate.namesSecret(control.names) ? nil : control.value.map { short($0, 300) },
                frame: CGRect(
                    x: (control.frame.minX - window.minX) / window.width, y: (control.frame.minY - window.minY) / window.height,
                    width: control.frame.width / window.width, height: control.frame.height / window.height),
                isEnabled: control.isEnabled, layer: control.layer)
        }
        return ModelScreen(
            app: short(app, 120), window: short(reading.title, 200), view: window.size, elements: elements,
            options: options ? controls.filter(\.isPressable).map(\.id) : nil)
    }

    // MARK: Choose

    /// What a model takes to be meant: the one of theirs that is set to Use, or else Apple's. Nil if there is none, or no answer: then
    /// the request is Claude's. `model` is nil for Apple's. `named` is what they called the control, and `kind` whether they called it a button or a link.
    func pick(_ goal: String, named: String? = nil, _ kind: QuickRequest.Kind? = nil, in reading: Reading, app: String, _ hands: Hands) async -> (model: String?, control: Reading.Control)? {
        // With more controls than a screen holds, the one that was meant could be among those left out.
        guard reading.isWhole, reading.controls.count(where: { $0.line != nil }) <= Self.mostElements, let screen = Self.screen(reading, app: app, options: true),
            screen.options?.isEmpty == false
        else { return nil }
        let id: String?
        let answer: ModelAnswer
        // Theirs comes first, also while it is not connected.
        if hub.models().contains(where: { $0.settings[.choose] == .use }) {
            guard let own = hub.model(using: .choose) else { return nil }
            (id, answer) = (own, await ask(own, goal, screen, hands))
        } else {
            // Which of two with the name they said is Claude's to tell: Apple's model is poor at it.
            guard let apple, apple.isWanted, let named else { return nil }
            // The rules take a last word "link" or "button" for the kind, and it can be part of the name, as in "Copy Link".
            let said = [named] + (kind.map { ["\(named) \($0)"] } ?? [])
            guard !said.contains(where: { Hands.isName($0, in: reading) }) else { return nil }
            (id, answer) = (nil, await ask(apple, goal, screen))
        }
        guard case .pick(let element) = answer, let control = reading.controls.first(where: { $0.id == element && $0.isPressable }) else { return nil }
        // Its steps are judged as those of a brain that has read the history.
        if let id, sawHistory.contains(id) { hands.knowsHistory = true }
        return (id, control)
    }

    private func ask(_ apple: AppleModel, _ goal: String, _ screen: ModelScreen) async -> ModelAnswer {
        let task = Task { [chooser = apple.chooser] in await chooser.choose(goal: goal, screen: screen) }
        appleAsked = task
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    /// Asks beside a press that a rule found. Nothing waits for the answer, and nothing is done with it but to compare.
    func compare(_ goal: String, in reading: Reading, app: String, ruled: String, _ hands: Hands) {
        let asked = hub.models(comparing: .choose)
        guard !asked.isEmpty, let screen = Self.screen(reading, app: app, options: true), screen.options?.contains(ruled) == true else { return }
        for id in asked {
            let key = UUID()
            shadows[key] = Task {
                defer { shadows[key] = nil }
                let start = ContinuousClock.now
                let answer = await ask(id, goal, screen, hands)
                // Stopped or replaced: it did not get its time.
                guard !Task.isCancelled else { return }
                let (kind, same): (String, Bool) =
                    switch answer {
                    case .pick(let element): ("press", element == ruled)
                    case .none: ("none", false)
                    case .noAnswer: ("no answer", false)
                    }
                hub.record(Comparison(model: id, job: .choose, theirs: "press", ours: kind, same: same, seconds: start.duration(to: .now) / .seconds(1)))
            }
        }
    }

    private func ask(_ id: String, _ goal: String, _ screen: ModelScreen, _ hands: Hands) async -> ModelAnswer {
        if hands.knowsHistory { sawHistory.insert(id) }
        asking.append(id)
        defer { if let at = asking.firstIndex(of: id) { asking.remove(at: at) } }
        return await hub.choose(id, goal: goal, screen: screen)
    }

    /// The screen history was just read. Whoever has a session open now may hear of it.
    func historyWasRead() { sawHistory.formUnion(asking + plans.filter(\.session.isOpen).map(\.id)) }

    func hasSeenHistory(_ id: String) -> Bool { sawHistory.contains(id) }

    // MARK: Plan, which only compares

    /// A request for Claude begins.
    func began(_ request: String) { goal = request }

    /// Claude looked or acted, and this is what it got. The models that compare get the same.
    func saw(_ reading: Reading, app: String, _ hands: Hands) {
        guard let goal, let screen = Self.screen(reading, app: app, options: false) else { return }
        if plans.isEmpty {
            plans = hub.models(comparing: .plan).compactMap { id in hub.plan(id, goal: goal).map { (id, $0) } }
        }
        window = reading.window
        for plan in plans {
            if hands.knowsHistory { sawHistory.insert(plan.id) }
            plan.session.show(screen)
        }
    }

    /// Claude is about to take a step. What each model proposed for the last screen is set beside it.
    func claude(_ step: Step) {
        for plan in plans {
            guard let proposal = plan.session.takeProposal() else { continue }
            let (kind, same) = Self.compared(step, proposal.step, window: window)
            hub.record(Comparison(model: plan.id, job: .plan, theirs: kind, ours: proposal.step.kind, same: same, seconds: proposal.seconds))
        }
    }

    /// The kind of Claude's step, and whether the model's is of that kind and on the same thing.
    static func compared(_ step: Step, _ proposed: ModelStep, window: CGRect) -> (String, Bool) {
        switch (step, proposed) {
        case (.press(let a), .press(let b)): ("press", a == b)
        case (.click(let point), .click(let x, let y)): ("click", hypot(window.minX + x * window.width - point.x, window.minY + y * window.height - point.y) <= 10)
        case (.type(let a, let into, _), .type(let b, let other, _)): ("type", a == b && into == other)
        case (.keys(let a), .keys(let b)): ("keys", a.map { $0.lowercased() } == b.map { $0.lowercased() })
        case (.scroll(let over, let down, let right), .scroll(let down2, let right2, let over2)):
            ("scroll", over == over2 && down.signum() == down2.signum() && right.signum() == right2.signum())
        case (.wait, .wait): ("wait", true)
        case (.open(let a, _), .open(let b, _)): ("open", a.localizedCaseInsensitiveCompare(b) == .orderedSame)
        case (.press, _): ("press", false)
        case (.click, _): ("click", false)
        case (.type, _): ("type", false)
        case (.keys, _): ("keys", false)
        case (.scroll, _): ("scroll", false)
        case (.wait, _): ("wait", false)
        case (.open, _): ("open", false)
        case (.openHidden, _): ("open", false)
        }
    }

    // MARK: Ending

    /// The request is done. Questions beside a rule's press have their few seconds and go on.
    func done() {
        for plan in plans {
            // That it was done at this point is what Claude did too.
            if let proposal = plan.session.takeProposal() {
                let kind = proposal.step.kind
                hub.record(Comparison(model: plan.id, job: .plan, theirs: "done", ours: kind, same: kind == "done", seconds: proposal.seconds))
            }
            plan.session.close()
        }
        (plans, goal) = ([], nil)
    }

    /// Stop, a newer request or the end of skymac: no session goes on, and no answer counts.
    func halt(_ reason: ModelHub.CloseReason) {
        // First, so that each close says why. No answer is read before this returns.
        hub.closeSessions(reason)
        appleAsked?.cancel()
        shadows.values.forEach { $0.cancel() }
        (plans, goal) = ([], nil)
    }
}
