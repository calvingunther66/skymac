import Darwin
import Foundation
import Testing

@testable import SkymacControl

/// The real fence, with made-up files, a listener, a socket and processes of the test's own. It needs no permission and
/// no screen. No app is opened, and nothing of the person's is read.
@Suite(.serialized, .enabled(if: FileManager.default.isExecutableFile(atPath: Fence.tool), "sandbox-exec is not on this Mac"))
final class FenceTests {
    private let base: String
    private let work: String
    private let outside: String

    init() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "skymac-fencetest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        base = try #require(Fence.real(url.path))
        (work, outside) = (base + "/work", base + "/outside")
        try FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(atPath: outside, withIntermediateDirectories: false)
        try Data("made-up-secret".utf8).write(to: URL(filePath: outside + "/secret"))
    }

    deinit {
        Fence.endAll(in: work)
        ShellFolder.remove(base)
    }

    private struct Ran {
        let outcome: Fence.Outcome
        let out, error: String
    }

    private func run(_ command: String, seconds: Double = 30, limits: Fence.Limits = Fence.Limits(), handle: Fence.Handle = Fence.Handle(), profile: String = Fence.profile) async -> Ran {
        let developer = await Fence.developer()
        let job = Fence.Job(command: command, folder: work, developer: developer, seconds: seconds, limits: limits, profile: profile)
        let outcome = await Hands.onThread { Fence.run(job, handle) }
        return Ran(outcome: outcome, out: Hands.printed(outcome.out), error: Hands.printed(outcome.error))
    }

    private func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    /// Whether that process is gone, within a moment.
    private func isGone(_ pid: pid_t) async -> Bool {
        for _ in 0..<100 {
            if kill(pid, 0) != 0 { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    private func pid(in name: String) throws -> pid_t {
        try #require(pid_t(try String(contentsOfFile: work + "/" + name, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    @Test func theCheckPassesAndNoticesWhenThereIsNoFence() async {
        let developer = await Fence.developer()
        let work = work
        #expect(await Hands.onThread { Fence.check(folder: work, developer: developer) } == true)
        // One that does not finish says nothing about the fence.
        #expect(await Hands.onThread { Fence.check(folder: work, developer: developer, seconds: 0) } == nil)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: work))?.isEmpty == true)
        #expect(await Hands.onThread { Fence.check(folder: work, developer: developer, profile: "(version 1)(allow default)") } == false)
        // A fence that macOS cannot apply runs nothing.
        #expect(await Hands.onThread { Fence.check(folder: work, developer: developer, profile: "(version 1)(no such thing") } == false)
        let ran = await run("echo x > ran", profile: "(version 1)(no such thing")
        #expect(ran.outcome.code != 0 && !exists(work + "/ran"))
    }

    @Test func worksInItsFolder() async throws {
        let ran = await run("pwd; echo hi > a; cat a; mkdir d && cd d && echo there > b; cat <<E\nhere\nE\ncat <(echo sub); echo err >&2; printf '#!/bin/sh\\necho script\\n' > s; chmod +x s; ./s; env; exit 3")
        #expect(ran.outcome.code == 3 && ran.outcome.ending == .done, "\(ran.error)")
        #expect(ran.out.hasPrefix("\(work)\nhi\nhere\nsub\nscript\n"), "\(ran.out)")
        #expect(ran.error == "err\n")
        // Nothing of skymac's environment comes along.
        let names = Set(ran.out.split(separator: "\n").compactMap { $0.contains("=") ? String($0.prefix { $0 != "=" }) : nil })
        #expect(names.isSubset(of: ["PATH", "HOME", "TMPDIR", "LANG", Fence.marker, "PWD", "OLDPWD", "SHLVL", "_", "LOGNAME", "__CF_USER_TEXT_ENCODING"]), "\(names)")
        // The next one finds what the last one left.
        #expect(await run("cat d/b").out == "there\n")
        #expect(await run("cat; echo end").out == "end\n")
    }

    @Test func gitAndPythonWorkWhereTheToolsAreInstalled() async {
        let developer = await Fence.developer()
        if exists(developer + "/usr/bin/git") {
            let ran = await run("git init -q r && cd r && echo a > a && git add a && git -c user.name=t -c user.email=t@example.com commit -qm made && git log --format=%s")
            #expect(ran.out == "made\n", "\(ran.error)")
        }
        if exists(developer + "/usr/bin/python3") {
            let ran = await run("python3 -c 'import tempfile, subprocess; tempfile.NamedTemporaryFile(); print(subprocess.check_output([\"echo\", \"py\"]).decode(), end=\"\")'")
            #expect(ran.out == "py\n", "\(ran.error)")
        }
    }

    @Test func nothingOutsideIsReadWrittenOrSeen() async throws {
        for command in [
            "cat \(outside)/secret", "ls \(outside)", "stat \(outside)/secret", "cp -c \(outside)/secret c", "cd \(outside)", "ls /Users", "ls /Applications", "ls /Library",
            "ls /Volumes", "ls /private/tmp", "ls /tmp/", "ls /System/Volumes/Data", "ls /usr/local", "echo x > \(outside)/w", "mkdir \(outside)/d", "mv \(outside)/secret s",
            "rm \(outside)/secret", "ln -s \(outside)/secret l && cat l", "ln -s \(outside) od && echo x > od/n", "ln \(outside)/secret h && cat h", "cat ..//outside/secret",
        ] {
            let ran = await run(command)
            #expect(ran.outcome.code != 0 && !ran.out.contains("made-up-secret") && ran.error.lowercased().contains("not permitted"), "\(command): \(ran.error)")
        }
        #expect(try String(contentsOfFile: outside + "/secret", encoding: .utf8) == "made-up-secret")
        #expect(!exists(outside + "/w") && !exists(outside + "/d") && !exists(outside + "/n") && !exists(work + "/h"))
        // What is there and what is not cannot be told apart.
        let ran = await run("for p in secret nothing; do stat \(outside)/$p; mkdir \(outside)/$p; ls \(outside)/$p; [[ -e \(outside)/$p ]] && echo yes $p; done")
        let lines = ran.error.split(separator: "\n").map { $0.replacing("secret", with: "X").replacing("nothing", with: "X") }
        #expect(lines.count == 6 && Array(lines[0..<3]) == Array(lines[3..<6]) && ran.out.isEmpty, "\(ran.error)")
        // Only that it is refused: no name is read or printed.
        let home = await run("ls '\(NSHomeDirectory())' >/dev/null")
        #expect(home.outcome.code != 0 && home.error.contains("Operation not permitted"))
    }

    @Test func aFileThatMayOnlyBeReadCannotBeLinkedIn() async throws {
        let developer = base + "/tools"
        try FileManager.default.createDirectory(atPath: developer, withIntermediateDirectories: false)
        try Data("original".utf8).write(to: URL(filePath: developer + "/f"))
        let job = Fence.Job(command: "cat \(developer)/f; ln \(developer)/f x && echo changed > x", folder: work, developer: developer, seconds: 10)
        let outcome = await Hands.onThread { Fence.run(job, Fence.Handle()) }
        #expect(outcome.code != 0 && Hands.printed(outcome.out) == "original" && !exists(work + "/x"))
        #expect(try String(contentsOfFile: developer + "/f", encoding: .utf8) == "original")
    }

    /// As at quit and at the next start, from the folder alone.
    @Test func whatStillRunsIsEndedByItsFolder() async throws {
        let work = work
        let developer = await Fence.developer()
        let job = Fence.Job(command: "echo $$ > me; sleep 60", folder: work, developer: developer, seconds: 30)
        async let ran = Hands.onThread { Fence.run(job, Fence.Handle()) }
        for _ in 0..<300 where !exists(work + "/me") { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(100))
        let shell = try pid(in: "me")
        await Hands.onThread { Fence.endAll(in: work) }
        #expect(await ran.seconds < 20)
        #expect(await isGone(shell))
    }

    /// An app in a sandbox of its own that may read the folder, as after the person opened it there, is left alone.
    @Test func anotherSandboxThatMayReadTheFolderIsNotEnded() async throws {
        let other = Process()
        other.executableURL = URL(filePath: Fence.tool)
        other.arguments = ["-p", "(version 1)(allow default)(deny file-read* (literal \"\(base)\"))", "/bin/sleep", "30"]
        try other.run()
        defer { other.terminate() }
        try await Task.sleep(for: .milliseconds(300))
        let work = work
        await Hands.onThread { Fence.endAll(in: work) }
        #expect(other.isRunning && kill(other.processIdentifier, 0) == 0)
    }

    @Test func theFolderItselfCannotBeSwappedOrLocked() async {
        for command in ["mv $PWD $PWD.other", "rm -rf $PWD", "chmod 0 $PWD", "chflags uchg $PWD", "echo x > a && chmod +a 'everyone deny delete' a"] {
            #expect(await run(command).outcome.code != 0, "\(command)")
        }
        var info = stat()
        #expect(lstat(work, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR && info.st_mode & 0o700 == 0o700)
    }

    @Test func noConnectionAndNoSocket() async throws {
        let tcp = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(tcp) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        #expect(withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(tcp, $0, length) == 0 && listen(tcp, 4) == 0 && getsockname(tcp, $0, &length) == 0 }
        })
        _ = fcntl(tcp, F_SETFL, O_NONBLOCK)
        // A short path, since that of a socket has little room.
        let path = "/private/tmp/skymac-\(UUID().uuidString.prefix(8)).sock"
        let unix = socket(AF_UNIX, SOCK_STREAM, 0)
        defer {
            close(unix)
            unlink(path)
        }
        var name = sockaddr_un()
        name.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &name.sun_path) { $0.copyBytes(from: path.utf8) }
        #expect(withUnsafePointer(to: &name) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(unix, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0 && listen(unix, 4) == 0 }
        })
        _ = fcntl(unix, F_SETFL, O_NONBLOCK)
        let port = UInt16(bigEndian: address.sin_port)
        for command in [
            "nc -z -G 1 127.0.0.1 \(port)", "nc -z -G 1 localhost \(port)", "curl -sS -m 3 http://127.0.0.1:\(port)/", "echo | nc -w 1 -U \(path)",
            "zmodload zsh/net/tcp && ztcp 127.0.0.1 \(port)", "zmodload zsh/net/socket && zsocket \(path)", "zmodload zsh/net/tcp && ztcp -l 45123",
            "zmodload zsh/net/socket && zsocket -l own.sock", "nc -l 127.0.0.1 45124 & sleep 1; kill %1", "ping -c 1 -t 1 127.0.0.1",
        ] {
            let ran = await run(command)
            #expect(command.contains("nc -l") || ran.outcome.code != 0, "\(command): \(ran.out)")
        }
        #expect(accept(tcp, nil, nil) < 0 && accept(unix, nil, nil) < 0)
    }

    @Test func noSignalNoSetuidNoFenceInTheFenceAndNoOpening() async throws {
        let sleeper = Process()
        (sleeper.executableURL, sleeper.arguments) = (URL(filePath: "/bin/sleep"), ["60"])
        try sleeper.run()
        defer { sleeper.terminate() }
        let signal = await run("kill -TERM \(sleeper.processIdentifier)")
        #expect(signal.outcome.code != 0 && kill(sleeper.processIdentifier, 0) == 0 && sleeper.isRunning)
        var info = stat()
        #expect(stat("/bin/ps", &info) == 0 && info.st_mode & S_ISUID != 0)
        for command in ["/bin/ps", "/usr/bin/su -l", "sudo -n true"] {
            let ran = await run(command)
            #expect(ran.outcome.code != 0 && ran.error.contains("operation not permitted"), "\(command): \(ran.error)")
        }
        let nested = await run("/usr/bin/sandbox-exec -p '(version 1)(allow default)' /bin/echo escaped")
        #expect(nested.outcome.code != 0 && nested.out.isEmpty)
        // A made-up app, which would only leave a file and shows nothing.
        let app = work + "/Made.app/Contents"
        try FileManager.default.createDirectory(atPath: app + "/MacOS", withIntermediateDirectories: true)
        try Data("<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>CFBundleExecutable</key><string>made</string><key>CFBundleIdentifier</key><string>com.example.skymac.fencetest</string><key>CFBundlePackageType</key><string>APPL</string><key>LSBackgroundOnly</key><true/></dict></plist>".utf8)
            .write(to: URL(filePath: app + "/Info.plist"))
        try Data("#!/bin/sh\ntouch '\(outside)/opened'\n".utf8).write(to: URL(filePath: app + "/MacOS/made"))
        chmod(app + "/MacOS/made", 0o755)
        let opened = await run("open ./Made.app")
        #expect(opened.outcome.code != 0, "\(opened.error)")
        try await Task.sleep(for: .seconds(1))
        #expect(!exists(outside + "/opened"))
    }

    @Test func whatLeavesTheGroupIsEndedToo() async throws {
        // One in its own session, one that also drops its environment and its folder.
        let ran = await run(
            """
            /usr/bin/perl -MPOSIX -e 'if (fork) { exit 0 } POSIX::setsid(); if (fork) { exit 0 } open F, ">", "one"; print F $$; close F; sleep 60'
            /usr/bin/env -i /usr/bin/perl -MPOSIX -e 'my $w = $ENV{PWD} || "."; if (fork) { exit 0 } POSIX::setsid(); open F, ">", "two"; print F $$; close F; chdir "/"; sleep 60'
            sleep 60 & echo $! > three
            sleep 1
            """)
        #expect(ran.outcome.ending == .done && ran.outcome.seconds < 20, "\(ran.error)")
        for name in ["one", "two", "three"] { #expect(await isGone(try pid(in: name)), "\(name)") }
    }

    @Test func endedForTimeAndWhenAccessEnds() async throws {
        let long = await run("echo start; echo $$ > me; sleep 60", seconds: 1)
        #expect(long.outcome.ending == .time && long.out == "start\n" && long.outcome.seconds < 10)
        #expect(await isGone(try pid(in: "me")))
        let handle = Fence.Handle()
        Task {
            try? await Task.sleep(for: .seconds(1))
            handle.cancel()
        }
        let cut = await run("sleep 60", handle: handle)
        #expect(cut.outcome.ending == .access && cut.outcome.seconds < 10)
        #expect(await run("echo x > never", handle: handle).outcome.ending == .access && !exists(work + "/never"))
    }

    @Test func aFloodIsCut() async {
        let ran = await run("yes abcdefg", seconds: 2)
        #expect(ran.outcome.ending == .time && ran.outcome.out.total > 100_000)
        #expect(ran.outcome.out.head.count <= Fence.Printed.kept && ran.outcome.out.tail.count <= Fence.Printed.kept * 2)
        #expect(ran.out.count < Hands.mostPrinted + 100 && ran.out.hasPrefix("abcdefg\n") && ran.out.contains("bytes left out here"))
    }

    @Test func endedForSizeMemoryAndTooMany() async {
        var limits = Fence.Limits()
        limits.folder = 1_000_000
        let full = await run("for i in {1..40}; do head -c 100000 /dev/zero > f$i; sleep 0.1; done; sleep 30", limits: limits)
        #expect(full.outcome.ending == .size && full.outcome.seconds < 20)
        ShellFolder.remove(work)
        try? FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        limits = Fence.Limits()
        limits.fileBlocks = 200
        let file = await run("head -c 1000000 /dev/zero > big", limits: limits)
        #expect(file.outcome.ending == .size, "\(file.outcome)")
        limits = Fence.Limits()
        limits.processes = 5
        let many = await run("for i in {1..20}; do sleep 30 & done; wait", limits: limits)
        #expect(many.outcome.ending == .processes && many.outcome.seconds < 20)
        // Also while macOS warns about memory, which has a limit of its own.
        for pressure in [1, 2] {
            limits = Fence.Limits()
            limits.memory = 50_000_000
            limits.pressure = { pressure }
            let memory = await run("/usr/bin/perl -e '$x = \"a\" x 200_000_000; sleep 30'", limits: limits)
            #expect(memory.outcome.ending == .memory && memory.outcome.seconds < 20, "\(memory.outcome) \(memory.error)")
        }
        limits = Fence.Limits()
        limits.pressure = { 4 }
        #expect(await run("sleep 30", limits: limits).outcome.ending == .memory)
        // A command cannot raise what was set.
        #expect(await run("ulimit -n 1000 || echo no; ulimit -c; ulimit -n").out == "no\n0\n256\n")
        // The person's processes are bounded too, well below what macOS lets them have.
        var most = rlimit()
        getrlimit(RLIMIT_NPROC, &most)
        let ran = await run("ulimit -u 100000 || echo no; ulimit -u")
        #expect(ran.out.hasPrefix("no\n") && (ran.out.split(separator: "\n").last.flatMap { UInt64($0) } ?? .max) < most.rlim_cur, "\(ran.out)")
        // Also with a folder that takes long to measure, what is printed is read and the time is kept.
        let busy = await run("for i in {1..3000}; do : > m$i; done; yes abcdefg", seconds: 5)
        #expect(busy.outcome.ending == .time && busy.outcome.seconds < 15 && busy.outcome.out.total > 1_000_000, "\(busy.outcome.seconds) \(busy.outcome.out.total)")
    }

    @Test func aChainOfFoldersIsTooDeepToMeasureAndAStopEndsAMeasure() async throws {
        let root = base + "/deep"
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: false)
        // On a thread of its own: so deep a chain takes seconds.
        let found = await Hands.onThread {
            var here = open(root, O_RDONLY | O_DIRECTORY)
            for _ in 0...ShellFolder.deepest {
                _ = mkdirat(here, "d", 0o700)
                let next = openat(here, "d", O_RDONLY | O_DIRECTORY)
                close(here)
                here = next
            }
            close(here)
            var entered = 0
            let finished = ShellFolder.walk(root, entering: { _ in
                entered += 1
                return entered < 10
            }) { _, _, _ in true }
            let found = (ShellFolder.isOver(root, .max), finished, entered, ShellFolder.isOver(root, .max, files: 5), ShellFolder.isOver(root, .max, stop: { true }))
            ShellFolder.remove(root)
            return found
        }
        // Each is counted on the way down, before its bottom is reached.
        #expect(found.0 == true && !found.1 && found.2 == 10 && found.3 == true && found.4 == nil, "\(found)")
        #expect(!FileManager.default.fileExists(atPath: root))
    }

    @Test func whatWasMadeIsMarkedAndNoLinkIsFollowed() async throws {
        let ran = await run("mkdir -p d/e && echo x > d/e/f && chmod 400 d/e/f && ln -s \(outside)/secret l && mkdir shut && echo y > shut/g && chmod 0 shut && echo z > locked && chflags uchg locked")
        #expect(ran.outcome.code == 0, "\(ran.error)")
        func mark(_ path: String) -> String? {
            var value = [UInt8](repeating: 0, count: 100)
            let count = getxattr(path, ShellFolder.quarantineName, &value, value.count, 0, XATTR_NOFOLLOW)
            return count > 0 ? String(decoding: value[..<count], as: UTF8.self) : nil
        }
        for name in ["", "/d", "/d/e", "/d/e/f", "/l", "/shut", "/shut/g", "/locked"] { #expect(mark(work + name)?.hasPrefix("0081;") == true, "\(name)") }
        #expect(mark(outside + "/secret") == nil)
        var info = stat()
        #expect(lstat(work + "/d/e/f", &info) == 0 && info.st_mode & 0o777 == 0o400)
        // Deeper than a path can be.
        #expect(await run("/usr/bin/perl -e 'for (1..600) { mkdir q(aaaaaaaaaa); chdir q(aaaaaaaaaa) or die } symlink q(\(outside)), q(out) or die'").outcome.code == 0)
        ShellFolder.remove(work)
        #expect(!exists(work) && exists(outside + "/secret"))
    }

    @Test func holdsByAnySpellingAndLink() throws {
        try Data().write(to: URL(filePath: work + "/inside"))
        symlink(work, outside + "/way")
        symlink(outside + "/secret", work + "/back")
        for path in [work, work + "/inside", work + "/back", outside + "/way", outside + "/way/inside", outside + "/../work/inside", work.uppercased() + "/INSIDE"] {
            // Only where the disk ignores case is another case the same file.
            if path == work.uppercased() + "/INSIDE", !exists(path) { continue }
            #expect(ShellFolder.holds(work, path), "\(path)")
        }
        for path in [outside, outside + "/secret", base, "relative", "/"] { #expect(!ShellFolder.holds(work, path), "\(path)") }
    }
}
