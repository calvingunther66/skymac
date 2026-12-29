import AppKit
import UniformTypeIdentifiers

/// The apps whose copies the clipboard history does not keep: their bundle ids in the settings, one on a line.
enum IgnoredApps {
    static let key = "clipboardIgnoredApps"

    static func ids(_ stored: String) -> [String] { stored.split(separator: "\n").map(String.init) }

    static func adding(_ apps: [URL], to stored: String) -> String {
        var ids = ids(stored)
        for id in apps.compactMap({ Bundle(url: $0)?.bundleIdentifier }) where !ids.contains(id) { ids.append(id) }
        return ids.joined(separator: "\n")
    }

    static func removing(_ id: String, from stored: String) -> String { ids(stored).filter { $0 != id }.joined(separator: "\n") }

    /// The app's name, or its id once it is gone.
    static func name(_ id: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { FileManager.default.displayName(atPath: $0.path) } ?? id
    }

    @MainActor static func choose(_ chosen: @escaping ([URL]) -> Void) {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(filePath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.begin { response in MainActor.assumeIsolated { if response == .OK { chosen(panel.urls) } } }
    }
}
