import Foundation
import SkymacMemory
import Testing

@testable import SkymacApp
@testable import SkymacControl

/// Requests with a brain that a test plays. Its only step is to wait, so nothing here acts.
@MainActor
@Suite final class AgentTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "skymac-\(UUID().uuidString.prefix(8))")
    private let brain = FakeBrain()
    /// The approval card: it stays open until the test answers.
    private var cards: [CheckedContinuation<Hands.Answer, Never>] = []
    /// How often the open card was told to close.
    private var dismissals = 0
    private var agent: Agent!

    init() throws {
        agent = try Agent(
            name: "test", folder: folder,
            ask: { [weak self] _ in await withCheckedContinuation { self?.cards.append($0) } },
            dismiss: { [weak self] in self?.dismissals += 1 }, brain: { [brain] _, _ in brain })
        // No test listens to real keys.
        agent.hands.startTap = { true }
    }

    isolated deinit {
        agent?.close()
        try? FileManager.default.removeItem(at: folder)
    }

    /// Asks, and returns the id that the brain got.
    private func ask(_ request: String) async throws -> String {
        let count = brain.ids.count
        agent.ask(request, speaking: false)
        try await until { self.brain.ids.count > count }
        return try #require(brain.ids.last)
    }

    private func until(_ isTrue: @MainActor () -> Bool) async throws {
        for _ in 0..<500 where !isTrue() { try await Task.sleep(for: .milliseconds(10)) }
        try #require(isTrue())
    }

    /// As from the socket: in a task of its own, which nobody cancels.
    private func call(_ tool: String, _ arguments: [String: Any], _ id: String?) -> Task<String, Never> {
        Task { await agent.tools.call(tool, arguments, for: id).text }
    }

    /// As Claude calls: through the helper, the socket and the server.
    private func callFromOutside(_ arguments: [String]) async throws -> String {
        let bundle = try #require(CommandLine.arguments.first { $0.contains(".xctest/") })
        let (process, input, output) = (Process(), Pipe(), Pipe())
        process.executableURL = URL(filePath: String(bundle.prefix(upTo: bundle.range(of: ".xctest/")!.lowerBound)))
            .deletingLastPathComponent().appending(path: "skymac-mcp")
        process.arguments = [folder.appending(path: "test.sock").path] + arguments
        (process.standardInput, process.standardOutput) = (input, output)
        try process.run()
        let line = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"act","arguments":{"app":"no such app","steps":[{"wait":0}]}}}"#
        try input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
        try input.fileHandleForWriting.close()
        return await Task.detached { String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) }.value
    }

    private func waits(_ seconds: Double..., in app: String = "no such app") -> [String: Any] { ["app": app, "steps": seconds.map { ["wait": $0] }] }
    private let save: [String: Any] = ["save": ["name": "Sort mail", "description": "Sorts mail.", "steps": "1. Open Mail."]]
    private let over = "this request is over"

    private func escapeTwice() {
        agent.hands.hearEscape(at: 100)
        agent.hands.hearEscape(at: 100.4)
    }

    @Test func aReplacedRequestTakesNoFurtherStep() async throws {
        let first = try await ask("one")
        // The first step is over as soon as the batch starts, and the second lasts longer than this test.
        // Finder is only read, if it may be.
        let (batch, queued) = (call("act", waits(0, 10, in: "Finder"), first), call("act", waits(0), first))
        try await Task.sleep(for: .milliseconds(500))
        let second = try await ask("two")
        #expect(brain.stops > 0)
        let report = await batch.value
        #expect(report.contains("1. Done: waited"))
        #expect(report.contains(over))
        #expect(!report.contains("2. Done"))
        #expect(!report.contains("Now:"))
        // One that still stood in line, and ones that come late.
        #expect(await queued.value.contains(over))
        for (tool, arguments) in [("act", waits(0)), ("look", [:]), ("recall", ["words": "tent"]), ("learn", ["cancel": true]), ("skill", [:]), ("skill", save)] {
            #expect(await call(tool, arguments, first).value.contains(over), "\(tool)")
            #expect(await call(tool, arguments, nil).value.contains(over), "\(tool)")
        }
        #expect(cards.isEmpty)
        let current = await call("act", waits(0, in: "Finder"), second).value
        #expect(current.contains("1. Done: waited"))
        #expect(current.contains("Now:"))
        #expect(agent.current == "two")
    }

    /// Finder is only read. Without the permission, that nothing was seen is just as true.
    @Test func aResultThatIsNotSeenStopsTheBatch() async throws {
        var events: [Island.Event] = []
        agent.onIsland = { events.append($0) }
        let id = try await ask("one")
        let steps: [[String: Any]] = [["wait": 0.0, "expect": "Xyzzy moved"], ["wait": 0.0]]
        let reply = await agent.tools.call("act", ["app": "Finder", "steps": steps], for: id)
        #expect(reply.isError)
        #expect(reply.text.contains("1. Done: waited. The step was made, but its result was not seen: "))
        #expect(!reply.text.contains("2. Done") && reply.text.contains("The other steps were not tried."))
        #expect(reply.text.contains("Now: "))
        // Something wrong in it is found before the step.
        let wrong = await agent.tools.call("act", ["app": "Finder", "steps": [["wait": 0.0, "gone": ""]]], for: id)
        #expect(wrong.isError && !wrong.text.contains("Done"))
        // A replaced request does not wait for it, and shows nothing.
        let batch = call("act", ["app": "Finder", "steps": steps], id)
        try await Task.sleep(for: .milliseconds(300))
        _ = try await ask("two")
        let report = await batch.value
        #expect(report.contains(over) && !report.contains("Now:"))
        // What it looks for is nobody else's business.
        #expect(!"\(events)".contains("Xyzzy"))
        let log = try? String(contentsOf: folder.appending(path: "actions.log"), encoding: .utf8)
        #expect(log?.contains("Xyzzy") != true)
    }

    /// The app in front has nothing to do with an app that could not be opened, so it is neither read nor asked for anything.
    @Test func aFailedOpenLeavesTheAppInFrontAlone() async throws {
        let id = try await ask("one")
        for step in [["open": "Xyzzy No Such App"], ["open": 3]] as [[String: Any]] {
            let reply = await agent.tools.call("act", ["steps": [step]], for: id)
            #expect(reply.isError && !reply.text.contains("Now:"), "\(reply.text)")
        }
    }

    /// Without the permission it says that instead.
    @Test func saysWhatWasSoBeforeTheStep() async throws {
        let id = try await ask("one")
        let reply = await agent.tools.call("act", ["app": "Finder", "steps": [["wait": 0.0, "gone": "Xyzzy moved"]]], for: id)
        #expect(reply.text.contains("was so before the step too") || reply.isError, "\(reply.text)")
    }

    @Test func aCallFromOutsideBringsItsRequest() async throws {
        let first = try await ask("one")
        #expect(try await callFromOutside([first]).contains("1. Done: waited"))
        #expect(try await callFromOutside([]).contains(over))
        let second = try await ask("two")
        #expect(try await callFromOutside([first]).contains(over))
        #expect(try await callFromOutside([second]).contains("1. Done: waited"))
    }

    /// The brain can end or fail while its question is still open.
    @Test func aCardClosesWithItsRequest() async throws {
        let saving = call("skill", save, try await ask("one"))
        try await until { !self.cards.isEmpty }
        var before = dismissals
        brain.finish("Done")
        try await until { self.agent.current == nil }
        #expect(dismissals == before + 1)
        cards.removeFirst().resume(returning: false)
        #expect(await saving.value.contains(over))

        // The way that a check from a script takes.
        let count = brain.ids.count
        let answer = Task { try await agent.answer("two") }
        try await until { self.brain.ids.count > count }
        before = dismissals
        brain.stop()
        await #expect(throws: (any Error).self) { try await answer.value }
        #expect(dismissals == before + 1)
    }

    @Test func aYesDoesNotOutliveItsRequest() async throws {
        let first = try await ask("one")
        let saving = call("skill", save, first)
        try await until { !self.cards.isEmpty }
        _ = try await ask("two")
        cards.removeFirst().resume(returning: true)
        #expect(await saving.value.contains(over))
        #expect(agent.memory.skills.all().isEmpty)
    }

    @Test func aYesInTimeCounts() async throws {
        let saving = call("skill", save, try await ask("one"))
        try await until { !self.cards.isEmpty }
        cards.removeFirst().resume(returning: true)
        #expect(await saving.value.contains("Kept"))
        #expect(agent.memory.skills.all().map(\.id) == ["sort-mail"])
    }

    @Test func aRequestReplacedAtOnceNeverStarts() async throws {
        agent.ask("one", speaking: false)
        _ = try await ask("two")
        #expect(brain.ids.count == 1)
        #expect(brain.requests.last?.hasSuffix("two") == true)
    }

    @Test func stopReachesTheRunningRequest() async throws {
        let first = try await ask("one")
        let batch = call("act", waits(0, 10), first)
        try await Task.sleep(for: .milliseconds(300))
        let stops = brain.stops
        agent.stop()
        #expect(brain.stops > stops)
        #expect(agent.current == nil)
        #expect(await batch.value.contains("stopped: the person pressed Stop"))
        #expect(await call("act", waits(0), first).value.contains("stopped"))
        // Only a new request lifts it.
        #expect(await call("act", waits(0), try await ask("two")).value.contains("1. Done: waited"))
    }

    @Test func escapeWorksDuringARequestAndNotAfterIt() async throws {
        escapeTwice()
        #expect(brain.stops == 0 && !agent.hands.isStopped)
        // Before the first step, and before the brain has even begun.
        agent.ask("one", speaking: false)
        escapeTwice()
        #expect(agent.hands.isStopped)
        #expect(agent.current == nil)

        _ = try await ask("two")
        #expect(!agent.hands.isStopped)
        brain.finish("Done")
        try await until { self.agent.current == nil }
        let stops = brain.stops
        escapeTwice()
        #expect(brain.stops == stops && !agent.hands.isStopped)
    }

    @Test func escapeWorksWhileACardIsOpen() async throws {
        let saving = call("skill", save, try await ask("one"))
        try await until { !self.cards.isEmpty }
        escapeTwice()
        #expect(agent.hands.isStopped)
        cards.removeFirst().resume(returning: true)
        #expect(await saving.value.contains("stopped"))
        #expect(agent.memory.skills.all().isEmpty)
    }

    @Test func aFinishedRequestLeavesNothingToUse() async throws {
        let first = try await ask("one")
        brain.finish("Done")
        try await until { self.agent.current == nil }
        #expect(await call("act", waits(0), first).value.contains(over))
    }

    /// What the island hears. The answer itself is not in it.
    @Test func theIslandHearsOfARequest() async throws {
        var events: [Island.Event] = []
        agent.onIsland = { events.append($0) }
        let first = try await ask("one")
        #expect(events == [.began(id: first, text: "one", place: "Test")])
        brain.use("mcp__skymac__look")
        brain.use("WebSearch")
        #expect(events.dropFirst() == [.tool(id: first, .web)])
        _ = await call("skill", [:], first).value
        #expect(events.dropFirst(2) == [.tool(id: first, .skill), .tool(id: first, nil)])
        brain.finish("The secret is 4.")
        try await until { self.agent.current == nil }
        #expect(events.dropFirst(4) == [.ended(id: first, .done(isSilent: false), speech: nil)])
        // A call that comes late is not reported.
        _ = await call("skill", [:], first).value
        #expect(events.count == 5)

        let second = try await ask("two")
        brain.finish("secret", isError: true)
        try await until { self.agent.current == nil }
        #expect(events.last == .ended(id: second, .failed(.other), speech: nil))
        let third = try await ask("three")
        brain.finish("Done")
        try await until { self.agent.current == nil }
        #expect(events.last == .ended(id: third, .done(isSilent: true), speech: nil))
        #expect(!"\(events)".contains("secret"))
    }

    @Test func theIslandHearsOfAStopButNotOfAReplacement() async throws {
        var events: [Island.Event] = []
        agent.onIsland = { events.append($0) }
        let (first, second) = (try await ask("one"), try await ask("two"))
        #expect(events == [.began(id: first, text: "one", place: "Test"), .began(id: second, text: "two", place: "Test")])
        escapeTwice()
        #expect(events.last == .ended(id: second, .stopped, speech: nil))
        #expect(events.count == 3)
    }

    /// The island is gone before the card opens, and comes back after the answer.
    @Test func theIslandMakesRoomForACard() async throws {
        var island = Island()
        var questions: [Bool] = []
        agent.onIsland = { [weak self] in
            if case .asking(let isAsking) = $0 {
                questions.append(isAsking)
                if isAsking { #expect(self?.cards.isEmpty == true) }
            }
            _ = island.take($0, at: .now)
        }
        let saving = call("skill", save, try await ask("one"))
        try await until { !self.cards.isEmpty }
        #expect(questions == [true] && island.shape == .none)
        cards.removeFirst().resume(returning: true)
        _ = await saving.value
        #expect(questions == [true, false] && island.shape == .pill)
    }

    /// A second one is refused at once while the first card stays.
    @Test func aSecondQuestionDoesNotBringTheIslandBackEarly() async throws {
        var island = Island()
        agent.onIsland = { _ = island.take($0, at: .now) }
        let first = call("skill", save, try await ask("one"))
        try await until { self.cards.count == 1 }
        // Past the line in which calls wait for each other.
        let second = Task { await agent.memory.call("skill", save) {}.text }
        try await until { self.cards.count == 2 }
        cards.removeLast().resume(returning: false)
        _ = await second.value
        #expect(island.mood == .needsYou && island.shape == .none)
        cards.removeLast().resume(returning: false)
        _ = await first.value
        #expect(island.shape == .pill)
    }

    /// The way that a check from a script takes.
    @Test func anAnswerCanBeWaitedFor() async throws {
        let answer = Task { try await agent.answer("one") }
        try await until { !self.brain.ids.isEmpty }
        #expect(await call("act", waits(0), brain.ids.last).value.contains("1. Done: waited"))
        brain.finish("Four.")
        #expect(try await answer.value == "Four.")
        #expect(agent.hands.request == nil)
    }
}

@MainActor
private final class FakeBrain: Brain {
    let place = "Test"
    private var onTool: (String) -> Void = { _ in }
    private(set) var ids: [String] = []
    private(set) var requests: [String] = []
    private(set) var stops = 0
    private var running: CheckedContinuation<Answer, any Error>?

    func run(
        _ request: String, id: String, continuing _: String?, skills _: [Skill], onTool: @escaping @MainActor (String) -> Void
    ) async throws -> Answer {
        ids.append(id)
        requests.append(request)
        self.onTool = onTool
        return try await withCheckedThrowingContinuation { running = $0 }
    }

    func use(_ tool: String) { onTool(tool) }

    func finish(_ text: String, isError: Bool = false) {
        running?.resume(returning: Answer(text: text, session: nil, isError: isError))
        running = nil
    }

    func stop() {
        stops += 1
        running?.resume(throwing: CancellationError())
        running = nil
    }
}
