import Foundation
import RecorderExport
import SkymacCore

/// What stays out of every answer: apps, addresses, window titles and hidden stretches.
///
/// The person's own list is the one that retrace-mcp, a tool for Claude, already uses. skymac
/// adds to it and never takes away. A list that exists and cannot be read closes the history.
public struct HistoryRules: Sendable {
    private let list: ExportDenyList

    /// Used even when the person has no list.
    private static let standard = """
        [privacy]
        exclude_bundles = ["com.apple.keychainaccess", "com.apple.Passwords"]
        exclude_url_patterns = ["accounts.google.com", "login.microsoftonline.com", "appleid.apple.com", "/oauth", "paypal.com", "chase.com", "bankofamerica.com", "wellsfargo.com", "vault.bitwarden.com", "my.1password.com"]
        exclude_window_patterns = ["1Password", "Bitwarden", "Online Banking", "Private Browsing", "Incognito", "InPrivate"]
        exclude_hidden_segments = true
        """

    /// skymac's own file, then the one of retrace-mcp.
    public static let files = [
        URL.applicationSupportDirectory.appending(path: "io.github.calvingunther66.skymac/history.toml"),
        URL.homeDirectory.appending(path: "dev/retrace-mcp/retrace_mcp.toml"),
    ]

    public static func load(_ files: [URL] = files) throws(HistoryError) -> HistoryRules {
        var list = ExportDenyList.parse(toml: standard)
        for file in files where FileManager.default.fileExists(atPath: file.path) {
            guard let own = try? ExportDenyList.load(path: file.path) else { throw .rules(file.lastPathComponent) }
            list = list.merged(with: own)
        }
        return HistoryRules(list: list)
    }

    func allows(bundleID: String?, windows: [String?], urls: [String?], isHidden: Bool) -> Bool {
        if let bundleID, Gate.holdsSecrets(bundleID) { return false }
        return list.violation(bundleIDs: [bundleID], urls: urls, windowTitles: windows, isHidden: isHidden) == nil
    }
}
