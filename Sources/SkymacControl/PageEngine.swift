import Foundation

/// Which kind of Chromium draws an app's pages. It describes a page only to someone who asks for it.
enum PageEngine {
    case browser, electron

    /// Found by what is in the app, not by its name: every Chromium keeps its pictures and texts in `resources.pak`.
    static func of(_ app: URL?) -> PageEngine? {
        guard let folder = app?.appending(path: "Contents/Frameworks") else { return nil }
        let files = FileManager.default
        let engines = ((try? files.contentsOfDirectory(atPath: folder.path)) ?? []).filter {
            $0.hasSuffix(".framework") && files.fileExists(atPath: folder.appending(path: "\($0)/Resources/resources.pak").path)
        }
        return engines.isEmpty ? nil : engines.contains("Electron Framework.framework") ? .electron : .browser
    }
}
