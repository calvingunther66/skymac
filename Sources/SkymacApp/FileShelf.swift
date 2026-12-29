import AppKit
import UniformTypeIdentifiers

/// Where skymac's own copies go when they leave the shelf. A test has one of its own, not the person's Trash.
protocol ShelfTrash {
    func trash(_ url: URL) throws
}

struct SystemTrash: ShelfTrash {
    func trash(_ url: URL) throws { try FileManager.default.trashItem(at: url, resultingItemURL: nil) }
}

/// A file that exists only as a promise, from Mail, Photos or a browser. Whoever promised writes it into the folder.
protocol ShelfPromise {
    /// Called inside a drag callback: macOS 27 asserts otherwise.
    func receive(into folder: URL, done: @escaping @Sendable (URL, (any Error)?) -> Void)
}

/// A file on the shelf, as a row shows it.
struct ShelfRow: Equatable, Identifiable {
    let id: Int
    var name: String
    var size: Int?
    var isFolder = false
    /// skymac's own copy, of a file that was only promised.
    var isCopy = false
    var isMissing = false

    var detail: String {
        if isMissing { return isCopy ? "Not found. Copy kept by skymac" : "Not found" }
        let size = isFolder ? "Folder" : size.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
        return [size, isCopy ? "Copy kept by skymac" : nil].compactMap(\.self).joined(separator: " · ")
    }

    /// By what the name says it is, so that the file is not opened.
    var type: UTType { isFolder ? .folder : UTType(filenameExtension: (name as NSString).pathExtension) ?? .data }
}

/// Files that they put down at the notch. It points to them: nothing of theirs is moved, copied, changed or deleted.
/// Only promised files have a copy, in skymac's own folder "Shelf", and that goes to the Trash, never away.
///
/// After a start nothing is resolved or looked at until they ask: macOS may ask about Desktop, Documents and Downloads.
/// Names and paths are in one file that only they can read, and nowhere else: no setting, log, journal or history.
@MainActor
final class FileShelf {
    static let most = 20
    static let folderName = "Shelf", fileName = "shelf.json"

    private struct Item: Codable {
        let id: Int
        var name: String
        var size: Int?
        var isFolder = false
        var path: String
        /// Of a file of theirs.
        var bookmark: Data?
        /// Of skymac's copy: its own folder and name, under "Shelf".
        var copy: String?
    }

    /// Something that is shown changed.
    var onChange: () -> Void = {}
    /// Why something was not done, for one line.
    private(set) var note: String?

    private let support: URL
    private var copies: URL { support.appending(path: Self.folderName, directoryHint: .isDirectory) }
    private var file: URL { support.appending(path: Self.fileName) }
    private let trash: any ShelfTrash
    private let resolve: (Data) -> URL?
    private let canSend: @MainActor ([URL]) -> Bool
    private let send: @MainActor ([URL]) -> Void
    private let reveal: (URL) -> Void
    private var items: [Item] = []
    /// What was looked at since the start: where it is, or nil if it is not found. Nothing for one not looked at.
    private var found: [Int: URL?] = [:]
    /// Folders of promises that have not arrived.
    private var waiting: Set<String> = []
    /// Higher once the shelf was emptied: what arrives for an earlier one is not put on it.
    private var round = 0

    init(
        folder: URL, trash: any ShelfTrash = SystemTrash(), resolve: @escaping (Data) -> URL? = FileShelf.resolved,
        canSend: @escaping @MainActor ([URL]) -> Bool = AirDrop.can,
        send: @escaping @MainActor ([URL]) -> Void = AirDrop.open,
        reveal: @escaping (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    ) {
        (support, self.trash, self.resolve, self.canSend, self.send, self.reveal) = (folder, trash, resolve, canSend, send, reveal)
        let saved = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Item].self, from: $0) } ?? []
        // A file that was tampered with must not name anything outside the folder.
        items = Array(saved.filter { $0.copy.map(Self.isCopyName) ?? ($0.bookmark != nil) }.prefix(Self.most))
    }

    nonisolated static func resolved(_ bookmark: Data) -> URL? {
        var isStale = false
        return try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &isStale)
    }

    private static func isCopyName(_ copy: String) -> Bool {
        let parts = copy.split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && UUID(uuidString: String(parts[0])) != nil && !["", ".", ".."].contains(parts[1])
    }

    var isEmpty: Bool { items.isEmpty }
    /// Promised files that have not arrived.
    var receiving: Int { waiting.count }

    var rows: [ShelfRow] {
        items.map { item in
            let isMissing = if case .some(.none) = found[item.id] { true } else { false }
            return ShelfRow(id: item.id, name: item.name, size: item.size, isFolder: item.isFolder, isCopy: item.copy != nil, isMissing: isMissing)
        }
    }

    // MARK: Putting down

    /// Files that are somewhere: only a note of where.
    func add(_ urls: [URL]) {
        note = nil
        var refused = 0
        for url in urls where url.isFileURL {
            let path = url.standardizedFileURL.path
            guard !items.contains(where: { $0.path == path }) else { continue }
            guard items.count + waiting.count < Self.most else {
                refused += 1
                continue
            }
            guard let bookmark = try? url.bookmarkData() else {
                note = "A file could not be put on the shelf."
                continue
            }
            put(url, bookmark: bookmark, copy: nil)
        }
        if refused > 0 { sayFull(refused) }
        save()
        onChange()
    }

    /// Each into a new folder of its own, so that nothing is written over.
    func receive(_ promises: [any ShelfPromise]) {
        guard !promises.isEmpty else { return }
        var refused = 0
        for promise in promises {
            guard items.count + waiting.count < Self.most else {
                refused += 1
                continue
            }
            let name = UUID().uuidString, folder = copies.appending(path: name, directoryHint: .isDirectory)
            do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) } catch {
                note = "A file could not be received."
                continue
            }
            waiting.insert(name)
            promise.receive(into: folder) { [weak self, round = round] url, error in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.arrived(url, error: error, in: name, round: round) } }
            }
        }
        if refused > 0 { sayFull(refused) }
        onChange()
    }

    /// The name is the sender's and is not trusted: only what lies right in the folder is taken, and nothing else is touched.
    private func arrived(_ url: URL, error: (any Error)?, in folderName: String, round: Int) {
        waiting.remove(folderName)
        let folder = copies.appending(path: folderName, directoryHint: .isDirectory)
        let name = url.standardizedFileURL.lastPathComponent, here = folder.appending(path: name)
        let type = (try? FileManager.default.attributesOfItem(atPath: here.path))?[.type] as? FileAttributeType
        // Failed partway: what was written goes too, unless the same promise already put a file here on a row.
        if error != nil, !items.contains(where: { $0.copy?.hasPrefix(folderName + "/") == true }) { _ = putAway(folder) }
        guard error == nil, !["", ".", "..", "/"].contains(name),
            url.standardizedFileURL.deletingLastPathComponent().resolvingSymlinksInPath().path == folder.resolvingSymlinksInPath().path,
            type == .typeRegular || type == .typeDirectory
        else {
            // Nothing is said about one for a shelf that was emptied.
            if round == self.round { note = "A file could not be received." }
            // Only if it is empty.
            rmdir(folder.path)
            return onChange()
        }
        let copy = folderName + "/" + name
        guard !items.contains(where: { $0.copy == copy }) else { return }
        // No room left, or the shelf was emptied meanwhile.
        guard round == self.round, items.count < Self.most else {
            try? trash.trash(here)
            rmdir(folder.path)
            if round == self.round { sayFull(1) }
            return onChange()
        }
        put(here, bookmark: nil, copy: copy)
        save()
        onChange()
    }

    private func put(_ url: URL, bookmark: Data?, copy: String?) {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey, .isPackageKey])
        let isFolder = values?.isDirectory == true && values?.isPackage != true
        let id = (items.map(\.id).max() ?? 0) + 1
        items.append(Item(id: id, name: url.lastPathComponent, size: values?.fileSize, isFolder: isFolder, path: url.standardizedFileURL.path, bookmark: bookmark, copy: copy))
        // It was just in their hand.
        found[id] = url
    }

    private func sayFull(_ refused: Int) { note = "The shelf holds \(Self.most) files. \(refused) not added." }

    // MARK: Looking

    /// Their click on the tab: where everything is now.
    func look() {
        for item in items { locate(item.id) }
        save()
        onChange()
    }

    @discardableResult private func locate(_ id: Int) -> URL? {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        let item = items[index]
        let url = item.copy.map { copies.appending(path: $0) } ?? item.bookmark.flatMap(resolve)
        guard let url, FileManager.default.fileExists(atPath: url.path) else {
            found[id] = .some(nil)
            return nil
        }
        found[id] = url
        // Renamed or moved: the row and the note of where follow.
        if item.copy == nil, url.standardizedFileURL.path != item.path {
            items[index].name = url.lastPathComponent
            items[index].path = url.standardizedFileURL.path
            if let bookmark = try? url.bookmarkData() { items[index].bookmark = bookmark }
        }
        return url
    }

    /// For their drag or click, of one or of all. What is not found is left out.
    func urls(_ id: Int? = nil) -> [URL] {
        let urls = items.filter { id == nil || $0.id == id }.compactMap { locate($0.id) }
        save()
        onChange()
        return urls
    }

    func show(_ id: Int) {
        if let url = urls(id).first { reveal(url) }
    }

    // MARK: AirDrop

    /// Only for what was looked at already: asking must not look.
    private var known: [URL] { items.compactMap { found[$0.id] ?? nil } }

    var canAirDrop: Bool { !items.isEmpty && items.allSatisfy { found[$0.id] != nil } && !known.isEmpty && canSend(known) }

    /// Their click. macOS's own window, where they pick the receiver.
    func airDrop() {
        let urls = urls()
        if !urls.isEmpty { send(urls) }
    }

    // MARK: Taking off

    func remove(_ id: Int) {
        note = nil
        if let index = items.firstIndex(where: { $0.id == id }), letGo(items[index]) {
            items.remove(at: index)
            found[id] = nil
        }
        save()
        onChange()
    }

    /// Off the shelf, all of them, and copies that are on no row, as after a quit while one arrived.
    /// False if the Trash did not take a copy, which then stays.
    @discardableResult func clear() -> Bool {
        note = nil
        items = items.filter { !letGo($0) }
        found = found.filter { id, _ in items.contains { $0.id == id } }
        save()
        var isCleared = !items.contains { $0.copy != nil }
        let kept = Set(items.compactMap { $0.copy?.split(separator: "/").first.map(String.init) })
        // Not where something is still to arrive.
        for name in (try? FileManager.default.contentsOfDirectory(atPath: copies.path)) ?? [] where !kept.contains(name) && !waiting.contains(name) && name != ".DS_Store" {
            if !putAway(copies.appending(path: name)) { (isCleared, note) = (false, Self.refusal) }
        }
        if isCleared { rmdir(copies.path) }
        onChange()
        return isCleared
    }

    /// For Reset All and Delete All Data, which may quit before a promise arrives: also what is still waited for.
    /// What the sender writes after this fails, lands in the Trash, or goes there when it says it is done.
    @discardableResult func empty() -> Bool {
        round += 1
        waiting = []
        return clear()
    }

    /// A folder of skymac's own, with whatever is in it. False if the Trash did not take it.
    private func putAway(_ folder: URL) -> Bool { rmdir(folder.path) == 0 || (try? trash.trash(folder)) != nil }

    static let refusal = "The Trash did not take skymac’s copy, so it stays."

    func forgetNote() { note = nil }

    /// Whether it may leave the shelf. A file of theirs always may, and is not touched.
    private func letGo(_ item: Item) -> Bool {
        guard let copy = item.copy else { return true }
        let url = copies.appending(path: copy), folder = url.deletingLastPathComponent()
        // Not there any more: nothing to put away.
        if (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil {
            do { try trash.trash(url) } catch {
                note = Self.refusal
                return false
            }
        }
        rmdir(folder.path)
        return true
    }

    /// Readable by them alone, from the first byte.
    private func save() {
        guard !items.isEmpty else {
            unlink(file.path)
            return
        }
        guard let data = try? JSONEncoder().encode(items), (try? Data(contentsOf: file)) != data else { return }
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let new = support.appending(path: Self.fileName + ".new")
        unlink(new.path)
        guard FileManager.default.createFile(atPath: new.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
        rename(new.path, file.path)
    }
}

/// macOS's own AirDrop window.
@MainActor
enum AirDrop {
    private static var service: NSSharingService?

    static func can(_ urls: [URL]) -> Bool { NSSharingService(named: .sendViaAirDrop)?.canPerform(withItems: urls) == true }

    /// skymac comes to the front, or the window would open behind the others. Only ever on their click.
    static func open(_ urls: [URL]) {
        service = NSSharingService(named: .sendViaAirDrop)
        NSApp.activate()
        service?.perform(withItems: urls)
    }
}
