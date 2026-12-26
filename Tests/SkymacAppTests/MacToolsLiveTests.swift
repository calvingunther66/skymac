import AppKit
import FreefallClient
import SkymacCore
import SkymacMemory
import Testing

@testable import SkymacApp
@testable import SkymacControl

/// Works in skymac's own test app, so it needs Accessibility and only runs with SKYMAC_LIVE_TEST=1. No picture of the screen is taken.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["SKYMAC_LIVE_TEST"] == "1"))
struct MacToolsLiveTests {
    /// The list that Claude gets after each act would be slower with a picture each time. Only a look has one.
    @Test func onlyALookReadsAPicture() async throws {
        let bundle = try #require(CommandLine.arguments.first { $0.contains(".xctest/") })
        let (process, output) = (Process(), Pipe())
        process.executableURL = URL(filePath: String(bundle.prefix(upTo: bundle.range(of: ".xctest/")!.lowerBound))).deletingLastPathComponent().appending(path: "SkymacFixture")
        (process.standardOutput, process.standardError) = (output, FileHandle.nullDevice)
        try process.run()
        defer { process.terminate() }
        await Task.detached { _ = output.fileHandleForReading.availableData }.value
        try await Task.sleep(for: .milliseconds(400))

        let hands = Hands(log: ActionLog(nil)) { _ in false }
        hands.startTap = { true }
        var pictures = 0
        hands.words = WordReader { _ in [] }
        hands.mayPhotograph = { _, _ in }
        hands.photograph = { _, _, _ in
            pictures += 1
            throw PictureError.noWindow
        }
        let memory = MemoryTools(history: History(path: "/nowhere/retrace.db"), skills: SkillStore(URL(filePath: "/nowhere")), teacher: Teacher(), log: ActionLog(nil)) { _ in false }
        let tools = MacTools(hands, memory)
        let request = hands.begin()
        let seen = await tools.call("look", ["app": "SkymacFixture"], for: request)
        #expect(!seen.isError && pictures == 1)
        let count = try #require(seen.text.split(separator: "\n").first { $0.contains("button \"Count\"") }?.prefix { $0 != " " })
        // A new request, since this one tries no more after a refusal.
        let next = hands.begin()
        let done = await tools.call("act", ["app": "SkymacFixture", "steps": [["press": String(count)]]], for: next)
        #expect(!done.isError && done.text.contains("Pressed count-button"), "\(done.text)")
        #expect(pictures == 1)
    }
}
