import CryptoKit
import Foundation

/// One file of the natural voice. `path` is its place in the repository, `hash` its SHA-256.
struct VoiceFile: Sendable, Equatable {
    let path: String
    let size: Int
    let hash: String

    init(_ path: String, _ size: Int, _ hash: String) {
        (self.path, self.size, self.hash) = (path, size, hash)
    }

    func matches(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        var hasher = SHA256()
        var count = 0
        while true {
            guard let more = autoreleasepool(invoking: { try? handle.read(upToCount: 1 << 20) }), !more.isEmpty else { break }
            hasher.update(data: more)
            count += more.count
        }
        return count == size && hasher.finalize().map { String(format: "%02x", $0) }.joined() == hash
    }
}

/// Reading and hashing files waits for the disk, so not on a thread of Swift's pool.
func offPool<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { done in DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: work()) } }
}

/// The natural voice's files in skymac's folder: whether they are there, their download, and their removal. Only a
/// click downloads. A file that does not match is not kept and not loaded.
@MainActor
@Observable
final class VoiceFiles {
    enum State: Equatable {
        case missing
        /// Bytes that are there.
        case downloading(Int)
        case ready
        case failed(String)
    }

    enum Failure: Error, Equatable {
        case noSpace(Int)
        case mismatch(String)
    }

    /// Loads one file into a place of its own, and says how many bytes of it have come.
    typealias Fetch = @Sendable (URL, @escaping @Sendable (Int) -> Void) async throws -> URL

    static let standard = VoiceFiles(folder: Agent.support.appending(path: "Voice"))
    /// Kept free beyond the files.
    nonisolated static let spare = 200_000_000

    /// What the library takes for its cache. Its files are in Models/pocket-tts in it.
    let folder: URL
    let files: [VoiceFile]
    var total: Int { files.reduce(0) { $0 + $1.size } }
    private(set) var state = State.missing
    var onReady: () -> Void = {}

    private let fetch: Fetch
    private let free: @Sendable (URL) -> Int
    private var work: Task<Void, Never>?

    init(folder: URL, files: [VoiceFile] = VoiceFiles.manifest, fetch: @escaping Fetch = VoiceFetch.fetch, free: @escaping @Sendable (URL) -> Int = VoiceFiles.freeSpace) {
        (self.folder, self.files, self.fetch, self.free) = (folder, files, fetch, free)
        refresh()
    }

    func place(of file: VoiceFile) -> URL { folder.appending(path: "Models/pocket-tts").appending(path: file.path) }

    static func address(of file: VoiceFile) -> URL {
        URL(string: "https://huggingface.co/\(source)/resolve/\(commit)/\(file.path)")!
    }

    /// Every file is there and as long as it should be. Their contents are checked before each load.
    var isReady: Bool {
        files.allSatisfy { (try? place(of: $0).resourceValues(forKeys: [.fileSizeKey]).fileSize) == $0.size }
    }

    /// Unless a download runs.
    func refresh() {
        if case .downloading = state { return }
        if isReady { state = .ready } else if case .failed = state { return } else { state = .missing }
    }

    /// Reads every file. One that does not match is removed, and nothing is loaded.
    func check() async throws {
        let places = files.map { ($0, place(of: $0)) }
        let bad = await offPool { places.filter { !$0.0.matches($0.1) } }
        guard let first = bad.first else { return }
        for (_, url) in bad { try? FileManager.default.removeItem(at: url) }
        refresh()
        throw Failure.mismatch(first.0.path)
    }

    /// Starts it, or goes on: files that are there and match are kept.
    func download() {
        if case .downloading = state { return }
        state = .downloading(0)
        work = Task {
            do {
                try await load()
                try Task.checkCancellation()
                state = .ready
                onReady()
            } catch {
                // Cancel and Remove have set the state themselves.
                if !Task.isCancelled { state = .failed(Self.words(error)) }
            }
        }
    }

    private func load() async throws {
        var missing: [VoiceFile] = []
        var done = 0
        for file in files {
            let url = place(of: file)
            if await offPool({ file.matches(url) }) {
                done += file.size
            } else {
                try Task.checkCancellation()
                try? FileManager.default.removeItem(at: url)
                missing.append(file)
            }
        }
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let needed = missing.reduce(0) { $0 + $1.size } + Self.spare
        guard missing.isEmpty || free(folder) >= needed else { throw Failure.noSpace(needed) }
        state = .downloading(done)
        for file in missing {
            let before = done
            let loaded = try await fetch(Self.address(of: file)) { [weak self] bytes in
                Task { @MainActor in self?.came(before + min(bytes, file.size)) }
            }
            defer { try? FileManager.default.removeItem(at: loaded) }
            guard await offPool({ file.matches(loaded) }) else { throw Failure.mismatch(file.path) }
            // Not after Cancel or Remove.
            try Task.checkCancellation()
            let url = place(of: file)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: loaded, to: url)
            done += file.size
            state = .downloading(done)
        }
    }

    private func came(_ bytes: Int) {
        if case .downloading(let had) = state, bytes > had { state = .downloading(bytes) }
    }

    /// What is done stays, for the next time.
    func cancel() {
        guard case .downloading = state else { return }
        work?.cancel()
        state = .missing
    }

    func remove() {
        work?.cancel()
        try? FileManager.default.removeItem(at: folder)
        state = .missing
    }

    static func words(_ error: any Error) -> String {
        switch error {
        case Failure.noSpace(let needed): "There is not enough free space. It needs \(megabytes(needed))."
        case Failure.mismatch: "A file that came was not the expected one, so it was not kept."
        default: "The download did not finish: \(error.localizedDescription)"
        }
    }

    static func megabytes(_ bytes: Int) -> String { "\((bytes + 500_000) / 1_000_000) MB" }

    nonisolated static func freeSpace(_ folder: URL) -> Int {
        let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        return free.map(Int.init) ?? 0
    }
}
