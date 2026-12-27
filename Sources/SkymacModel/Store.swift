import Foundation

public enum ModelError: Error, Equatable {
    case badID, exists, unknown
    /// The card that was shown is not the one the model has now.
    case cardChanged
    case notOffered
    /// The socket could not be opened.
    case socket
}

/// What is on disk. `models/ID.json` is what the model reads: its id, its key and where the socket is. What the owner agreed to is in
/// another file, which a model has no reason to read. Both are only for the owner.
struct Store {
    struct Entry: Codable, Equatable {
        /// The card that was agreed to.
        var card: ModelCard?
        var settings: [String: JobSetting] = [:]
        /// A card with the right key that nobody has agreed to yet.
        var asked: ModelCard?
        var hasConnected = false
    }

    let folder: URL
    var socket: URL { folder.appending(path: "models.sock") }
    var models: URL { folder.appending(path: "models") }
    var compared: ComparedFile { ComparedFile(url: models.appending(path: "compared.jsonl")) }
    /// No id has a `_`, so no model can have this name.
    private var chosen: URL { models.appending(path: "chosen_models.json") }

    func file(_ id: String) -> URL { models.appending(path: "\(id).json") }

    /// Whatever the file says, `plan` never gets Use and two models never both have it. The file is no protection against other programs
    /// that run as the owner: what one writes there is taken as agreed to.
    func load() -> (entries: [String: Entry], keys: [String: String]) {
        guard let data = try? Data(contentsOf: chosen), let file = try? JSON.read(data), let stored = file["models"]?.object else { return ([:], [:]) }
        var entries: [String: Entry] = [:]
        var keys: [String: String] = [:]
        for (id, json) in stored where ModelCard.isID(id) {
            var entry = (try? JSONDecoder().decode(Entry.self, from: json.data)) ?? Entry()
            if entry.card?.id != id { (entry.card, entry.settings) = (nil, [:]) }
            if entry.asked?.id != id { entry.asked = nil }
            let usable = entry.card?.usable ?? []
            entry.settings = Dictionary(uniqueKeysWithValues: usable.map { job in
                let setting = entry.settings[job.rawValue] ?? .off
                return (job.rawValue, job.settings.contains(setting) ? setting : .compare)
            })
            entries[id] = entry
            if let data = try? Data(contentsOf: self.file(id)), let key = (try? JSON.read(data))?["key"]?.string, key.utf8.count >= 32 { keys[id] = key }
        }
        // Two with Use for one job are not possible, so neither has it.
        for job in ModelJob.used {
            let using = entries.filter { $0.value.settings[job.rawValue] == .use }.keys
            if using.count > 1 { for id in using { entries[id]?.settings[job.rawValue] = .compare } }
        }
        return (entries, keys)
    }

    func save(_ entries: [String: Entry]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try write(try encoder.encode(["models": entries]), to: chosen)
    }

    /// The file for a new model, with a key of its own.
    func make(_ id: String, key: String) throws {
        let fields: JSON = ["id": .string(id), "key": .string(key), "socket": .string(socket.path)]
        try write(fields.data, to: file(id))
    }

    static func newKey() -> String {
        var random = SystemRandomNumberGenerator()
        return (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &random)) }.joined()
    }

    func delete(_ id: String) { try? FileManager.default.removeItem(at: file(id)) }

    /// Readable by the owner only, in a folder that only the owner can enter, and whole or not there.
    private func write(_ data: Data, to url: URL) throws {
        let files = FileManager.default
        try files.createDirectory(at: models, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: models.path)
        let new = url.appendingPathExtension("new")
        try? files.removeItem(at: new)
        guard files.createFile(atPath: new.path, contents: data, attributes: [.posixPermissions: 0o600]), rename(new.path, url.path) == 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
    }
}
