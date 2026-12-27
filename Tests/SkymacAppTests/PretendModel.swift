import Darwin
import Foundation
import Testing

@testable import SkymacApp
@testable import SkymacModel

/// A model of the owner's, played by a test over the real socket, in a temporary folder.
final class PretendModel: @unchecked Sendable {
    typealias Message = [String: Any]

    private let lock = NSLock()
    private var lines: [String] = []
    private var count = 0
    private let descriptor: Int32
    /// What it sends back for a screen. Nil says nothing.
    private let answer: @Sendable (Message) -> Message?

    /// Everything that skymac sent, as it came.
    var received: [String] { lock.withLock { lines } }
    func messages(_ type: String) -> [Message] { received.compactMap(Self.object).filter { $0["type"] as? String == type } }
    var closes: [String] { messages("close").compactMap { $0["reason"] as? String } }

    private static func object(_ line: String) -> Message? { try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? Message }

    init(_ file: URL, jobs: [String] = ["choose", "plan"], answer: @escaping @Sendable (Message) -> Message? = { _ in nil }) throws {
        self.answer = answer
        let given = try #require(Self.object(String(contentsOf: file, encoding: .utf8)))
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = try #require(given["socket"] as? String)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { [descriptor] in Darwin.connect(descriptor, $0, size) } }
        try #require(result == 0)
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        send([
            "type": "hello", "versions": [1], "key": given["key"]!,
            "card": ["id": given["id"]!, "jobs": jobs, "senses": ["elements"], "place": "thisMac"],
        ])
        Thread.detachNewThread { self.read() }
    }

    /// Ends the connection, and with it the thread.
    func hangUp() { shutdown(descriptor, SHUT_RDWR) }

    func send(_ message: Message) {
        guard var data = try? JSONSerialization.data(withJSONObject: message) else { return }
        data.append(10)
        _ = data.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
    }

    private func read() {
        var pending = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let size = Darwin.read(descriptor, &buffer, buffer.count)
            guard size > 0 else { break }
            pending.append(contentsOf: buffer[..<size])
            while let end = pending.firstIndex(of: 10) {
                let line = String(decoding: pending[..<end], as: UTF8.self)
                pending = Data(pending[(end + 1)...])
                lock.withLock { lines.append(line) }
                if let message = Self.object(line), message["type"] as? String == "observe", var reply = answer(message) {
                    let n = lock.withLock {
                        count += 1
                        return count
                    }
                    (reply["type"], reply["session"], reply["n"], reply["seen"]) = ("output", message["session"], n, message["n"])
                    send(reply)
                }
            }
        }
        close(descriptor)
    }

    /// Added, let in and connected.
    @MainActor
    static func connected(
        to hub: ModelHub, _ id: String = "mine", jobs: [String] = ["choose", "plan"], answer: @escaping @Sendable (Message) -> Message? = { _ in nil }
    ) async throws -> PretendModel {
        let file = try hub.add(id)
        let first = try PretendModel(file, jobs: jobs)
        try await wait { hub.models().first { $0.id == id }?.state == .wantsIn }
        first.hangUp()
        try hub.agree(id, to: try #require(hub.models().first { $0.id == id }?.card))
        let model = try PretendModel(file, jobs: jobs, answer: answer)
        try await wait { !model.messages("welcome").isEmpty && hub.models().first { $0.id == id }?.state == .connected }
        return model
    }

    @MainActor
    static func wait(_ isTrue: @MainActor () -> Bool, _ location: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<1000 where !isTrue() { try await Task.sleep(for: .milliseconds(10)) }
        try #require(isTrue(), sourceLocation: location)
    }
}
