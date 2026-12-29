import Darwin
import Foundation

/// Listens on a socket file that only this user can open, and answers each line. It answers only this program and what it started,
/// since the id of a request is no secret: anyone can read it in the list of processes.
public final class SocketServer: @unchecked Sendable {
    /// The line, and the id of the request that the connection belongs to.
    public typealias Handler = @Sendable (Data, String?) async -> Data?

    public enum Failure: Error { case path, system(Int32) }

    private let door: Door

    /// A socket file at `path` that only this user can open, listening. Its folder is made the same way.
    static func listening(at path: String) throws -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { throw Failure.path }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let folder = URL(filePath: path).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        unlink(path)

        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw Failure.system(errno) }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(descriptor, $0, size) }
        }
        guard bound == 0, chmod(path, 0o600) == 0, listen(descriptor, 8) == 0 else {
            let error = errno
            Darwin.close(descriptor)
            throw Failure.system(error)
        }
        return descriptor
    }

    /// Whether the other end is this process or comes from it, such as the helper that Claude Code starts.
    static func isOurs(_ client: Int32) -> Bool {
        var pid: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(client, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0 else { return false }
        for _ in 0..<16 where pid > 1 {
            if pid == getpid() { return true }
            var info = proc_bsdinfo()
            let length = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, length) == length else { return false }
            pid = pid_t(info.pbi_ppid)
        }
        return false
    }

    /// False if not all of it went out.
    static func send(_ data: Data, to client: Int32) -> Bool {
        data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = write(client, bytes.baseAddress! + offset, bytes.count - offset)
                if count <= 0 { return false }
                offset += count
            }
            return true
        }
    }

    public init(path: String, handler: @escaping Handler) throws {
        door = try Door(path: path)
        door.open { client in
            guard Self.isOurs(client) else {
                Darwin.close(client)
                return
            }
            Thread.detachNewThread { Self.serve(client, handler) }
        }
    }

    public func stop() { door.close() }

    /// One message at a time for each connection, in order. The first line may say
    /// `request ID`. That holds for the whole connection and cannot be changed later.
    private static func serve(_ client: Int32, _ handler: @escaping Handler) {
        defer { Darwin.close(client) }
        var pending = Data()
        var isFirst = true
        var request: String?
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let count = read(client, &buffer, buffer.count)
            guard count > 0 else { return }
            pending.append(contentsOf: buffer[..<count])
            guard pending.count < 4_000_000 else { return }
            while let end = pending.firstIndex(of: 10) {
                let line = Data(pending[..<end])
                pending = Data(pending[(end + 1)...])
                guard !line.isEmpty else { continue }
                defer { isFirst = false }
                if isFirst, line.starts(with: Data("request ".utf8)) {
                    request = String(decoding: line.dropFirst(8), as: UTF8.self)
                    continue
                }
                let named = request
                let done = DispatchSemaphore(value: 0)
                nonisolated(unsafe) var answer: Data?
                Task {
                    answer = await handler(line, named)
                    done.signal()
                }
                done.wait()
                guard let answer else { continue }
                let sent = send(answer, to: client)
                guard sent else { return }
            }
        }
    }
}
