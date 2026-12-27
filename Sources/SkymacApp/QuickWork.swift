import AppKit
import SkymacControl
import SkymacCore

/// Does what a rule understood, on this Mac and without a model. Each step goes through `Hands`, as Claude's do.
@MainActor
final class QuickWork {
    nonisolated static let place = "On this Mac"

    struct Outcome: Equatable {
        /// Short, and in skymac's own words.
        let says: String
        var isDone = true
        /// Opening, scrolling and pressing are seen, so nothing is said about them.
        var isSpoken = false
        /// For Claude, where "you" is not the person.
        var note: String?

        static func failed(_ result: StepResult) -> Outcome? { result.forPerson.map { Outcome(says: $0, isDone: false, isSpoken: true, note: result.why) } }
    }

    let apps: InstalledApps
    private let hands: Hands
    /// The models that may pick a control, if there are any.
    var models: Models?

    init(_ hands: Hands, apps: InstalledApps = InstalledApps()) { (self.hands, self.apps) = (hands, apps) }

    private static let browsers: Set = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary", "org.chromium.Chromium",
        "org.mozilla.firefox", "com.microsoft.edgemac", "com.brave.Browser", "company.thebrowser.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
    ]

    /// Lines. What one is differs: a row in a list, 40 points in Chrome. So less than a window, and they do not lose their place.
    static let some = 10
    /// The most that one step scrolls, and how often. A page that is longer stops on the way.
    static let most = 200, rounds = 15

    /// `front`: the app that was in front when they began to speak or type. `said`: their words, which a model of theirs may be asked about.
    /// Nil if there is nothing to act on. Then nothing was done, and the request is for Claude.
    func run(_ request: QuickRequest, said: String = "", in front: NSRunningApplication?, for id: String) async -> Outcome? {
        switch request {
        case .stop: return nil
        case .time, .date: return QuickRules.answer(request).map { Outcome(says: $0, isSpoken: true) }
        case .open(let app, let isSwitch):
            guard !isSwitch || apps.isRunning(app) else { return nil }
            return await step(.open(app.file, show: true), nil, id, "\(isSwitch ? "Switched to" : "Opened") \(app.name).")
        case .address(let address):
            return await step(.open(address, show: true), nil, id, "Opened \(URLComponents(string: address)?.host ?? "the address").")
        case .scroll, .press, .browse: break
        }
        guard let front, !front.isTerminated, front != .current, await hands.hasWindow(front) else { return nil }
        let name = front.localizedName ?? "the app"
        switch request {
        case .scroll(let way):
            let (isDown, isFar) = (way == .down || way == .bottom, way == .top || way == .bottom)
            let lines = (isDown ? 1 : -1) * (isFar ? Self.most : Self.some)
            // Nobody can say where the end of a page is, so it goes far enough for most.
            for _ in 1..<(isFar ? Self.rounds : 1) {
                if let failure = await failure(.scroll(id: nil, down: lines, right: 0), front, id) { return failure }
            }
            return await step(.scroll(id: nil, down: lines, right: 0), front, id, "Scrolled \(isDown ? "down" : "up") in \(name).")
        case .press(let control, let kind):
            do {
                let (found, reading) = try await hands.find(named: control, kind, in: front, for: id)
                if let found {
                    models?.compare(said, in: reading, app: name, ruled: found, hands)
                    return await step(.press(id: found), front, id, "Pressed “\(control)” in \(name).")
                }
                // No rule could tell which is meant. A model on this side may say, and then they are always asked.
                guard let picked = await models?.pick(said, named: control, kind, in: reading, app: name, hands) else { return nil }
                try hands.check(id)
                let doubt = Doubt(why: "no rule could tell which control you meant", who: picked.model.map { "your model “\($0)”" } ?? "Apple's model on this Mac")
                let result = await hands.run(.press(id: picked.control.id), in: front, for: id, doubt: doubt, seen: picked.control)
                return .failed(result) ?? Outcome(says: "Pressed what \(picked.model == nil ? "Apple's model" : "your model") picked in \(name).")
            } catch { return .failed(.failed(error.localizedDescription)) }
        case .browse(let what):
            guard Self.browsers.contains(front.bundleIdentifier ?? "") else { return nil }
            // What the page does with it cannot be known, so nothing more is claimed.
            switch what {
            case .back: return await choose("[", front, id, "Told \(name) to go back.")
            case .forward: return await choose("]", front, id, "Told \(name) to go forward.")
            case .newTab: return await step(.keys(["cmd", "t"]), front, id, "Told \(name) to open a new tab.")
            case .reload: return await step(.keys(["cmd", "r"]), front, id, "Told \(name) to reload.")
            }
        default: return nil
        }
    }

    /// From the browser's menu. The keys go to the page first, and in an editor there they move the text.
    private func choose(_ key: String, _ app: NSRunningApplication, _ id: String, _ says: String) async -> Outcome? {
        do {
            guard let item = try await hands.menuItem(for: key, in: app, for: id) else { return nil }
            return await step(.press(id: item), app, id, says)
        } catch { return .failed(.failed(error.localizedDescription)) }
    }

    private func step(_ step: Step, _ app: NSRunningApplication?, _ id: String, _ says: String) async -> Outcome {
        await failure(step, app, id) ?? Outcome(says: says)
    }

    private func failure(_ step: Step, _ app: NSRunningApplication?, _ id: String) async -> Outcome? {
        .failed(await hands.run(step, in: app, for: id))
    }
}
