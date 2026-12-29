import Darwin
import Foundation

/// A socket that listens until `close`. Only the thread that waits for connections closes the socket: on macOS, a `close` in one
/// thread can wait for good for an `accept` in another, and that would hold up the main thread.
final class Door: @unchecked Sendable {
    private let descriptor: Int32
    /// Closing its second end wakes the thread that waits.
    private let wake: (read: Int32, write: Int32)
    private let path: String
    private let lock = NSLock()
    private var isClosed = false

    init(path: String) throws {
        var ends: [Int32] = [-1, -1]
        guard pipe(&ends) == 0 else { throw SocketServer.Failure.system(errno) }
        // No program that skymac starts may hold on to an end of it.
        for end in ends { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
        do { descriptor = try SocketServer.listening(at: path) } catch {
            ends.forEach { _ = Darwin.close($0) }
            throw error
        }
        // A connection that is gone again by the time it is accepted must not block the thread.
        _ = fcntl(descriptor, F_SETFL, O_NONBLOCK)
        (wake, self.path) = ((ends[0], ends[1]), path)
    }

    /// Hands each connection from a program of this user to `took`, on a thread of its own, until `close`.
    func open(_ took: @escaping @Sendable (Int32) -> Void) {
        Thread.detachNewThread { [self] in
            while let client = next() { took(client) }
            Darwin.close(descriptor)
            Darwin.close(wake.read)
        }
    }

    /// Returns at once. The socket file goes, and no connection is taken any more.
    func close() {
        lock.withLock {
            guard !isClosed else { return }
            isClosed = true
            unlink(path)
            Darwin.close(wake.write)
        }
    }

    /// Nil once it is closed.
    private func next() -> Int32? {
        while true {
            var files = [pollfd(fd: wake.read, events: Int16(POLLIN), revents: 0), pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)]
            guard poll(&files, 2, -1) >= 0 else {
                if errno == EINTR { continue }
                return nil
            }
            if files[0].revents != 0 { return nil }
            let client = accept(descriptor, nil, nil)
            if client < 0 {
                if [EINTR, EAGAIN, ECONNABORTED].contains(errno) { continue }
                return nil
            }
            var (user, group) = (uid_t.max, gid_t.max)
            guard getpeereid(client, &user, &group) == 0, user == getuid() else {
                Darwin.close(client)
                continue
            }
            // It takes this over from the socket that listens.
            _ = fcntl(client, F_SETFL, 0)
            var on: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            return client
        }
    }
}
