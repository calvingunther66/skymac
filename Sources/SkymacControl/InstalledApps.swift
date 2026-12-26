import AppKit
import FreefallCore
import SkymacCore

/// The installed apps by name, for the rules. They are read away from the main thread and kept, so that a rule finds them at once.
@MainActor
public final class InstalledApps {
    public private(set) var all: [AppName] = []
    private var reading: Task<Void, Never>?

    public init() { refresh() }

    /// For a test, which brings its own.
    init(_ all: [AppName]) { self.all = all }

    /// When the person turns to skymac: something may be new. Until it is read, the last list counts.
    public func refresh() {
        guard reading == nil else { return }
        reading = Task {
            all = await away { Self.read() }
            reading = nil
        }
    }

    public func isRunning(_ app: AppName) -> Bool {
        NSWorkspace.shared.runningApplications.contains { $0.bundleURL?.deletingPathExtension().lastPathComponent.caseInsensitiveCompare(app.file.replacing(/\.app$/, with: "")) == .orderedSame }
    }

    /// In the folders where `Hands` looks for a name, and in its order: of two files with one name it opens the first.
    /// What skymac may not use anyway is left out.
    nonisolated static func read(_ folders: [String] = OpenTarget.appDirectories(home: NSHomeDirectory())) -> [AppName] {
        var seen: Set<String> = []
        // Finder lives apart from the others. It is always running, and that is how its plain name is found.
        return [AppName(file: "Finder")] + folders.flatMap { folder in
            let files = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
            return files.compactMap { file -> AppName? in
                guard file.hasSuffix(".app"), seen.insert(file.lowercased()).inserted else { return nil }
                let url = URL(filePath: folder).appending(path: file)
                // A Bundle would stay in memory for each of them.
                let about = CFBundleCopyInfoDictionaryForURL(url as CFURL) as? [String: Any] ?? [:]
                let name = FileManager.default.displayName(atPath: url.path)
                let names = [name.hasSuffix(".app") ? String(name.dropLast(4)) : name, about["CFBundleDisplayName"] as? String].compactMap(\.self)
                let app = AppContext(name: names[0], bundleID: about["CFBundleIdentifier"] as? String)
                return Gate.offLimits(app) == nil ? AppName(file: file, names: names) : nil
            }
        }
    }
}
