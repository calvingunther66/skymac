import Darwin
import Foundation

// The command for a terminal and for Claude Code. It only passes words to the skymac app, which holds the
// permissions and decides. It has none itself.
let usage = """
    Usage: skymac-cli COMMAND

      ask "TEXT" [--continue ID] [--json]   Give skymac a task and print its answer
      status                                Whether a request runs, recording, version
      stop                                  Stop what skymac is doing
      activity                              Today's requests in general words
      mcp                                   A Model Context Protocol server on standard input and output
      help                                  This

    Switch it on first: skymac's Settings, Claude, "Let Claude Code and the command line use skymac".
    Exit codes: 0 done, 1 not done, 2 wrong use, 3 skymac is not running, 4 not switched on.
    --socket PATH talks to another socket.
    """

signal(SIGPIPE, SIG_IGN)

func fail(_ words: String, _ code: Int32) -> Never {
    FileHandle.standardError.write(Data((words + "\n").utf8))
    exit(code)
}

func wrong() -> Never { fail(usage, 2) }

var arguments = Array(CommandLine.arguments.dropFirst())
var path = NSHomeDirectory() + "/Library/Application Support/io.github.calvingunther66.skymac/outside.sock"
if arguments.first == "--socket" {
    guard arguments.count > 1 else { wrong() }
    path = arguments[1]
    arguments.removeFirst(2)
}
guard let command = arguments.first else { wrong() }
arguments.removeFirst()

/// The words of `ask`, and what goes with them.
var call: [String: Any] = [:]
var wantsJSON = false
switch command {
case "help", "--help", "-h":
    print(usage)
    exit(0)
case "ask":
    var text: String?
    while !arguments.isEmpty {
        let next = arguments.removeFirst()
        if next == "--json" {
            wantsJSON = true
        } else if next == "--continue" {
            guard !arguments.isEmpty, call["conversation"] == nil else { wrong() }
            call["conversation"] = arguments.removeFirst()
        } else {
            guard text == nil, !next.hasPrefix("--") else { wrong() }
            text = next
        }
    }
    guard let text, text.contains(where: { !$0.isWhitespace }) else { wrong() }
    call["text"] = text
case "status", "stop", "activity", "mcp": guard arguments.isEmpty else { wrong() }
default: wrong()
}

/// Nil if nothing listens there.
func connected(to path: String) -> Int32? {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
    let server = socket(AF_UNIX, SOCK_STREAM, 0)
    let result = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(server, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    if result == 0 { return server }
    close(server)
    return nil
}

guard let server = connected(to: path) else {
    // While skymac runs, the socket for its own Claude is there beside the other one.
    if let other = connected(to: URL(filePath: path).deletingLastPathComponent().appending(path: "mcp.sock").path) {
        close(other)
        fail("Not switched on. In skymac's Settings, under Claude, turn on \"Let Claude Code and the command line use skymac\".", 4)
    }
    fail("skymac is not running. Open Skymac.app.", 3)
}

@Sendable func send(_ data: Data, to output: Int32) -> Bool {
    data.withUnsafeBytes { bytes in
        var offset = 0
        while offset < bytes.count {
            let count = write(output, bytes.baseAddress! + offset, bytes.count - offset)
            if count <= 0 { return false }
            offset += count
        }
        return true
    }
}

/// Calls each whole line, and returns at the end.
@Sendable func lines(of input: Int32, _ each: (Data) -> Bool) {
    var buffer = [UInt8](repeating: 0, count: 65536)
    var pending = Data()
    while true {
        let count = read(input, &buffer, buffer.count)
        if count <= 0 { return }
        pending.append(contentsOf: buffer[..<count])
        while let end = pending.firstIndex(of: 10) {
            let line = Data(pending[..<end])
            pending = Data(pending[(end + 1)...])
            if !each(line) { return }
        }
    }
}

@Sendable func object(_ line: Data) -> [String: Any]? { try? JSONSerialization.jsonObject(with: line) as? [String: Any] }

/// Requests that have no answer yet.
final class Open: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var isOver = false

    func add(_ change: Int) -> Bool {
        lock.withLock {
            count += change
            return isOver && count <= 0
        }
    }

    func end() -> Bool {
        lock.withLock {
            isOver = true
            return count <= 0
        }
    }
}

if command == "mcp" {
    let open = Open()
    Thread.detachNewThread {
        lines(of: STDIN_FILENO) { line in
            let message = object(line)
            if message?["id"] != nil, message?["method"] != nil { _ = open.add(1) }
            return send(line + Data("\n".utf8), to: server)
        }
        // The client is done once everything it asked is answered. It ends this program if it will not wait.
        if open.end() { exit(0) }
        // Gone altogether, and not just done asking: then skymac must see the connection close, which ends what runs.
        var reader = pollfd(fd: STDOUT_FILENO, events: Int16(POLLOUT), revents: 0)
        while true {
            if poll(&reader, 1, 0) > 0, reader.revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0 { exit(0) }
            sleep(1)
        }
    }
    lines(of: server) { line in
        guard send(line + Data("\n".utf8), to: STDOUT_FILENO) else { return false }
        let message = object(line)
        if message?["id"] != nil, message?["method"] == nil, open.add(-1) { exit(0) }
        return true
    }
    fail("skymac closed the connection.", 1)
}

let request: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": command, "arguments": call] as [String: Any]]
guard let data = try? JSONSerialization.data(withJSONObject: request), data.count < 4_000_000 else { fail("That is too long.", 2) }
_ = send(data + Data("\n".utf8), to: server)

var reply: [String: Any]?
lines(of: server) { line in
    reply = object(line)?["result"] as? [String: Any]
    return false
}
guard let reply else { fail("skymac closed the connection without an answer.", 1) }
let text = (reply["content"] as? [[String: Any]])?.first?["text"] as? String ?? ""
let structured = reply["structuredContent"] as? [String: Any]
let isError = reply["isError"] as? Bool ?? true

if wantsJSON, let structured, let json = try? JSONSerialization.data(withJSONObject: structured, options: [.sortedKeys, .withoutEscapingSlashes]) {
    print(String(decoding: json, as: UTF8.self))
} else if command == "ask", let answer = structured?["answer"] as? String {
    if isError { FileHandle.standardError.write(Data((answer + "\n").utf8)) } else { print(answer) }
    // Beside the answer, so that a script gets the answer alone.
    if let id = structured?["conversation"] as? String { FileHandle.standardError.write(Data("Conversation: \(id)\n".utf8)) }
} else if isError {
    FileHandle.standardError.write(Data((text + "\n").utf8))
} else {
    print(text)
}
exit(isError ? 1 : 0)
