import Foundation
import SkymacControl

/// The journal in general words. None of this reads the sealed details, and so none of it can show them.
enum ActivityWords {
    typealias Entry = Journal.Entry

    static func title(_ entry: Entry) -> String {
        let how =
            switch entry.origin {
            case .spoken: "Asked aloud"
            case .typed: "Typed"
            case .shortcut: "From a shortcut"
            case .outside: "From Claude Code"
            }
        let apps = unique(entry.apps)
        if !apps.isEmpty { return "\(how), worked in \(list(apps))" }
        let steps = entry.steps.values.reduce(0, +)
        if steps > 0 { return "\(how), took \(count(steps, "step"))" }
        return "\(how), no steps on the screen"
    }

    /// A choice of "Keep activity for".
    static func length(days: Int) -> String {
        switch days {
        case 0: "Forever"
        case 365: "1 year"
        default: "\(days) days"
        }
    }

    /// The same inside a sentence.
    static func kept(_ days: Int) -> String {
        switch days {
        case 0: "until you clear it"
        case 365: "for 1 year"
        default: "for \(days) days"
        }
    }

    static func maker(_ maker: Entry.Maker) -> String { maker == .claude ? "Claude" : "On this Mac" }

    /// "Done" from Claude only means that an answer came back.
    static func ending(_ entry: Entry) -> String {
        switch entry.ending {
        case .done: entry.by == .claude ? "Answered" : "Done"
        case .stopped: "Stopped"
        case .replaced: "Replaced by a new request"
        case .quit: "skymac quit"
        case .claudeMissing: "Claude Code not installed"
        case .noStart: "Claude Code didn’t start"
        case .noAnswer: "No answer"
        case .failed: "Didn’t work"
        }
    }

    static func length(_ entry: Entry) -> String {
        let seconds = max(Int(entry.ended.timeIntervalSince(entry.started).rounded()), 0)
        return seconds < 60 ? "\(seconds) s" : "\(seconds / 60) min \(seconds % 60) s"
    }

    /// "2 presses, 1 typing", most first.
    static func steps(_ steps: [String: Int]) -> String {
        steps.filter { $0.value > 0 }.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map { (kind, number) -> String in
            switch kind {
            case "press": count(number, "press", "presses")
            case "click": count(number, "click")
            case "type": count(number, "time typing", "times typing")
            case "keys": count(number, "key press", "key presses")
            case "scroll": count(number, "scroll")
            case "open": count(number, "opening", "openings")
            default: "\(number) \(kind)"
            }
        }.joined(separator: ", ")
    }

    /// One step of the details.
    static func step(_ kind: String) -> String {
        switch kind {
        case "press": "Pressed"
        case "click": "Clicked"
        case "type": "Typed"
        case "keys": "Pressed keys"
        case "scroll": "Scrolled"
        case "open": "Opened"
        default: kind
        }
    }

    /// What a shorter length would remove. It names only what there is.
    static func removal(requests: Int, conversations: Int) -> String {
        let parts = [(requests, "request"), (conversations, "stored conversation")].filter { $0.0 > 0 }
        return "This removes \(list(parts.map { count($0.0, $0.1) })) for good."
    }

    static func answer(_ approval: Entry.Approval) -> String {
        let answer =
            switch approval.answer {
            case .allowed: "Allowed"
            case .declined: "Declined"
            case .timedOut: "No answer"
            case .dismissed: "Card closed, so no"
            }
        let waited = "waited \(max(Int(approval.seconds.rounded()), 0)) s"
        return [answer, approval.app, "asked because \(Journal.plain(approval.kind))", waited].compactMap(\.self).joined(separator: " · ")
    }

    /// One line for each thing that happened with extra access.
    static func access(_ access: Entry.Access) -> String {
        let what =
            switch access.what {
            case .asked: "Asked for"
            case .allowed: "You allowed"
            case .refused: "You did not allow"
            case .used: "Used"
            case .ended: "Ended"
            }
        let kind =
            switch access.kind {
            case "use": "using the app"
            case "press": "a press"
            case "keys": "keys"
            case "type": "typing"
            case "open": "opening"
            case "shell": "running commands"
            default: "something"
            }
        let why = access.ending.map {
            switch $0 {
            case "conversation": "with the conversation"
            case "connection": "with the connection"
            case "stopped": "by Stop"
            case "locked": "because the Mac was locked or left"
            case "quit": "because skymac quit"
            case "button": "by End"
            case "time": "after its time"
            case "off": "because a switch was turned off"
            case "used up": "since it was used up"
            case "fence": "because macOS did not hold the fence"
            default: "for another reason"
            }
        }
        return [what, access.app, kind, why].compactMap(\.self).joined(separator: " · ")
    }

    /// What is said of the folder of the commands. It is deleted at the first daily look after that time.
    static func files(_ files: Hands.KeptFiles, now: Date = .now) -> String {
        guard case .kept(let until, let canOpen) = files else { return "The files were deleted." }
        let kept = until < now ? "The files are deleted soon." : "Files are kept until \(until.formatted(.dateTime.day().month(.wide)))."
        // Why the button is off.
        return canOpen ? kept : kept + " Show Files waits until commands there are done and their files are marked."
    }

    /// How many commands ran, and then how each ended.
    static func commands(_ commands: [Journal.Entry.Command]) -> [String] {
        let ran = commands.count { $0.ending != "not run" }
        return ["\(count(ran, "command")) ran"] + commands.map { command in
            let how =
                switch command.ending {
                case "time": "Ended for time"
                case "memory": "Ended for memory"
                case "size": "Ended for size"
                case "processes": "Ended for too many processes"
                case "access": "Ended with the access"
                case "not run": "Not run"
                default: command.code.map { "Exit \($0)" } ?? "Ended by a signal"
                }
            return "\(how) · \(command.seconds.formatted(.number.precision(.fractionLength(1)))) s"
        }
    }

    /// The journal keeps a short code, never the gate's own sentence, which can quote the screen.
    static func refusal(_ refusal: Journal.Entry.Refusal) -> String {
        [refusal.app, kind(refusal.kind), "refused because \(Journal.plain(refusal.reason))"].compactMap(\.self).joined(separator: " · ")
    }

    private static func kind(_ kind: String) -> String? {
        switch kind {
        case "press": "a press"
        case "click": "a click"
        case "type": "typing"
        case "keys": "keys"
        case "scroll": "a scroll"
        case "open": "opening"
        default: nil
        }
    }

    static func unique(_ names: [String]) -> [String] {
        var seen: Set<String> = []
        return names.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    static func list(_ names: [String]) -> String {
        switch names.count {
        case 0: ""
        case 1: names[0]
        case 2: "\(names[0]) and \(names[1])"
        case 3: "\(names[0]), \(names[1]) and \(names[2])"
        default: "\(names[0]), \(names[1]) and \(names.count - 2) more"
        }
    }

    static func count(_ number: Int, _ one: String, _ many: String? = nil) -> String {
        "\(number) \(number == 1 ? one : many ?? one + "s")"
    }
}

/// What the list of Activity can be narrowed to.
enum ActivityFilter: String, CaseIterable, Identifiable {
    case all = "All", neededYou = "Needed You", refused = "Refused", failed = "Failed"

    var id: String { rawValue }

    func has(_ entry: Journal.Entry) -> Bool {
        switch self {
        case .all: true
        case .neededYou: !entry.approvals.isEmpty
        case .refused: !entry.refusals.isEmpty
        case .failed: [.claudeMissing, .noStart, .noAnswer, .failed].contains(entry.ending)
        }
    }
}

struct ActivityDay: Identifiable {
    let day: Date
    var entries: [Journal.Entry]
    var id: Date { day }

    /// Newest first.
    static func days(_ entries: [Journal.Entry], calendar: Calendar = .current) -> [ActivityDay] {
        Dictionary(grouping: entries) { calendar.startOfDay(for: $0.started) }
            .map { ActivityDay(day: $0.key, entries: $0.value.sorted { $0.started > $1.started }) }
            .sorted { $0.day > $1.day }
    }
}

/// One bar of the chart: the requests of one maker on one day.
struct ActivityBar: Identifiable, Equatable {
    let day: Date
    let maker: Journal.Entry.Maker
    let count: Int
    var id: String { "\(day.timeIntervalSinceReferenceDate) \(maker.rawValue)" }

    /// The last `length` days up to and with today. Days without a request have no bar.
    static func bars(_ entries: [Journal.Entry], now: Date, length: Int = 30, calendar: Calendar = .current) -> [ActivityBar] {
        let today = calendar.startOfDay(for: now)
        guard let first = calendar.date(byAdding: .day, value: 1 - length, to: today) else { return [] }
        var counts: [Date: [Journal.Entry.Maker: Int]] = [:]
        for entry in entries where entry.started >= first && entry.started <= now {
            counts[calendar.startOfDay(for: entry.started), default: [:]][entry.by, default: 0] += 1
        }
        return counts.sorted { $0.key < $1.key }.flatMap { day, makers in
            [Journal.Entry.Maker.claude, .rule].compactMap { maker in makers[maker].map { ActivityBar(day: day, maker: maker, count: $0) } }
        }
    }
}

/// "Today" on the Now page.
struct DaySummary: Equatable {
    var requests = 0, withoutClaude = 0, steps = 0, yes = 0, no = 0, refused = 0

    init() {}

    init(_ entries: [Journal.Entry], on now: Date, calendar: Calendar = .current) {
        // Worked out once: there can be many entries, and the Now page counts them every second.
        guard let today = calendar.dateInterval(of: .day, for: now) else { return }
        for entry in entries where entry.started >= today.start && entry.started < today.end {
            requests += 1
            if entry.by == .rule { withoutClaude += 1 }
            steps += entry.steps.values.reduce(0, +)
            yes += entry.approvals.count { $0.answer == .allowed }
            no += entry.approvals.count { $0.answer == .declined }
            refused += entry.refusals.count
        }
    }
}
