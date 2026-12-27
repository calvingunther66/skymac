import Foundation

/// What a model did beside skymac or Claude, one JSON line each, in `models/compared.jsonl`. Only kinds of steps and numbers: never a name,
/// typed text, a goal, an app or anything else from the screen.
public struct Comparison: Codable, Equatable, Sendable {
    public var time: Date
    public var model: String
    public var job: ModelJob
    /// The kind of step that was taken, and the kind that the model would have taken.
    public var theirs: String
    public var ours: String
    /// The same kind, and on the same thing.
    public var same: Bool
    public var seconds: Double

    static let kinds: Set = ["press", "click", "type", "keys", "scroll", "wait", "open", "path", "done", "none", "no answer"]

    /// A kind that skymac does not know is kept as "other", so that no text can get in here.
    public init(model: String, job: ModelJob, theirs: String, ours: String, same: Bool, seconds: Double, time: Date = .now) {
        func known(_ kind: String) -> String { Self.kinds.contains(kind) ? kind : "other" }
        (self.time, self.model, self.job, self.theirs, self.ours, self.same, self.seconds) = (time, model, job, known(theirs), known(ours), same, seconds)
    }
}

/// How often it was the same.
public struct Tally: Equatable, Sendable {
    public var same = 0
    public var of = 0

    public init(same: Int = 0, of: Int = 0) { (self.same, self.of) = (same, of) }

    mutating func add(_ wasSame: Bool) {
        of += 1
        if wasSame { same += 1 }
    }
}

/// The file, readable by the owner only, and bounded like the action log. Used on the hub's queue.
struct ComparedFile {
    let url: URL
    var limit = 1_000_000
    private var old: URL { url.appendingPathExtension("old") }

    /// True if the file was full and started anew.
    @discardableResult
    func add(_ comparison: Comparison) -> Bool {
        let files = FileManager.default
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let line = try? encoder.encode(comparison) else { return false }
        var isNew = false
        if let size = try? files.attributesOfItem(atPath: url.path)[.size] as? Int, size > limit {
            isNew = true
            try? files.removeItem(at: old)
            try? files.moveItem(at: url, to: old)
        }
        if !files.fileExists(atPath: url.path) { files.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
        // What could not be written is not counted: read the file again.
        guard let file = try? FileHandle(forWritingTo: url) else { return true }
        defer { try? file.close() }
        do {
            _ = try file.seekToEnd()
            try file.write(contentsOf: line + Data("\n".utf8))
        } catch {
            return true
        }
        return isNew
    }

    private func lines(_ url: URL) -> [(Data, Comparison)] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return ((try? Data(contentsOf: url)) ?? Data()).split(separator: UInt8(ascii: "\n")).compactMap { line in
            (try? decoder.decode(Comparison.self, from: Data(line))).map { (Data(line), $0) }
        }
    }

    func tallies() -> [String: [ModelJob: Tally]] {
        var found: [String: [ModelJob: Tally]] = [:]
        for (_, comparison) in lines(old) + lines(url) {
            found[comparison.model, default: [:]][comparison.job, default: Tally()].add(comparison.same)
        }
        return found
    }

    /// For a model that is removed. Another with the same id starts from nothing.
    func forget(_ model: String) {
        for url in [old, url] where FileManager.default.fileExists(atPath: url.path) {
            let kept = lines(url).filter { $0.1.model != model }.reduce(into: Data()) { $0 += $1.0 + Data("\n".utf8) }
            // Written over, so that it stays readable by the owner only.
            guard let file = try? FileHandle(forWritingTo: url) else { continue }
            defer { try? file.close() }
            try? file.truncate(atOffset: 0)
            try? file.write(contentsOf: kept)
        }
    }
}
