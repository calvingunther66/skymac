import Foundation
import SkymacControl
import SkymacCore
import SkymacMCP
import SkymacMemory

/// A task that runs beside the request in the foreground, with a brain of its own. `Hands` decides what it may do; this
/// only runs it and keeps its answer. Nothing of one is given to another.
@MainActor
final class SideTask {
    let id: String
    let number: Int
    let words: String
    /// The person's conversation or the outside connection that asked. Only that reads the answer.
    let owner: String
    let isOutside: Bool
    let brain: any Brain
    /// Its own entry in the journal.
    let notes: RequestNotes
    let started = Date.now
    var steps = 0
    var work: Task<Void, Never>?
    var answer: String?
    var ending: Journal.Entry.Ending?
    var isOver = false
    /// For a program outside, which waits for it.
    var connection: OutsideSocket.Connection?
    var done: ((SideTask) -> Void)?

    init(id: String, number: Int, words: String, owner: String, isOutside: Bool, brain: any Brain, notes: RequestNotes) {
        (self.id, self.number, self.words, self.owner, self.isOutside, self.brain, self.notes) = (id, number, words, owner, isOutside, brain, notes)
    }
}

/// The tasks that run, and the last that ended.
@MainActor
final class SideTasks {
    private(set) var all: [SideTask] = []
    var running: [SideTask] { all.filter { !$0.isOver } }

    subscript(id: String?) -> SideTask? { all.first { $0.id == id } }

    func add(_ task: SideTask) {
        let over = all.filter(\.isOver)
        all.removeAll { old in over.dropLast(7).contains { $0 === old } }
        all.append(task)
    }
}

extension Agent {
    /// `parent`: the foreground request whose Claude asks. `connection`: the program outside that asks. One of the two.
    func startTask(_ words: String, app: String?, parent: String?, connection: OutsideSocket.Connection? = nil) -> Result<SideTask, Hands.NoTask> {
        let id: String
        switch hands.beginBeside(app: app, parent: parent) {
        case .success(let made): id = made
        case .failure(let refused): return .failure(refused)
        }
        let notes = RequestNotes(journal)
        notes.isApp = self.notes.isApp
        let brain = makeBrain()
        let isOutside = hands.isOutside(id)
        (brain.isTask, brain.isForOutside) = (true, isOutside)
        (brain as? ClaudeCode)?.sessions = sessions
        notes.session = { [brain] in brain.latestSession.flatMap(UUID.init(uuidString:)) }
        let number = hands.tasksBeside.first { $0.id == id }?.number ?? 2
        let task = SideTask(id: id, number: number, words: words, owner: connection?.id ?? hands.session ?? talk, isOutside: isOutside, brain: brain, notes: notes)
        task.connection = connection
        side.add(task)
        onIsland(.beside(id: id, number: number, app: hands.tasksBeside.first { $0.id == id }?.app))
        notes.began(words, id: id, origin: isOutside ? .outside : .typed, rule: nil, model: brain is ClaudeCode ? ClaudeCode.model : nil)
        onTask(task)
        task.work = Task { [weak self, weak task] in
            guard let self, let task, hands.isBeside(id) else { return }
            var (text, ending) = ("", Journal.Entry.Ending.done)
            do {
                let answer = try await task.brain.run(Self.situation(nil) + words, id: id, continuing: nil, skills: []) { _ in }
                (text, ending) = (answer.text, answer.isError ? .failed : .done)
                task.notes.tokens(id, answer.tokens)
            } catch {
                (text, ending) = ("That didn’t work. \(error.localizedDescription)", RequestNotes.ending(.failed(Island.Failure(error))))
            }
            // Ended meanwhile: then what it said is dropped.
            guard hands.isBeside(id) else { return }
            (task.answer, task.ending) = (text, ending)
            hands.endTask(id, why: "it is done")
        }
        return .success(task)
    }

    /// `Hands` ended it, however that came about.
    func taskEnded(_ id: String, why: String) {
        guard let task = side[id], !task.isOver else { return }
        task.isOver = true
        task.work?.cancel()
        task.brain.stop()
        if task.ending == nil { task.ending = hands.isStopped ? .stopped : .failed }
        if task.answer == nil { task.answer = "Not finished: \(why)." }
        task.notes.end(task.ending ?? .failed)
        // Only that it has ended. What it found is read with `tasks`.
        if !task.isOutside, task.owner == talk { note("task \(task.number), which you started, has ended. tasks reads what it found.") }
        task.done?(task)
        tools.forget(id)
        onIsland(.besideEnded(id))
        onTask(task)
    }

    /// The person's End, for one task.
    func endTask(_ id: String) {
        side[id]?.ending = .stopped
        hands.endTask(id, why: "the person ended it")
    }

    /// The person's "Bring it here" for one task. That ends it too, by their own doing.
    func bringTaskHere(_ id: String) {
        side[id]?.ending = .stopped
        hands.bringHere(task: id)
        // With nothing out of sight yet there is nothing to bring, and it goes on.
        if hands.isBeside(id) { side[id]?.ending = nil }
    }

    /// For Claude's `task` and `tasks`, of the person's foreground request alone.
    func taskTool(_ tool: String, _ arguments: [String: Any], for request: String) -> ToolReply {
        if tool == "tasks" {
            let mine = side.all.filter { !$0.isOutside && $0.owner == hands.session }
            let lines = mine.map { "Task \($0.number) “\($0.words.prefix(80))”: " + ($0.isOver ? $0.answer ?? "" : "still running.") }
            return ToolReply(lines.isEmpty ? "No tasks beside this one." : lines.joined(separator: "\n"))
        }
        guard let text = (arguments["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return ToolReply("task needs text.", isError: true)
        }
        switch startTask(text, app: arguments["app"] as? String, parent: request) {
        case .success(let task): return ToolReply("Task \(task.number) began beside this one, out of sight. Go on. tasks reads what it finds.")
        case .failure(let refused): return ToolReply("Not started: \(refused.why). Do it yourself after this, or tell the person.", isError: true)
        }
    }

    /// An `ask` from outside while another request runs: beside it, out of sight, if there is a place. Nil if there is none.
    func askBeside(_ words: String, from connection: OutsideSocket.Connection) async -> OutsideAnswer? {
        guard letsOutside, connection.isOpen, teacher.lesson == nil, outside?.connection !== connection,
            !side.running.contains(where: { $0.connection === connection }), QuickRules.read(words, apps: quick.apps.all) != .stop,
            case .success(let task) = startTask(words, app: nil, parent: nil, connection: connection)
        else { return nil }
        return await withCheckedContinuation { done in
            task.done = { task in
                done.resume(returning: OutsideAnswer(
                    text: task.answer ?? "", ending: (task.ending ?? .failed).rawValue, seconds: Date.now.timeIntervalSince(task.started), steps: task.steps,
                    conversation: task.brain.latestSession?.lowercased()))
            }
        }
    }

    /// The program that asked is gone, or took it back.
    func endTasks(of connection: OutsideSocket.Connection) {
        for task in side.running where task.connection === connection {
            task.ending = .stopped
            hands.endTask(task.id, why: "the program that asked took it back")
        }
    }
}
