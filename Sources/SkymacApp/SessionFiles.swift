import CryptoKit
import Foundation

/// What seals the small key of each archive: the lock on the details, so the same switch and the same Touch ID or password.
@MainActor
protocol SessionSeal: AnyObject, Sendable {
    func seal(_ data: Data) throws -> Journal.Entry.Sealed
    /// Nil while locked. It never asks.
    func open(_ sealed: Journal.Entry.Sealed) -> Data?
}

/// Claude Code's own copy of skymac's conversations: put away in skymac's folder, sealed, and given back to go on with one.
///
/// Only the four places of one session in this one project are ever touched, and no link is followed. The transcript
/// is the first to go and the last to come back. So while it is there, all the rest of its session is too.
actor SessionFiles {
    /// A conversation in skymac's folder.
    struct Kept: Identifiable, Sendable, Equatable {
        var id: UUID
        var used: Date
        var bytes: Int
        /// From before skymac put them away. No entry of the journal holds it, so only the person removes it.
        var isEarlier: Bool
    }

    enum Given: Equatable, Sendable { case given, gone, locked, damaged, occupied, failed }

    /// Writes a file that is not there yet. A test puts a full disk in its place.
    typealias Writer = @Sendable (Data, URL) throws -> Void

    /// Ids and times, and nothing else.
    private struct List: Codable {
        /// `removed`: the person removed it while its originals could not be. They are never put away again, only removed.
        /// `outside`: asked for from outside skymac, so it may be gone on with for a while.
        struct Session: Codable { var id: String; var used: Date; var earlier: Bool; var removed: Bool?; var outside: Bool? }
        var sessions: [Session] = []
    }

    private struct Item: Codable, Equatable {
        /// From Claude Code's folder.
        var path: String
        /// Nil for a folder.
        var data: Data?
        var mode: UInt16
    }

    /// What is known of an archive without opening it: enough to finish removing originals that were cut off.
    private struct Archive: Codable {
        struct Mark: Codable { var path: String; var length: Int?; var digest: Data? }
        var key: Journal.Entry.Sealed
        var marks: [Mark]
        var box: Data
        /// Of the box, to tell a damaged one.
        var check: Data
    }

    /// Larger than this stays where it is: it is all held in memory.
    private static let most = 200_000_000
    /// Seconds after its last use in which one from outside stays where Claude Code can use it.
    static let outsideRest = 3600.0
    /// Waits for one from outside to be too old.
    private var later: (due: Date, wait: Task<Void, Never>)?

    private let claude: URL
    private let work: URL
    private let store: URL
    private let seal: any SessionSeal
    private let put: Writer
    private let now: @Sendable () -> Date
    private var list: List?
    /// Runs that are alive, by session.
    private var alive: [String: Int] = [:]
    /// How many are being put away. Their new keys are not in any file yet.
    private var putting = 0
    /// The key that the switch last turned to.
    private var wanted: Journal.Entry.Sealed.Key?

    /// `claude`: Claude Code's folder, ~/.claude. `work`: the folder it runs in for skymac. `store`: where the archives go.
    init(claude: URL, work: URL, store: URL, seal: any SessionSeal, put: @escaping Writer = SessionFiles.write, now: @escaping @Sendable () -> Date = { .now }) {
        (self.claude, self.work, self.store, self.seal, self.put, self.now) = (claude, work, store, seal, put, now)
    }

    /// The app's own.
    @MainActor static func standard(seal: any SessionSeal) -> SessionFiles {
        SessionFiles(
            claude: URL.homeDirectory.appending(path: ".claude"), work: Agent.support.appending(path: "claude"),
            store: Agent.support.appending(path: "sessions"), seal: seal)
    }

    /// How Claude Code names a project's folder: every character that is not a letter or digit becomes "-".
    static func project(_ folder: URL) -> String {
        var (base, rest) = (folder.standardizedFileURL, [String]())
        var real = realpath(base.path, nil)
        // It may not be made yet.
        while real == nil, base.path != "/" {
            rest.insert(base.lastPathComponent, at: 0)
            base.deleteLastPathComponent()
            real = realpath(base.path, nil)
        }
        defer { free(real) }
        let path = rest.reduce(real.map { String(cString: $0) } ?? base.path) { ($0 as NSString).appendingPathComponent($1) }
        let dash = UInt16(UInt8(ascii: "-"))
        return String(decoding: path.utf16.map { unit in
            (48...57).contains(unit) || (65...90).contains(unit) || (97...122).contains(unit) ? unit : dash
        }, as: UTF16.self)
    }

    // MARK: Runs

    /// A run of this session is alive, so it stays. Written down at once, so a stopped or failed run is covered too.
    func began(_ session: String, isOutside: Bool = false) {
        guard let id = Self.plain(session) else { return }
        load()
        alive[id, default: 0] += 1
        // A new run of it is a new use.
        if let index = list?.sessions.firstIndex(where: { $0.id == id }) { list?.sessions[index].removed = nil }
        touch(id)
        if isOutside, let index = list?.sessions.firstIndex(where: { $0.id == id }) {
            list?.sessions[index].outside = true
            save()
        }
    }

    func ended(_ session: String) {
        guard let id = Self.plain(session), let count = alive[id] else { return }
        alive[id] = count > 1 ? count - 1 : nil
        touch(id)
    }

    // MARK: Putting away

    /// Whether one from outside can still just go on.
    func isFresh(_ session: UUID) -> Bool {
        let id = session.uuidString.lowercased()
        load()
        guard let found = list?.sessions.first(where: { $0.id == id }), found.removed != true, now().timeIntervalSince(found.used) < Self.outsideRest else { return false }
        return place(transcriptPath(id), id).map { kind($0) == S_IFREG } == true
    }

    /// Puts away what is not in use: all but `keeping`, or only what was not used for `idle` seconds.
    /// One from outside stays for its hour, unless `all`. What fails stays where it is, for the next time.
    func putAway(keeping: String? = nil, idle: TimeInterval = 0, all: Bool = false) async {
        load()
        let keeping = keeping.flatMap(Self.plain)
        for session in list?.sessions ?? [] {
            guard let id = Self.plain(session.id), id != keeping, alive[id] == nil else { continue }
            let left = Self.outsideRest - now().timeIntervalSince(session.used)
            if session.outside == true, session.removed != true, !all, left > 0 {
                comeBack(in: left + 1)
                continue
            }
            guard now().timeIntervalSince(session.used) >= idle else { continue }
            await putAway(id, used: session.used)
        }
    }

    private func comeBack(in seconds: TimeInterval) {
        let due = now().addingTimeInterval(seconds)
        // The soonest one counts.
        if let later, later.due <= due { return }
        later?.wait.cancel()
        later = (due, Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { await self?.cameBack() }
        })
    }

    private func cameBack() async {
        later = nil
        await putAway(idle: 600)
    }

    private func putAway(_ id: String, used: Date) async {
        putting += 1
        defer { putting -= 1 }
        if list?.sessions.first(where: { $0.id == id })?.removed == true { return erase(id) }
        guard hasProject, let found = originals(id) else { return }
        let old = stored(id)
        guard !found.isEmpty else {
            // Nothing was ever there, or it was removed by others.
            if !exists(file(id)) { forget(id) }
            return
        }
        let transcript = transcriptPath(id)
        // Without its transcript these are what a removal or a giving back that was cut off left. The archive has them.
        guard found.contains(where: { $0.path == transcript }) || !exists(file(id)) else {
            if let old { drop(old.marks, id) }
            return
        }
        // A transcript only grows. One that was rewritten must not take the place of what is kept, and nor must
        // anything take the place of a damaged archive: those are set aside.
        var isOther = old == nil && exists(file(id))
        if let mark = old?.marks.first(where: { $0.path == transcript }), let length = mark.length,
            let data = found.first(where: { $0.path == transcript })?.data {
            isOther = data.count < length || Self.digest(data.prefix(length)) != mark.digest
        }
        let key = SymmetricKey(size: .bits256)
        guard let sealed = try? await seal.seal(key.withUnsafeBytes { Data($0) }) else { return }
        // A run may have begun meanwhile, or it was just given back.
        guard alive[id] == nil, list?.sessions.first(where: { $0.id == id })?.used == used else { return }
        // The switch was turned off meanwhile, and the open key may be about to go.
        guard sealed.key != .open || wanted != .locked else { return }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let packed = try? encoder.encode(found), let box = try? AES.GCM.seal(packed, using: key, authenticating: Data(id.utf8)).combined else { return }
        let marks = found.map { Archive.Mark(path: $0.path, length: $0.data?.count, digest: $0.data.map { Self.digest($0) }) }
        let made = Archive(key: sealed, marks: marks, box: box, check: Self.digest(box))
        guard keep(made, id, packed: packed, key: key, settingAside: isOther) else { return }
        drop(marks, id)
    }

    /// Writes it beside its place, reads it back and compares, and only then puts it there.
    private func keep(_ archive: Archive, _ id: String, packed: Data, key: SymmetricKey, settingAside: Bool) -> Bool {
        let new = store.appending(path: ".new-\(UUID().uuidString)")
        defer { unlink(new.path) }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        do {
            try makeStore()
            let written = try encoder.encode(archive)
            try put(written, new)
            let read = try Data(contentsOf: new)
            let back = try PropertyListDecoder().decode(Archive.self, from: read)
            guard read == written, back.key == archive.key, back.check == archive.check, Self.digest(back.box) == back.check,
                try AES.GCM.open(AES.GCM.SealedBox(combined: back.box), using: key, authenticating: Data(id.utf8)) == packed
            else { return false }
        } catch { return false }
        // A second name for the one that is there, so that there is no moment without it.
        let aside = store.appending(path: "\(id).old-\(UUID().uuidString)")
        guard !settingAside || link(file(id).path, aside.path) == 0 else { return false }
        guard rename(new.path, file(id).path) == 0 else {
            unlink(aside.path)
            return false
        }
        return true
    }

    /// Removes the originals that are still just as they were packed.
    private func drop(_ marks: [Archive.Mark], _ id: String) {
        let transcript = transcriptPath(id)
        func same(_ mark: Archive.Mark) -> URL? {
            guard let url = place(mark.path, id), kind(url) == S_IFREG, let data = try? Data(contentsOf: url), Self.digest(data) == mark.digest else { return nil }
            return url
        }
        if let mark = marks.first(where: { $0.path == transcript }), let url = place(mark.path, id), kind(url) != nil {
            guard let url = same(mark), unlink(url.path) == 0 else { return }
        }
        for mark in marks where mark.digest != nil && mark.path != transcript {
            if let url = same(mark) { unlink(url.path) }
        }
        // Only the empty ones go.
        for mark in marks.reversed() where mark.digest == nil {
            if let url = place(mark.path, id) { rmdir(url.path) }
        }
    }

    // MARK: Giving back

    /// Whether there is something to continue.
    func isThere(_ id: UUID) -> Bool {
        let id = id.uuidString.lowercased()
        return exists(file(id)) || place(transcriptPath(id), id).map { kind($0) == S_IFREG } == true
    }

    /// Puts the files back where they were, never over one that is there. The archive stays until it is put away again.
    func giveBack(_ session: UUID) async -> Given {
        let id = session.uuidString.lowercased()
        load()
        if let url = place(transcriptPath(id), id), kind(url) == S_IFREG {
            touch(id)
            return .given
        }
        guard exists(file(id)) else { return .gone }
        guard let archive = stored(id) else { return .damaged }
        guard let data = await seal.open(archive.key) else { return .locked }
        guard let packed = try? AES.GCM.open(AES.GCM.SealedBox(combined: archive.box), using: SymmetricKey(data: data), authenticating: Data(id.utf8)),
            let items = try? PropertyListDecoder().decode([Item].self, from: packed)
        else { return .damaged }
        // All of it is looked at before anything is written.
        var missing: [(item: Item, url: URL)] = []
        for item in items {
            guard let url = place(item.path, id) else { return .occupied }
            switch kind(url) {
            case nil: missing.append((item, url))
            case S_IFDIR? where item.data == nil: break
            case S_IFREG? where item.data != nil && (try? Data(contentsOf: url)) == item.data: break
            default: return .occupied
            }
        }
        let transcript = transcriptPath(id)
        missing = missing.filter { $0.item.path != transcript } + missing.filter { $0.item.path == transcript }
        var made: [URL] = []
        for (item, url) in missing {
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                if let data = item.data {
                    // In skymac's folder, on the same disk, so that the next launch finds what a crash left.
                    let new = store.appending(path: ".back-\(UUID().uuidString)")
                    defer { unlink(new.path) }
                    try put(data, new)
                    guard chmod(new.path, mode_t(item.mode)) == 0, (try? Data(contentsOf: new)) == data,
                        renamex_np(new.path, url.path, UInt32(RENAME_EXCL)) == 0
                    else { throw CocoaError(.fileWriteUnknown) }
                } else {
                    guard mkdir(url.path, mode_t(item.mode)) == 0, chmod(url.path, mode_t(item.mode)) == 0 else { throw CocoaError(.fileWriteUnknown) }
                }
                made.append(url)
            } catch {
                // Back to how it was.
                for url in made.reversed() where unlink(url.path) != 0 { rmdir(url.path) }
                return .failed
            }
        }
        touch(id)
        // If no request follows, it goes away again like any other.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(601))
            await self?.putAway(idle: 600)
        }
        return .given
    }

    // MARK: What is kept

    /// Whether it was cleared or removed, so that there is nothing to go on with.
    func isRemoved(_ session: String) -> Bool {
        guard let id = Self.plain(session) else { return false }
        load()
        return list?.sessions.first { $0.id == id }.map { $0.removed == true } ?? true
    }

    /// For Delete All Data, after which skymac quits: the earlier ones too, and one whose run was just stopped.
    func removeAll() {
        load()
        alive = [:]
        for session in list?.sessions ?? [] { if let id = UUID(uuidString: session.id) { remove(id) } }
        for url in archives() { unlink(url.path) }
    }

    func kept() -> [Kept] {
        load()
        var aside: [String: Int] = [:]
        for url in archives() where url.lastPathComponent.count > 36 { aside[String(url.lastPathComponent.prefix(36)), default: 0] += size(url) ?? 0 }
        return (list?.sessions ?? []).compactMap { session in
            guard let id = UUID(uuidString: session.id), let plain = Self.plain(session.id), let bytes = size(file(plain)) else { return nil }
            return Kept(id: id, used: session.used, bytes: bytes + (aside[plain] ?? 0), isEarlier: session.earlier)
        }.sorted { $0.used > $1.used }
    }

    /// Removes a listed conversation for good: what is kept, and what is in Claude Code's folder if it was given back.
    /// False while a run of it is alive, and then nothing is removed.
    @discardableResult
    func remove(_ session: UUID) -> Bool {
        let id = session.uuidString.lowercased()
        load()
        guard alive[id] == nil, let index = list?.sessions.firstIndex(where: { $0.id == id }) else { return false }
        list?.sessions[index].removed = true
        save()
        for url in archives() where url.lastPathComponent.hasPrefix(id + ".old-") { unlink(url.path) }
        unlink(file(id).path)
        erase(id)
        return true
    }

    /// The originals of a removed one. While they cannot all be looked at, none is touched and it stays listed.
    private func erase(_ id: String) {
        guard hasProject, let found = originals(id, reading: false) else { return }
        // What is in a folder goes before the folder.
        for item in found.reversed() {
            guard let url = place(item.path, id) else { continue }
            if kind(url) == S_IFDIR { rmdir(url.path) } else { unlink(url.path) }
        }
        if originals(id, reading: false)?.isEmpty == true { forget(id) }
    }

    /// The archive goes with its last entry. `sessions`: those that entries still hold. One that no entry holds
    /// also stays while it was used after `usedBefore`: a crash can leave one without an entry.
    func prune(keeping sessions: Set<UUID>, usedBefore: Date = .distantFuture) {
        load()
        for session in list?.sessions ?? [] where !session.earlier && alive[session.id] == nil && session.used < usedBefore {
            if let id = UUID(uuidString: session.id), !sessions.contains(id), exists(file(session.id)) { remove(id) }
        }
    }

    /// For Clear Activity: all but the earlier ones and those in use, also one that is not put away yet.
    func clear() {
        load()
        for session in list?.sessions ?? [] where !session.earlier && alive[session.id] == nil {
            if let id = UUID(uuidString: session.id) { remove(id) }
        }
    }

    /// For the switch: only the small keys are sealed anew. False if one is still sealed to another key,
    /// and then that key must be kept.
    func reseal(to key: Journal.Entry.Sealed.Key, _ turn: @MainActor (Journal.Entry.Sealed) -> Journal.Entry.Sealed?) async -> Bool {
        wanted = key
        var isAll = true
        for url in archives() {
            guard let old = stored(at: url), old.key.key != key else { continue }
            let new = await turn(old.key)
            // Read again: it may have been put away anew meanwhile.
            guard let new, var archive = stored(at: url), archive.key == old.key else {
                isAll = false
                continue
            }
            archive.key = new
            let beside = store.appending(path: ".new-\(UUID().uuidString)")
            defer { unlink(beside.path) }
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            guard let written = try? encoder.encode(archive), (try? put(written, beside)) != nil, (try? Data(contentsOf: beside)) == written,
                rename(beside.path, url.path) == 0
            else {
                isAll = false
                continue
            }
        }
        return isAll
    }

    /// Whether anything kept still needs this key to be opened. While it does, the key must not be removed.
    func isSealed(to key: Journal.Entry.Sealed.Key) -> Bool { putting > 0 || archives().contains { stored(at: $0)?.key.key == key } }

    // MARK: The list

    private var listFile: URL { store.appending(path: "list.json") }

    private func load() {
        guard list == nil else { return }
        // What a crash left half written. One of them is a conversation in clear.
        let left = [".back-", ".new-", ".list.json."]
        for name in (try? FileManager.default.contentsOfDirectory(atPath: store.path)) ?? [] where left.contains(where: name.hasPrefix) {
            unlink(store.appending(path: name).path)
        }
        let decoder = JSONDecoder()
        let isFirst = !exists(listFile)
        var found = (try? Data(contentsOf: listFile)).flatMap { try? decoder.decode(List.self, from: $0) } ?? List()
        // An archive that the list lost is the person's to remove.
        for name in (try? FileManager.default.contentsOfDirectory(atPath: store.path)) ?? [] where Self.plain(name) == name {
            if !found.sessions.contains(where: { $0.id == name }) { found.sessions.append(List.Session(id: name, used: modified(file(name)), earlier: true)) }
        }
        // Once: the conversations that skymac's own folder held before there was a list.
        if isFirst, hasProject {
            let folder = claude.appending(path: "projects").appending(path: Self.project(work))
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasSuffix(".jsonl") {
                let id = String(name.dropLast(6))
                let url = folder.appending(path: name)
                guard Self.plain(id) == id, kind(url) == S_IFREG, !found.sessions.contains(where: { $0.id == id }) else { continue }
                found.sessions.append(List.Session(id: id, used: modified(url), earlier: true))
            }
        }
        list = found
        save()
    }

    private func touch(_ id: String) {
        if let index = list?.sessions.firstIndex(where: { $0.id == id }) {
            list?.sessions[index].used = now()
        } else {
            list?.sessions.append(List.Session(id: id, used: now(), earlier: false))
        }
        save()
    }

    private func forget(_ id: String) {
        list?.sessions.removeAll { $0.id == id }
        save()
    }

    /// If it fails, the next change writes all of it again.
    private func save() {
        guard let list, let data = try? JSONEncoder().encode(list) else { return }
        try? Journal.write(data, to: listFile)
    }

    // MARK: Files

    /// A plain UUID, as Claude Code writes it, or nil.
    private static func plain(_ text: String) -> String? { UUID(uuidString: text).map { $0.uuidString.lowercased() } == text.lowercased() ? text.lowercased() : nil }

    private static func digest(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

    private func file(_ id: String) -> URL { store.appending(path: id) }

    private func stored(_ id: String) -> Archive? { stored(at: file(id)) }

    /// Every archive in the store: `<id>`, and `<id>.old-…` for those set aside.
    private func archives() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(atPath: store.path)) ?? [])
            .filter { Self.plain(String($0.prefix(36))) != nil && ($0.count == 36 || $0.dropFirst(36).hasPrefix(".old-")) }
            .map { store.appending(path: $0) }
    }

    private func size(_ url: URL) -> Int? { (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int }

    /// Nil if it is not there or damaged.
    private func stored(at url: URL) -> Archive? {
        guard let data = try? Data(contentsOf: url), let archive = try? PropertyListDecoder().decode(Archive.self, from: data),
            Self.digest(archive.box) == archive.check
        else { return nil }
        return archive
    }

    private func makeStore() throws {
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: store.path)
    }

    /// What is at a path, without following a link. Nil if nothing is.
    private func kind(_ url: URL) -> mode_t? {
        var info = stat()
        return lstat(url.path, &info) == 0 ? info.st_mode & S_IFMT : nil
    }

    private func exists(_ url: URL) -> Bool { kind(url) != nil }

    private func modified(_ url: URL) -> Date {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date ?? now()
    }

    private var hasProject: Bool {
        let projects = claude.appending(path: "projects")
        return [claude, projects, projects.appending(path: Self.project(work))].allSatisfy { kind($0) == S_IFDIR }
    }

    private func transcriptPath(_ id: String) -> String { "projects/\(Self.project(work))/\(id).jsonl" }

    /// The four places of a session.
    private func roots(_ id: String) -> [String] {
        [transcriptPath(id), "projects/\(Self.project(work))/\(id)", "file-history/\(id)", "session-env/\(id)"]
    }

    /// Where a path from Claude Code's folder is. Nil unless it is in one of the session's places, with no link on the way.
    private func place(_ path: String, _ id: String) -> URL? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
            roots(id).contains(where: { path == $0 || (!$0.hasSuffix(".jsonl") && path.hasPrefix($0 + "/")) })
        else { return nil }
        var url = claude
        for (index, part) in parts.enumerated() {
            if let found = kind(url), found != S_IFDIR { return nil }
            url.append(path: part)
            if index == parts.count - 1, kind(url) == S_IFLNK { return nil }
        }
        return url
    }

    /// All the files and folders of a session, each folder before what is in it. Nil if anything about it
    /// is not plain: a link, something that is neither file nor folder, unreadable, or too large.
    /// Not `reading`: only where they are, of any size.
    private func originals(_ id: String, reading: Bool = true) -> [Item]? {
        var items: [Item] = []
        var bytes = 0
        func take(_ path: String) -> Bool {
            guard let url = place(path, id) else { return false }
            var info = stat()
            guard lstat(url.path, &info) == 0 else { return errno == ENOENT }
            switch info.st_mode & S_IFMT {
            case S_IFREG:
                var data: Data?
                if reading {
                    bytes += Int(info.st_size)
                    guard bytes <= Self.most, let read = try? Data(contentsOf: url) else { return false }
                    data = read
                }
                items.append(Item(path: path, data: data, mode: UInt16(info.st_mode & 0o777)))
                return true
            case S_IFDIR:
                guard path != transcriptPath(id), let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) else { return false }
                items.append(Item(path: path, data: nil, mode: UInt16(info.st_mode & 0o777)))
                return names.sorted().allSatisfy { take(path + "/" + $0) }
            default:
                return false
            }
        }
        return roots(id).allSatisfy(take) ? items : nil
    }

    /// Only for this person, and on the disk before it returns.
    static let write: Writer = { data, url in
        let descriptor = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try file.write(contentsOf: data)
        try file.synchronize()
        try file.close()
    }
}
