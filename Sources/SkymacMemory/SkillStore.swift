import Foundation

/// Something the person taught, written so that both of you can read it.
public struct Skill: Equatable, Sendable, Identifiable {
    /// Its folder: lowercase words with hyphens.
    public let id: String
    public let summary: String
    /// Markdown.
    public let steps: String
    public let file: URL
    public let learned: Date?
}

public enum SkillError: LocalizedError, Equatable {
    case name, summary, steps, missing(String), disk(String)

    public var errorDescription: String? {
        switch self {
        case .name: "a skill needs a short name with letters or digits."
        case .summary: "a skill needs a summary of one line, at most 300 characters, that says when to use it."
        case .steps: "a skill needs steps, at most 12,000 characters."
        case .missing(let name): "there is no skill called \(name)."
        case .disk(let why): "the skill could not be saved (\(why))."
        }
    }
}

/// The skills, one folder each with a SKILL.md: the format that Claude Code reads too.
public struct SkillStore: Sendable {
    public let folder: URL

    public init(_ folder: URL = .applicationSupportDirectory.appending(path: "io.github.calvingunther66.skymac/skills")) { self.folder = folder }

    public func all() -> [Skill] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.sorted().compactMap { try? read($0) }
    }

    public func read(_ name: String) throws(SkillError) -> Skill {
        guard let id = Self.id(name) else { throw .name }
        let file = folder.appending(path: id).appending(path: "SKILL.md")
        guard let text = try? String(contentsOf: file, encoding: .utf8), text.utf8.count < 60_000 else { throw .missing(name) }
        var (header, body) = ("", text)
        if let match = text.wholeMatch(of: /---\n([\s\S]*?)\n---\n?([\s\S]*)/) { (header, body) = (String(match.1), String(match.2)) }
        func value(_ key: String) -> String? {
            header.split(separator: "\n").first { $0.hasPrefix(key + ": ") }.map { String($0.dropFirst(key.count + 2)).trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
        }
        return Skill(
            id: id, summary: value("description") ?? "", steps: body.trimmingCharacters(in: .whitespacesAndNewlines), file: file,
            learned: value("learned").flatMap { try? Date($0, strategy: .iso8601) })
    }

    /// What would be written, checked. Nothing is on the disk yet, so the person can be asked first.
    public func draft(name: String, summary: String, steps: String) throws(SkillError) -> Skill {
        guard let id = Self.id(name) else { throw .name }
        let summary = summary.replacing(/\s+/, with: " ").replacing("\"", with: "'").trimmingCharacters(in: .whitespaces)
        guard !summary.isEmpty, summary.count <= 300 else { throw .summary }
        let steps = steps.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !steps.isEmpty, steps.count <= 12_000 else { throw .steps }
        return Skill(id: id, summary: summary, steps: steps, file: folder.appending(path: id).appending(path: "SKILL.md"), learned: .now)
    }

    /// Replaces a skill with the same name.
    public func save(_ skill: Skill) throws(SkillError) {
        let text = """
            ---
            name: \(skill.id)
            description: "\(skill.summary)"
            learned: \((skill.learned ?? .now).formatted(.iso8601))
            ---

            \(skill.steps)

            """
        do {
            let place = skill.file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try Data(text.utf8).write(to: skill.file, options: .atomic)
        } catch { throw .disk(error.localizedDescription) }
    }

    /// To the Trash, so it can come back.
    public func remove(_ name: String) throws(SkillError) {
        let skill = try read(name)
        do { try FileManager.default.trashItem(at: skill.file.deletingLastPathComponent(), resultingItemURL: nil) } catch { throw .disk(error.localizedDescription) }
    }

    static func id(_ name: String) -> String? {
        let plain = name.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
        let words = plain.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        let id = words.joined(separator: "-").lowercased().prefix(60)
        return id.isEmpty ? nil : String(id)
    }
}
