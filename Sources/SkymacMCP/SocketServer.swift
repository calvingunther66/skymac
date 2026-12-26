import Darwin
import Foundation

/// Listens on a socket file that only this user can open, and answers each line.
public final class SocketServer: @unchecked Sendable {
    /// The line, and the id of the request that the connection belongs to.
    public typealias Handler = @Sendable (Data, String?) async -> Data?

    public enum Failure: Error { case path, system(Int32) }

    private let descriptor: Int32
    private let path: String

    public init(path: String, handler: @escaping Handler) throws {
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
        self.descriptor = descriptor
        self.path = path
        Thread.detachNewThread {
            while true {
                let client = accept(descriptor, nil, nil)
                if client < 0 {
                    if errno == EINTR { continue }
                    return
                }
                var (user, group) = (uid_t.max, gid_t.max)
                guard getpeereid(client, &user, &group) == 0, user == getuid() else {
                    Darwin.close(client)
                    continue
                }
                var on: Int32 = 1
                setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                Thread.detachNewThread { Self.serve(client, handler) }
            }
        }
    }

    public func stop() {
        Darwin.shutdown(descriptor, SHUT_RDWR)
        Darwin.close(descriptor)
        unlink(path)
    }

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
                let sent = answer.withUnsafeBytes { bytes in
                    var offset = 0
                    while offset < bytes.count {
                        let count = write(client, bytes.baseAddress! + offset, bytes.count - offset)
                        if count <= 0 { return false }
                        offset += count
                    }
                    return true
                }
                guard sent else { return }
            }
        }
    }
}
