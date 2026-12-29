import Foundation
import Testing

@testable import SkymacMCP

@MainActor
private final class Echo: ToolHost {
    var calls: [String] = []
    var requests: [String?] = []
    func call(_ tool: String, _ arguments: [String: Any], for request: String?) async -> ToolReply {
        calls.append(tool)
        requests.append(request)
        return ToolReply(arguments["app"] as? String ?? "none", jpeg: tool == "look" ? Data([1, 2]) : nil)
    }
}

@MainActor
@Suite struct ServerTests {
    private func send(_ server: MCPServer, _ json: String, for request: String? = nil) async throws -> [String: Any] {
        let data = try #require(await server.handle(Data(json.utf8), for: request))
        #expect(data.last == 10)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// The notch's clipboard history has no way out: no tool, from Claude or from outside, is for it.
    @Test func noToolIsForTheClipboard() {
        let tools = MCPServer.tools + MCPServer.outsideTools + MCPServer.shellTools + MCPServer.taskTools
        let names = tools.compactMap { $0["name"] as? String }
        #expect(names.contains("look") && names.contains("status"))
        #expect(!names.contains { $0.localizedCaseInsensitiveContains("clip") || $0.localizedCaseInsensitiveContains("paste") })
    }

    @Test func offersItsTools() async throws {
        let host = Echo()
        let server = MCPServer(host: host)
        let hello = try await send(server, #"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#)
        #expect((hello["result"] as? [String: Any])?["protocolVersion"] as? String == "2025-03-26")
        let list = try await send(server, #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)
        let tools = try #require((list["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        #expect(tools.compactMap { $0["name"] as? String } == ["look", "act", "consent", "say", "listen", "recall", "learn", "skill"])
        #expect(await server.handle(Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8), for: nil) == nil)
    }

    @Test func callsAToolAndReturnsAPicture() async throws {
        let host = Echo()
        let reply = try await send(MCPServer(host: host), #"{"jsonrpc":"2.0","id":"a","method":"tools/call","params":{"name":"look","arguments":{"app":"Mail"}}}"#)
        #expect(reply["id"] as? String == "a")
        let content = try #require((reply["result"] as? [String: Any])?["content"] as? [[String: Any]])
        #expect(content.first?["text"] as? String == "Mail")
        #expect(content.last?["mimeType"] as? String == "image/jpeg")
    }

    @Test func passesOnWhichRequestACallIsFor() async throws {
        let host = Echo()
        let call = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"look","request":"other","arguments":{"request":"other"}}}"#
        _ = try await send(MCPServer(host: host), call, for: "one")
        _ = try await send(MCPServer(host: host), call)
        #expect(host.requests == ["one", nil])
    }

    @Test func answersNonsenseWithAnError() async throws {
        let host = Echo()
        #expect(try await send(MCPServer(host: host), "{")["error"] != nil)
        #expect(try await send(MCPServer(host: host), #"{"jsonrpc":"2.0","id":1,"method":"nope"}"#)["error"] != nil)
        #expect(host.calls.isEmpty)
    }
}
