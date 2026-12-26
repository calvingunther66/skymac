import Foundation
import Testing

@testable import SkymacApp
@testable import SkymacControl

/// Everything is made up and in a temporary folder. The real ~/.claude is not looked at, and Claude Code is not run.
@MainActor
struct SessionFilesTests {
    private let mac = MadeUpMac()

    @Test func onlyListedSessionsGoAndEveryByteComesBack() async throws {
        let files = mac.files()
        _ = await files.kept()
        let (id, other) = (UUID(), UUID())
        mac.session(id)
        mac.session(other)
        // The same id in another project.
        let elsewhere = mac.claude.appending(path: "projects/-another-project/\(mac.name(id)).jsonl")
        mac.put("theirs", at: elsewhere)
        let before = mac.tree()
        await files.began(mac.name(id))
        await files.ended(mac.name(id))
        await files.putAway()
        #expect(mac.tree() == before.filter { !$0.key.contains(mac.name(id)) || $0.key.contains("-another-project") })
        #expect(mac.text(elsewhere) == "theirs")
        let kept = await files.kept()
        #expect(kept.map(\.id) == [id])
        #expect(kept.first?.isEarlier == false)
        #expect(mac.mode(mac.store) == 0o700)
        #expect(mac.mode(mac.store.appending(path: mac.name(id))) == 0o600)
        #expect(!mac.holds("telltale", under: mac.store))
        #expect(await files.isThere(id))
        #expect(await files.giveBack(id) == .given)
        #expect(mac.tree() == before)
        // The archive stays until it is put away again.
        #expect(await files.kept().count == 1)
    }

    @Test(arguments: ["../x", "..", "projects", "", "00000000-0000-0000-0000-000000000000/../x"])
    func anIdThatIsNotAUUIDGoesNowhere(bad: String) async throws {
        let files = mac.files()
        _ = await files.kept()
        mac.put("mine", at: mac.project.appending(path: "x.jsonl"))
        mac.put("mine", at: mac.claude.appending(path: "projects/x.jsonl"))
        let before = mac.tree()
        await files.began(bad)
        await files.ended(bad)
        await files.putAway()
        #expect(mac.tree() == before)
        #expect(await files.kept().isEmpty)
    }

    @Test(arguments: ["transcript", "inside", "parent"])
    func aLinkGoesNowhere(link: String) async throws {
        let files = mac.files()
        _ = await files.kept()
        let id = UUID()
        mac.session(id)
        let outside = mac.root.appending(path: "outside")
        mac.put("not Claude Code's", at: outside.appending(path: "secret"))
        let manager = FileManager.default
        switch link {
        case "transcript":
            try manager.removeItem(at: mac.transcript(id))
            try manager.createSymbolicLink(at: mac.transcript(id), withDestinationURL: outside.appending(path: "secret"))
        case "inside":
            try manager.createSymbolicLink(at: mac.claude.appending(path: "file-history/\(mac.name(id))/link"), withDestinationURL: outside)
        default:
            try manager.removeItem(at: mac.claude.appending(path: "file-history"))
            try manager.createSymbolicLink(at: mac.claude.appending(path: "file-history"), withDestinationURL: outside)
        }
        let before = mac.tree()
        await files.began(mac.name(id))
        await files.ended(mac.name(id))
        await files.putAway()
        #expect(mac.tree() == before)
        #expect(mac.text(outside.appending(path: "secret")) == "not Claude Code's")
        #expect(await files.kept().isEmpty)
    }

    @Test func aSessionInUseAndAContinuedOneStay() async throws {
        let files = mac.files()
        _ = await files.kept()
        let (running, continued) = (UUID(), UUID())
        mac.session(running)
        mac.session(continued)
        await files.began(mac.name(running))
        await files.began(mac.name(continued))
        await files.ended(mac.name(continued))
        await files.putAway(keeping: mac.name(continued))
        #expect(mac.exists(mac.transcript(running)) && mac.exists(mac.transcript(continued)))
        // Not old enough.
        await files.putAway(idle: 600)
        #expect(mac.exists(mac.transcript(continued)))
        await files.putAway()
        #expect(mac.exists(mac.transcript(running)))
        #expect(!mac.exists(mac.transcript(continued)))
    }

    /// A pretend Claude Code, which names its session and then ends, or waits to be stopped.
    @Test(arguments: [false, true])
    func aStoppedAndAFailedRunArePutAway(isStopped: Bool) async throws {
        let id = UUID()
        mac.folders()
        let program = mac.root.appending(path: "pretend")
        mac.put(
            """
            #!/bin/sh
            cat > /dev/null
            echo telltale > '\(mac.transcript(id).path)'
            echo '{"type":"system","session_id":"\(mac.name(id))"}'
            \(isStopped ? "exec sleep 20" : "exit 1")
            """, at: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: program.path)
        let files = mac.files()
        let claude = ClaudeCode(folder: mac.work, helper: URL(filePath: "/usr/bin/false"), socket: "none", program: program.path)
        claude.sessions = files
        let run = Task { try await claude.run("hello", id: "test", continuing: nil) }
        if isStopped {
            for _ in 0..<500 where claude.latestSession == nil { try await Task.sleep(for: .milliseconds(20)) }
            claude.stop()
        }
        await #expect(throws: (any Error).self) { _ = try await run.value }
        #expect(claude.latestSession == mac.name(id))
        await files.putAway()
        #expect(!mac.exists(mac.transcript(id)))
        #expect(await files.kept().map(\.id) == [id])
    }

    /// Ask, clear, ask: the next request begins a new conversation, and does not go on with the cleared one.
    @Test func aClearedConversationIsNotGoneOnWith() async throws {
        mac.folders()
        let program = mac.root.appending(path: "pretend")
        let resumed = mac.root.appending(path: "resumed")
        mac.put(
            """
            #!/bin/sh
            cat > /dev/null
            id=
            while [ $# -gt 0 ]; do [ "$1" = --resume ] && id=$2; shift; done
            echo "resume:$id" >> '\(resumed.path)'
            if [ -z "$id" ]; then id=$(uuidgen | tr A-F a-f); elif [ ! -f '\(mac.project.path)'/$id.jsonl ]; then echo 'No conversation found' >&2; exit 1; fi
            echo telltale >> '\(mac.project.path)'/$id.jsonl
            echo '{"type":"result","result":"Done","session_id":"'$id'","is_error":false}'
            """, at: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: program.path)
        let files = mac.files()
        let folder = FileManager.default.temporaryDirectory.appending(path: "skymac-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: folder) }
        let work = mac.work
        let agent = try Agent(
            name: "test", folder: folder, ask: { _ in false }, dismiss: {},
            brain: { _, _ in ClaudeCode(folder: work, helper: URL(filePath: "/usr/bin/false"), socket: "none", program: program.path) },
            voice: PretendVoice(), ears: PretendEars().ears)
        defer { agent.close() }
        agent.hands.startTap = { true }
        agent.sessions = files
        func ask(_ words: String) async throws {
            agent.ask(words, speaking: false, typed: true)
            for _ in 0..<500 where agent.current != nil { try await Task.sleep(for: .milliseconds(20)) }
            try #require(agent.current == nil)
        }
        try await ask("remember the tent")
        try await ask("and its price")
        await files.clear()
        await agent.forgetRemoved()
        try await ask("what was it")
        // Also when only the next request learns of it.
        await files.clear()
        try await ask("once more")
        let lines = try #require(mac.text(resumed)).split(separator: "\n").map(String.init)
        #expect(lines.count == 4)
        #expect(lines.map { $0 == "resume:" } == [true, false, true, true])
    }

    @Test func aRestartPicksUpWhatWasLeft() async throws {
        let id = UUID()
        let first = mac.files()
        _ = await first.kept()
        mac.session(id)
        let before = mac.tree()
        await first.began(mac.name(id))
        // It quits with the run alive. The next launch knows the id.
        let second = mac.files()
        await second.putAway()
        #expect(!mac.exists(mac.transcript(id)))
        // As if it had stopped while the originals were being removed.
        let history = mac.claude.appending(path: "file-history/\(mac.name(id))/a@v1")
        mac.put("telltale history", at: history)
        await mac.files().putAway()
        #expect(!mac.exists(history))
        #expect(await second.giveBack(id) == .given)
        #expect(mac.tree() == before)
    }

    @Test func aLeftoverThatIsNotInTheArchiveStays() async throws {
        let id = try await mac.putAway()
        let history = mac.claude.appending(path: "file-history/\(mac.name(id))/a@v1")
        mac.put("something else", at: history)
        await mac.files().putAway()
        #expect(mac.text(history) == "something else")
    }

    @Test(arguments: [Fault.throwing, .full, .damaged])
    func aBadWriteNeverLosesTheOriginals(fault: Fault) async throws {
        let disk = Disk()
        let files = mac.files(disk: disk)
        _ = await files.kept()
        let id = UUID()
        mac.session(id)
        let before = mac.tree()
        await files.began(mac.name(id))
        await files.ended(mac.name(id))
        disk.fault = fault
        await files.putAway()
        #expect(mac.tree() == before)
        #expect(await files.kept().isEmpty)
        // And an archive that is there is not replaced by one.
        disk.fault = nil
        await files.putAway()
        #expect(await files.giveBack(id) == .given)
        mac.append(" more", to: mac.transcript(id))
        let archive = try Data(contentsOf: mac.store.appending(path: mac.name(id)))
        disk.fault = fault
        await files.putAway()
        #expect(mac.text(mac.transcript(id)) == "telltale transcript more")
        #expect(try Data(contentsOf: mac.store.appending(path: mac.name(id))) == archive)
    }

    @Test func aDamagedArchiveGivesNothingAndRemovesNothing() async throws {
        let id = try await mac.putAway()
        let archive = mac.store.appending(path: mac.name(id))
        var data = try Data(contentsOf: archive)
        data = data.prefix(data.count / 2)
        try data.write(to: archive)
        let history = mac.claude.appending(path: "file-history/\(mac.name(id))/a@v1")
        mac.put("telltale history", at: history)
        let before = mac.tree()
        let files = mac.files()
        await files.putAway()
        #expect(await files.giveBack(id) == .damaged)
        #expect(mac.tree() == before)
    }

    @Test func aRewrittenTranscriptIsPutAwayAndWhatWasKeptIsSetAside() async throws {
        let id = try await mac.putAway()
        let files = mac.files()
        #expect(await files.giveBack(id) == .given)
        let archive = try Data(contentsOf: mac.store.appending(path: mac.name(id)))
        mac.put("new", at: mac.transcript(id))
        await files.putAway()
        #expect(!mac.exists(mac.transcript(id)))
        let aside = try #require(mac.stored().first { $0.hasPrefix(mac.name(id) + ".old-") })
        #expect(try Data(contentsOf: mac.store.appending(path: aside)) == archive)
        #expect(await files.isSealed(to: .locked))
        // The switch reaches the one set aside too.
        let turned = await files.reseal(to: .open) { Journal.Entry.Sealed(key: .open, secret: $0.secret, box: $0.box) }
        #expect(turned)
        #expect(await files.isSealed(to: .locked) == false)
        #expect(await files.giveBack(id) == .given)
        #expect(mac.text(mac.transcript(id)) == "new")
        await files.remove(id)
        #expect(!mac.stored().contains { $0.hasPrefix(mac.name(id)) })
    }

    @Test func removingAGivenBackConversationRemovesItForGood() async throws {
        let id = try await mac.putAway()
        let files = mac.files()
        #expect(await files.giveBack(id) == .given)
        mac.append(" more", to: mac.transcript(id))
        await files.began(mac.name(id))
        #expect(await files.remove(id) == false)
        #expect(mac.exists(mac.transcript(id)))
        await files.ended(mac.name(id))
        #expect(await files.remove(id))
        #expect(!mac.tree().keys.contains { $0.contains(mac.name(id)) })
        await files.putAway()
        #expect(await files.kept().isEmpty)
    }

    @Test func whatCannotBeRemovedYetIsNeverPutAwayAgain() async throws {
        let id = try await mac.putAway()
        let files = mac.files()
        #expect(await files.giveBack(id) == .given)
        let link = mac.claude.appending(path: "file-history/\(mac.name(id))/link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: mac.root)
        #expect(await files.remove(id))
        #expect(mac.exists(mac.transcript(id)))
        await mac.files().putAway()
        #expect(mac.stored() == ["list.json"])
        try FileManager.default.removeItem(at: link)
        await mac.files().putAway()
        #expect(!mac.exists(mac.transcript(id)))
    }

    @Test func whatACrashLeftHalfWrittenGoesAtTheNextLaunch() async throws {
        let id = try await mac.putAway()
        mac.put("telltale", at: mac.store.appending(path: ".back-left"))
        _ = await mac.files().kept()
        #expect(mac.stored().sorted() == [mac.name(id), "list.json"].sorted())
    }

    @Test func givingBackNeverOverwrites() async throws {
        let id = try await mac.putAway()
        let history = mac.claude.appending(path: "file-history/\(mac.name(id))/a@v1")
        mac.put("in the way", at: history)
        let before = mac.tree()
        #expect(await mac.files().giveBack(id) == .occupied)
        #expect(mac.tree() == before)
    }

    @Test(arguments: [Fault.throwing, .full, .damaged])
    func aGivingBackThatFailsLeavesNothingHalfDone(fault: Fault) async throws {
        let id = try await mac.putAway()
        let disk = Disk()
        let files = mac.files(disk: disk)
        disk.fault = fault
        #expect(await files.giveBack(id) == .failed)
        #expect(!mac.stored().contains { $0.hasPrefix(".") })
        #expect(!mac.exists(mac.transcript(id)))
        disk.fault = nil
        #expect(await files.giveBack(id) == .given)
        #expect(mac.text(mac.transcript(id)) == "telltale transcript")
    }

    @Test func aLockedKeyGivesNothingBack() async throws {
        let id = try await mac.putAway()
        let before = mac.tree()
        mac.seal.isOpen = false
        #expect(await mac.files().giveBack(id) == .locked)
        #expect(mac.tree() == before)
    }

    @Test func nothingIsRemovedWhileNothingCanBeSealed() async throws {
        let files = mac.files()
        _ = await files.kept()
        let id = UUID()
        mac.session(id)
        let before = mac.tree()
        mac.seal.isBroken = true
        await files.began(mac.name(id))
        await files.ended(mac.name(id))
        await files.putAway()
        #expect(mac.tree() == before)
    }

    @Test func earlierConversationsAreTakenInOnce() async throws {
        let (earlier, later) = (UUID(), UUID())
        mac.session(earlier)
        mac.put("notes", at: mac.project.appending(path: "notes.jsonl"))
        let files = mac.files()
        await files.putAway()
        #expect(!mac.exists(mac.transcript(earlier)))
        #expect(mac.exists(mac.project.appending(path: "notes.jsonl")))
        #expect(await files.kept().map(\.isEarlier) == [true])
        // No entry holds it, and it stays until the person removes it.
        await files.prune(keeping: [])
        #expect(await files.kept().map(\.id) == [earlier])
        // What turns up later without having been listed is not skymac's to take.
        mac.session(later)
        await mac.files().putAway()
        #expect(mac.exists(mac.transcript(later)))
        await files.remove(earlier)
        #expect(await files.kept().isEmpty)
        #expect(await files.isThere(earlier) == false)
    }

    @Test func withoutTheProjectFolderNothingHappens() async throws {
        let id = UUID()
        let history = mac.claude.appending(path: "file-history/\(mac.name(id))/a@v1")
        mac.put("telltale", at: history)
        let files = mac.files()
        await files.began(mac.name(id))
        await files.ended(mac.name(id))
        await files.putAway()
        #expect(mac.exists(history))
    }

    @Test func anArchiveGoesWithItsLastEntry() async throws {
        let id = try await mac.putAway()
        let files = mac.files()
        await files.prune(keeping: [id])
        #expect(await files.kept().count == 1)
        await files.prune(keeping: [])
        #expect(await files.kept().isEmpty)
    }

    @Test func theSwitchSealsOnlyTheSmallKeyAnew() async throws {
        let id = try await mac.putAway()
        let files = mac.files()
        let refused = await files.reseal(to: .open) { _ in nil }
        #expect(!refused)
        let turned = await files.reseal(to: .open) { Journal.Entry.Sealed(key: .open, secret: $0.secret, box: $0.box) }
        #expect(turned)
        #expect(await files.giveBack(id) == .given)
    }

    @Test func theProjectsNameIsMadeFromItsPath() {
        let name = SessionFiles.project(URL(filePath: "/no-such/Application Support/io.github.x/claude"))
        #expect(name == "-no-such-Application-Support-io-github-x-claude")
    }
}

enum Fault: Sendable {
    /// Nothing is written.
    case throwing
    /// Half of it is, and then there is no room.
    case full
    /// It is written wrong, and nothing says so.
    case damaged
}

private final class Disk: @unchecked Sendable {
    var fault: Fault?

    func write(_ data: Data, _ url: URL) throws {
        switch fault {
        case nil: try SessionFiles.write(data, url)
        case .throwing: throw CocoaError(.fileWriteUnknown)
        case .full:
            try SessionFiles.write(data.prefix(data.count / 2), url)
            throw CocoaError(.fileWriteOutOfSpace)
        case .damaged:
            var wrong = data
            wrong[wrong.count / 2] ^= 1
            try SessionFiles.write(wrong, url)
        }
    }
}

/// Seals nothing: it only remembers whether it is open.
@MainActor
private final class PretendSeal: SessionSeal {
    var isOpen = true
    var isBroken = false

    func seal(_ data: Data) throws -> Journal.Entry.Sealed {
        if isBroken { throw CocoaError(.fileWriteUnknown) }
        return Journal.Entry.Sealed(key: .locked, secret: Data(), box: Data(data.map { $0 ^ 0x5a }))
    }

    func open(_ sealed: Journal.Entry.Sealed) -> Data? { isOpen ? Data(sealed.box.map { $0 ^ 0x5a }) : nil }
}

/// A Claude Code folder and skymac's own, both made up.
@MainActor
private final class MadeUpMac {
    let root = FileManager.default.temporaryDirectory.appending(path: "skymac-sessions-\(UUID().uuidString)")
    let seal = PretendSeal()
    var claude: URL { root.appending(path: ".claude") }
    var work: URL { root.appending(path: "Application Support/skymac/claude") }
    var store: URL { root.appending(path: "Application Support/skymac/sessions") }
    var project: URL { claude.appending(path: "projects/\(SessionFiles.project(work))") }

    init() { try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true) }

    isolated deinit { try? FileManager.default.removeItem(at: root) }

    func files(disk: Disk? = nil) -> SessionFiles {
        let put: SessionFiles.Writer = if let disk { { try disk.write($0, $1) } } else { SessionFiles.write }
        return SessionFiles(claude: claude, work: work, store: store, seal: seal, put: put)
    }

    func name(_ id: UUID) -> String { id.uuidString.lowercased() }

    func transcript(_ id: UUID) -> URL { project.appending(path: "\(name(id)).jsonl") }

    func folders() {
        for path in [project, claude.appending(path: "file-history"), claude.appending(path: "session-env")] {
            try? FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        }
    }

    /// All four places of a session, with a folder in a folder and an empty one.
    func session(_ id: UUID) {
        folders()
        put("telltale transcript", at: transcript(id))
        put("telltale subagent", at: project.appending(path: "\(name(id))/subagents/one.jsonl"))
        put("telltale history", at: claude.appending(path: "file-history/\(name(id))/a@v1"))
        try? FileManager.default.createDirectory(at: claude.appending(path: "session-env/\(name(id))"), withIntermediateDirectories: true)
    }

    /// A session that was made, and then put away.
    func putAway() async throws -> UUID {
        let files = files()
        _ = await files.kept()
        let id = UUID()
        session(id)
        await files.began(name(id))
        await files.ended(name(id))
        await files.putAway()
        try #require(!exists(transcript(id)))
        return id
    }

    func put(_ text: String, at url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: url)
    }

    func append(_ text: String, to url: URL) { put((self.text(url) ?? "") + text, at: url) }

    func text(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    func mode(_ url: URL) -> Int? { (try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int }

    /// The names in skymac's folder.
    func stored() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: store.path)) ?? [] }

    /// Every path of Claude Code's folder, with its bytes and permissions.
    func tree() -> [String: String] {
        var all: [String: String] = [:]
        for path in (try? FileManager.default.subpathsOfDirectory(atPath: claude.path)) ?? [] {
            let url = claude.appending(path: path)
            all[path] = "\(mode(url) ?? 0) \((try? Data(contentsOf: url))?.base64EncodedString() ?? "")"
        }
        return all
    }

    func holds(_ words: String, under folder: URL) -> Bool {
        ((try? FileManager.default.subpathsOfDirectory(atPath: folder.path)) ?? []).contains {
            (try? Data(contentsOf: folder.appending(path: $0)))?.range(of: Data(words.utf8)) != nil
        }
    }
}
