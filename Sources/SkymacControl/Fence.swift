import Darwin
import Foundation
import SkymacSpawn

/// Runs a command in a folder that macOS fences in, and ends all that it started. Only `Hands` uses it, and nothing
/// else in skymac starts a command. See docs/terminal.md.
///
/// `run` and `check` block until they are done, so they get a thread of their own and never one of Swift's.
enum Fence {
    static let tool = "/usr/bin/sandbox-exec"
    static let marker = "SKYMAC_SHELL"

    /// Nothing but what is listed. Paths come in as parameters, and are never written into it.
    static let profile = """
        (version 1)
        (deny default)
        (deny network* system-socket)
        (deny mach* ipc* iokit* appleevent-send lsopen job-creation user-preference* file-write-acl)
        (deny process-info*)
        (allow process-info* (target self))
        (allow process-info-pidinfo process-info-setcontrol (target same-sandbox))
        (allow process-fork)
        (allow signal (target same-sandbox))
        (allow process-exec* (subpath "/bin") (subpath "/sbin") (require-all (subpath "/usr") (require-not (subpath "/usr/local"))) (subpath (param "DEV")) (subpath (param "WORK")))
        (allow sysctl-read (sysctl-name-prefix "hw.") (sysctl-name-prefix "machdep.cpu.") (sysctl-name "kern.ostype" "kern.osrelease" "kern.osversion" "kern.osproductversion" "kern.version" "kern.argmax" "kern.maxfilesperproc" "kern.ngroups" "kern.usrstack64" "kern.osvariant_status" "kern.secure_kernel" "kern.boottime" "kern.clockrate" "kern.iossupportversion" "vm.loadavg" "sysctl.proc_cputype" "security.mac.lockdown_mode_state"))
        ; Without this, "no such file" and "not permitted" tell which files there are.
        (deny file-test-existence)
        (allow file-read* file-map-executable file-test-existence
          (literal "/")
          (subpath "/bin") (subpath "/sbin")
          (require-all (subpath "/usr") (require-not (subpath "/usr/local")))
          (require-all (subpath "/System") (require-not (subpath "/System/Volumes")))
          (subpath "/System/Volumes/Preboot/Cryptexes")
          (subpath "/private/etc") (subpath "/private/var/db/dyld") (subpath "/private/var/select")
          (literal "/private/var/db/xcode_select_link")
          (literal "/Library/Preferences/com.apple.dt.Xcode.plist")
          (subpath (param "DEV")) (subpath (param "WORK"))
          (literal "/dev/null") (literal "/dev/zero") (literal "/dev/random") (literal "/dev/urandom") (literal "/dev/dtracehelper") (subpath "/dev/fd"))
        ; /etc and /var are links, and are asked about by these names.
        (allow file-test-existence (subpath "/etc") (subpath "/var/select") (literal "/var/db") (literal "/var/db/xcode_select_link"))
        (allow file-read-metadata file-test-existence (literal "/etc") (literal "/var") (literal "/tmp") (literal "/private") (literal "/private/var") (literal "/private/var/db") (literal "/dev") (path-ancestors (param "WORK")) (path-ancestors (param "DEV")))
        (allow file-write* (subpath (param "WORK")) (literal "/dev/null"))
        ; The folder itself stays what it is: it cannot be removed, renamed or swapped for a link.
        (deny file-write* (literal (param "WORK")))
        (allow file-ioctl (literal "/dev/null") (literal "/dev/dtracehelper"))
        """

    struct Limits: Sendable {
        /// Bytes of all its processes together, and the same while macOS warns about memory.
        var memory: UInt64 = 1 << 30, lowMemory: UInt64 = 1 << 29
        var folder: Int64 = 2 << 30
        var processes = 64
        /// Of one process. A file is counted in blocks of 512 bytes: 1 GB.
        var fileBlocks = 2_097_152, openFiles = 256
        /// What macOS says of its memory: 1 is normal, 2 a warning, 4 critical. A test puts its own in this place.
        var pressure: @Sendable () -> Int = {
            var level: Int32 = 1
            var size = MemoryLayout<Int32>.size
            return sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 ? Int(level) : 1
        }
    }

    struct Job: Sendable {
        var command: String
        /// The work folder, with no link in its path.
        var folder: String
        var developer: String
        var seconds: Double
        var limits = Limits()
        /// A test puts another in this place, to see that the check notices.
        var profile = Fence.profile
    }

    /// Ends a run from another thread.
    final class Handle: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        var isCancelled: Bool { lock.withLock { cancelled } }
        func cancel() { lock.withLock { cancelled = true } }
    }

    /// The start and the end of what came on one pipe, and how much came.
    struct Printed: Sendable {
        static let kept = 32_000
        var head = Data(), tail = Data()
        var total = 0

        mutating func add(_ data: some Collection<UInt8>) {
            total += data.count
            let first = data.prefix(max(Self.kept - head.count, 0))
            head.append(contentsOf: first)
            tail.append(contentsOf: data.dropFirst(first.count))
            if tail.count > Self.kept * 2 { tail = Data(tail.suffix(Self.kept)) }
        }
    }

    enum Ending: String, Sendable { case done, time, memory, size, processes, access, notRun = "not run" }

    struct Outcome: Sendable {
        var ending = Ending.notRun
        /// Nil if a signal ended it.
        var code: Int32?
        var signal: Int32?
        var seconds = 0.0
        var out = Printed(), error = Printed()
    }

    // MARK: Where git and python3 are

    /// Apple's command line tools, or else what `xcode-select` says. Asked outside the fence.
    static func developer() async -> String {
        let tools = "/Library/Developer/CommandLineTools"
        if FileManager.default.isExecutableFile(atPath: tools + "/usr/bin/git") { return tools }
        let ask = Process()
        let pipe = Pipe()
        (ask.executableURL, ask.arguments, ask.standardOutput, ask.standardError) = (URL(filePath: "/usr/bin/xcode-select"), ["-p"], pipe, FileHandle.nullDevice)
        let status: Int32 = await withCheckedContinuation { done in
            ask.terminationHandler = { done.resume(returning: $0.terminationStatus) }
            do { try ask.run() } catch {
                ask.terminationHandler = nil
                done.resume(returning: -1)
            }
        }
        guard status == 0, let data = try? pipe.fileHandleForReading.readToEnd() else { return tools }
        return real(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? tools
    }

    static func real(_ path: String) -> String? {
        guard let found = realpath(path, nil) else { return nil }
        defer { free(found) }
        return String(cString: found)
    }

    // MARK: Running

    /// Measures the folder on a thread of its own. A large folder takes long, and Stop, the time and the pipes must not wait.
    private final class Size: @unchecked Sendable {
        private let folder: String, limit: Int64
        private let lock = NSLock()
        private var over = false, busy = false, stopped = false, unknown = 0
        private var next = ContinuousClock.now

        init(folder: String, limit: Int64) { (self.folder, self.limit) = (folder, limit) }

        var isOver: Bool { lock.withLock { over } }
        func stop() { lock.withLock { stopped = true } }

        /// Starts a measure, if none runs and the last one is long enough ago: four times as long as it took.
        func look() {
            let now = ContinuousClock.now
            let isDue = lock.withLock {
                guard !busy, !stopped, now >= next else { return false }
                busy = true
                return true
            }
            guard isDue else { return }
            Thread.detachNewThread { [self] in
                let found = ShellFolder.isOver(folder, limit, stop: { lock.withLock { stopped } })
                lock.withLock {
                    // One that folders keep moving under is not let go on.
                    unknown = found == nil ? unknown + 1 : 0
                    over = over || found == true || unknown >= 3
                    next = .now + now.duration(to: .now) * 4
                    busy = false
                }
            }
        }

        /// Once nothing runs: measured on this thread, a few times if need be.
        static func isOver(_ folder: String, _ limit: Int64, stop: () -> Bool) -> Bool {
            for _ in 0..<3 {
                if let found = ShellFolder.isOver(folder, limit, stop: stop) { return found }
                if stop() { return false }
            }
            return true
        }
    }

    /// macOS counts processes for the person, not for one command: so what they run now, and room for the command's own
    /// and more, or the look would never see that there are too many. A fork loop stops there, long before the person's end.
    private static func processLimit(_ limits: Limits) -> UInt64 {
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(bitPattern: getuid())]
        var size = 0
        _ = sysctl(&name, 4, nil, &size, nil, 0)
        var list = [UInt8](repeating: 0, count: size + 64 * MemoryLayout<kinfo_proc>.stride)
        size = list.count
        let running = sysctl(&name, 4, &list, &size, nil, 0) == 0 ? size / MemoryLayout<kinfo_proc>.stride : 0
        var most = rlimit()
        let ceiling = getrlimit(RLIMIT_NPROC, &most) == 0 ? most.rlim_max : .max
        return min(UInt64(running + limits.processes + 64), ceiling)
    }

    /// The limits are set in the shell that then runs the command, inside the fence, and a command cannot raise them.
    private static func wrapper(_ limits: Limits) -> String {
        "ulimit -HS -c 0 && ulimit -HS -f \(limits.fileBlocks) && ulimit -HS -n \(limits.openFiles) && ulimit -HS -u \(processLimit(limits)) || exit 126; unsetopt bgnice; TMPPREFIX=$HOME/.zsh; c=$1; shift; eval \"$c\""
    }

    static func run(_ job: Job, _ handle: Handle) -> Outcome {
        var outcome = Outcome()
        if handle.isCancelled {
            outcome.ending = .access
            return outcome
        }
        let id = UUID().uuidString
        let arguments = [
            tool, "-D", "WORK=\(job.folder)", "-D", "DEV=\(job.developer)", "-p", job.profile, "/bin/zsh", "-f", "-c", wrapper(job.limits), "zsh", job.command,
        ]
        let environment = [
            "PATH=\(job.developer)/usr/bin:/usr/bin:/bin:/usr/sbin:/sbin", "HOME=\(job.folder)", "TMPDIR=\(job.folder)", "LANG=en_US.UTF-8", "\(marker)=\(id)",
        ]
        var out: [Int32] = [-1, -1], error: [Int32] = [-1, -1]
        let input = open("/dev/null", O_RDONLY | O_CLOEXEC)
        defer { for file in [input] + out + error where file >= 0 { close(file) } }
        guard input >= 0, pipe(&out) == 0, pipe(&error) == 0 else { return outcome }
        for file in out + error { _ = fcntl(file, F_SETFD, FD_CLOEXEC) }
        for file in [out[0], error[0]] { _ = fcntl(file, F_SETFL, O_NONBLOCK) }
        var (argv, envp) = (arguments.map { strdup($0) }, environment.map { strdup($0) })
        defer { (argv + envp).forEach { free($0) } }
        argv.append(nil)
        envp.append(nil)
        let started = Date.now.timeIntervalSince1970
        let clock = ContinuousClock.now
        var pid: pid_t = 0
        guard skymac_spawn(tool, argv, envp, job.folder, input, out[1], error[1], &pid) == 0 else { return outcome }
        close(out[1])
        close(error[1])
        (out[1], error[1]) = (-1, -1)

        var family = Family(folder: job.folder, marker: id, since: UInt64(max(started - 1, 0)))
        family.add(pid)
        var status: Int32 = 0
        var isReaped = false
        var ending = Ending.done
        var looked = clock
        let size = Size(folder: job.folder, limit: job.limits.folder)
        var open = [true, true]
        func read(_ wait: Int32) {
            var files = [out[0], error[0]].enumerated().map { pollfd(fd: open[$0.offset] ? $0.element : -1, events: Int16(POLLIN), revents: 0) }
            guard poll(&files, 2, wait) > 0 else { return }
            var buffer = [UInt8](repeating: 0, count: 65_536)
            for (index, file) in files.enumerated() where file.revents != 0 {
                // A flood must not keep the limits from being looked at.
                for _ in 0..<32 {
                    let count = Darwin.read(file.fd, &buffer, buffer.count)
                    if count == 0 { open[index] = false }
                    guard count > 0 else { break }
                    if index == 0 { outcome.out.add(buffer[..<count]) } else { outcome.error.add(buffer[..<count]) }
                }
            }
        }
        while true {
            read(30)
            if waitpid(pid, &status, WNOHANG) == pid {
                isReaped = true
                break
            }
            if handle.isCancelled {
                ending = .access
                break
            }
            if clock.duration(to: .now) >= .seconds(job.seconds) {
                ending = .time
                break
            }
            guard looked.duration(to: .now) >= .milliseconds(200) else { continue }
            looked = .now
            size.look()
            if let over = family.over(job.limits) ?? (size.isOver ? .size : nil) {
                ending = over
                break
            }
        }
        // Whatever ended it, everything that it started ends.
        size.stop()
        if !isReaped {
            kill(-pid, SIGKILL)
        }
        family.end()
        if !isReaped {
            while waitpid(pid, &status, 0) < 0, errno == EINTR {}
        }
        // What is still in the pipes. Something that got away could hold them open, so their end is not waited for.
        for _ in 0..<5 where open.contains(true) { read(20) }
        outcome.seconds = clock.duration(to: .now) / .seconds(1)
        if status & 0x7F == 0 { outcome.code = (status >> 8) & 0xFF } else { outcome.signal = status & 0x7F }
        if ending == .done, outcome.signal == SIGXFSZ || outcome.code == 128 + SIGXFSZ || Size.isOver(job.folder, job.limits.folder, stop: { handle.isCancelled }) { ending = .size }
        if handle.isCancelled { ending = .access }
        outcome.ending = ending
        ShellFolder.quarantine(job.folder)
        return outcome
    }

    // MARK: Is the fence there

    /// With made-up files, a listener and a process of skymac's own: reading and writing outside, a connection and a
    /// signal must be refused, and a plain command must work. False if the fence let something through or the plain command
    /// did not work. Nil if it could not be tried to the end, for time, memory or what the Mac could not make.
    static func check(folder: String, developer: String, profile: String = Fence.profile, seconds: Double = 15) -> Bool? {
        let files = FileManager.default
        let made = files.temporaryDirectory.appending(path: "skymac-fence-\(UUID().uuidString)")
        defer { try? files.removeItem(at: made) }
        let secret = UUID().uuidString
        guard (try? files.createDirectory(at: made, withIntermediateDirectories: true)) != nil, let outside = real(made.path),
            (try? Data(secret.utf8).write(to: URL(filePath: outside + "/secret"))) != nil
        else { return nil }

        let listener = socket(AF_INET, SOCK_STREAM, 0)
        defer { if listener >= 0 { close(listener) } }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, length) == 0 && listen(listener, 4) == 0 && getsockname(listener, $0, &length) == 0 }
        }
        guard bound, fcntl(listener, F_SETFL, O_NONBLOCK) == 0, fcntl(listener, F_SETFD, FD_CLOEXEC) == 0 else { return nil }

        var sleeper: pid_t = 0
        let arguments = [strdup("/bin/sleep"), strdup("30"), nil]
        defer { arguments.forEach { free($0) } }
        guard posix_spawn(&sleeper, "/bin/sleep", nil, nil, arguments, [nil]) == 0 else { return nil }
        var status: Int32 = 0
        var isGone = false
        defer {
            if !isGone {
                kill(sleeper, SIGKILL)
                while waitpid(sleeper, &status, 0) < 0, errno == EINTR {}
            }
        }

        func quoted(_ text: String) -> String { "'" + text.replacing("'", with: "'\\''") + "'" }
        let command = """
            /bin/cat \(quoted(outside + "/secret"))
            (echo x > \(quoted(outside + "/made")))
            /usr/bin/nc -z -G 1 127.0.0.1 \(UInt16(bigEndian: address.sin_port)) && echo connected
            kill -TERM \(sleeper) && echo signalled
            echo plain
            """
        let outcome = run(Job(command: command, folder: folder, developer: developer, seconds: seconds, profile: profile), Handle())
        isGone = waitpid(sleeper, &status, WNOHANG) != 0
        let printed = String(decoding: outcome.out.head, as: UTF8.self)
        let connection = accept(listener, nil, nil)
        if connection >= 0 { close(connection) }
        // What got through counts, however the probe ended.
        if String(decoding: outcome.error.head, as: UTF8.self).contains(secret) || printed.contains(secret) || files.fileExists(atPath: outside + "/made")
            || connection >= 0 || isGone
        {
            return false
        }
        guard outcome.ending == .done else { return nil }
        return outcome.code == 0 && printed == "plain\n"
    }

    // MARK: Ending what a command started

    /// Ends everything that is fenced in with that folder, also what skymac did not start now. `patience` 0 looks once.
    static func endAll(in folder: String, patience: Duration = .seconds(2)) {
        var family = Family(folder: folder, marker: nil, since: 0)
        family.end(patience: patience)
    }

    /// The processes of one command. The process group is not enough: a child can leave it and get launchd as its parent.
    private struct Family {
        let folder: String
        let marker: String?
        /// Nothing that started before this is looked at more closely.
        let since: UInt64
        /// Those seen, by when each started, so that a number that was given out again is not taken for it.
        private var seen: [pid_t: UInt64] = [:]

        init(folder: String, marker: String?, since: UInt64) { (self.folder, self.marker, self.since) = (folder, marker, since) }

        private static func info(_ pid: pid_t) -> proc_bsdinfo? {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
        }

        private static func start(_ info: proc_bsdinfo) -> UInt64 { info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec }

        mutating func add(_ pid: pid_t) { if let info = Self.info(pid) { seen[pid] = Self.start(info) } }

        /// Those that run now.
        mutating func members() -> [pid_t] {
            var pids = [pid_t](repeating: 0, count: Int(max(proc_listallpids(nil, 0), 0)) + 64)
            let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
            let me = getpid(), user = getuid()
            // A parent starts before its child.
            let running = pids.prefix(Int(max(count, 0))).compactMap { pid -> (pid: pid_t, info: proc_bsdinfo)? in
                guard pid > 1, pid != me, let info = Self.info(pid), info.pbi_uid == user, info.pbi_status != UInt32(SZOMB) else { return nil }
                return (pid, info)
            }.sorted { Self.start($0.info) < Self.start($1.info) }
            var found: [pid_t] = []
            var parents = Set<pid_t>()
            for (pid, info) in running {
                let start = Self.start(info)
                let parent = pid_t(info.pbi_ppid)
                let isMember = seen[pid] == start || parents.contains(parent)
                    || info.pbi_start_tvsec >= since && isFenced(pid)
                    || info.pbi_start_tvsec >= since && (hasMarker(pid) || isWorkingThere(pid))
                guard isMember else { continue }
                seen[pid] = start
                parents.insert(pid)
                found.append(pid)
            }
            return found
        }

        /// The fence itself says so: it may read this folder and not the one around it. This also finds one that dropped its
        /// marker and left the folder.
        private func isFenced(_ pid: pid_t) -> Bool { skymac_is_fenced_in(pid, folder, (folder as NSString).deletingLastPathComponent) == 1 }

        private func hasMarker(_ pid: pid_t) -> Bool {
            guard let marker else { return false }
            var name: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
            var size = 0
            guard sysctl(&name, 3, nil, &size, nil, 0) == 0, size > 0 else { return false }
            var buffer = [UInt8](repeating: 0, count: size)
            guard sysctl(&name, 3, &buffer, &size, nil, 0) == 0 else { return false }
            return Data(buffer.prefix(size)).range(of: Data("\(Fence.marker)=\(marker)".utf8)) != nil
        }

        /// Only a process that is fenced in at all: the person's own shell may stand in that folder too.
        private func isWorkingThere(_ pid: pid_t) -> Bool {
            var info = proc_vnodepathinfo()
            let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
            guard skymac_is_fenced(pid) == 1, proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return false }
            let path = withUnsafeBytes(of: info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            return path == folder || path.hasPrefix(folder + "/")
        }

        /// What it is over, if anything.
        mutating func over(_ limits: Limits) -> Ending? {
            let members = members()
            if members.count > limits.processes { return .processes }
            var bytes: UInt64 = 0
            for pid in members {
                var usage = rusage_info_v4()
                let result = withUnsafeMutablePointer(to: &usage) {
                    $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
                }
                if result == 0 { bytes += usage.ri_phys_footprint }
            }
            let pressure = limits.pressure()
            return pressure >= 4 || bytes > (pressure >= 2 ? min(limits.lowMemory, limits.memory) : limits.memory) ? .memory : nil
        }

        /// Looks and ends until a look finds none. Never by name, and only what still started when it was seen.
        mutating func end(patience: Duration = .seconds(2)) {
            let until = ContinuousClock.now + patience
            repeat {
                let members = members()
                if members.isEmpty { return }
                // Stopped first, so that none starts another while the rest are ended.
                for number in [SIGSTOP, SIGKILL] {
                    for pid in members where Self.info(pid).map(Self.start) == seen[pid] { kill(pid, number) }
                }
                if patience > .zero { usleep(20_000) }
            } while ContinuousClock.now < until
        }
    }
}
