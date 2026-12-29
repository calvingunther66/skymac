import Foundation
import Testing

@testable import SkymacMCP

/// The real helper, as Claude starts it.
@Suite struct SocketTests {
    /// Sends the lines through skymac-mcp and returns what comes back.
    private func send(_ lines: String, _ arguments: [String]) async throws -> String {
        let folder = FileManager.default.temporaryDirectory.appending(path: "skymac-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appending(path: "test.sock").path
        // Says which request each line came with.
        let server = try SocketServer(path: path) { line, request in Data("\(request ?? "none"): \(String(decoding: line, as: UTF8.self))\n".utf8) }
        defer { server.stop() }
        let bundle = try #require(CommandLine.arguments.first { $0.contains(".xctest/") })
        let (process, input, output) = (Process(), Pipe(), Pipe())
        process.executableURL = URL(filePath: String(bundle.prefix(upTo: bundle.range(of: ".xctest/")!.lowerBound)))
            .deletingLastPathComponent().appending(path: "skymac-mcp")
        process.arguments = [path] + arguments
        (process.standardInput, process.standardOutput) = (input, output)
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: Data(lines.utf8))
        try input.fileHandleForWriting.close()
        // On a thread of its own: Swift's are as few as the cores, and other tests need them to answer.
        return await withCheckedContinuation { done in
            Thread.detachNewThread { done.resume(returning: String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)) }
        }
    }

    @Test func theHelperSaysWhichRequestItIsFor() async throws {
        #expect(try await send("a\nb\n", ["one"]) == "one: a\none: b\n")
        #expect(try await send("a\n", []) == "none: a\n")
    }

    /// The id of a request can be read in the list of processes, so knowing it is not enough.
    @Test func aProgramThatSkymacDidNotStartGetsNothing() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "skymac-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appending(path: "test.sock").path
        let server = try SocketServer(path: path) { line, _ in line + Data("\n".utf8) }
        defer { server.stop() }
        /// What netcat gets back. `isOurs` false: its parent has ended, so it no longer comes from this process.
        func answer(isOurs: Bool) async throws -> String {
            let out = folder.appending(path: "\(isOurs).txt").path
            let ask = "(printf 'request one\\nhello\\n'; sleep 1) | nc -U '\(path)' > '\(out)'"
            let process = Process()
            process.executableURL = URL(filePath: "/bin/sh")
            process.arguments = ["-c", isOurs ? "\(ask); touch '\(out).done'" : "(sleep 0.3; \(ask); touch '\(out).done') &"]
            try process.run()
            for _ in 0..<200 where !FileManager.default.fileExists(atPath: out + ".done") { try await Task.sleep(for: .milliseconds(50)) }
            #expect(FileManager.default.fileExists(atPath: out + ".done"))
            return try String(contentsOfFile: out, encoding: .utf8)
        }
        #expect(try await answer(isOurs: true) == "hello\n")
        #expect(try await answer(isOurs: false) == "")
    }

    /// Closing the socket used to wait, sometimes for good, for the thread that takes connections. skymac does this on its main thread.
    @Test func stoppingNeverWaits() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "skymac-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appending(path: "test.sock").path
        // On a thread of its own, so that one that waits is seen here and holds up nothing else.
        let (rounds, round) = AsyncStream<Bool>.makeStream()
        Thread.detachNewThread {
            for _ in 0..<500 {
                guard let server = try? OutsideSocket(path: path, handler: { line, _ in line }, closed: { _ in }) else { break }
                server.stop()
                server.stop()
                round.yield(true)
            }
            round.finish()
        }
        let limit = Task {
            try? await Task.sleep(for: .seconds(60))
            round.finish()
        }
        var count = 0
        for await _ in rounds { count += 1 }
        limit.cancel()
        #expect(count == 500)
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    @Test func aConnectionCannotChangeItsRequest() async throws {
        #expect(try await send("request two\na\n", ["one"]) == "one: request two\none: a\n")
    }
}
