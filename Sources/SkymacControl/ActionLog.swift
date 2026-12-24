import Foundation

/// What skymac did, one JSON line each, on this Mac only.
public final class ActionLog: @unchecked Sendable {
    private struct Entry: Encodable {
        let time: Date
        let app, step, verdict, detail: String
    }

    private let url: URL?
    private let queue = DispatchQueue(label: "skymac.log")

    /// Nil keeps nothing.
    public init(_ url: URL?) { self.url = url }

    public func write(app: String, step: String, verdict: String, detail: String) {
        guard let url else { return }
        // What was typed may be private: only its length is kept.
        let step = step.replacing(/^type “(.*)” into/.dotMatchesNewlines()) { "type \($0.1.count) characters into" }
        let entry = Entry(time: .now, app: app, step: step, verdict: verdict, detail: detail)
        queue.async {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            guard let line = try? encoder.encode(entry) else { return }
            let files = FileManager.default
            try? files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if let size = try? files.attributesOfItem(atPath: url.path)[.size] as? Int, size > 2_000_000 {
                try? files.removeItem(at: url.appendingPathExtension("old"))
                try? files.moveItem(at: url, to: url.appendingPathExtension("old"))
            }
            if !files.fileExists(atPath: url.path) { files.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
            guard let file = try? FileHandle(forWritingTo: url) else { return }
            defer { try? file.close() }
            _ = try? file.seekToEnd()
            try? file.write(contentsOf: line + Data("\n".utf8))
        }
    }

    /// Waits until everything so far is on disk.
    public func flush() { queue.sync {} }
}
