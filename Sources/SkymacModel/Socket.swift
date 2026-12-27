import Darwin
import Foundation

/// The socket file that models connect to. As `SocketServer`, only this user can open it. Its own code, since skymac sends here unasked.
struct Listener {
    private let descriptor: Int32
    private let path: String

    /// `accepted` gets each connection of this user, on the thread that accepts.
    init(path: String, accepted: @escaping @Sendable (Int32) -> Void) throws {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw ModelError.socket }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let folder = URL(filePath: path).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        unlink(path)

        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw ModelError.socket }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(descriptor, $0, size) }
        }
        guard bound == 0, chmod(path, 0o600) == 0, listen(descriptor, 8) == 0 else {
            Darwin.close(descriptor)
            throw ModelError.socket
        }
        (self.descriptor, self.path) = (descriptor, path)
        Thread.detachNewThread {
            while true {
                let client = accept(descriptor, nil, nil)
                if client < 0 {
                    if errno == EINTR || errno == ECONNABORTED { continue }
                    if errno == EMFILE || errno == ENFILE {
                        usleep(100_000)
                        continue
                    }
                    return
                }
                var (user, group) = (uid_t.max, gid_t.max)
                guard getpeereid(client, &user, &group) == 0, user == getuid() else {
                    Darwin.close(client)
                    continue
                }
                var on: Int32 = 1
                // This fails once the other end has gone, and a write to it would then end skymac.
                guard setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
                    Darwin.close(client)
                    continue
                }
                accepted(client)
            }
        }
    }

    func stop() {
        Darwin.shutdown(descriptor, SHUT_RDWR)
        Darwin.close(descriptor)
        unlink(path)
    }
}

/// How long skymac waits for a model. The tests make these short.
struct Timing: Sendable {
    var hello = 5.0
    var refusal = 1.0
    /// Without being able to write anything, then skymac hangs up.
    var write = 5.0
}

/// One connection. Everything but the file descriptor belongs to the hub's queue. A thread reads and another writes, so that a model
/// that is slow at either holds up nothing else.
final class Connection: @unchecked Sendable {
    enum Out {
        case line(Data)
        case hangUp
    }

    let descriptor: Int32
    var desk: Desk
    var out: [Out] = []
    /// The newest screen of a session that has not been sent. An older one is left out, and its results stay due at the desk.
    var screens: [(session: String, screen: ModelScreen)] = []
    var sessions: [String: Live] = [:]
    var counter = 0
    var isWelcome = false
    /// Refused or hung up: what it sends is not looked at any more.
    var isDeaf = false
    var isGone = false
    let wake = DispatchSemaphore(value: 0)
    let written = DispatchSemaphore(value: 0)

    init(_ descriptor: Int32, desk: Desk, timing: Timing) {
        (self.descriptor, self.desk) = (descriptor, desk)
        var limit = timeval(tv_sec: Int(timing.write), tv_usec: Int32(timing.write.truncatingRemainder(dividingBy: 1) * 1_000_000))
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
    }

    /// Wakes both threads.
    func shut() { Darwin.shutdown(descriptor, SHUT_RDWR) }

    /// False if the model did not take a byte for too long, or has gone.
    func write(_ data: Data) -> Bool {
        data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
                if count < 0, errno == EINTR { continue }
                if count <= 0 { return false }
                offset += count
            }
            return true
        }
    }

    /// Hands each line to `take`, until the connection ends. A line that is too long is handed over as it is, and nothing after it is read.
    func read(_ take: (Data) -> Void) {
        var pending = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        var isOver = false
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return }
            if isOver { continue }
            var searched = pending.count
            pending.append(contentsOf: buffer[..<count])
            var start = 0
            while let end = pending[searched...].firstIndex(of: 10) {
                take(Data(pending[start..<end]))
                (start, searched) = (end + 1, end + 1)
            }
            if start > 0 { pending = Data(pending[start...]) }
            if pending.count > Messages.lineBytes {
                take(pending)
                (pending, isOver) = (Data(), true)
            }
        }
    }
}
