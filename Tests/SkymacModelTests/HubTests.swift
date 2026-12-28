import Darwin
import Foundation
import Testing

@testable import SkymacModel

/// A temporary folder whose path is short enough for a socket.
func folder() -> URL { FileManager.default.temporaryDirectory.appending(path: "sk-\(UUID().uuidString.prefix(8))") }

/// Looks again until it is so, or 10 seconds have passed.
func until(at: SourceLocation = #_sourceLocation, _ what: () -> Bool) async throws {
    for _ in 0..<1000 {
        if what() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("still not so after 10 s", sourceLocation: at)
}

func screen(_ options: [String]? = ["e1", "e2"], name: String = "Archive") -> ModelScreen {
    ModelScreen(
        app: "Post", window: "Inbox", view: CGSize(width: 1000, height: 800),
        elements: [
            ModelElement(id: "e1", role: "button", name: "Reply", frame: CGRect(x: 0.04, y: 0.05, width: 0.11, height: 0.035)),
            ModelElement(id: "e2", role: "button", name: name, frame: CGRect(x: 0.17, y: 0.05, width: 0.11, height: 0.035)),
            ModelElement(id: "e3", role: "password field", name: "Password", value: "invented", frame: CGRect(x: 0.9, y: -0.1, width: 0.3, height: 0.2)),
        ], options: options)
}

/// A model that the test speaks for.
private final class Client {
    let descriptor: Int32
    private var pending = Data()

    init(_ path: URL) throws {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.path.utf8) }
        descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(descriptor, $0, size) } }
        try #require(result == 0)
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var limit = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
    }

    deinit { close(descriptor) }

    func send(_ message: JSON) {
        let data = message.data + [10]
        _ = data.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
    }

    /// The next message, or nothing once skymac has hung up.
    /// It waits on a thread of its own: Swift has only as many as the Mac has cores, and the hub needs one to answer.
    func next() async -> JSON? {
        nonisolated(unsafe) let client = self
        return await withCheckedContinuation { done in Thread.detachNewThread { done.resume(returning: client.nextLine()) } }
    }

    private func nextLine() -> JSON? {
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            if let end = pending.firstIndex(of: 10) {
                let line = Data(pending[..<end])
                pending = Data(pending[(end + 1)...])
                return try? JSON.read(line)
            }
            let count = read(descriptor, &buffer, buffer.count)
            guard count > 0 else { return nil }
            pending.append(contentsOf: buffer[..<count])
        }
    }
}

private func hello(_ file: URL, jobs: [JSON] = ["choose", "plan"], senses: [JSON] = ["elements"], key: String? = nil) throws -> JSON {
    let given = try JSON.read(Data(contentsOf: file))
    return [
        "type": "hello", "versions": [1], "key": key.map(JSON.string) ?? given["key"]!,
        "card": ["id": given["id"]!, "jobs": .array(jobs), "senses": .array(senses), "place": "thisMac"],
    ]
}

/// A hub with the model `mine`, agreed to and connected.
private func connected(_ timing: Timing = Timing(refusal: 0.05), jobs: [JSON] = ["choose", "plan"]) async throws -> (ModelHub, Client, URL) {
    let folder = folder()
    let hub = ModelHub(folder: folder, timing: timing)
    let file = try hub.add("mine")
    let socket = folder.appending(path: "models.sock")
    let first = try Client(socket)
    first.send(try hello(file, jobs: jobs))
    #expect(await first.next()?["code"] == "card")
    #expect(await first.next() == nil)
    try hub.agree("mine", to: try #require(hub.models()[0].card))
    let client = try Client(socket)
    client.send(try hello(file, jobs: jobs))
    #expect(await client.next()?["type"] == "welcome")
    return (hub, client, folder)
}

private func mode(_ url: URL) throws -> Int { try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as! Int }

@Test func addingAndRemoving() throws {
    let folder = folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let hub = ModelHub(folder: folder)
    defer { hub.stop() }
    let socket = folder.appending(path: "models.sock")
    #expect(!FileManager.default.fileExists(atPath: socket.path))
    for bad in ["", "Mine", "../mine", String(repeating: "a", count: 41)] { #expect(throws: ModelError.badID) { try hub.add(bad) } }

    let file = try hub.add("mine")
    #expect(throws: ModelError.exists) { try hub.add("mine") }
    let given = try #require(try JSON.read(Data(contentsOf: file)).object)
    #expect(Set(given.keys) == ["id", "key", "socket"] && given["socket"] == .string(socket.path))
    #expect(given["key"]!.string!.count == 64)
    #expect(try mode(file) == 0o600)
    #expect(try mode(file.deletingLastPathComponent()) == 0o700)
    #expect(try mode(socket) == 0o600)
    let chosen = file.deletingLastPathComponent().appending(path: "chosen_models.json")
    #expect(try mode(chosen) == 0o600)
    #expect(try !String(contentsOf: chosen, encoding: .utf8).contains(given["key"]!.string!))
    #expect(hub.models().map(\.state) == [.neverConnected])

    try hub.remove("mine")
    #expect(hub.models().isEmpty)
    #expect(!FileManager.default.fileExists(atPath: file.path) && !FileManager.default.fileExists(atPath: socket.path))
}

@Test func aCardHasToBeAgreedTo() async throws {
    let (hub, client, folder) = try await connected(jobs: ["choose", "plan", "control"])
    defer { hub.stop(); try? FileManager.default.removeItem(at: folder) }
    let info = hub.models()[0]
    #expect(info.state == .connected && info.settings == [.choose: .compare, .plan: .compare])
    #expect(hub.model(using: .choose) == nil && hub.models(comparing: .choose) == ["mine"])
    #expect(throws: ModelError.notOffered) { try hub.set(.use, for: .plan, of: "mine") }
    #expect(throws: ModelError.notOffered) { try hub.set(.use, for: .control, of: "mine") }
    try hub.set(.use, for: .choose, of: "mine")
    #expect(hub.model(using: .choose) == "mine")

    // Kept over a restart.
    hub.stop()
    let again = ModelHub(folder: folder, timing: Timing(refusal: 0.05))
    defer { again.stop() }
    #expect(again.models()[0].settings == [.choose: .use, .plan: .compare] && again.models()[0].state == .notConnected)

    // A card with more in it is refused until it was agreed to, and an earlier yes does not count for it.
    let bigger = try Client(folder.appending(path: "models.sock"))
    bigger.send(try hello(info.file, jobs: ["choose"], senses: ["elements", "image"]))
    #expect(await bigger.next()?["code"] == "card")
    let asked = try #require(again.models()[0].card)
    #expect(again.models()[0].state == .wantsIn && asked.senses == [.elements, .image])
    #expect(throws: ModelError.cardChanged) { try again.agree("mine", to: info.card!) }
    try again.agree("mine", to: asked)
    #expect(again.models()[0].settings == [.choose: .compare])
    _ = client
}

@Test func aStoredFileCannotGiveMore() throws {
    let folder = folder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = Store(folder: folder)
    let card = ModelCard(id: "a", jobs: [.choose, .plan], senses: [.elements])
    var blind = card
    (blind.id, blind.senses) = ("c", [.image])
    var other = card
    other.id = "b"
    try store.save([
        "a": Store.Entry(card: card, settings: ["choose": .use, "plan": .use, "control": .use]),
        "b": Store.Entry(card: other, settings: ["choose": .use]),
        "c": Store.Entry(card: blind, settings: ["choose": .use]),
        "d": Store.Entry(card: card, settings: ["choose": .use]),
    ])
    let entries = store.load().entries
    #expect(entries["a"]?.settings == ["choose": .compare, "plan": .compare])
    #expect(entries["b"]?.settings == ["choose": .compare, "plan": .off])
    #expect(entries["c"]?.settings == [:])
    #expect(entries["d"]?.card == nil && entries["d"]?.settings == [:])
}

@Test func aWrongKeyAndTooManyWithoutAWelcome() async throws {
    let folder = folder()
    let hub = ModelHub(folder: folder, timing: Timing(hello: 1, refusal: 0.5))
    defer { hub.stop(); try? FileManager.default.removeItem(at: folder) }
    let file = try hub.add("mine")
    let socket = folder.appending(path: "models.sock")

    let wrong = try Client(socket)
    let began = ContinuousClock.now
    wrong.send(try hello(file, key: String(repeating: "0", count: 64)))
    let answer = try #require(await wrong.next())
    #expect(answer["code"] == "key" && ContinuousClock.now - began >= .seconds(0.5))
    #expect(await wrong.next() == nil)
    #expect(hub.models()[0].state == .neverConnected)

    // Four that say nothing, and the fifth is closed at once. The four are closed when the time for a hello is up.
    let silent = try (0..<4).map { _ in try Client(socket) }
    let fifth = try Client(socket)
    let start = ContinuousClock.now
    #expect(await fifth.next() == nil && ContinuousClock.now - start < .seconds(0.5))
    for client in silent { #expect(await client.next() == nil) }
    #expect(ContinuousClock.now - start >= .seconds(0.5))
}

@Test func choosing() async throws {
    let (hub, client, folder) = try await connected()
    defer { hub.stop(); try? FileManager.default.removeItem(at: folder) }

    async let answer = hub.choose("mine", goal: "archive this message", screen: screen())
    let opened = try #require(await client.next())
    #expect(opened["job"] == "choose" && opened["goal"] == "archive this message" && opened["time_limit"]?.number == 5)
    let seen = try #require(await client.next())
    #expect(seen["options"] == ["e1", "e2", "none"])
    let password = seen["elements"]!.array![2]
    #expect(password["value"] == nil && password["frame"]!.array!.allSatisfy { (0...1).contains($0.number!) })
    client.send(["type": "output", "session": opened["session"]!, "n": 1, "seen": 1, "scores": ["e2": .double(0.9), "e1": .double(0.1)]])
    #expect(await answer == .pick("e2"))
    #expect(await client.next()?["reason"] == "finished")

    // A second program with the same key cannot take its place.
    let second = try Client(folder.appending(path: "models.sock"))
    second.send(try hello(hub.models()[0].file))
    #expect(await second.next()?["code"] == "busy")

    async let none = hub.choose("mine", goal: "x", screen: screen())
    var next = try #require(await client.next())
    _ = await client.next()
    client.send(["type": "output", "session": next["session"]!, "n": 1, "seen": 1, "pick": "none"])
    #expect(await none == ModelAnswer.none)
    _ = await client.next()

    async let wrong = hub.choose("mine", goal: "x", screen: screen())
    next = try #require(await client.next())
    _ = await client.next()
    client.send(["type": "output", "session": next["session"]!, "n": 1, "seen": 1, "pick": "e3"])
    #expect(await wrong == .noAnswer)
    #expect(await client.next()?["code"] == "bad_message")
    #expect(await client.next()?["reason"] == "bad_output")

    async let slow = hub.choose("mine", goal: "x", screen: screen(), timeLimit: 0.3)
    _ = (await client.next(), await client.next())
    #expect(await slow == .noAnswer)
    #expect(await client.next()?["reason"] == "time_limit")

    let task = Task { await hub.choose("mine", goal: "x", screen: screen()) }
    _ = (await client.next(), await client.next())
    task.cancel()
    #expect(await task.value == .noAnswer)
    #expect(await client.next()?["reason"] == "cancelled")

    async let stopped = hub.choose("mine", goal: "x", screen: screen())
    _ = (await client.next(), await client.next())
    hub.closeSessions(.stopped)
    #expect(await stopped == .noAnswer)
    #expect(await client.next()?["reason"] == "stopped")

    async let gone = hub.choose("mine", goal: "x", screen: screen())
    _ = (await client.next(), await client.next())
    shutdown(client.descriptor, SHUT_RDWR)
    #expect(await gone == .noAnswer)
    try await until { hub.models()[0].state == .notConnected }
    #expect(await hub.choose("mine", goal: "x", screen: screen()) == .noAnswer)
}

@Test func aPlanSessionActsOnNothingAndStaysAlive() async throws {
    let (hub, client, folder) = try await connected()
    defer { hub.stop(); try? FileManager.default.removeItem(at: folder) }
    let plan = try #require(hub.plan("mine", goal: "archive this message"))
    let session = try #require(await client.next())["session"]!
    // As many looks as a long request has. The model answers each of them, and each step is skipped.
    for n in 1...40 {
        plan.show(screen(nil))
        let seen = try #require(await client.next())
        #expect(seen["n"] == .int(n) && seen["options"] == nil)
        #expect(seen["results"]?.array == (n == 1 ? nil : [["output": .int(n - 1), "result": "skipped"]]))
        client.send(["type": "output", "session": session, "n": .int(n), "seen": .int(n), "propose": ["press": "e2"]])
        var proposal: ModelProposal?
        try await until {
            proposal = proposal ?? plan.takeProposal()
            return proposal != nil
        }
        #expect(proposal?.step == .press("e2"))
        #expect(plan.takeProposal() == nil)
    }
    #expect(plan.isOpen)
    plan.close()
    #expect(await client.next()?["reason"] == "finished")
    try await until { !plan.isOpen }

    try hub.set(.off, for: .plan, of: "mine")
    #expect(hub.plan("mine", goal: "x") == nil)
}

@Test func aModelThatDoesNotReadMissesScreensAndIsHungUpOn() async throws {
    let (hub, client, folder) = try await connected(Timing(refusal: 0.05, write: 1))
    defer { hub.stop(); try? FileManager.default.removeItem(at: folder) }
    let plan = try #require(hub.plan("mine", goal: "x"))
    let session = try #require(await client.next())["session"]!
    plan.show(screen(nil))
    _ = await client.next()
    client.send(["type": "output", "session": session, "n": 1, "seen": 1, "propose": ["press": "e2"]])
    try await until { plan.takeProposal() != nil }

    // Far more than the socket holds. None of this waits.
    let began = ContinuousClock.now
    for _ in 0..<50 { plan.show(screen(nil, name: String(repeating: "a", count: 200_000))) }
    #expect(ContinuousClock.now - began < .seconds(0.5))
    try await Task.sleep(for: .milliseconds(200))
    var numbers: [Int] = []
    var results = 0
    plan.show(screen(nil, name: "last"))
    while let seen = await client.next() {
        numbers.append(seen["n"]!.int!)
        results += seen["results"]?.array?.count ?? 0
        if seen["elements"]!.array![1]["name"] == "last" { break }
    }
    #expect(numbers.count < 20 && numbers == Array(2..<2 + numbers.count))
    #expect(results == 1)

    plan.show(screen(nil, name: String(repeating: "a", count: 900_000)))
    try await until { hub.models()[0].state == .notConnected }
    #expect(!plan.isOpen)
}