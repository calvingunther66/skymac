import Foundation
import LocalAuthentication
import Observation
import SkymacControl
import SkymacCore

/// What was asked of skymac and how it ended, one line for each request. It is what Activity shows.
///
/// Outside the sealed details there are only counts, app names and short codes. Never typed text, keys, names of
/// controls, addresses, what was on the screen, what was said back or error text.
@MainActor @Observable
final class Journal {
    struct Entry: Codable, Identifiable, Sendable, Equatable {
        enum Origin: String, Codable, Sendable { case spoken, typed, shortcut, outside }
        enum Maker: String, Codable, Sendable { case claude, rule }
        enum Ending: String, Codable, Sendable { case done, stopped, replaced, quit, claudeMissing, noStart, noAnswer, failed }
        struct Sealed: Codable, Sendable, Equatable {
            enum Key: String, Codable, Sendable { case locked, open }
            var key: Key
            var secret: Data
            var box: Data
        }
        struct Refusal: Codable, Sendable, Equatable {
            var app: String?
            var kind: String
            var reason: String
        }
        struct Approval: Codable, Sendable, Equatable {
            enum Answer: String, Codable, Sendable { case allowed, declined, timedOut, dismissed }
            var app: String?
            var kind: String
            var answer: Answer
            var seconds: Double
        }
        /// What was asked for beyond the gate and what became of it: kinds and app names, never what it says.
        struct Access: Codable, Sendable, Equatable {
            enum What: String, Codable, Sendable { case asked, allowed, refused, used, ended }
            var what: What
            var app: String?
            var kind: String
            /// Why it ended.
            var ending: String?
        }
        /// One command: how it ended and how long it took. What it was and printed is only sealed.
        struct Command: Codable, Sendable, Equatable {
            var code: Int32?
            var ending: String
            var seconds: Double
        }
        var id: UUID
        var started: Date
        var ended: Date
        var origin: Origin
        var by: Maker
        var rule: String?
        var model: String?
        var ending: Ending
        var sealed: Sealed?
        var steps: [String: Int]
        var apps: [String]
        var refusals: [Refusal]
        var approvals: [Approval]
        var skills: [String]
        var tokens: Int?
        /// Claude Code's conversation, if there is one to go on with.
        var session: UUID?
        /// Only in the file. A skymac that does not know an origin would drop the whole line, so "outside"
        /// is written here, and the origin as "typed".
        var from: String? = nil
        var access: [Access]? = nil
        var commands: [Command]? = nil
        /// The folders that the commands wrote in, one for each yes: the grant's random id, and nothing of a path or a file.
        var commandFolders: [String]? = nil

        var written: Entry {
            var entry = self
            if origin == .outside { (entry.origin, entry.from) = (.typed, "outside") }
            return entry
        }

        var read: Entry {
            var entry = self
            if from == "outside" { (entry.origin, entry.from) = (.outside, nil) }
            return entry
        }
    }

    /// "Keep activity for", in days. 0 is forever.
    nonisolated static let keepKey = "keepsActivityDays"
    nonisolated static let lengths = [7, 30, 90, 365, 0]

    /// What is stored under `keepKey` as a length: 30 when missing or odd.
    nonisolated static func days(_ stored: Any?) -> Int { (stored as? Int).flatMap { lengths.contains($0) ? $0 : nil } ?? 30 }

    /// What ended before this is too old.
    nonisolated static func cutoff(_ days: Int, now: Date = .now) -> Date { days == 0 ? .distantPast : now.addingTimeInterval(-Double(days) * 86_400) }

    /// Newest first.
    private(set) var entries: [Entry] = []
    private(set) var keepsDays: Int
    let details: DetailLock
    /// Claude Code's conversations as skymac keeps them. They are sealed with the same keys, and go with their entries.
    @ObservationIgnored var sessions: SessionFiles?
    @ObservationIgnored private let defaults: UserDefaults
    /// False if a part of the file could not be read. Then no conversation is taken to be without an entry.
    @ObservationIgnored private var isWhole = true
    /// Goes up with every clear.
    @ObservationIgnored private var cleared = 0
    @ObservationIgnored private var hasTurnedSessions = false
    @ObservationIgnored private var hasSwept = false
    @ObservationIgnored private let file: URL?
    @ObservationIgnored private var isLoaded = false
    /// While the switch is being turned, which takes a while with many entries.
    private(set) var isTurning = false
    @ObservationIgnored private let writing = DispatchQueue(label: "skymac.journal", qos: .utility)

    /// `file` nil keeps everything in memory, for tests and pictures.
    init(file: URL?, details: DetailLock, defaults: UserDefaults = .standard) {
        (self.file, self.details, self.defaults) = (file, details, defaults)
        keepsDays = Self.days(defaults.object(forKey: Self.keepKey))
    }

    /// The app's own, beside actions.log.
    static func standard(_ folder: URL = Agent.support) -> Journal {
        Journal(file: folder.appending(path: "requests.jsonl"), details: DetailLock(folder: folder))
    }

    func load() async {
        if !hasSwept { sweep() }
        if !isLoaded {
            let file = file
            let found = await Task.detached { Self.read(file) }.value
            // Something may have been added or cleared meanwhile, which reads it too.
            if !isLoaded {
                take(found)
                await pruneSessions()
            }
        }
        // A switch that was turned off, or half on, leaves nothing open behind.
        guard !details.showsFreely, !isTurning else { return }
        if await reseal(to: .locked, with: nil) { save() }
        // Reading every conversation takes a while, so once is enough.
        if !hasTurnedSessions {
            hasTurnedSessions = true
            await resealSessions(to: .locked, with: nil)
        }
        await forgetUnused(.open)
    }

    /// Seals the details first, and writes the entry without them if that fails.
    func add(_ entry: Entry, details: Details) {
        if !isLoaded { take(Self.read(file)) }
        var entry = entry
        entry.sealed = try? self.details.seal(details)
        entries.removeAll { $0.id == entry.id }
        entries.append(entry)
        let count = entries.count
        prune()
        save()
        if entries.count < count { Task { await pruneSessions() } }
    }

    /// What happened later to something that was allowed in that request: it was used, or it ended.
    func add(_ access: [Entry.Access], to id: UUID) {
        if !isLoaded { take(Self.read(file)) }
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        let before = entries[index].access ?? []
        // That it was used is said once.
        let access = access.filter { $0.what != .used || !before.contains($0) }
        guard !access.isEmpty else { return }
        entries[index].access = Array((before + access).suffix(RequestNotes.mostAccess))
        save()
    }

    /// A command that ended after its request had.
    func add(_ command: Entry.Command, to id: UUID) {
        if !isLoaded { take(Self.read(file)) }
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].commands = Array(((entries[index].commands ?? []) + [command]).suffix(RequestNotes.mostAccess))
        save()
    }

    /// Removes what is too old. At launch, when the length changes and once a day.
    func tidy() async {
        await load()
        let count = entries.count
        prune()
        if entries.count < count { save() }
        await pruneSessions()
    }

    /// The person was asked first, if this removes anything.
    func setKeeps(_ days: Int) async {
        keepsDays = Self.days(days)
        defaults.set(keepsDays, forKey: Self.keepKey)
        await tidy()
    }

    /// Reset All removed what is stored. Showing details goes off. The length stays, so that nothing is removed unasked.
    func settingsWereReset() async {
        defaults.set(keepsDays, forKey: Self.keepKey)
        _ = await setShowsFreely(false)
    }

    /// Removes the entries and their conversations. The keys go too, unless an earlier conversation still needs one.
    func clear() async {
        cleared += 1
        isLoaded = true
        entries = []
        if let file { writing.sync { try? FileManager.default.removeItem(at: file) } }
        sweep()
        _ = details.keepShowing(false)
        await sessions?.clear()
        await resealSessions(to: .locked, with: nil)
        await forgetUnused(.open)
        await forgetUnused(.locked)
    }

    /// For Delete All Data: the entries, every stored conversation, the earlier ones too, and the keys.
    func deleteEverything() async {
        await sessions?.removeAll()
        await clear()
    }

    /// Turns "Show Details Without Unlocking", and seals what is kept to the other key. Turning it on asks once,
    /// and does nothing if they say no. True if the switch is now as wanted.
    func setShowsFreely(_ on: Bool) async -> Bool {
        guard !isTurning else { return false }
        isTurning = true
        defer { isTurning = false }
        if !isLoaded { take(Self.read(file)) }
        guard on != details.showsFreely else { return true }
        if on {
            guard let context = await details.askToShowFreely() else { return false }
            defer { context.invalidate() }
            let before = cleared
            if await reseal(to: .open, with: context) { save() }
            if before == cleared { await resealSessions(to: .open, with: context) }
            // Cleared meanwhile, which turns it off.
            guard before == cleared, details.keepShowing(true) else { return false }
            // What came in or was put away while that went on was still locked.
            if await reseal(to: .open, with: context) { save() }
            if before == cleared { await resealSessions(to: .open, with: context) }
            return true
        }
        // First the switch, so that what comes in meanwhile is locked.
        _ = details.keepShowing(false)
        if await reseal(to: .locked, with: nil) { save() }
        await resealSessions(to: .locked, with: nil)
        await forgetUnused(.open)
        return true
    }

    /// A crash in the middle of `write` leaves a whole copy beside the file, which nothing else would remove.
    private func sweep() {
        hasSwept = true
        guard let file else { return }
        let folder = file.deletingLastPathComponent()
        let left = [".\(file.lastPathComponent).", ".details-"]
        // Behind any save, so that none is taken from under it.
        writing.sync {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where left.contains(where: name.hasPrefix) {
                try? FileManager.default.removeItem(at: folder.appending(path: name))
            }
        }
    }

    /// Waits until it is on the disk. For quitting.
    func flush() { writing.sync {} }

    /// Every entry names the key it is sealed to, so a stop halfway leaves all of them readable. The Secure Enclave
    /// takes a few milliseconds for each, so the work is done away from the main actor, some at a time.
    private func reseal(to key: Entry.Sealed.Key, with context: LAContext?) async -> Bool {
        let before = cleared
        var changed = false
        var isChanging = true
        // Entries can come and go while it waits, so it goes over them until a pass changes nothing.
        while isChanging, before == cleared {
            isChanging = false
            let waiting = entries.compactMap { entry in entry.sealed.flatMap { $0.key == key ? nil : (id: entry.id, sealed: $0) } }
            guard !waiting.isEmpty, let work = details.resealer(to: key, with: context) else { break }
            for start in stride(from: 0, to: waiting.count, by: 50) where before == cleared {
                let some = Array(waiting[start..<min(start + 50, waiting.count)])
                let old = some.map(\.sealed)
                let new = await Task.detached(priority: .userInitiated) { work(old) }.value
                guard before == cleared else { break }
                let made = Dictionary(zip(some, new).compactMap { one, new in new.map { (one.id, (old: one.sealed, new: $0)) } }) { first, _ in first }
                for index in entries.indices {
                    guard let pair = made[entries[index].id], entries[index].sealed == pair.old else { continue }
                    entries[index].sealed = pair.new
                    (changed, isChanging) = (true, true)
                }
            }
        }
        return changed
    }

    private func resealSessions(to key: Entry.Sealed.Key, with context: LAContext?) async {
        _ = await sessions?.reseal(to: key) { [details] in details.reseal($0, to: key, with: context) }
    }

    /// A key goes only when nothing is sealed to it: no entry and no kept conversation.
    private func forgetUnused(_ key: Entry.Sealed.Key) async {
        guard details.holds(key) else { return }
        if await sessions?.isSealed(to: key) == true { return }
        guard !entries.contains(where: { $0.sealed?.key == key }), key != .open || !details.showsFreely else { return }
        details.forget(key)
    }

    /// Only once the file is read: a conversation goes when no entry holds it and it is too old.
    private func pruneSessions() async {
        guard let sessions, isLoaded, isWhole else { return }
        await sessions.prune(keeping: Set(entries.compactMap(\.session)), usedBefore: Self.cutoff(keepsDays))
    }

    private func take(_ found: (entries: [Entry], isWhole: Bool)) {
        isLoaded = true
        isWhole = found.isWhole
        let known = Set(entries.map(\.id))
        entries += found.entries.filter { !known.contains($0.id) }
        prune()
    }

    private func prune() {
        let oldest = Self.cutoff(keepsDays)
        entries = entries.filter { $0.ended > oldest }.sorted { $0.ended > $1.ended }
    }

    nonisolated private static func read(_ file: URL?) -> (entries: [Entry], isWhole: Bool) {
        guard let file, FileManager.default.fileExists(atPath: file.path) else { return ([], true) }
        guard let data = try? Data(contentsOf: file) else { return ([], false) }
        let decoder = JSONDecoder()
        let lines = data.split(separator: UInt8(ascii: "\n"))
        // A broken line is skipped.
        let entries = lines.compactMap { (try? decoder.decode(Entry.self, from: Data($0)))?.read }
        return (entries, entries.count == lines.count)
    }

    /// All of it anew, away from the main thread.
    private func save() {
        guard let file else { return }
        let entries = entries
        writing.async {
            let encoder = JSONEncoder()
            var data = Data()
            for entry in entries.reversed() {
                guard let line = try? encoder.encode(entry.written) else { continue }
                data += line
                data.append(UInt8(ascii: "\n"))
            }
            try? Self.write(data, to: file)
        }
    }

    /// Only for this person: the file 0600 and its folder 0700, from the first byte, and never half written.
    nonisolated static func write(_ data: Data, to file: URL) throws {
        let folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let new = folder.appending(path: ".\(file.lastPathComponent).\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: new.path, contents: data, attributes: [.posixPermissions: 0o600]),
            rename(new.path, file.path) == 0
        else {
            try? FileManager.default.removeItem(at: new)
            throw CocoaError(.fileWriteUnknown)
        }
    }

    // MARK: Short codes

    /// On one line and short.
    nonisolated static func line(_ text: String) -> String {
        String(text.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(200))
    }

    /// The gate's reason as a code. Its sentences can quote the screen, so none is kept.
    nonisolated static func code(_ why: String) -> String {
        if why.hasPrefix("the dialog says:") { return "dialog" }
        // It carries the app's name.
        if why.hasPrefix("it may take a secret out of ") { return "takeSecret" }
        if why.hasPrefix("what is drawn on it says that it may ") {
            return codes.first { why.contains($0.words) }?.code ?? "other"
        }
        return codes.first { why == $0.words || why == "it may \($0.words)" }?.code ?? "other"
    }

    /// A code in words for the person.
    nonisolated static func plain(_ code: String) -> String {
        switch code {
        case "ownApp": "skymac and Claude do not control themselves"
        case "systemPrompt": "macOS’s own prompts are for you"
        case "systemSettings": "System Settings is for you"
        case "passwordManager": "password managers are off limits"
        case "damaging": "the text could damage this Mac"
        case "unknownTarget": "skymac could not tell what it would do"
        case "passwordField": "password fields are for you"
        case "manyKeys": "it was more than one key at a time"
        case "forceQuit": "Force Quit is for you"
        case "logOut": "locking and logging out are for you"
        case "badAddress": "it was not something that can be opened"
        case "delete": "it may delete something"
        case "send": "it may send or publish something"
        case "money": "it may spend money"
        case "agree": "it may agree to or allow something"
        case "change": "it may change this Mac or an app"
        case "history": "it could pass on something from your screen history"
        case "dialog": "of what the dialog says"
        case "terminal": "it works in a terminal"
        case "secretField": "the field asks for payment or sign-in details"
        case "shortcut": "it is a shortcut that skymac does not know"
        case "file": "it opens a file or folder"
        case "address": "the address is not an ordinary one"
        case "skill": "it changes your skills"
        case "takeSecret": "it may take a secret out of a password manager"
        case "setting": "it may change a setting"
        case "runs": "it may run a shortcut or a script"
        case "privacyPane": "that pane takes only exact steps that you ticked"
        case "secretTyping": "nothing is typed into a field that holds a secret"
        case "commandFiles": "what commands made is not opened for anyone"
        default: "of one of skymac’s rules"
        }
    }

    nonisolated private static let codes: [(words: String, code: String)] = [
        ("that is in the folder that commands write in", "commandFiles"),
        ("skymac and Claude do not control themselves", "ownApp"),
        ("it may change a setting", "setting"),
        ("it may run a shortcut or a script", "runs"),
        ("in Privacy & Security, and in panes that skymac does not know, only the exact steps that the person ticked are taken", "privacyPane"),
        ("no field that holds a secret is typed into", "secretTyping"),
        ("macOS's own permission and password prompts are for the person", "systemPrompt"),
        ("System Settings is for the person", "systemSettings"),
        ("password managers are off limits", "passwordManager"),
        ("that text can damage this Mac when it runs", "damaging"),
        ("skymac cannot tell where the text would go", "unknownTarget"),
        ("skymac cannot tell what is there", "unknownTarget"),
        ("skymac cannot tell what Return would do", "unknownTarget"),
        ("skymac cannot tell what Space would press", "unknownTarget"),
        ("it has no name, so skymac cannot tell what it does", "unknownTarget"),
        ("password fields are for the person", "passwordField"),
        ("it would submit a password", "passwordField"),
        ("one key at a time, with its modifiers", "manyKeys"),
        ("Force Quit is for the person", "forceQuit"),
        ("locking and logging out are for the person", "logOut"),
        ("nothing to open", "badAddress"),
        ("not a web address", "badAddress"),
        ("delete or remove something", "delete"),
        ("it may delete something", "delete"),
        ("send or publish something", "send"),
        ("a line break can send what is written", "send"),
        ("this shortcut can send or submit", "send"),
        ("Return can send what is written", "send"),
        ("spend money", "money"),
        ("agree to or allow something", "agree"),
        ("change this Mac or an app", "change"),
        ("the address could carry something from your screen history", "history"),
        ("it types into a web page after reading your screen history", "history"),
        ("it types into a terminal", "terminal"),
        ("it presses a key in a terminal", "terminal"),
        ("the field asks for payment or sign-in details", "secretField"),
        ("it is a one-letter shortcut", "shortcut"),
        ("skymac does not know this shortcut", "shortcut"),
        ("it opens a file or folder", "file"),
        ("it is not an ordinary web address", "address"),
        ("the address holds a sign-in", "address"),
        ("the address carries a lot of text", "address"),
        ("Claude will follow these steps when you ask for this", "skill"),
        ("it goes to the Trash", "skill"),
    ]
}

/// Puts together the entry of the request that runs, from what `Agent` hears. It only listens.
///
/// Without a journal it does nothing. What comes with another request's id is not taken.
@MainActor
final class RequestNotes {
    private struct Running {
        let id: String
        var entry: Journal.Entry
        var details: Details
        /// False for look and act from outside, which have no conversation here.
        var keepsSession = true
        /// Cards that wait for an answer.
        var cards: [Int: (app: String?, kind: String, asked: Date, limit: Double, isSecond: Bool)] = [:]
    }

    /// Lines of extra access that one request keeps.
    nonisolated static let mostAccess = 200

    private let journal: Journal?
    private var running: Running?
    /// Which entry each card was asked in and each item allowed in, so that what comes later is written there.
    private var cardsOfAccess: [UUID: UUID] = [:]
    private var granted: [UUID: UUID] = [:]
    private var cards = 0
    /// Whether this is the name of an app. Anything else that is opened is not kept by name.
    var isApp: (String) -> Bool = { _ in false }
    /// Claude Code's conversation of the request that runs, if it has one yet.
    var session: () -> UUID? = { nil }
    var now: () -> Date = { .now }

    init(_ journal: Journal?) { self.journal = journal }

    /// `rule` nil: it is for `model`.
    func began(_ words: String, id: String, origin: Journal.Entry.Origin, rule: QuickRequest?, model: String?, keepsSession: Bool = true) {
        guard journal != nil else { return }
        let entry = Journal.Entry(
            id: UUID(uuidString: id) ?? UUID(), started: now(), ended: now(), origin: origin, by: rule == nil ? .claude : .rule,
            rule: rule.map(Self.name), model: rule == nil ? model : nil, ending: .done, sealed: nil, steps: [:], apps: [],
            refusals: [], approvals: [], skills: [], tokens: nil)
        running = Running(id: id, entry: entry, details: Details(words: Journal.line(words), steps: []), keepsSession: keepsSession)
    }

    /// The same entry again, for a connection that goes on. False if it is no longer kept.
    func goOn(_ kept: (entry: Journal.Entry, details: Details), id: String) -> Bool {
        guard let stored = journal?.entries.first(where: { $0.id == kept.entry.id }) else { return false }
        var entry = kept.entry
        // What came later, such as the end of what was allowed, is only in the stored one.
        entry.access = stored.access
        running = Running(id: id, entry: entry, details: kept.details, keepsSession: false)
        return true
    }

    /// A rule found nothing to do, and the same request goes to the model.
    func passedOn(_ id: String, model: String?) {
        guard running?.id == id else { return }
        running?.entry.by = .claude
        running?.entry.rule = nil
        running?.entry.model = model
    }

    /// Answered by a rule while another request runs, which goes on.
    func answeredAtOnce(_ words: String, origin: Journal.Entry.Origin, rule: QuickRequest) {
        let other = running
        began(words, id: UUID().uuidString, origin: origin, rule: rule, model: nil)
        end(.done)
        running = other
    }

    func step(_ id: String, _ note: StepNote, isOver: Bool) {
        guard !isOver, running?.id == id else { return }
        let kind = Self.name(note.kind)
        var app: String? = note.app.isEmpty ? nil : note.app
        var isListed = app != nil
        // What is opened can be a folder or an address.
        if note.kind == .open {
            isListed = isApp(note.app)
            if !isListed, !note.isAddress { app = "something" }
        }
        running?.entry.steps[kind, default: 0] += 1
        if isListed { use(app) }
        running?.details.steps.append(Details.Step(kind: kind, name: note.name, app: app))
    }

    func refused(_ id: String, _ kind: StepNote.Kind, app: String, why: String) {
        guard running?.id == id else { return }
        let app = kind == .open ? (isApp(app) ? app : nil) : app.isEmpty ? nil : app
        running?.entry.refusals.append(Journal.Entry.Refusal(app: app, kind: Self.name(kind), reason: Journal.code(why)))
    }

    /// A card is about to be shown. `isSecond`: another is open, so this one is refused unseen.
    /// Returns what `answered` wants.
    func asking(_ question: Question, isSecond: Bool) -> Int {
        cards += 1
        guard running != nil else { return cards }
        var app: String? = question.app.isEmpty ? nil : question.app
        // For something to open, the card names all of it, address and all.
        if question.what == "open \(question.app)", !isApp(question.app) { app = nil }
        running?.cards[cards] = (app, Journal.code(question.why), now(), question.detail == nil ? ApprovalCard.seconds : ApprovalCard.readingSeconds, isSecond)
        return cards
    }

    func answered(_ card: Int, _ yes: Bool) {
        guard let waiting = running?.cards.removeValue(forKey: card) else { return }
        let seconds = now().timeIntervalSince(waiting.asked)
        // The card says only yes or no. A no that took all of its time was no answer.
        let answer: Journal.Entry.Approval.Answer = yes ? .allowed : waiting.isSecond ? .dismissed : seconds >= waiting.limit - 0.5 ? .timedOut : .declined
        running?.entry.approvals.append(Journal.Entry.Approval(app: waiting.app, kind: waiting.kind, answer: answer, seconds: seconds))
    }

    /// Sealed commands that one request keeps, and the characters of each part of one.
    nonisolated static let mostCommands = 40, mostKept = 2000

    /// A command begins, with nil, and has ended. What it was and printed is only kept sealed, while the request runs.
    /// `folder`: the id of the folder it runs in.
    func command(_ id: String, _ command: String, _ run: Hands.CommandRun?, folder: UUID? = nil) {
        guard let journal else { return }
        func cut(_ text: String) -> String { text.count > Self.mostKept ? text.prefix(Self.mostKept) + "…" : text }
        let line = run.map { Journal.Entry.Command(code: $0.code, ending: $0.ending, seconds: $0.seconds) }
        guard running?.id == id else {
            if let line, let entry = UUID(uuidString: id) { journal.add(line, to: entry) }
            return
        }
        // A yes that ended and was given again has a new folder, and the old one still has files.
        if let folder = folder?.uuidString {
            let before = running?.entry.commandFolders ?? []
            if !before.contains(folder) { running?.entry.commandFolders = before + [folder] }
        }
        var kept = running?.details.commands ?? []
        if let run, let line {
            let before = running?.entry.commands ?? []
            running?.entry.commands = Array((before + [line]).suffix(Self.mostAccess))
            if !kept.isEmpty {
                kept[kept.count - 1] += [("Printed", run.out), ("Errors", run.error)].filter { !$0.1.isEmpty }.map { "\n\($0.0):\n\(cut($0.1))" }.joined()
            }
        } else {
            kept = Array((kept + [cut(command)]).suffix(Self.mostCommands))
        }
        running?.details.commands = kept
    }

    /// What was asked, ticked, refused, used and when it ended. By name it is only kept sealed, while the request runs.
    func consent(_ event: Hands.ConsentEvent) {
        switch event {
        case .asked(let request):
            guard let entry = running?.entry.id else { return }
            cardsOfAccess[request.id] = entry
            access(.asked, request.items, in: entry)
        case .answered(let request, let allowed):
            // A Stop closes the entry before the card goes.
            guard let entry = cardsOfAccess.removeValue(forKey: request.id) else { return }
            for item in allowed { granted[item.id] = entry }
            access(.allowed, allowed, in: entry)
            access(.refused, request.items.filter { item in !allowed.contains { $0.id == item.id } }, in: entry)
        case .used(let item):
            if let entry = granted[item.id] { access(.used, [item], in: entry) }
        case .ended(let grants, let why):
            for item in grants.flatMap(\.items) {
                if let entry = granted.removeValue(forKey: item.id) { access(.ended, [item], in: entry, ending: why.rawValue) }
            }
        }
    }

    private func access(_ what: Journal.Entry.Access.What, _ items: [Consent.Item], in entry: UUID, ending: String? = nil) {
        guard let journal, !items.isEmpty else { return }
        let lines = items.map { Journal.Entry.Access(what: what, app: $0.app?.name, kind: $0.kind.rawValue, ending: ending) }
        guard running?.entry.id == entry else { return journal.add(lines, to: entry) }
        let before = running?.entry.access ?? []
        // That it was used is said once, or the lines that matter would be pushed out.
        running?.entry.access = Array((before + lines.filter { what != .used || !before.contains($0) }).suffix(Self.mostAccess))
        // What was only asked about was not worked in.
        if what == .used { for app in items.compactMap(\.app?.name) { use(app) } }
        let word =
            switch what {
            case .asked: "Asked"
            case .allowed: "Allowed"
            case .refused: "Not allowed"
            case .used: "Used"
            case .ended: "Ended"
            }
        let said = running?.details.access ?? []
        running?.details.access = said + items.map { "\(word): \($0.words)" }.filter { what != .used || !said.contains($0) }
    }

    func skill(_ id: String) {
        guard running?.entry.skills.contains(id) == false else { return }
        running?.entry.skills.append(id)
    }

    func tokens(_ id: String, _ count: Int) {
        guard running?.id == id, count > 0 else { return }
        running?.entry.tokens = count
    }

    /// Once for each request: what comes after the first end finds nothing.
    @discardableResult func end(_ ending: Journal.Entry.Ending) -> (entry: Journal.Entry, details: Details)? {
        guard var running, let journal else { return nil }
        self.running = nil
        // Stop, and a new request, take the card away.
        for (_, card) in running.cards.sorted(by: { $0.key < $1.key }) {
            running.entry.approvals.append(Journal.Entry.Approval(app: card.app, kind: card.kind, answer: .dismissed, seconds: now().timeIntervalSince(card.asked)))
        }
        for app in running.entry.approvals.compactMap(\.app) + running.entry.refusals.compactMap(\.app) where app != "Skills" {
            if !running.entry.apps.contains(app) { running.entry.apps.append(app) }
        }
        running.entry.ended = now()
        running.entry.ending = ending
        if running.entry.by == .claude, running.keepsSession { running.entry.session = session() }
        journal.add(running.entry, details: running.details)
        return (running.entry, running.details)
    }

    func flush() { journal?.flush() }

    static func ending(_ ending: Island.Ending) -> Journal.Entry.Ending {
        switch ending {
        case .done: .done
        case .stopped: .stopped
        case .failed(.missing): .claudeMissing
        case .failed(.start): .noStart
        case .failed(.noAnswer): .noAnswer
        case .failed: .failed
        }
    }

    private func use(_ app: String?) {
        guard let app, running?.entry.apps.contains(app) == false else { return }
        running?.entry.apps.append(app)
    }

    private static func name(_ kind: StepNote.Kind) -> String {
        switch kind {
        case .press: "press"
        case .click: "click"
        case .type: "type"
        case .keys: "keys"
        case .scroll: "scroll"
        case .open: "open"
        }
    }

    private static func name(_ rule: QuickRequest) -> String {
        switch rule {
        case .open: "open"
        case .address: "address"
        case .scroll: "scroll"
        case .press: "press"
        case .browse: "browse"
        case .time: "time"
        case .date: "date"
        case .stop: "stop"
        }
    }
}
