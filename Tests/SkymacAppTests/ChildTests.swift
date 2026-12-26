import Darwin
import Foundation
import Testing

@testable import SkymacApp

/// ClaudeCode with a small shell script in the place of Claude. The script does what the request says.
@MainActor
@Suite final class ChildTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "skymac-\(UUID().uuidString.prefix(8))")
    private let claude: ClaudeCode

    init() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let script = folder.appending(path: "claude")
        // It gives its number as the name of a tool, and its arguments as the answer.
        try Data(#"""
            #!/bin/sh
            read -r what
            say() { echo '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"'$$'"}]}}'; }
            case "$what" in
            answer) say; printf '%s\n' "$@" > arguments; echo '{"type":"result","result":"Four.","session_id":"s"}' ;;
            fail) say; echo "No plan." >&2; exit 1 ;;
            slow) trap 'sleep 1; exit 0' TERM; say; while :; do sleep 0.05; done ;;
            deaf) trap '' TERM; say; while :; do sleep 0.05; done ;;
            *) say; exec sleep 60 ;;
            esac
            """#.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        claude = ClaudeCode(folder: folder, helper: URL(filePath: "/helper"), socket: "/socket", program: script.path)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    /// A run that has begun, and its process.
    private func start(_ request: String) async throws -> (run: Task<Answer, any Error>, pid: pid_t) {
        var pid: pid_t?
        let run = Task { try await claude.run(request, id: "id", continuing: nil) { pid = pid_t($0) } }
        for _ in 0..<500 where pid == nil { try await Task.sleep(for: .milliseconds(10)) }
        return (run, try #require(pid))
    }

    /// Nothing is left of it, not even a process that has ended and was not collected.
    private func isGone(_ pid: pid_t) -> Bool { waitpid(pid, nil, WNOHANG) == -1 && errno == ECHILD }

    @Test func theHelperGetsTheRequestAndIsAllowed() async throws {
        let (run, pid) = try await start("answer")
        #expect(try await run.value.text == "Four.")
        #expect(isGone(pid))
        let lines = try String(contentsOf: folder.appending(path: "arguments"), encoding: .utf8).split(separator: "\n").map(String.init)
        func json(after name: String) throws -> [String: Any] {
            let index = try #require(lines.firstIndex(of: name))
            return try #require(try JSONSerialization.jsonObject(with: Data(lines[index + 1].utf8)) as? [String: Any])
        }
        let server = try #require((try json(after: "--mcp-config")["mcpServers"] as? [String: [String: Any]])?["skymac"])
        let command = [try #require(server["command"] as? String)] + (try #require(server["args"] as? [String]))
        #expect(command == ["/helper", "/socket", "id"])
        let allowed = try #require(try json(after: "--settings")["allowedMcpServers"] as? [[String: Any]])
        #expect(allowed.contains { $0["serverCommand"] as? [String] == command })
    }

    @Test func anOldRunDoesNotTakeStopFromTheNewOne() async throws {
        let old = try await start("slow")
        claude.stop()
        let new = try await start("sleep")
        await #expect(throws: (any Error).self) { try await old.run.value }
        #expect(isGone(old.pid))
        #expect(kill(new.pid, 0) == 0)
        claude.stop()
        await #expect(throws: (any Error).self) { try await new.run.value }
        #expect(isGone(new.pid))
    }

    @Test func aCancelledRunLeavesNoProcess() async throws {
        let (run, pid) = try await start("sleep")
        run.cancel()
        await #expect(throws: (any Error).self) { try await run.value }
        #expect(isGone(pid))
    }

    @Test func aFailedRunSaysWhyAndLeavesNoProcess() async throws {
        let (run, pid) = try await start("fail")
        await #expect(throws: (any Error).self) { try await run.value }
        do { _ = try await run.value } catch { #expect(error.localizedDescription == "No plan.") }
        #expect(isGone(pid))
    }

    @Test func oneThatDoesNotListenIsEnded() async throws {
        let (run, pid) = try await start("deaf")
        claude.stop()
        await #expect(throws: (any Error).self) { try await run.value }
        #expect(isGone(pid))
    }

    @Test func nothingIsSignalledOnceItIsReaped() async throws {
        let pid = try sleeper(in: 0)
        let other = try sleeper(in: pid)
        defer {
            kill(other, SIGKILL)
            waitpid(other, nil, 0)
        }
        let child = Child(pid)
        #expect(child.signal(0))
        kill(pid, SIGKILL)
        await child.reap()
        #expect(child.isReaped && isGone(pid))
        // The other one keeps the group, so a signal would arrive.
        #expect(kill(-pid, 0) == 0)
        #expect(!child.signal(0))
        // A second time does no harm.
        await child.reap()
    }

    /// A process that only waits, in this process group. 0 makes a new one.
    private func sleeper(in group: pid_t) throws -> pid_t {
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setpgroup(&attributes, group)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP))
        var words: [UnsafeMutablePointer<CChar>?] = [strdup("sleep"), strdup("60"), nil]
        defer { words.forEach { free($0) } }
        var pid: pid_t = 0
        try #require(posix_spawn(&pid, "/bin/sleep", nil, &attributes, &words, nil) == 0)
        return pid
    }
}
