import Darwin
import Foundation

// What Claude starts. It only passes lines between Claude and the skymac app, which holds
// the permissions and decides. It has none itself.
//
//   skymac-mcp SOCKET REQUEST
//
// REQUEST is the id of the request that Claude was started for. It goes first, so that the
// app can refuse a Claude whose request is over.
signal(SIGPIPE, SIG_IGN)
let path = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : NSHomeDirectory() + "/Library/Application Support/io.github.calvingunther66.skymac/mcp.sock"

var address = sockaddr_un()
address.sun_family = sa_family_t(AF_UNIX)
guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { exit(2) }
withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
let server = socket(AF_UNIX, SOCK_STREAM, 0)
let connected = withUnsafePointer(to: &address) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(server, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
}
guard connected == 0 else {
    FileHandle.standardError.write(Data("skymac is not running. Open Skymac.app.\n".utf8))
    exit(1)
}

@Sendable func copy(from input: Int32, to output: Int32) {
    var buffer = [UInt8](repeating: 0, count: 65536)
    while true {
        let count = read(input, &buffer, buffer.count)
        if count <= 0 { return }
        var offset = 0
        while offset < count {
            let sent = buffer.withUnsafeBytes { write(output, $0.baseAddress! + offset, count - offset) }
            if sent <= 0 { return }
            offset += sent
        }
    }
}

if CommandLine.arguments.count > 2 {
    let first = Array("request \(CommandLine.arguments[2])\n".utf8)
    guard write(server, first, first.count) == first.count else { exit(1) }
}

Thread.detachNewThread {
    copy(from: STDIN_FILENO, to: server)
    shutdown(server, SHUT_WR)
}
copy(from: server, to: STDOUT_FILENO)
