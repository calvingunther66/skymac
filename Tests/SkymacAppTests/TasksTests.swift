import Foundation
import SkymacCore
import SkymacMCP
import Testing

@testable import SkymacApp
@testable import SkymacControl

private let noon = Date(timeIntervalSince1970: 1_800_000_000)

extension Island {
    /// Made up: a request, more than usual open, and that many tasks beside. `isAway`: the request works out of sight too.
    static func withTasks(_ count: Int, isAway: Bool) -> Island {
        var island = Island()
        _ = island.take(.began(id: "one", text: String(repeating: "Add up the receipts and write them down. ", count: 4), place: "Claude"), at: noon)
        _ = island.take(.step(id: "one", StepNote(kind: .press, name: "New Document", app: "TextEdit"), isOver: false), at: noon)
        if isAway { _ = island.take(.away("TextEdit"), at: noon) }
        _ = island.take(.access(Access(apps: ["Shortcuts", "Mail"], until: noon.addingTimeInterval(24 * 60))), at: noon)
        for number in 0..<count {
            _ = island.take(.beside(id: "task\(number)", number: number + 2, app: number % 2 == 0 ? "Calculator" : "TextEdit"), at: noon)
        }
        if count > 0 { _ = island.take(.step(id: "task0", StepNote(kind: .press, name: "Equals", app: "Calculator"), isOver: false), at: noon) }
        return island
    }
}

/// Tasks beside the request, with brains that the test plays. No display is made, no app is started and Claude Code is not run.
@MainActor
@Suite(.serialized) final class TasksTests {
    private let desk = Desk()
    private var brains: [PlayedBrain] = []
    private var agent: Agent { desk.agent }

    init() throws {
        // The first one is the foreground's, and each task gets one of its own.
        try desk.open(brain: { [weak self] in
            let brain = PlayedBrain()
            self?.brains.append(brain)
            return brain
        })
        desk.defaults.set(true, forKey: HiddenDisplay.key)
        desk.defaults.set(3, forKey: Hands.tasksKey)
        agent.hands.memory = { (1, 90) }
    }

    /// The person's request, and its id.
    private func person(_ words: String = "do these at the same time") async throws -> String {
        agent.ask(words, speaking: false, typed: true)
        try await until { !self.brains[0].ids.isEmpty && self.agent.hands.request == self.brains[0].ids.last }
        return try #require(agent.hands.request)
    }

    private func start(_ text: String, _ app: String? = nil, _ request: String) async throws -> ToolReply {
        let count = brains.count
        let reply = await agent.tools.call("task", app.map { ["text": text, "app": $0] } ?? ["text": text], for: request)
        if !reply.isError { try await until { self.brains.count == count + 1 && !self.brains[count].ids.isEmpty } }
        return reply
    }

    @Test func theToolsAreOnlyThereForTheForegroundRequestWhileItMay() async throws {
        let id = try await person()
        #expect(agent.tools.extra(for: id).compactMap { $0["name"] as? String } == ["task", "tasks"])
        desk.defaults.set(false, forKey: HiddenDisplay.key)
        #expect(agent.tools.extra(for: id).isEmpty)
        #expect(try await start("add", "Calculator", id).text.contains("switched off"))
        desk.defaults.set(true, forKey: HiddenDisplay.key)
        _ = try await start("add", "Calculator", id)
        let task = try #require(brains[1].ids.last)
        #expect(agent.tools.extra(for: task).isEmpty && brains[1].isTaskRun)
        for tool in ["task", "tasks", "recall", "learn", "skill", "say", "listen"] {
            #expect(await agent.tools.call(tool, ["text": "more"], for: task).isError, "\(tool)")
        }
        #expect(agent.tools.hidden(for: task).isSuperset(of: ["recall", "say"]) && brains.count == 2)
    }

    @Test func eachTaskHasItsOwnBrainAndOnlyItsStarterReadsIt() async throws {
        let id = try await person()
        _ = try await start("WORDS-OF-ONE", "Calculator", id)
        _ = try await start("WORDS-OF-TWO", "TextEdit", id)
        #expect(try await start("again", "Calculator", id).text.contains("taken"))
        #expect(!brains[1].requests[0].contains("WORDS-OF-TWO") && !brains[2].requests[0].contains("WORDS-OF-ONE"))
        #expect(!brains[0].requests[0].contains("WORDS-OF"))
        brains[1].finish("ANSWER-ONE")
        try await until { self.agent.side.running.count == 1 }
        // The other goes on, and fails alone.
        let read = await agent.tools.call("tasks", [:], for: id).text
        #expect(read.contains("ANSWER-ONE") && read.contains("still running"))
        brains[2].finish("ANSWER-TWO", isError: true)
        try await until { self.agent.side.running.isEmpty }
        brains[0].finish("Both are done.", session: UUID().uuidString)
        try await until { self.agent.current == nil }
        // Each has an entry of its own in the journal.
        #expect(desk.journal.entries.count == 3 && desk.journal.entries.filter { $0.ending == .failed }.count == 1)
        agent.ask("what did they find", speaking: false, typed: true)
        try await until { self.brains[0].ids.count == 2 }
        #expect(brains[0].requests[1].contains("has ended") && !brains[0].requests[1].contains("ANSWER"))
        let later = await agent.tools.call("tasks", [:], for: brains[0].ids[1]).text
        #expect(later.contains("ANSWER-TWO"), "\(later)")
        #expect(await agent.tools.call("tasks", [:], for: id).isError)
    }

    @Test func aNewRequestLeavesThemAndStopEndsThemAll() async throws {
        let id = try await person()
        _ = try await start("one", "Calculator", id)
        _ = try await start("two", "TextEdit", id)
        _ = try await person("something else")
        #expect(agent.side.running.count == 2)
        agent.stop()
        #expect(agent.side.running.isEmpty && agent.hands.tasksBeside.isEmpty && brains.dropFirst().allSatisfy { $0.stops > 0 })
        #expect(agent.side.all.allSatisfy { $0.ending == .stopped })
    }

    @Test func stopAlsoWhenOnlyTasksRun() async throws {
        let id = try await person()
        _ = try await start("one", "Calculator", id)
        brains[0].finish("Done")
        try await until { self.agent.current == nil }
        agent.stop()
        #expect(agent.side.running.isEmpty && agent.hands.isStopped)
    }

    @Test func anAskFromOutsideRunsBesideThePersonsRequest() async throws {
        _ = try await person("mine")
        let stops = brains[0].stops
        let command = try desk.command(["ask", "count to two", "--json"])
        try await until { self.brains.count == 2 && !self.brains[1].ids.isEmpty }
        #expect(brains[1].outside == [true] && brains[1].isTaskRun && agent.current == "mine")
        #expect(agent.side.running.map(\.isOutside) == [true])
        brains[1].finish("Two.")
        let result = await command.result()
        #expect(result.code == 0 && result.object?["answer"] as? String == "Two.", "\(result.errors)")
        #expect(agent.current == "mine" && !brains[0].ids.isEmpty && brains[0].stops == stops)
        // With the switch off it is as ever: the person comes first.
        desk.defaults.set(false, forKey: HiddenDisplay.key)
        let busy = try await desk.command(["ask", "three", "--json"]).result()
        #expect(busy.object?["ending"] as? String == "busy" && brains.count == 2)
    }

    // MARK: Cards one at a time

    /// Cards stay up until the test answers them.
    private final class Cards {
        var up: [CheckedContinuation<Hands.Answer, Never>] = []
        var most = 0
        func answer(_ yes: Hands.Answer) { up.removeFirst().resume(returning: yes) }
    }

    private func holdCards() -> Cards {
        let cards = Cards()
        desk.answer = { _ in
            await withCheckedContinuation {
                cards.up.append($0)
                cards.most = max(cards.most, cards.up.count)
            }
        }
        return cards
    }

    /// A step of that request that asks. True if it may go ahead.
    private func asks(_ id: String) -> Task<Bool, Never> {
        Task {
            do { return try await agent.hands.permit(.open("~/Downloads/x"), nil, AppContext(name: "x", bundleID: nil), says: "open", for: id) == nil } catch { return false }
        }
    }

    private func pause(_ seconds: Double = 0.2) async throws { try await Task.sleep(for: .seconds(seconds)) }

    @Test func cardsComeOneAtATimeAndSayWhichTask() async throws {
        let cards = holdCards()
        let id = try await person()
        _ = try await start("one", "Calculator", id)
        _ = try await start("two", "TextEdit", id)
        let (a, b) = (try #require(brains[1].ids.last), try #require(brains[2].ids.last))
        let first = asks(a)
        try await until { cards.up.count == 1 }
        let second = asks(b)
        let third = asks(id)
        try await pause(0.6)
        #expect(cards.up.count == 1 && desk.cards.count == 1)
        cards.answer(true)
        try await until { self.desk.cards.count == 2 && cards.up.count == 1 }
        cards.answer(false)
        try await until { self.desk.cards.count == 3 && cards.up.count == 1 }
        cards.answer(true)
        #expect(await first.value)
        #expect(await second.value == false)
        #expect(await third.value)
        #expect(cards.most == 1 && desk.cards.map(\.from) == ["Task 2, x", "Task 3, x", "Task 1, x"])
        brains[2].finish("Done")
        try await until { self.agent.side.running.count == 1 }
        // It waited behind the first, and that is not counted as its time.
        let waited = try #require(desk.journal.entries.first { $0.approvals.map(\.answer) == [.declined] })
        #expect(waited.approvals[0].seconds < 0.4, "\(waited.approvals[0].seconds)")
    }

    @Test func aQueuedCardOfATaskThatEndedIsNeverShown() async throws {
        let cards = holdCards()
        let id = try await person()
        _ = try await start("one", "Calculator", id)
        _ = try await start("two", "TextEdit", id)
        let (a, b) = (try #require(brains[1].ids.last), try #require(brains[2].ids.last))
        // Some other card is up, so the task's waits, and counts as not on the screen.
        agent.questions.open = 1
        let queued = asks(a)
        try await until { self.agent.questions.isQueued(a) }
        #expect(!agent.hands.isAskingBeside)
        let next = asks(b)
        try await pause(0.1)
        agent.endTask(a)
        #expect(await queued.value == false && desk.cards.isEmpty)
        agent.questions.open = 0
        try await until { cards.up.count == 1 }
        #expect(desk.cards.map(\.task) == [b] && agent.hands.isAskingBeside)
        cards.answer(true)
        #expect(await next.value)
    }

    @Test func stopDropsWhatIsQueued() async throws {
        let cards = holdCards()
        let id = try await person()
        _ = try await start("one", "Calculator", id)
        let a = try #require(brains[1].ids.last)
        let first = asks(a)
        try await until { cards.up.count == 1 }
        let second = asks(id)
        try await pause(0.1)
        agent.stop()
        // The card that is up is taken away, which answers no.
        cards.answer(false)
        #expect(await first.value == false)
        #expect(await second.value == false && desk.cards.count == 1)
    }

    // MARK: What the person sees

    @Test func theIslandHasALineForEachTaskAndItsOwnEnd() async throws {
        var island = Island()
        var told: [Island.Event] = []
        agent.onIsland = { told.append($0) }
        let id = try await person()
        _ = try await start("WORDS-OF-ONE", "Calculator", id)
        _ = try await start("WORDS-OF-TWO", "TextEdit", id)
        for event in told { _ = island.take(event, at: noon) }
        #expect(island.beside.map(\.line) == ["Task 2: Calculator, thinking.", "Task 3: TextEdit, thinking."])
        #expect(!island.beside.contains { $0.line.contains("WORDS") })
        let a = island.beside[0].id
        var note = StepNote(kind: .open, name: nil, app: "Calculator")
        note.isOutOfSight = true
        _ = island.take(.step(id: a, note, isOver: true), at: noon)
        #expect(island.beside[0].isAway && island.beside[0].line == "Task 2: Opening Calculator." && !island.beside[1].isAway)
        _ = island.take(.tick, at: noon + 1)
        #expect(island.beside[0].step == nil)
        // The person's request ends, and the tasks stay, with a Stop for them.
        brains[0].finish("Done")
        try await until { self.agent.current == nil }
        for event in told.dropFirst(2) { _ = island.take(event, at: noon + 1) }
        // Its end is still shown, and the tasks are not said to be nothing.
        #expect(NowState(island, now: noon + 1).sentence == "2 tasks are working out of sight.")
        _ = island.take(.tick, at: noon + 60)
        #expect(island.beside.count == 2 && island.shape == .pill && island.canStop && island.target == .tasks && island.line == nil)
        #expect(island.besideLine == "2 tasks out of sight")
        #expect(NowState(island).sentence == "2 tasks are working out of sight." && NowState(island).canStop && NowState(island).beside.count == 2)
        _ = island.take(.clicked, at: noon + 60)
        // As for every button, a press that was meant for what was there before does nothing.
        #expect(island.take(.endTask(a), at: noon + 60.1).isEmpty)
        #expect(island.take(.endTask(a), at: noon + 61) == [.endTask(a)])
        told = []
        agent.endTask(a)
        #expect(agent.side.running.map(\.number) == [3] && agent.side[a]?.ending == .stopped)
        for event in told { _ = island.take(event, at: noon + 62) }
        #expect(island.beside.map(\.number) == [3])
        agent.stop()
        for event in told { _ = island.take(event, at: noon + 63) }
        #expect(island.beside.isEmpty && NowState(island).beside.isEmpty)
    }

    @Test func theIslandCoversNoMoreWithTasksThanWithout() {
        func height(_ island: Island) -> CGFloat { IslandHost(rootView: IslandView(island: island)).fittingSize.height }
        func open(_ count: Int, isAway: Bool) -> Island {
            var island = Island.withTasks(count, isAway: isAway)
            _ = island.take(.clicked, at: noon)
            return island
        }
        #expect(IslandHost(rootView: IslandView(island: .withTasks(4, isAway: false))).fittingSize == IslandView.said)
        let most = height(open(0, isAway: true))
        for count in 1...4 { #expect(height(open(count, isAway: false)) <= most, "\(count): \(height(open(count, isAway: false))) \(most)") }
        // Working out of sight itself takes one of the four places.
        for count in 1...3 { #expect(height(open(count, isAway: true)) <= most, "\(count): \(height(open(count, isAway: true))) \(most)") }
        #expect(height(open(6, isAway: false)) == height(open(4, isAway: false)))
    }

    @Test func whatThePersonEndsIsStoppedAndNotFailed() async throws {
        let id = try await person()
        _ = try await start("one", "Calculator", id)
        _ = try await start("two", "TextEdit", id)
        // Nothing of it is out of sight yet, so there is nothing to bring.
        let first = try #require(brains[1].ids.last)
        agent.bringTaskHere(first)
        #expect(agent.side[first]?.ending == nil && agent.side.running.count == 2)
        agent.stopWorkingOutOfSight()
        #expect(agent.side.running.isEmpty && agent.side.all.allSatisfy { $0.ending == .stopped })
    }

    @Test func givingUpOnWorkingOutOfSightEndsEveryTask() async throws {
        let id = try await person()
        _ = try await start("one", "Calculator", id)
        agent.hands.hidden.onGivenUp("a window did not stay")
        #expect(agent.side.running.isEmpty && !desk.defaults.bool(forKey: HiddenDisplay.key))
    }

    @Test func howManyIsASettingThatResetAllPutsBack() {
        #expect(agent.hands.tasksAtOnce() == 3)
        // Reset All removes the stored settings first.
        desk.defaults.removeObject(forKey: Hands.tasksKey)
        agent.settingsWereReset()
        #expect(agent.hands.tasksAtOnce() == Hands.automaticTasks())
        #expect(SettingsSearch.hits(matching: "tasks at once").map(\.id) == ["safety.tasks"])
        #expect(WindowPage.settings(matching: "tasks at once") == [.safety])
    }

    @Test func lettingProgramsUseItOffEndsTheirTasksOnly() async throws {
        let id = try await person("mine")
        _ = try await start("one", "Calculator", id)
        let command = try desk.command(["ask", "two", "--json"])
        try await until { self.brains.count == 3 && !self.brains[2].ids.isEmpty }
        #expect(agent.setLetsOutside(false))
        #expect(agent.side.running.map(\.isOutside) == [false])
        _ = await command.result()
    }
}
