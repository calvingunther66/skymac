import Foundation
import Testing

@testable import SkymacApp

/// The real command as a process, working in skymac's own test app. It needs Accessibility and only runs with
/// SKYMAC_LIVE_TEST=1. No picture of the screen is taken, and Claude Code is not run.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["SKYMAC_LIVE_TEST"] == "1"))
struct OutsideLiveTests {
    @Test func theCommandLooksAndActsInTheTestApp() async throws {
        let (process, output) = (Process(), Pipe())
        process.executableURL = try built("SkymacFixture")
        (process.standardOutput, process.standardError) = (output, FileHandle.nullDevice)
        try process.run()
        defer { process.terminate() }
        await Task.detached { _ = output.fileHandleForReading.availableData }.value
        try await Task.sleep(for: .milliseconds(400))

        let desk = Desk()
        try desk.open()
        let client = try desk.client()
        let seen = try await client.call("look", ["app": "SkymacFixture"])
        func id(_ name: String) throws -> String {
            String(try #require(seen.split(separator: "\n").first { $0.contains("button \"\(name)\"") }, "\(seen)").prefix { $0 != " " })
        }
        let done = try await client.call("act", ["app": "SkymacFixture", "steps": [["press": try id("Count")]]])
        #expect(done.contains("Pressed count-button"), "\(done)")
        // A risky one asks, the card says who wants it, and no is no.
        let asked = try await client.call("act", ["app": "SkymacFixture", "steps": [["press": try id("Delete")]]])
        #expect(asked.contains("did not approve"), "\(asked)")
        #expect(desk.cards.map(\.who) == [Agent.outsideName])
        client.kill()
        try await until { desk.agent.current == nil }
        #expect(desk.journal.entries.first?.origin == .outside && desk.journal.entries.first?.steps == ["press": 1])
    }
}
