import Foundation
import Testing

@testable import SkymacModel

/// The examples that the Python tests read too. Every entry is run, as test_golden.py runs it.
private let golden = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../ml/model-kit/golden").standardized

private func cases(_ name: String) throws -> [JSON] {
    try #require(try JSON.read(Data(contentsOf: golden.appending(path: name))).array)
}

/// The line of an entry or a step.
private func line(_ entry: JSON, _ field: String) throws -> Data {
    if let hex = entry["hex"]?.string {
        let digits = Array(hex)
        return Data(stride(from: 0, to: digits.count, by: 2).map { UInt8(String(digits[$0...$0 + 1]), radix: 16)! })
    }
    if let line = entry["line"]?.string { return Data(line.utf8) }
    var data = try #require(entry[field]).data
    if let size = entry["pad_to"]?.int {
        #expect(data.count <= size)
        data += Data(repeating: 32, count: size - data.count)
    }
    return data
}

@Test func everyMessage() throws {
    let all = try cases("messages.json")
    #expect(all.count > 50)
    for entry in all {
        let name = entry["name"]!.string!
        var code: String?
        do {
            let message = try Messages.read(try line(entry, "message"))
            try Messages.check(message, from: entry["from"]!.string! == "model" ? .model : .skymac)
        } catch let bad as Messages.Bad {
            code = bad.code
        }
        #expect(code == entry["error"]!.string, "\(name)")
    }
}

@Test func everyConversation() throws {
    let all = try cases("conversations.json")
    #expect(all.count > 40)
    for entry in all { try run(entry) }
}

private func run(_ entry: JSON) throws {
    let name = entry["name"]!.string!
    let jobs = Set(entry["jobs"]!.array!.map { ModelJob(rawValue: $0.string!)! })
    let card = ModelCard(id: "mine", jobs: jobs, senses: [.elements])
    var chosen = entry["agreed"]?.bool ?? true ? Desk.Choice(key: "k-1", card: card, jobs: jobs) : Desk.Choice(key: "k-1")
    var now = 0.0
    let connected = Desk.Connected()
    if entry["connected"]?.bool == true { connected.ids = ["mine"] }
    func desk() -> Desk { Desk(choice: { $0 == "mine" ? chosen : nil }, connected: connected, clock: { now }) }
    var current = desk()

    for (index, step) in entry["steps"]!.array!.enumerated() {
        let at: Comment = "\(name), step \(index + 1)"
        if let later = step["later"]?.number {
            now += later
        } else if let agreed = step["agree"]?.array {
            chosen = Desk.Choice(key: "k-1", card: card, jobs: Set(agreed.map { ModelJob(rawValue: $0.string!)! }))
        } else if let message = step["skymac"] {
            try Messages.check(message, from: .skymac)
            if step["never"]?.bool == true {
                // Its form is right, so it is the desk that refuses.
                #expect(throws: Messages.Bad.self, at) { try current.sent(message) }
                continue
            }
            if message["type"]?.string == "observe" {
                #expect(message["results"]?.array ?? [] == current.sessions[message["session"]!.string!]?.owed, at)
            }
            let ruling = try current.sent(message)
            #expect(ruling?.dropped ?? [] == step["dropped"]?.array?.compactMap(\.int) ?? [], at)
        } else if let n = step["turn"]?.int {
            compare(current.turn(step["session"]!.string!, n), step, at)
        } else if let n = step["became"]?.int {
            compare(current.became(step["session"]!.string!, n, step["result"]!.string!, why: step["why"]?.string), step, at)
        } else {
            var ruling: Desk.Ruling?
            for line in try lines(step) {
                ruling = current.take(line)
                compare(ruling!, step, at)
            }
            if let expected = step["jobs"]?.array { #expect(current.jobs.map(\.rawValue).sorted() == expected.compactMap(\.string), at) }
            if ruling?.hangUp == true { current = desk() }
        }
    }
}

/// The line of a step, or several whose `n` goes up.
private func lines(_ step: JSON) throws -> [Data] {
    var fields = try #require(step.object)
    if let times = step["text_times"]?.int, var model = step["model"]?.object {
        model["text"] = .string(String(repeating: model["text"]!.string!, count: times))
        fields["model"] = .object(model)
    }
    let step = JSON.object(fields)
    guard let times = step["times"]?.int else { return [try line(step, "model")] }
    var model = step["model"]!.object!
    let first = model["n"]!.int!
    return (0..<times).map {
        model["n"] = .int(first + $0)
        return JSON.object(model).data
    }
}

private func compare(_ ruling: Desk.Ruling, _ step: JSON, _ at: Comment) {
    let comment: Comment = "\(at.rawValue): \(ruling.why)"
    #expect(ruling.what == step["then"]?.string, comment)
    #expect(ruling.code == step["code"]?.string, comment)
    #expect(ruling.close == step["close"]?.string, comment)
    #expect(ruling.dropped == step["dropped"]?.array?.compactMap(\.int) ?? [], comment)
    #expect(ruling.hangUp == (step["hang_up"]?.bool ?? false), comment)
}

@Test func theExamplesInTheDocumentation() throws {
    let text = try String(contentsOf: golden.appending(path: "../../../docs/model-protocol.md").standardized, encoding: .utf8)
    let examples = text.components(separatedBy: "```json\n").dropFirst().flatMap { $0.components(separatedBy: "```")[0].split(separator: "\n") }
    #expect(examples.count >= 10)
    for example in examples {
        let message = try Messages.read(Data(example.utf8))
        try Messages.check(message, from: ["hello", "output", "error"].contains(message["type"]?.string) ? .model : .skymac)
    }
}

@Test func deeplyNested() {
    #expect(throws: Messages.Bad.self) { try Messages.read(Data(repeating: UInt8(ascii: "["), count: 500_000)) }
}

@Test func whatIsWrittenIsReadBack() throws {
    let value: JSON = ["text": "“a” \\ \" \n \t \u{1} 🏕", "list": [1, .double(0.5), .bool(true), .null]]
    #expect(try JSON.read(value.data) == value)
    let pair = "\"\\" + "ud83c\\" + "udfd5\""
    #expect(try JSON.read(Data(pair.utf8)) == "🏕")
}
