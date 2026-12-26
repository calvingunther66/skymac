import Foundation

public enum ReadFailure: Error, CustomStringConvertible, LocalizedError {
    /// The helper failed a moment ago and is being left alone.
    case paused(until: Date)
    /// This read failed: the helper hung, crashed, answered nonsense or said so.
    case failed(String)
    /// The app ended the helper in the middle of the read.
    case stopped

    public var description: String {
        switch self {
        case .paused: "Reading helper is waiting before it starts again"
        case .failed(let why): "Reading helper: \(why)"
        case .stopped: "Reading helper was restarted"
        }
    }
    public var errorDescription: String? { description }
}

/// Runs Vision in a process of its own, which can be ended when it hangs or fails and gives its memory back when
/// it is gone. Pixels and text go through two pipes that only the helper inherits.
public final class ReadingHelper: @unchecked Sendable {
    public struct Limits: Sendable {
        /// For one frame.
        public var frame: TimeInterval = 20
        /// For a helper's first frame, while macOS may still be preparing the model.
        public var first: TimeInterval = 600
        /// The same once a helper has worked before.
        public var later: TimeInterval = 120
        /// A helper unused this long is replaced. It ends itself a little later.
        public var idle: TimeInterval = 45
        public var pause: TimeInterval = 5
        public var longestPause: TimeInterval = 600

        public init() {}
    }

    private let executable: URL
    private let arguments: [String]
    private let limits: Limits
    private let queue = DispatchQueue(label: "skymac.recorder.reading-helper", qos: .utility)

    /// Guards everything below. The pipes themselves are only used on `queue`.
    private let lock = NSLock()
    private var pid: pid_t = 0
    private var input: Int32 = -1, output: Int32 = -1
    private var killed = false, fresh = true, hasWorked = false
    private var lastUse = Date.distantPast
    private var deadline: Date?
    private var failures = 0
    private var resumeAt: Date?

    public init(executable: URL, arguments: [String] = [], limits: Limits = Limits()) {
        (self.executable, self.arguments, self.limits) = (executable, arguments, limits)
    }

    /// The helper inside the app. Nil in tests and tools, which read in their own process.
    public static func inApp() -> ReadingHelper? {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/Helpers/skymac-read")
        guard Bundle.main.bundleURL.pathExtension == "app", FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
        return ReadingHelper(executable: url)
    }

    public var pausedUntil: Date? { lock.withLock { resumeAt.flatMap { $0 > Date() ? $0 : nil } } }
    /// A read is under way and still within its time.
    public var isBusy: Bool { lock.withLock { deadline.map { $0 > Date() } ?? false } }
    public var processID: pid_t? { lock.withLock { pid > 0 ? pid : nil } }
    public var state: String {
        lock.withLock {
            "\(pid > 0 ? "running" : "not running"), \(failures) failure(s) in a row\(deadline == nil ? "" : ", reading")"
        }
    }

    /// Ends the process, also in the middle of a read. The next read starts a new one.
    public func stop() {
        lock.withLock {
            guard pid > 0 else { return }
            killed = true
            kill(pid, SIGKILL)
        }
        queue.async { self.retire() }
    }

    public func read(_ request: ReadRequest, pixels: Data) async throws -> [ReadLine] {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try self.exchange(request, pixels) }) }
        }
    }

    private func exchange(_ request: ReadRequest, _ pixels: Data) throws -> [ReadLine] {
        if let until = pausedUntil { throw ReadFailure.paused(until: until) }
        // One that was killed, has ended by itself or was idle is replaced, and that is no failure.
        let stale = lock.withLock {
            guard pid > 0 else { return false }
            var status: Int32 = 0
            if waitpid(pid, &status, WNOHANG) == pid {
                pid = 0
                return true
            }
            return killed || Date().timeIntervalSince(lastUse) > limits.idle
        }
        if stale { retire() }
        // A helper that answered with an error still works. It is kept once; a second error in a row starts afresh.
        var saidSo = false
        do {
            if lock.withLock({ pid == 0 }) { try start() }
            let limit = lock.withLock {
                let limit = !fresh ? limits.frame : hasWorked ? limits.later : limits.first
                deadline = Date() + limit
                return limit
            }
            defer { lock.withLock { deadline = nil } }
            let end = Date() + limit
            var request = request
            request.bytes = pixels.count
            let header = try JSONEncoder().encode(request)
            try transfer(withUnsafeBytes(of: UInt32(header.count).bigEndian) { Data($0) } + header, by: end)
            try transfer(pixels, by: end)
            let size = try receive(4, by: end).reduce(0) { $0 << 8 | Int($1) }
            guard size > 0, size < 1 << 23, let reply = try? JSONDecoder().decode(ReadReply.self, from: receive(size, by: end))
            else { throw ReadFailure.failed("answered nonsense") }
            guard let lines = reply.lines else {
                saidSo = true
                throw ReadFailure.failed(reply.error ?? "answered nonsense")
            }
            lock.withLock { (failures, resumeAt, fresh, hasWorked, lastUse) = (0, nil, false, true, Date()) }
            return lines
        } catch {
            let (stopped, count) = lock.withLock {
                if !killed {
                    failures += 1
                    fresh = false
                    lastUse = Date()
                    if failures > 1 { resumeAt = Date() + min(limits.pause * pow(2, Double(failures - 2)), limits.longestPause) }
                }
                return (killed, failures)
            }
            if !saidSo || count > 1 { retire() }
            throw stopped ? ReadFailure.stopped : error
        }
    }

    private func start() throws {
        var toHelper: [Int32] = [0, 0], fromHelper: [Int32] = [0, 0]
        guard pipe(&toHelper) == 0 else { throw ReadFailure.failed("no pipe") }
        guard pipe(&fromHelper) == 0 else {
            toHelper.forEach { close($0) }
            throw ReadFailure.failed("no pipe")
        }
        // Nothing else the app starts may hold these, or the helper would not see the app end.
        (toHelper + fromHelper).forEach { _ = fcntl($0, F_SETFD, FD_CLOEXEC) }
        var actions: posix_spawn_file_actions_t?, attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer {
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attributes)
        }
        posix_spawn_file_actions_adddup2(&actions, toHelper[0], 0)
        posix_spawn_file_actions_adddup2(&actions, fromHelper[1], 1)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))
        let argv = ([executable.path] + arguments).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var child: pid_t = 0
        let result = posix_spawn(&child, executable.path, &actions, &attributes, argv, environ)
        close(toHelper[0])
        close(fromHelper[1])
        guard result == 0 else {
            close(toHelper[1])
            close(fromHelper[0])
            throw ReadFailure.failed("could not start (\(result))")
        }
        _ = fcntl(toHelper[1], F_SETNOSIGPIPE, 1)
        _ = fcntl(toHelper[1], F_SETFL, O_NONBLOCK)
        _ = fcntl(fromHelper[0], F_SETFL, O_NONBLOCK)
        lock.withLock { (pid, input, output, killed, fresh) = (child, toHelper[1], fromHelper[0], false, true) }
    }

    private func retire() {
        lock.withLock {
            if pid > 0 {
                kill(pid, SIGKILL)
                var status: Int32 = 0
                while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
                pid = 0
            }
            if input >= 0 { close(input) }
            if output >= 0 { close(output) }
            (input, output) = (-1, -1)
        }
    }

    private func wait(_ descriptor: Int32, _ events: Int32, by end: Date) throws {
        while true {
            let left = end.timeIntervalSinceNow
            guard left > 0 else { throw ReadFailure.failed("no answer in time") }
            var waiting = pollfd(fd: descriptor, events: Int16(events), revents: 0)
            if poll(&waiting, 1, Int32(min(left, 3600) * 1000) + 1) > 0 { return }
        }
    }

    private func transfer(_ data: Data, by end: Date) throws {
        try data.withUnsafeBytes { bytes in
            var done = 0
            while done < bytes.count {
                try wait(input, POLLOUT, by: end)
                let n = write(input, bytes.baseAddress! + done, bytes.count - done)
                if n < 0 && (errno == EAGAIN || errno == EINTR) { continue }
                guard n > 0 else { throw ReadFailure.failed("ended") }
                done += n
            }
        }
    }

    private func receive(_ count: Int, by end: Date) throws -> Data {
        var data = Data(count: count), done = 0
        while done < count {
            try wait(output, POLLIN, by: end)
            let n = data.withUnsafeMutableBytes { Darwin.read(output, $0.baseAddress! + done, count - done) }
            if n < 0 && (errno == EAGAIN || errno == EINTR) { continue }
            guard n > 0 else { throw ReadFailure.failed("ended") }
            done += n
        }
        return data
    }

    deinit { retire() }
}
