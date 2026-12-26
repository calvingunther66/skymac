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
        return await Task.detached { String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) }.value
    }

    @Test func theHelperSaysWhichRequestItIsFor() async throws {
        #expect(try await send("a\nb\n", ["one"]) == "one: a\none: b\n")
        #expect(try await send("a\n", []) == "none: a\n")
    }

    @Test func aConnectionCannotChangeItsRequest() async throws {
        #expect(try await send("request two\na\n", ["one"]) == "one: request two\none: a\n")
    }
}
