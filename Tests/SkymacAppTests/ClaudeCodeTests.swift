import Foundation
import Testing

@testable import SkymacApp

/// Uses the real Claude Code and the person's plan, so it only runs with SKYMAC_CLAUDE_TEST=1.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["SKYMAC_CLAUDE_TEST"] == "1"))
struct ClaudeCodeTests {
    private let claude = ClaudeCode(
        folder: FileManager.default.temporaryDirectory.appending(path: "skymac-test"), helper: URL(filePath: "/usr/bin/false"), socket: "none")

    @Test func aFollowUpKnowsWhatWasSaid() async throws {
        let first = try await claude.run("My lucky number is 4183. Just say OK.", continuing: nil)
        let session = try #require(first.session)
        let second = try await claude.run("What is my lucky number? Digits only.", continuing: session)
        #expect(second.text.contains("4183"))
    }

    @Test func stopEndsItAtOnce() async throws {
        let start = Date.now
        Task {
            try await Task.sleep(for: .seconds(2))
            claude.stop()
        }
        await #expect(throws: (any Error).self) {
            _ = try await claude.run("Count slowly from one to two thousand in words.", continuing: nil)
        }
        #expect(Date.now.timeIntervalSince(start) < 6)
    }
}
