import Foundation
import SkymacControl
import SkymacMemory
import Testing

@testable import SkymacApp

@MainActor
@Suite struct MemoryToolsTests {
    private let store = SkillStore(FileManager.default.temporaryDirectory.appending(path: "skymac-tools-\(UUID().uuidString)"))

    private func tools(_ asked: @escaping (Question) -> Bool) -> MemoryTools {
        MemoryTools(history: History(path: "/nowhere/retrace.db"), skills: store, teacher: Teacher(), log: ActionLog(nil)) { asked($0) ? .yes : .no }
    }

    @Test func keepsASkillOnlyAfterAYesToAllOfIt() async throws {
        defer { try? FileManager.default.removeItem(at: store.folder) }
        var (questions, yes) = ([Question](), false)
        let tools = tools { question in
            questions.append(question)
            return yes
        }
        let save: [String: Any] = ["save": ["name": "File an expense", "description": "Files a receipt.", "steps": "1. Open Books."]]
        #expect(await tools.call("skill", save) {}.isError)
        #expect(store.all().isEmpty)
        #expect(questions.last?.detail == "Files a receipt.\n\n1. Open Books.")
        yes = true
        #expect(await !tools.call("skill", save) {}.isError)
        #expect(store.all().map(\.id) == ["file-an-expense"])
        #expect(await tools.call("skill", ["read": "file-an-expense"]) {}.text.contains("1. Open Books."))
        yes = false
        #expect(await tools.call("skill", ["forget": "file-an-expense"]) {}.isError)
        #expect(store.all().count == 1)
    }

    @Test func saysWhenThereIsNoHistory() async {
        let reply = await tools { _ in false }.call("recall", ["words": "tent"]) {}
        #expect(reply.isError)
        #expect(reply.text.contains("no screen history"))
    }

    @Test func readsTimes() throws {
        let noon = try #require(try MemoryTools.time("2026-12-24T12:00"))
        #expect(MemoryTools.text(noon) == "2026-12-24 12:00")
        #expect(MemoryTools.text(try #require(try MemoryTools.time("2026-12-24", isEnd: true))) == "2026-12-25 00:00")
        #expect(try MemoryTools.time(nil) == nil)
        #expect(throws: MemoryTools.BadTime.self) { try MemoryTools.time("yesterday") }
    }

    @Test func aLessonEndsWhenThePersonTurnsToSkymac() async throws {
        let teacher = Teacher()
        #expect(teacher.finish() == nil)
        teacher.begin("sort mail")
        #expect(Agent.situation(teacher.lesson).contains("“sort mail”"))
        try await Task.sleep(for: .milliseconds(400))
        teacher.personTurnedHere()
        let turned = Date.now
        try await Task.sleep(for: .milliseconds(200))
        let (lesson, end) = try #require(teacher.finish())
        #expect(lesson.name == "sort mail")
        #expect(end < turned && end >= lesson.start)
        #expect(teacher.lesson == nil)
    }

    @Test func aRequestThatIsOverLeavesTheLesson() async throws {
        let tools = tools { _ in false }
        // Far more than a busy Mac holds a test up.
        tools.settles = 120
        tools.teacher.begin("sort mail")
        let start = ContinuousClock.now
        let reply = await tools.call("learn", ["finish": true]) { if start.duration(to: .now) > .milliseconds(300) { throw HandsError.over } }
        #expect(reply.text.contains("this request is over"))
        // It does not hold up the next one either. Not stopped, it would wait for 2 minutes.
        #expect(start.duration(to: .now) < .seconds(60))
        #expect(tools.teacher.lesson?.name == "sort mail")
    }

    @Test func namesSkillsToClaude() throws {
        #expect(ClaudeCode.system([]) == ClaudeCode.system)
        #expect(ClaudeCode.system([try store.draft(name: "Sort mail", summary: "Sorts mail.", steps: "1. a")]).hasSuffix("- sort-mail: Sorts mail."))
    }
}
