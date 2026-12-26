import Darwin
import Foundation

/// A program that skymac started, with its own process group.
///
/// Its number is free for another program once it is reaped. Signals and reaping both happen
/// on the main actor, so none is ever sent after that.
@MainActor
final class Child {
    let pid: pid_t
    private(set) var isReaped = false

    init(_ pid: pid_t) { self.pid = pid }

    /// Asks it to end, and ends it if it has not after `patience`.
    func stop(patience: Duration = .seconds(2)) {
        guard signal(SIGTERM) else { return }
        Task {
            try? await Task.sleep(for: patience)
            signal(SIGKILL)
        }
    }

    /// False if it is gone.
    @discardableResult
    func signal(_ number: Int32) -> Bool {
        guard !isReaped else { return false }
        return kill(-pid, number) == 0
    }

    /// The lines of a pipe as they come, on a thread of their own. `FileHandle.bytes` reads all
    /// files of the app in one line, so a program that is slow to end would hold up the next one,
    /// and a cancelled task would wait for it.
    static func lines(of file: FileHandle) -> AsyncStream<String> {
        let (lines, sink) = AsyncStream<String>.makeStream()
        Thread.detachNewThread {
            var pending = Data()
            while true {
                let data = file.availableData
                if data.isEmpty { break }
                pending.append(data)
                while let end = pending.firstIndex(of: 10) {
                    sink.yield(String(decoding: pending[..<end], as: UTF8.self))
                    pending = Data(pending[(end + 1)...])
                }
            }
            if !pending.isEmpty { sink.yield(String(decoding: pending, as: UTF8.self)) }
            sink.finish()
        }
        return lines
    }

    /// Returns when it has ended. A cancelled task waits too.
    func reap() async {
        let pid = pid
        await withCheckedContinuation { done in
            DispatchQueue.global().async {
                // Only looks. The number stays taken until the main actor reaps it.
                var info = siginfo_t()
                while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) != 0, errno == EINTR {}
                done.resume()
            }
        }
        guard !isReaped else { return }
        while waitpid(pid, nil, 0) < 0, errno == EINTR {}
        isReaped = true
    }
}
