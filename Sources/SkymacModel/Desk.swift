import Foundation

/// One connection, as far as its messages go: what becomes of each of them. It is `Desk` in ml/model-kit/model_kit/pretend.py, and
/// ml/model-kit/golden/conversations.json tests both. It does nothing itself, and has no gate and no hands.
struct Desk {
    static let mistakes = 10        // within a minute, then skymac hangs up
    static let lines = 500          // within a second, and one more hangs up
    static let sessionsAtOnce = 8
    static let waiting = 8          // steps that may wait for their turn
    static let useless = 50         // steps in a row that did not work, then the session closes
    static let textBytes = 100_000  // for a whole session
    static let stale = 1.0          // seconds that a place on the screen still counts once a newer screen was sent
    private static let oneAnswer: Set<ModelJob> = [.route, .choose, .judge, .ground]
    private static let answers: [ModelJob: Set<String>] = [
        .route: ["scores", "pick"], .choose: ["scores", "pick"], .judge: ["scores", "pick"], .ground: ["propose", "pick"],
        .plan: ["propose", "done"], .answer: ["text", "done"], .control: ["propose", "done"],
    ]

    /// A model that the person added: its key, the card they agreed to and the jobs they gave it. Without a card they have not agreed yet.
    struct Choice {
        var key: String
        var card: ModelCard?
        var jobs: Set<ModelJob> = []
    }

    /// The ids of the models that are connected, shared by all desks, since each may be connected only once.
    final class Connected { var ids: Set<String> = [] }

    struct Ruling {
        /// welcome, take, run, drop, gave_up, error, or what became of a step.
        var what: String
        /// Of the error to send.
        var code: String?
        var why = ""
        /// The reason, if the session ends here.
        var close: String?
        /// Its steps without a result, which are not carried out any more.
        var dropped: [Int] = []
        var hangUp = false
        var message: JSON?
    }

    struct Session {
        struct Screen {
            let sent: TimeInterval
            let options: [String]?
            let elements: [String: Place]
            let hasView: Bool
        }

        let job: ModelJob
        let until: TimeInterval
        var shown = 0
        var screens: [Int: Screen] = [:]
        var elements: [String: Place] = [:]     // as they were last sent
        var last = 0
        var steps: [Int: JSON] = [:]            // n: output. Without a result yet. A `done` may be the last of them
        var owed: [JSON] = []                   // results that the next screen has to carry
        var knows = 0                           // the first screen that tells of the last step that did not work
        var useless = 0
        var text = 0
        var over = false
    }

    /// What makes an element the same one, with its frame in points.
    struct Place {
        let role, name: String
        let frame: [Double]

        /// Without a view, a thousandth counts as one.
        init(_ element: JSON, view: JSON?) {
            let size = [view?["width"]?.number ?? 1000, view?["height"]?.number ?? 1000]
            (role, name) = (element["role"]?.string ?? "", element["name"]?.string ?? "")
            frame = (element["frame"]?.array ?? []).enumerated().map { ($0.element.number ?? 0) * size[$0.offset % 2] }
        }

        /// As `ElementCheck` in Swift: another role or name, or more than a point away.
        func differs(from other: Place) -> Bool {
            !role.utf8.elementsEqual(other.role.utf8) || !name.utf8.elementsEqual(other.name.utf8) || zip(frame, other.frame).contains { abs($0 - $1) > 1 }
        }
    }

    let choice: (String) -> Choice?
    let connected: Connected
    let clock: () -> TimeInterval
    private(set) var id: String?
    var jobs: Set<ModelJob> = []
    private(set) var senses: Set<ModelSense> = []
    private(set) var sessions: [String: Session] = [:]
    private var mistakeTimes: [TimeInterval] = []
    private var lineTimes: [TimeInterval] = []

    init(choice: @escaping (String) -> Choice?, connected: Connected, clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        (self.choice, self.connected, self.clock) = (choice, connected, clock)
    }

    // MARK: What the model sends

    /// A line, read. This takes the longest, so it can be done away from whatever guards the desk.
    static func parse(_ line: Data) -> (message: JSON?, bad: Messages.Bad?) {
        var message: JSON?
        do {
            message = try Messages.read(line)
            try Messages.check(message!, from: .model)
            return (message, nil)
        } catch {
            return (message, error)
        }
    }

    mutating func take(_ line: Data) -> Ruling { take(Self.parse(line)) }

    /// What to do with a line from the model.
    mutating func take(_ parsed: (message: JSON?, bad: Messages.Bad?)) -> Ruling {
        let now = clock()
        if lineTimes.count == Self.lines, now - lineTimes[0] < 1 {
            return Ruling(what: "error", code: "too_many", why: "more than \(Self.lines) messages in a second", hangUp: true)
        }
        lineTimes.append(now)
        if lineTimes.count > Self.lines { lineTimes.removeFirst() }
        let message = parsed.message
        do {
            if let bad = parsed.bad { throw bad }
            guard let message else { throw Messages.Bad("not JSON in UTF-8") }
            if id == nil { return try hello(message) }
            try Messages.need(message["type"]?.string != "hello", "a second hello")
            guard let name = message["session"]?.string, let session = sessions[name], !session.over else {
                return Ruling(what: "drop", message: message)       // it crossed with the close
            }
            if message["type"]?.string == "error" { return end(name, "gave_up", "gave_up", message) }
            if now > session.until { return end(name, "time_limit", "drop", message) }
            if session.steps[session.last]?["done"] != nil { return Ruling(what: "drop", message: message) }        // it said that it was done
            return try output(name, message)
        } catch {
            let bad = error as? Messages.Bad ?? Messages.Bad("bad message")
            mistakeTimes.append(now)
            if mistakeTimes.count > Self.mistakes { mistakeTimes.removeFirst() }
            let hangUp = id == nil || bad.code == "too_large" || mistakeTimes.count == Self.mistakes && now - mistakeTimes[0] <= 60
            var ruling = Ruling(what: "error", message: message)
            if let name = message?["session"]?.string, message?["type"]?.string == "output", sessions[name]?.over == false {
                ruling = end(name, "bad_output", "error", message)
            }
            (ruling.code, ruling.why, ruling.hangUp) = (bad.code, bad.why, hangUp)
            return ruling
        }
    }

    private mutating func hello(_ message: JSON) throws(Messages.Bad) -> Ruling {
        guard message["type"]?.string == "hello", let card = ModelCard(message["card"]) else { throw Messages.Bad("the first message is a hello") }
        let chosen = choice(card.id)
        if message["versions"]?.array?.contains(.int(Messages.version)) != true {
            throw Messages.Bad("this skymac speaks version \(Messages.version)", "version")
        }
        // The same answer for an unknown model and a wrong key.
        guard let chosen, Self.same(chosen.key, message["key"]?.string ?? "") else {
            throw Messages.Bad("not a model that was added in skymac's settings", "key")
        }
        guard chosen.card == card else { throw Messages.Bad("nobody has agreed to this card yet. See skymac's settings", "card") }
        if connected.ids.contains(card.id) { throw Messages.Bad("this model is connected already", "busy") }
        (id, senses) = (card.id, card.senses)
        connected.ids.insert(card.id)
        jobs = chosen.jobs.intersection(card.jobs)
        return Ruling(what: "welcome", message: message)
    }

    /// In constant time, so that a wrong key tells nothing about the right one.
    private static func same(_ key: String, _ given: String) -> Bool {
        let (a, b) = (Array(key.utf8), Array(given.utf8))
        guard !a.isEmpty else { return false }
        var difference = a.count ^ b.count
        for (index, byte) in b.enumerated() { difference |= Int(byte ^ a[index % a.count]) }
        return difference == 0
    }

    private mutating func output(_ name: String, _ message: JSON) throws(Messages.Bad) -> Ruling {
        var session = sessions[name]!
        let kind = Messages.kinds.first { message[$0] != nil }!
        let (n, seen, value) = (message["n"]!.int!, message["seen"]!.int!, message[kind]!)
        try Messages.need(n > session.last, "n goes up with each output")
        guard let screen = session.screens[seen] else { throw Messages.Bad("seen is no screen of this session") }
        try Messages.need(Self.answers[session.job]!.contains(kind), "\(kind) is no answer to \(session.job.rawValue)")
        session.last = n
        sessions[name] = session
        if kind == "pick" { try Messages.need(screen.options?.contains(value.string!) == true, "the pick is not one of the options") }
        if kind == "scores" {
            try Messages.need(screen.options.map { !$0.isEmpty && Set(value.object!.keys).isSubset(of: $0) } == true, "a score for something that is not one of the options")
        }
        if kind == "text" || kind == "done" {
            session.text += value.string!.utf8.count
            sessions[name] = session
            try Messages.need(session.text <= Self.textBytes, "more than \(Self.textBytes) bytes of text")
        }
        if kind == "propose" {
            try Messages.need(session.job != .ground || value["press"] != nil || value["click"] != nil, "ground answers with press or click")
            try Messages.need(Self.named(value).allSatisfy { screen.elements[$0] != nil }, "a step on something that is not on that screen")
            try Messages.need(screen.hasView || value["click"] == nil && value["path"] == nil, "a place on a screen without a view")
        }
        if Self.oneAnswer.contains(session.job) { return end(name, "finished", "take", message) }
        if kind == "text" { return Ruling(what: "take", message: message) }
        if seen < session.knows { return result(name, message, "skipped") }         // the model could not know yet that a step before it did not work
        if kind == "propose" {
            if let problem = outdated(session, message) { return result(name, message, problem) }
            if value["path"] != nil {
                for (_, old) in session.steps.sorted(by: { $0.key < $1.key }) where old["propose"]?["path"] != nil {
                    _ = result(name, old, "replaced")
                }
                session = sessions[name]!
            }
            if session.steps.count >= Self.waiting {
                session.knows = session.shown + 1
                sessions[name] = session
                return result(name, message, "skipped")
            }
        } else if session.steps.isEmpty {
            return end(name, "finished", "take", message)
        }
        sessions[name]?.steps[n] = message
        return Ruling(what: "take", message: message)
    }

    // MARK: What becomes of its steps

    /// Just before step `n` is carried out, and again once the person has said yes to it. Only `run` lets it go on.
    mutating func turn(_ name: String, _ n: Int) -> Ruling {
        guard let session = sessions[name], !session.over, let step = session.steps[n] else { return Ruling(what: "drop") }
        if clock() > session.until { return end(name, "time_limit", "drop") }
        if let problem = outdated(session, step) { return result(name, step, problem) }
        return Ruling(what: "run")
    }

    /// What the hands and the gate made of step `n`: done, failed, refused, skipped or declined.
    mutating func became(_ name: String, _ n: Int, _ what: String, why: String? = nil) -> Ruling {
        guard let session = sessions[name], !session.over, let step = session.steps[n] else { return Ruling(what: "drop") }
        if what == "declined" { return end(name, "declined", "declined") }
        return result(name, step, what, why: why)
    }

    /// What was on the screen in `seen` has to be there still. The newest screen alone would only be compared with itself.
    private func outdated(_ session: Session, _ message: JSON) -> String? {
        let step = message["propose"]!
        let seen = message["seen"]!.int!
        if step["click"] != nil || step["path"] != nil {
            let newer = session.screens.filter { $0.key > seen }.min { $0.key < $1.key }
            return newer.map { clock() - $0.value.sent > Self.stale } == true ? "late" : nil
        }
        let then = session.screens[seen]!.elements
        return Self.named(step).contains { id in session.elements[id].map { then[id]!.differs(from: $0) } ?? true } ? "failed" : nil
    }

    private mutating func result(_ name: String, _ message: JSON, _ what: String, why: String? = nil) -> Ruling {
        var session = sessions[name]!
        let n = message["n"]!.int!
        session.steps[n] = nil
        var owed: [String: JSON] = ["output": .int(n), "result": .string(what)]
        if let why, !why.isEmpty { owed["why"] = .string(why) }
        session.owed.append(.object(owed))
        if what == "done" {
            session.useless = 0
        } else if what != "replaced" {
            session.useless += 1
            // What was sent after it counted on it. A path stands for itself.
            if what != "skipped", message["propose"]?["path"] == nil {
                session.knows = session.shown + 1
                for later in session.steps.keys.filter({ $0 > n }).sorted() {
                    session.steps[later] = nil
                    session.owed.append(["output": .int(later), "result": "skipped"])
                    session.useless += 1
                }
            }
            if session.useless >= Self.useless {
                sessions[name] = session
                return end(name, "bad_output", what, message)
            }
        }
        sessions[name] = session
        if let first = session.steps.keys.min(), session.steps[first]?["done"] != nil { return end(name, "finished", what, message) }
        return Ruling(what: what, message: message)
    }

    /// However a session ends, its steps without a result are not carried out any more.
    private mutating func end(_ name: String, _ reason: String, _ what: String, _ message: JSON? = nil) -> Ruling {
        var session = sessions[name]!
        let dropped = session.steps.filter { $0.value["propose"] != nil }.keys.sorted()
        session.over = true
        (session.steps, session.owed, session.screens, session.elements) = ([:], [], [:], [:])
        sessions[name] = session
        return Ruling(what: what, close: reason, dropped: dropped, message: message)
    }

    /// The ids of the elements that a step is about.
    private static func named(_ step: JSON) -> [String] {
        [step["press"], step["into"], step["scroll"]?["over"]].compactMap { $0?.string }
    }

    // MARK: What skymac sends

    /// Takes note of what skymac sends, and throws for what it must not send.
    @discardableResult
    mutating func sent(_ message: JSON) throws(Messages.Bad) -> Ruling? {
        guard let name = message["session"]?.string else { return nil }
        let session = sessions[name]
        switch message["type"]?.string {
        case "open":
            guard let job = message["job"]?.string.flatMap(ModelJob.init), jobs.contains(job) else { throw Messages.Bad("the person did not give it this job") }
            try Messages.need(session == nil, "an id is used once")
            try Messages.need(sessions.values.filter { !$0.over }.count < Self.sessionsAtOnce, "too many sessions at once")
            sessions[name] = Session(job: job, until: clock() + (message["time_limit"]?.number ?? 0))
        case "observe":
            guard var session, !session.over else { return nil }
            let format = message["picture"]?["format"]?.string
            let shown: [(ModelSense, Bool)] = [
                (.elements, message["elements"] != nil), (.pointer, message["pointer"] != nil), (.image, format == "jpeg"), (.frames, format == "bgra"),
            ]
            try Messages.need(shown.allSatisfy { !$0.1 || senses.contains($0.0) }, "a sense that is not on the card")
            let results = message["results"]?.array ?? []
            try Messages.need(session.owed.allSatisfy(results.contains), "a screen without the results that are due")
            session.owed = []
            var here: [String: Place] = [:]
            if let elements = message["elements"]?.array {
                here = Dictionary(elements.map { ($0["id"]?.string ?? "", Place($0, view: message["view"])) }) { _, last in last }
                session.elements = here
            }
            session.shown = message["n"]?.int ?? 0
            session.screens[session.shown] = Session.Screen(
                sent: clock(), options: message["options"]?.array?.compactMap(\.string), elements: here, hasView: message["view"] != nil)
            sessions[name] = session
        case "close":
            if let session, !session.over { return end(name, message["reason"]?.string ?? "", "drop") }
        default: break
        }
        return nil
    }

    func gone() {
        if let id { connected.ids.remove(id) }
    }
}
