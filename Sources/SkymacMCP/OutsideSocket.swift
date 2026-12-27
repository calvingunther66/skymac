import Darwin
import Foundation

/// The socket for programs outside skymac. Unlike `SocketServer` it answers the lines of a connection side by side, so that
/// a stop gets through while a task runs, it tells when a connection is gone, and it limits how much one can ask of it.
public final class OutsideSocket: @unchecked Sendable {
    /// `spare`: beyond `most`, for one line each, so that a stop still gets through. What may be in it is the handler's matter.
    public static let most = 8, spare = 2, longest = 4_000_000, atOnce = 16

    public final class Connection: @unchecked Sendable {
        public let id = UUID().uuidString
        private let lock = NSLock()
        private var open = true
        private var waiting = 0
        /// Only here is the descriptor written to and closed, so a late answer never reaches another file.
        fileprivate let writes = DispatchQueue(label: "skymac.outside")
        fileprivate var descriptor: Int32

        /// Over the limit: closed after its first answer.
        public let isSpare: Bool

        fileprivate init(_ descriptor: Int32, isSpare: Bool) { (self.descriptor, self.isSpare) = (descriptor, isSpare) }

        public var isOpen: Bool { lock.withLock { open } }

        fileprivate func shut() {
            lock.withLock {
                if open { Darwin.shutdown(descriptor, SHUT_RDWR) }
                open = false
            }
        }

        fileprivate func take() -> Bool { lock.withLock { waiting += 1; return waiting <= OutsideSocket.atOnce } }
        fileprivate func answered() { lock.withLock { waiting -= 1 } }
    }

    public typealias Handler = @Sendable (Data, Connection) async -> Data?

    private let descriptor: Int32
    private let path: String
    private let lock = NSLock()
    private var clients: [String: Connection] = [:]
    private var isStopped = false

    /// `closed`: the other end is gone, or sends no more.
    public init(path: String, handler: @escaping Handler, closed: @escaping @Sendable (Connection) -> Void) throws {
        let descriptor = try SocketServer.listening(at: path)
        (self.descriptor, self.path) = (descriptor, path)
        Thread.detachNewThread { [weak self] in
            while let client = SocketServer.accepted(descriptor) {
                guard let self, let connection = add(client) else {
                    Darwin.close(client)
                    continue
                }
                Thread.detachNewThread { self.serve(connection, handler, closed) }
            }
        }
    }

    /// The socket file goes, and every connection with it.
    public func stop() {
        let open: [Connection] = lock.withLock {
            guard !isStopped else { return [] }
            isStopped = true
            Darwin.shutdown(descriptor, SHUT_RDWR)
            Darwin.close(descriptor)
            unlink(path)
            return Array(clients.values)
        }
        open.forEach { $0.shut() }
    }

    private func add(_ client: Int32) -> Connection? {
        lock.withLock {
            guard !isStopped, clients.count < Self.most + Self.spare else { return nil }
            let isSpare = clients.values.filter { !$0.isSpare }.count >= Self.most
            if isSpare {
                // One that says nothing gives its place back.
                var wait = timeval(tv_sec: 2, tv_usec: 0)
                setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
            }
            // One that reads nothing is given up on.
            var limit = timeval(tv_sec: 10, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
            let connection = Connection(client, isSpare: isSpare)
            clients[connection.id] = connection
            return connection
        }
    }

    private func serve(_ connection: Connection, _ handler: @escaping Handler, _ closed: @Sendable (Connection) -> Void) {
        let client = connection.descriptor
        var pending = Data()
        // How much of it is known to hold no end of a line. A long line comes in thousands of pieces.
        var looked = 0
        var buffer = [UInt8](repeating: 0, count: 65536)
        reading: while true {
            let count = read(client, &buffer, buffer.count)
            guard count > 0 else { break }
            pending.append(contentsOf: buffer[..<count])
            while let end = pending[looked...].firstIndex(of: 10) {
                let line = Data(pending[..<end])
                pending = Data(pending[(end + 1)...])
                looked = 0
                guard line.count <= Self.longest else { break reading }
                guard !line.isEmpty else { continue }
                guard connection.take() else { break reading }
                Task {
                    let answer = await handler(line, connection)
                    connection.answered()
                    guard let answer else { return }
                    connection.writes.async {
                        if connection.descriptor >= 0, !SocketServer.send(answer, to: connection.descriptor) || connection.isSpare { connection.shut() }
                    }
                }
            }
            looked = pending.count
            guard pending.count <= Self.longest else { break }
        }
        connection.shut()
        connection.writes.async {
            Darwin.close(connection.descriptor)
            connection.descriptor = -1
        }
        lock.withLock { clients[connection.id] = nil }
        closed(connection)
    }
}
