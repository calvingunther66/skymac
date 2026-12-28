import AppKit
import CryptoKit
import Foundation
import LocalAuthentication
import Synchronization
import SkymacMemory
import Testing

@testable import SkymacApp
@testable import SkymacControl
@testable import SkymacCore

/// Temporary folders, made-up data, keys in plain memory and a pretend Touch ID. No real prompt is ever raised.
@MainActor
@Suite final class JournalTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "skymac-\(UUID().uuidString.prefix(8))")
    private let suiteName = "skymac-journal-test-\(UUID().uuidString)"
    private lazy var defaults = UserDefaults(suiteName: suiteName)!
    private let touch = PretendTouch()
    private let center = NotificationCenter()
    /// Whether skymac is in front, as the lock is told.
    private var isFront = true
    private var file: URL { folder.appending(path: "requests.jsonl") }

    isolated deinit {
        try? FileManager.default.removeItem(at: folder)
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
    }

    private func journal(keys: any DetailKeys = SoftKeys(), lifetime: Duration = .seconds(120)) -> Journal {
        let lock = DetailLock(
            folder: folder, authenticator: touch, keys: keys, defaults: defaults, lifetime: lifetime, workspace: center, everywhere: center,
            app: center, isFront: { self.isFront })
        return Journal(file: file, details: lock, defaults: defaults)
    }

    private func entry(_ ended: Date = .now) -> Journal.Entry {
        Journal.Entry(
            id: UUID(), started: ended.addingTimeInterval(-2), ended: ended, origin: .typed, by: .claude, rule: nil, model: nil, ending: .done,
            sealed: nil, steps: [:], apps: [], refusals: [], approvals: [], skills: [], tokens: nil)
    }

    private let secret = Details(words: "TELLTALE-WORDS", steps: [Details.Step(kind: "press", name: "TELLTALE-NAME", app: "Mail")])

    private var written: String { (try? String(contentsOf: file, encoding: .utf8)) ?? "" }
    private var keyFiles: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".key") }.sorted()
    }

    private func until(_ isTrue: @MainActor () -> Bool) async throws {
        for _ in 0..<500 where !isTrue() { try await Task.sleep(for: .milliseconds(10)) }
        try #require(isTrue())
    }

    // MARK: The lock

    @Test func detailsAreSealedAndOpenForOneVisit() async throws {
        let journal = self.journal()
        journal.add(entry(), details: secret)
        journal.flush()
        let kept = try #require(journal.entries.first)
        #expect(kept.sealed?.key == .locked)
        #expect(!written.isEmpty && !written.contains("TELLTALE"))
        #expect(journal.details.details(of: kept) == nil && touch.asked == 0)
        #expect(await journal.details.unlock())
        #expect(journal.details.details(of: kept) == secret)
        #expect(await journal.details.unlock())
        #expect(touch.asked == 1)
        journal.details.lock()
        #expect(journal.details.state == .locked && journal.details.details(of: kept) == nil)
        #expect(await journal.details.unlock())
        #expect(touch.asked == 2)
        // One context for each, never used again.
        #expect(touch.contexts[0] !== touch.contexts[1])
    }

    @Test func wordsAreOneShortLine() async throws {
        let journal = self.journal()
        journal.add(entry(), details: Details(words: "one\ntwo " + String(repeating: "x", count: 400), steps: []))
        #expect(await journal.details.unlock())
        let words = try #require(journal.details.details(of: journal.entries[0])?.words)
        #expect(words.hasPrefix("one two ") && words.count == 200)
    }

    @Test func aRefusedCancelledOrFailedUnlockOpensNothing() async throws {
        let journal = self.journal()
        journal.add(entry(), details: secret)
        touch.answer = false
        #expect(await journal.details.unlock() == false)
        #expect(journal.details.state == .locked && journal.details.details(of: journal.entries[0]) == nil)
        // The page is left while the question is up, and a yes comes late.
        touch.waits = true
        let late = Task { await journal.details.unlock() }
        try await until { self.touch.isWaiting }
        #expect(journal.details.state == .asking)
        // Never twice at once.
        #expect(await journal.details.unlock() == false)
        #expect(touch.asked == 2)
        journal.details.lock()
        touch.say(true)
        #expect(await late.value == false)
        #expect(journal.details.state == .locked && journal.details.details(of: journal.entries[0]) == nil)
    }

    @Test func theEndOfAVisitLocks() async throws {
        let journal = self.journal()
        let causes: [Notification.Name] = [
            NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification,
            Notification.Name("com.apple.screenIsLocked"), NSApplication.didResignActiveNotification,
        ]
        for cause in causes {
            #expect(await journal.details.unlock())
            center.post(name: cause, object: nil)
            try await until { journal.details.state == .locked }
        }
        // The question itself may take the front.
        touch.waits = true
        let asked = Task { await journal.details.unlock() }
        try await until { self.touch.isWaiting }
        center.post(name: NSApplication.didResignActiveNotification, object: nil)
        touch.say(true)
        #expect(await asked.value)
    }

    @Test func itLocksByItselfAfterATime() async throws {
        let journal = self.journal(lifetime: .milliseconds(50))
        #expect(await journal.details.unlock())
        try await until { journal.details.state == .locked }
    }

    // MARK: The switch

    @Test func theSwitchGoesBothWays() async throws {
        let journal = self.journal()
        journal.add(entry(), details: secret)
        touch.answer = false
        #expect(await journal.setShowsFreely(true) == false)
        #expect(!journal.details.showsFreely && journal.entries[0].sealed?.key == .locked)
        #expect(!defaults.bool(forKey: DetailLock.showsFreelyKey) && !keyFiles.contains("details-open.key"))

        touch.answer = true
        #expect(await journal.setShowsFreely(true))
        journal.flush()
        #expect(journal.details.showsFreely && journal.details.state == .open && journal.entries[0].sealed?.key == .open)
        #expect(!written.contains("TELLTALE"))
        #expect(journal.details.details(of: journal.entries[0]) == secret)
        journal.add(entry(), details: secret)
        #expect(journal.entries.allSatisfy { $0.sealed?.key == .open })

        let later = self.journal()
        await later.load()
        let asked = touch.asked
        #expect(later.details.showsFreely && later.details.details(of: later.entries[0]) == secret)

        #expect(await later.setShowsFreely(false))
        #expect(touch.asked == asked && later.entries.allSatisfy { $0.sealed?.key == .locked })
        #expect(later.details.state == .locked && later.details.details(of: later.entries[0]) == nil)
        #expect(!keyFiles.contains("details-open.key"))
    }

    @Test func aSwitchStoppedHalfwayLeavesEveryEntryReadable() async throws {
        let journal = self.journal()
        journal.add(entry(), details: secret)
        #expect(await journal.setShowsFreely(true))
        journal.flush()
        // As if it had stopped with the entries resealed and the switch not stored.
        defaults.set(false, forKey: DetailLock.showsFreelyKey)
        let later = self.journal()
        #expect(!later.details.showsFreely)
        await later.load()
        later.flush()
        #expect(later.entries.first?.sealed?.key == .locked && !keyFiles.contains("details-open.key"))
        #expect(await later.details.unlock())
        #expect(later.details.details(of: later.entries[0]) == secret)
    }

    @Test func flippingTheDefaultOpensNothing() async throws {
        let journal = self.journal()
        journal.add(entry(), details: secret)
        journal.flush()
        defaults.set(true, forKey: DetailLock.showsFreelyKey)
        let later = self.journal()
        await later.load()
        #expect(!later.details.showsFreely && later.details.state == .locked)
        later.add(entry(), details: secret)
        #expect(later.entries.allSatisfy { $0.sealed?.key == .locked && later.details.details(of: $0) == nil })
        #expect(touch.asked == 0)
    }

    // MARK: When something is wrong

    @Test func aMissingKeyLosesTheOldDetailsOnly() async throws {
        let journal = self.journal()
        journal.add(entry(.now.addingTimeInterval(-60)), details: secret)
        try FileManager.default.removeItem(at: folder.appending(path: "details-locked.key"))
        journal.add(entry(), details: secret)
        #expect(await journal.details.unlock())
        #expect(journal.entries.count == 2)
        #expect(journal.details.details(of: journal.entries[0]) == secret)
        #expect(journal.details.details(of: journal.entries[1]) == nil)
    }

    @Test func withoutKeysTheEntryIsKeptWithoutDetails() throws {
        let journal = self.journal(keys: NoKeys())
        journal.add(entry(), details: secret)
        journal.flush()
        #expect(journal.entries.count == 1 && journal.entries[0].sealed == nil)
        #expect(journal.details.state == .unavailable)
        #expect(!written.isEmpty && !written.contains("TELLTALE"))
    }

    // MARK: The file

    @Test func oldEntriesGoAndNoneForTheirNumber() async throws {
        let now = Date.now
        let entries = [entry(now.addingTimeInterval(-31 * 86_400))] + (0..<20_000).map { entry(now.addingTimeInterval(Double(-$0))) }
        let encoder = JSONEncoder()
        let lines = try entries.map { String(decoding: try encoder.encode($0), as: UTF8.self) }
        try Journal.write(Data(lines.joined(separator: "\n").utf8), to: file)
        let journal = self.journal()
        await journal.load()
        #expect(journal.entries.count == 20_000)
        #expect(journal.entries.first?.id == entries[1].id)
        #expect(!journal.entries.contains { $0.id == entries[0].id })
    }

    @Test func theLengthIsKeptAndActsAtOnce() async throws {
        #expect(Journal.days(nil) == 30 && Journal.days(12) == 30 && Journal.days("7") == 30 && Journal.days(0) == 0)
        let journal = self.journal()
        journal.add(entry(.now.addingTimeInterval(-10 * 86_400)), details: secret)
        await journal.setKeeps(0)
        #expect(journal.entries.count == 1 && self.journal().keepsDays == 0)
        await journal.setKeeps(7)
        #expect(journal.entries.isEmpty)
    }

    private func sessionFiles(_ journal: Journal) -> SessionFiles {
        let files = SessionFiles(
            claude: folder.appending(path: "claude-home"), work: folder.appending(path: "work"), store: folder.appending(path: "sessions"),
            seal: journal.details)
        journal.sessions = files
        return files
    }

    /// A conversation in a made-up Claude Code folder, put away under the journal's lock.
    private func conversation(_ journal: Journal, earlier: Bool) async throws -> (files: SessionFiles, id: UUID) {
        let files = sessionFiles(journal)
        let id = UUID()
        let name = id.uuidString.lowercased()
        let project = folder.appending(path: "claude-home/projects/\(SessionFiles.project(folder.appending(path: "work")))")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        // What is there at the first look is an earlier one.
        if !earlier { _ = await files.kept() }
        try Data("made up".utf8).write(to: project.appending(path: "\(name).jsonl"))
        if !earlier {
            await files.began(name)
            await files.ended(name)
        }
        await files.putAway()
        #expect(await files.kept().contains { $0.id == id })
        return (files, id)
    }

    @Test func theSwitchTakesTheConversationsAlong() async throws {
        let journal = self.journal()
        #expect(await journal.setShowsFreely(true))
        let (files, id) = try await conversation(journal, earlier: true)
        #expect(await files.isSealed(to: .open))
        #expect(await journal.setShowsFreely(false))
        #expect(await files.isSealed(to: .open) == false)
        #expect(!keyFiles.contains("details-open.key"))
        #expect(await journal.details.unlock())
        #expect(await files.giveBack(id) == .given)
    }

    @Test func aSwitchStoppedHalfwayKeepsTheKeyOfAConversation() async throws {
        let journal = self.journal()
        #expect(await journal.setShowsFreely(true))
        let (_, id) = try await conversation(journal, earlier: true)
        defaults.set(false, forKey: DetailLock.showsFreelyKey)
        let later = self.journal()
        let files = sessionFiles(later)
        await later.load()
        #expect(await later.details.unlock())
        #expect(await files.giveBack(id) == .given)
    }

    @Test func clearRemovesTheConversationsButNotEarlierOnes() async throws {
        let journal = self.journal()
        let (_, earlier) = try await conversation(journal, earlier: true)
        let (_, own) = try await conversation(journal, earlier: false)
        await journal.clear()
        let left = await journal.sessions?.kept().map(\.id)
        #expect(left == [earlier] && !(left ?? []).contains(own))
        #expect(keyFiles == ["details-locked.key"])
        _ = await journal.sessions?.remove(earlier)
        await journal.clear()
        #expect(keyFiles.isEmpty)
    }

    @Test func deleteAllDataLeavesNoEntryNoConversationAndNoKey() async throws {
        let journal = self.journal()
        let (files, _) = try await conversation(journal, earlier: true)
        _ = try await conversation(journal, earlier: false)
        journal.add(entry(), details: secret)
        await journal.deleteEverything()
        #expect(journal.entries.isEmpty && !FileManager.default.fileExists(atPath: file.path))
        #expect(await files.kept().isEmpty)
        #expect(keyFiles.isEmpty)
    }

    @Test func aKeyThatFailsOnceIsSetAsideAndStillOpens() async throws {
        let keys = FlakyKeys()
        let journal = self.journal(keys: keys)
        journal.add(entry(), details: secret)
        keys.failsOnce = true
        journal.add(entry(), details: secret)
        let kept = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("details-locked.key") }
        #expect(kept.count == 2 && kept.contains { $0.hasPrefix("details-locked.key.old-") })
        #expect(await journal.details.unlock())
        for entry in journal.entries { #expect(journal.details.details(of: entry) == secret) }
        journal.details.lock()
        // Turning the switch takes both along, and Clear Activity removes the old key with the new.
        #expect(await journal.setShowsFreely(true))
        #expect(journal.entries.allSatisfy { $0.sealed?.key == .open })
        await journal.clear()
        #expect(try !FileManager.default.contentsOfDirectory(atPath: folder.path).contains { $0.hasPrefix("details-locked.key") })
    }

    @Test func aKeyThatCannotBeReadIsNotWrittenOver() async throws {
        let journal = self.journal()
        journal.add(entry(), details: secret)
        let key = folder.appending(path: "details-locked.key")
        let before = try Data(contentsOf: key)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: key.path)
        journal.add(entry(), details: secret)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: key.path)
        #expect(journal.entries.count == 2 && journal.entries.count { $0.sealed == nil } == 1)
        #expect(try Data(contentsOf: key) == before)
    }

    @Test func halfWrittenCopiesAreRemoved() async throws {
        let journal = self.journal()
        journal.add(entry(), details: secret)
        journal.flush()
        let left = [".requests.jsonl.\(UUID().uuidString)", ".details-locked.key.\(UUID().uuidString)"].map { folder.appending(path: $0) }
        for url in left { try Data("left over".utf8).write(to: url) }
        await self.journal().load()
        #expect(left.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        for url in left { try Data("left over".utf8).write(to: url) }
        await journal.clear()
        #expect(left.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
    }

    @Test func whatComesInWhileTheSwitchTurnsOnIsNotLeftLocked() async throws {
        let journal = self.journal()
        journal.add(entry(), details: secret)
        // A conversation, whose resealing is where the request ends.
        let id = UUID().uuidString.lowercased()
        let project = folder.appending(path: "claude-home/projects/\(SessionFiles.project(folder.appending(path: "work")))")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try Data("made up".utf8).write(to: project.appending(path: "\(id).jsonl"))
        let (late, words) = (entry(), secret)
        let isTurning = Mutex(false)
        let files = SessionFiles(
            claude: folder.appending(path: "claude-home"), work: folder.appending(path: "work"), store: folder.appending(path: "sessions"),
            seal: journal.details,
            put: { data, url in
                // The second writing of an archive is the resealing. The main actor waits for it, so it is free.
                if url.lastPathComponent.hasPrefix(".new-"), isTurning.withLock({ $0 }) {
                    isTurning.withLock { $0 = false }
                    DispatchQueue.main.sync { MainActor.assumeIsolated { journal.add(late, details: words) } }
                }
                try SessionFiles.write(data, url)
            })
        journal.sessions = files
        await files.putAway()
        isTurning.withLock { $0 = true }
        #expect(await journal.setShowsFreely(true))
        #expect(journal.entries.count == 2 && journal.entries.allSatisfy { $0.sealed?.key == .open })
    }

    @Test func givingBackAsksAgainWhileTheSwitchIsOff() async throws {
        let journal = self.journal()
        #expect(await journal.details.unlock())
        #expect(await journal.details.unlockAnew())
        #expect(touch.asked == 2)
        touch.answer = false
        #expect(await journal.details.unlockAnew() == false)
        #expect(journal.details.state == .locked)
        touch.answer = true
        #expect(await journal.setShowsFreely(true))
        #expect(await journal.details.unlockAnew())
        #expect(touch.asked == 4)
    }

    @Test func leavingWhileTheQuestionIsUpOpensNothing() async throws {
        let journal = self.journal()
        touch.waits = true
        let asked = Task { await journal.details.unlock() }
        try await until { self.touch.isWaiting }
        isFront = false
        center.post(name: NSApplication.didResignActiveNotification, object: nil)
        // It is heard on the main queue.
        try await Task.sleep(for: .milliseconds(50))
        touch.say(true)
        #expect(await asked.value == false)
        #expect(journal.details.state == .locked)
    }

    @Test func aBrokenLineIsSkipped() async throws {
        let good = entry()
        let line = String(decoding: try JSONEncoder().encode(good), as: UTF8.self)
        try Journal.write(Data("not json\n\(line)\n{\"id\":".utf8), to: file)
        let journal = self.journal()
        await journal.load()
        #expect(journal.entries == [good])
    }

    @Test func onlyThisPersonCanReadTheFiles() throws {
        let journal = self.journal()
        journal.add(entry(), details: secret)
        journal.flush()
        func rights(_ url: URL) throws -> Int? { try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int }
        #expect(try rights(folder) == 0o700)
        #expect(try rights(file) == 0o600)
        #expect(try rights(folder.appending(path: "details-locked.key")) == 0o600)
    }

    @Test func clearRemovesTheEntriesAndBothKeys() async throws {
        let journal = self.journal()
        journal.add(entry(), details: secret)
        #expect(await journal.setShowsFreely(true))
        journal.add(entry(), details: secret)
        await journal.clear()
        journal.flush()
        #expect(journal.entries.isEmpty && !journal.details.showsFreely && journal.details.state == .locked)
        #expect(!FileManager.default.fileExists(atPath: file.path) && keyFiles.isEmpty)
    }

    @Test func aWindowWithDetailsIsKeptOutOfCaptures() {
        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        DetailLock.keepOutOfHistory(window, true)
        #expect(window.sharingType == .none)
        DetailLock.keepOutOfHistory(window, false)
        #expect(window.sharingType == .readOnly)
    }

    // MARK: What is kept

    @Test func nothingFromTheScreenIsKeptOutsideTheSeal() async throws {
        let journal = self.journal()
        let notes = RequestNotes(journal)
        notes.isApp = { $0 == "Mail" }
        let id = UUID().uuidString
        notes.began("TELLTALE-WORDS", id: id, origin: .spoken, rule: nil, model: "model")
        notes.step(id, StepNote(kind: .type, name: "TELLTALE-NAME", app: "Mail"), isOver: false)
        notes.step(id, StepNote(kind: .type, name: "TELLTALE-NAME", app: "Mail"), isOver: true)
        notes.step(id, StepNote(kind: .open, name: nil, app: "example.com", isAddress: true), isOver: false)
        notes.step(id, StepNote(kind: .open, name: nil, app: "TELLTALE.Folder"), isOver: false)
        notes.refused(id, .open, app: "TELLTALE-FOLDER", why: "not a web address")
        notes.refused(id, .type, app: "Mail", why: "password fields are for the person")
        let address = "https://example.com/TELLTALE-PATH?q=TELLTALE-QUERY"
        let card = notes.asking(
            Question(
                app: address, what: "open \(address)", why: "the dialog says: TELLTALE-SCREEN", detail: "TELLTALE-CARD",
                drawn: Question.Drawing("TELLTALE-DRAWN", isAround: false)), isSecond: false)
        notes.answered(card, true)
        notes.skill("sort-mail")
        notes.skill("sort-mail")
        notes.tokens(id, 12)
        // Another request's id counts for nothing.
        notes.step("other", StepNote(kind: .press, name: "x", app: "TELLTALE-OTHER"), isOver: false)
        notes.refused("other", .press, app: "TELLTALE-OTHER", why: "")
        notes.end(.done)
        notes.end(.stopped)
        journal.flush()

        #expect(journal.entries.count == 1)
        let entry = journal.entries[0]
        #expect(entry.id == UUID(uuidString: id) && entry.ending == .done && entry.origin == .spoken && entry.model == "model")
        #expect(entry.steps == ["type": 1, "open": 2] && entry.apps == ["Mail"] && entry.skills == ["sort-mail"] && entry.tokens == 12)
        #expect(entry.refusals.map(\.reason) == ["badAddress", "passwordField"] && entry.refusals.map(\.app) == [nil, "Mail"])
        #expect(entry.approvals.map(\.kind) == ["dialog"] && entry.approvals.map(\.app) == [nil] && entry.approvals[0].answer == .allowed)
        #expect(!written.contains("TELLTALE") && !written.contains("example.com"))
        #expect(await journal.details.unlock())
        #expect(journal.details.details(of: entry) == Details(words: "TELLTALE-WORDS", steps: [
            Details.Step(kind: "type", name: "TELLTALE-NAME", app: "Mail"), Details.Step(kind: "open", name: nil, app: "example.com"),
            Details.Step(kind: "open", name: nil, app: "something"),
        ]))
    }

    @Test func aCardsAnswer() {
        let journal = self.journal()
        let notes = RequestNotes(journal)
        var now = Date.now
        notes.now = { now }
        let question = Question(app: "Mail", what: "press “Send”", why: "it may send or publish something")
        notes.began("send it", id: UUID().uuidString, origin: .typed, rule: nil, model: nil)
        for (yes, seconds, isSecond) in [(true, 3.0, false), (false, 2, false), (false, ApprovalCard.seconds, false), (false, 0, true)] {
            let card = notes.asking(question, isSecond: isSecond)
            now += seconds
            notes.answered(card, yes)
        }
        _ = notes.asking(question, isSecond: false)
        notes.end(.stopped)
        #expect(journal.entries[0].approvals.map(\.answer) == [.allowed, .declined, .timedOut, .dismissed, .dismissed])
        #expect(journal.entries[0].approvals.allSatisfy { $0.kind == "send" && $0.app == "Mail" })
    }

    @Test func theGatesReasonsHaveCodes() {
        let mail = AppContext(name: "Mail", bundleID: "com.apple.mail")
        let terminal = AppContext(name: "Terminal", bundleID: "com.apple.terminal")
        let button = ActionTarget(role: "AXButton", names: ["Delete"])
        let field = ActionTarget(role: "AXTextField", names: ["Card number"])
        let verdicts = [
            Gate.judge(.press, on: button, in: mail), Gate.judge(.press, on: nil, in: mail),
            Gate.judge(.press, on: button, in: AppContext(name: "Passwords", bundleID: "com.apple.passwords")),
            Gate.judge(.type("x"), on: field, in: mail), Gate.judge(.type("x"), on: nil, in: mail), Gate.judge(.type("sudo x"), on: field, in: mail),
            Gate.judge(.type("ls"), on: field, in: terminal), Gate.judge(.keys(["cmd", "return"]), on: nil, in: mail),
            Gate.judge(.keys(["e"]), on: nil, in: mail), Gate.judge(.keys(["a", "b"]), on: nil, in: mail),
            Gate.judge(.open("ftp://example.com"), on: nil, in: mail), Gate.judge(.open("~/x"), on: nil, in: mail),
        ]
        for verdict in verdicts {
            switch verdict {
            case .allow: Issue.record("expected a question or a no")
            case .ask(let why), .deny(let why): #expect(Journal.code(why) != "other", "\(why)")
            }
        }
        #expect(Journal.code("TELLTALE") == "other")
        // Those that only come up with something allowed.
        func opened(_ name: String, _ id: String, _ role: String, _ control: String, window: String = "") -> Verdict {
            let app = Consent.App(name: name, bundleID: id, path: "/Applications/\(name).app", signer: "apple")
            let access = Consent.Access(items: [Consent.Item(kind: .use, app: app)], app: app, window: window)
            return Gate.judge(.press, on: ActionTarget(role: role, names: [control]), in: AppContext(name: name, bundleID: id), outside: true, access: access)
        }
        for verdict in [
            opened("Passwords", "com.apple.passwords", "AXButton", "Copy"), opened("System Settings", "com.apple.systempreferences", "AXCheckBox", "x", window: "General"),
            opened("System Settings", "com.apple.systempreferences", "AXCheckBox", "x", window: "Camera"), opened("Shortcuts", "com.apple.shortcuts", "AXButton", "Run"),
        ] {
            switch verdict {
            case .allow: Issue.record("expected a question or a no")
            case .ask(let why), .deny(let why): #expect(Journal.code(why) != "other", "\(why)")
            }
        }
        #expect(Journal.code("no field that holds a secret is typed into") == "secretTyping")
    }

    // MARK: Every end of a request

    private func agent(_ brain: JournalBrain, _ journal: Journal) throws -> Agent {
        let agent = try Agent(
            name: "test", folder: folder, ask: { _ in false }, dismiss: {}, brain: { _, _ in brain }, voice: PretendVoice(),
            ears: PretendEars().ears, journal: journal)
        // No test listens to real keys.
        agent.hands.startTap = { true }
        return agent
    }

    @Test func eachEndIsWrittenOnce() async throws {
        let (brain, journal) = (JournalBrain(), self.journal())
        let agent = try self.agent(brain, journal)
        func ask(_ words: String) async throws {
            let count = brain.count
            agent.ask(words, speaking: false, typed: true)
            try await until { brain.count > count }
        }
        func ends() async throws { try await until { agent.current == nil } }

        try await ask("one")
        brain.finish("TELLTALE-ANSWER")
        try await ends()
        try await ask("two")
        brain.finish("TELLTALE-ANSWER", isError: true)
        try await ends()
        for problem in [ClaudeCode.Problem.missing, .start(1), .noAnswer("TELLTALE-STDERR")] {
            try await ask("three")
            brain.fail(problem)
            try await ends()
        }
        try await ask("four")
        agent.stop()
        agent.stop()
        try await ask("five")
        agent.hands.hearEscape(at: 100)
        agent.hands.hearEscape(at: 100.4)
        try await ask("six")
        agent.ask("stop", speaking: false)
        agent.close()
        agent.close()

        #expect(journal.entries.reversed().map(\.ending) == [.done, .failed, .claudeMissing, .noStart, .noAnswer, .stopped, .stopped, .stopped])
        #expect(!written.contains("TELLTALE"))
    }

    @Test func replacedAndQuit() async throws {
        let (brain, journal) = (JournalBrain(), self.journal())
        let agent = try self.agent(brain, journal)
        agent.ask("one", speaking: false)
        try await until { brain.count == 1 }
        agent.ask("two", speaking: false)
        try await until { brain.count == 2 }
        agent.close()
        agent.close()
        #expect(journal.entries.reversed().map(\.ending) == [.replaced, .quit])
        // On the disk before the app is gone.
        #expect(written.split(separator: "\n").count == 2)
    }

    @Test func aRuleAndOneThatFallsThrough() async throws {
        let (brain, journal) = (JournalBrain(), self.journal())
        let agent = try self.agent(brain, journal)
        agent.ask("what time is it", speaking: false)
        try await until { journal.entries.count == 1 }
        #expect(journal.entries[0].by == .rule && journal.entries[0].rule == "time" && journal.entries[0].ending == .done)
        // Nothing in front to scroll, so the same request goes to the brain.
        agent.ask("scroll down", speaking: false)
        try await until { brain.count == 1 }
        brain.finish("Done")
        try await until { journal.entries.count == 2 }
        #expect(journal.entries[0].by == .claude && journal.entries[0].rule == nil)
        #expect(journal.entries[0].id == UUID(uuidString: brain.ids[0]))
        agent.close()
        #expect(journal.entries.count == 2)
    }

    @Test func withoutAJournalNothingIsWritten() async throws {
        let brain = JournalBrain()
        let agent = try Agent(
            name: "test", folder: folder, ask: { _ in false }, dismiss: {}, brain: { _, _ in brain }, voice: PretendVoice(), ears: PretendEars().ears)
        agent.hands.startTap = { true }
        agent.ask("one", speaking: false)
        try await until { brain.count == 1 }
        agent.close()
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }
}

/// Touch ID, played by a test.
@MainActor
private final class PretendTouch: Authenticator {
    var answer = true
    var waits = false
    private(set) var asked = 0
    private(set) var contexts: [LAContext] = []
    private var waiting: CheckedContinuation<Bool, Never>?
    var isWaiting: Bool { waiting != nil }

    func authenticate(_ context: LAContext, reason _: String) async -> Bool {
        asked += 1
        contexts.append(context)
        if waits { return await withCheckedContinuation { waiting = $0 } }
        return answer
    }

    func say(_ yes: Bool) {
        waits = false
        waiting?.resume(returning: yes)
        waiting = nil
    }
}

/// Keys that fail to load once, as the Secure Enclave might.
private final class FlakyKeys: DetailKeys, @unchecked Sendable {
    private let real = SoftKeys()
    var failsOnce = false
    var isAvailable: Bool { true }
    func make(locked: Bool) throws -> (data: Data, publicKey: P256.KeyAgreement.PublicKey) { try real.make(locked: locked) }
    func publicKey(_ data: Data) throws -> P256.KeyAgreement.PublicKey {
        if failsOnce {
            failsOnce = false
            throw CocoaError(.fileReadUnknown)
        }
        return try real.publicKey(data)
    }
    func open(_ box: Data, secret: Data, with data: Data, context: LAContext) throws -> Data {
        try real.open(box, secret: secret, with: data, context: context)
    }
}

/// A Mac whose Secure Enclave does nothing.
private struct NoKeys: DetailKeys {
    struct Broken: Error {}
    var isAvailable: Bool { false }
    func make(locked _: Bool) throws -> (data: Data, publicKey: P256.KeyAgreement.PublicKey) { throw Broken() }
    func publicKey(_: Data) throws -> P256.KeyAgreement.PublicKey { throw Broken() }
    func open(_: Data, secret _: Data, with _: Data, context _: LAContext) throws -> Data { throw Broken() }
}

/// A brain that can also fail.
@MainActor
private final class JournalBrain: Brain {
    let place = "Claude"
    private(set) var ids: [String] = []
    var count: Int { ids.count }
    private var running: CheckedContinuation<Answer, any Error>?

    func run(_: String, id: String, continuing _: String?, skills _: [Skill], onTool _: @escaping @MainActor (String) -> Void) async throws -> Answer {
        ids.append(id)
        return try await withCheckedThrowingContinuation { running = $0 }
    }

    func finish(_ text: String, isError: Bool = false) {
        running?.resume(returning: Answer(text: text, session: nil, isError: isError, tokens: 3))
        running = nil
    }

    func fail(_ error: any Error) {
        running?.resume(throwing: error)
        running = nil
    }

    func stop() {
        running?.resume(throwing: CancellationError())
        running = nil
    }
}
