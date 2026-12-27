import Foundation

/// What a message may look like, whoever sends it. The rules are in docs/model-protocol.md, and ml/model-kit/golden/messages.json tests them.
/// It follows messages.py.
enum Messages {
    static let version = 1
    /// The longest line, without its line break.
    static let lineBytes = 1_000_000
    static let none = "none"
    static let kinds = ["scores", "pick", "propose", "text", "done"]
    static let reasons: Set = ["finished", "cancelled", "stopped", "time_limit", "declined", "bad_output", "gave_up"]
    static let results: Set = ["done", "failed", "refused", "replaced", "late", "skipped"]
    private static let steps: [String: Set<String>] = [
        "press": [], "click": [], "type": ["into", "replace"], "keys": [], "scroll": [], "wait": [], "open": ["show"], "path": [],
    ]

    enum Sender { case model, skymac }

    /// A message that breaks the rules, with the code that goes into the error.
    struct Bad: Error {
        let code: String
        let why: String
        init(_ why: String, _ code: String = "bad_message") { (self.why, self.code) = (why, code) }
    }

    static func read(_ line: Data) throws(Bad) -> JSON {
        guard line.count <= lineBytes else { throw Bad("the line is too long", "too_large") }
        guard let message = try? JSON.read(line) else { throw Bad("not JSON in UTF-8") }
        try need(message.object != nil, "not an object")
        return message
    }

    static func write(_ message: JSON) throws(Bad) -> Data {
        var line = message.data
        guard line.count <= lineBytes else { throw Bad("the line is too long", "too_large") }
        line.append(10)
        return line
    }

    /// Throws if this message may not come from that side. Fields that are not known are ignored.
    static func check(_ m: JSON, from sender: Sender) throws(Bad) {
        guard let type = m["type"]?.string else { throw Bad("no type") }
        switch (sender, type) {
        case (.model, "hello"): try hello(m)
        case (.model, "output"): try output(m)
        case (.model, "error"), (.skymac, "error"): try error(m)
        case (.skymac, "welcome"):
            try need(isCount(m["version"]), "no version")
            try need(isSet(m["jobs"], ModelJob.self), "jobs that do not exist")
        case (.skymac, "open"): try open(m)
        case (.skymac, "observe"): try observe(m)
        case (.skymac, "close"):
            try session(m)
            try need(m["reason"]?.string.map(reasons.contains) == true, "no such reason")
        default: throw Bad("that side sends no such type", "unknown_type")
        }
    }

    // MARK: What each type needs

    private static func hello(_ m: JSON) throws(Bad) {
        let versions = m["versions"]?.array
        try need(versions.map { !$0.isEmpty && $0.allSatisfy { isCount($0) } } == true, "versions is a list of numbers")
        try need(isText(m["key"], 200), "no key")
        guard let card = m["card"], card.object != nil else { throw Bad("no card") }
        try need(card["id"]?.string.map(ModelCard.isID) == true, "an id is 1 to 40 of a-z, 0-9 and -")
        try need(isSet(card["jobs"], ModelJob.self) && card["jobs"]?.array?.isEmpty == false, "jobs that do not exist")
        try need(isSet(card["senses"], ModelSense.self), "senses that do not exist")
        try need(card["place"]?.string.flatMap(ModelPlace.init) != nil, "a place that does not exist")
    }

    private static func open(_ m: JSON) throws(Bad) {
        try session(m)
        try need(m["job"]?.string.flatMap(ModelJob.init) != nil, "a job that does not exist")
        try need(isText(m["goal"]), "no goal")
        try need(m["time_limit"]?.number.map { $0 > 0 } == true, "no time limit")
    }

    private static func observe(_ m: JSON) throws(Bad) {
        try session(m)
        try need(isCount(m["n"]), "n counts from 1")
        try need(m["at"]?.number.map { $0 >= 0 } == true, "at is in seconds")
        for name in ["app", "window"] { try need(m[name] == nil || isText(m[name]), "\(name) is text") }
        if let view = m["view"] {
            try need(["width", "height"].allSatisfy { view[$0]?.number.map { $0 > 0 } == true }, "view has a width and a height")
        }
        try need(m["elements"] == nil || m["elements"]?.array != nil, "elements is a list")
        var ids: Set<String> = []
        for e in m["elements"]?.array ?? [] {
            guard e.object != nil, isText(e["id"]), isText(e["name"]), isText(e["role"]), let id = e["id"]?.string, let role = e["role"]?.string else {
                throw Bad("an element has an id, a role and a name")
            }
            try need(!ids.contains(id) && id != none, "two elements with one id")
            ids.insert(id)
            try need(e["frame"]?.array.map { $0.count == 4 && $0.allSatisfy { isShare($0) } } == true, "a frame is x, y, width and height from 0 to 1")
            try need(e["value"] == nil || isText(e["value"]), "a value is text")
            try need(e["value"] == nil || !isPassword(role), "the value of a password field is never sent")
            try need(e["enabled"] == nil || e["enabled"]?.bool != nil, "enabled is true or false")
            try need(e["layer"] == nil || isText(e["layer"]), "a layer is text")
        }
        if let options = m["options"] {
            let texts = options.array?.compactMap(\.string)
            try need(texts != nil && texts?.count == options.array?.count && Set(texts ?? []).count == texts?.count, "options is a list of different texts")
            try need(texts?.contains(none) == true, "the options always include none")
        }
        if let pointer = m["pointer"] { try point(pointer) }
        if let p = m["picture"] {
            let format = p["format"]?.string
            try need(format == "jpeg" || format == "bgra", "a picture is jpeg or bgra")
            guard ["width", "height", "bytes"].allSatisfy({ isCount(p[$0]) }), let width = p["width"]?.int, let height = p["height"]?.int,
                let bytes = p["bytes"]?.int, bytes <= 20_000_000
            else { throw Bad("a picture has a width, a height and its bytes") }
            let (pixels, over) = width.multipliedReportingOverflow(by: height)
            try need(format == "jpeg" || !over && pixels <= 5_000_000 && bytes == pixels * 4, "bgra has four bytes for each pixel")
        }
        try need(m["results"] == nil || m["results"]?.array != nil, "results is a list")
        for r in m["results"]?.array ?? [] {
            try need(isCount(r["output"]) && r["result"]?.string.map(results.contains) == true, "a result names an output")
            try need(r["why"] == nil || isText(r["why"]), "why is text")
        }
    }

    private static func output(_ m: JSON) throws(Bad) {
        try session(m)
        try need(isCount(m["n"]) && isCount(m["seen"]), "n and seen count from 1")
        let given = kinds.filter { m[$0] != nil }
        try need(given.count == 1, "an output has exactly one of \(kinds.joined(separator: ", "))")
        let value = m[given[0]]!
        switch given[0] {
        case "scores": try need(value.object.map { !$0.isEmpty && $0.values.allSatisfy { isShare($0) } } == true, "scores are probabilities from 0 to 1")
        case "propose": try step(value)
        default: try need(isText(value), "\(given[0]) is text")
        }
    }

    private static func step(_ step: JSON) throws(Bad) {
        guard let fields = step.object else { throw Bad("a step is an object") }
        let given = steps.keys.filter { fields[$0] != nil }
        try need(given.count == 1, "a step has exactly one of \(steps.keys.sorted().joined(separator: ", "))")
        let name = given[0]
        let value = fields[name]!
        // Elsewhere an unknown field is ignored. Here that could turn the step into another one than the model meant.
        try need(Set(fields.keys).isSubset(of: steps[name]!.union([name])), "a step with a field that skymac does not know")
        switch name {
        case "press": try need(isText(value), "press names an element")
        case "click": try point(value)
        case "type":
            try need(isText(value) && (fields["into"] == nil || isText(fields["into"])) && (fields["replace"] == nil || fields["replace"]?.bool != nil), "type is text, into an element")
        case "open": try need(isText(value) && (fields["show"] == nil || fields["show"]?.bool != nil), "open names an app or an address")
        case "keys":
            try need(value.array.map { (1...5).contains($0.count) && $0.allSatisfy { isText($0) } } == true, "keys is a list of keys")
        case "wait": try need(value.number.map { $0 >= 0 && $0 <= 10 } == true, "wait is 0 to 10 seconds")
        case "scroll":
            guard let scroll = value.object, Set(scroll.keys).isSubset(of: ["down", "right", "over"]) else { throw Bad("scroll has down, right and over") }
            try need(["down", "right"].allSatisfy { key in scroll[key].map { $0.int.map { (-1000...1000).contains($0) } == true } ?? true }, "scroll is in lines, 1000 at most")
            try need(scroll["over"] == nil || isText(scroll["over"]), "over names an element")
        default:
            guard let points = value.array, (2...64).contains(points.count) else { throw Bad("a path has 2 to 64 points") }
            try need(points.allSatisfy { p in p.array.map { $0.count == 3 && isShare($0[0]) && isShare($0[1]) && $0[2].number != nil } == true }, "a point of a path is x, y and seconds")
            let times = points.compactMap { $0.array?[2].number }
            try need(times == times.sorted() && times[0] >= 0 && times[times.count - 1] <= 2, "a path runs forward and takes at most 2 s")
        }
    }

    private static func error(_ m: JSON) throws(Bad) {
        if m["session"] != nil { try session(m) }
        try need(isText(m["code"], 40) && isText(m["message"], 500), "an error has a code and a message")
    }

    private static func session(_ m: JSON) throws(Bad) {
        try need(isText(m["session"], 40) && m["session"]?.string?.isEmpty == false, "no session")
    }

    private static func point(_ p: JSON) throws(Bad) {
        try need(p.object.map { Set($0.keys) == ["x", "y"] && $0.values.allSatisfy { isShare($0) } } == true, "a point is x and y from 0 to 1")
    }

    // MARK: Small questions

    static func need(_ fine: Bool, _ why: String) throws(Bad) {
        if !fine { throw Bad(why) }
    }

    /// Whatever macOS calls it.
    static func isPassword(_ role: String) -> Bool {
        role.localizedCaseInsensitiveContains("password") || role.localizedCaseInsensitiveContains("secure")
    }

    private static func isText(_ v: JSON?, _ most: Int = lineBytes) -> Bool { v?.string.map { $0.unicodeScalars.count <= most } == true }
    private static func isCount(_ v: JSON?) -> Bool { v?.int.map { $0 > 0 } == true }
    private static func isShare(_ v: JSON) -> Bool { v.number.map { $0 >= 0 && $0 <= 1 } == true }
    private static func isSet<T: RawRepresentable & Hashable>(_ v: JSON?, _: T.Type) -> Bool where T.RawValue == String {
        guard let items = v?.array else { return false }
        let known = items.compactMap { $0.string.flatMap(T.init) }
        return known.count == items.count && Set(known).count == known.count
    }
}
