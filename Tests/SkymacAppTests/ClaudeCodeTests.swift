import Foundation
import SkymacMCP
import Testing

@testable import SkymacApp

/// Uses the real Claude Code and the person's plan, so it only runs with SKYMAC_CLAUDE_TEST=1.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["SKYMAC_CLAUDE_TEST"] == "1"))
struct ClaudeCodeTests {
    private let claude = ClaudeCode(
        folder: FileManager.default.temporaryDirectory.appending(path: "skymac-test"), helper: URL(filePath: "/usr/bin/false"), socket: "none")

    @Test func aFollowUpKnowsWhatWasSaid() async throws {
        let first = try await claude.run("My lucky number is 4183. Just say OK.", id: "test", continuing: nil)
        let session = try #require(first.session)
        let second = try await claude.run("What is my lucky number? Digits only.", id: "test", continuing: session)
        #expect(second.text.contains("4183"))
    }

    /// Mail is only pretended, so nothing opens on the screen.
    @Test(arguments: [("Open my mail.", true), ("How many unread emails do I have?", false)])
    func opensMailWithoutTalkingAboutIt(request: String, isSilent: Bool) async throws {
        let mac = PretendMac()
        let server = MCPServer(host: mac)
        let path = FileManager.default.temporaryDirectory.appending(path: "skymac-test/\(isSilent).sock").path
        let socket = try SocketServer(path: path) { line, request in await server.handle(line, for: request) }
        defer { socket.stop() }
        let bundle = try #require(CommandLine.arguments.first { $0.contains(".xctest/") })
        let helper = URL(filePath: String(bundle.prefix(upTo: bundle.range(of: ".xctest/")!.lowerBound))).deletingLastPathComponent().appending(path: "skymac-mcp")
        let claude = ClaudeCode(folder: FileManager.default.temporaryDirectory.appending(path: "skymac-test"), helper: helper, socket: path)
        let start = Date.now
        let answer = try await claude.run(request, id: "test", continuing: nil)
        print("“\(request)” took \(Date.now.timeIntervalSince(start).formatted(.number.precision(.fractionLength(1)))) s, \(mac.calls), \(answer.tokens) tokens: \(answer.text)")
        #expect(!mac.calls.isEmpty)
        #expect(ClaudeCode.isSilent(answer.text) == isSilent)
        if !isSilent { #expect(answer.text.contains("713")) }
        #expect(answer.tokens < 40_000)
    }

    @Test func stopEndsItAtOnce() async throws {
        let start = Date.now
        Task {
            try await Task.sleep(for: .seconds(2))
            claude.stop()
        }
        await #expect(throws: (any Error).self) {
            _ = try await claude.run("Count slowly from one to two thousand in words.", id: "test", continuing: nil)
        }
        #expect(Date.now.timeIntervalSince(start) < 6)
    }
}

@MainActor
private final class PretendMac: ToolHost {
    var calls: [String] = []

    func call(_ tool: String, _ arguments: [String: Any], for _: String?) async -> ToolReply {
        calls.append(tool)
        let steps = arguments["steps"] as? [[String: Any]] ?? []
        let opened = steps.contains { ($0["open"] as? String)?.contains("Mail") == true }
        return ToolReply(
            """
            \(opened ? "1. Done: open Mail\n\nNow: " : "")Mail (in front). Windows: “All Inboxes – 1,917 messages, 713 unread”.
            e1 button "Get Mail"
            e2 button "New Message"
            e3 searchfield "Search"
            Some of it is out of view. Scroll to see more.
            Running apps: Finder, Mail, Safari.
            """)
    }
}
