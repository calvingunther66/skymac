import Foundation

/// Cleans noisy Chrome PWA prefixes from dashboard window titles.
enum DashboardWindowTitleFormatter {
    private static let chromePWABundlePrefixes = [
        "com.google.Chrome.app.",
        "com.google.Chrome.canary.app."
    ]

    private static let chromeBrowserBundleIDs: Set<String> = [
        "com.google.Chrome",
        "com.google.Chrome.canary"
    ]

    static func displayTitle(for rawTitle: String, appBundleID: String) -> String {
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return rawTitle }

        if isChromePWABundleID(appBundleID) {
            return stripChromePWAPrefix(from: title)
        }

        if chromeBrowserBundleIDs.contains(appBundleID),
           title.localizedCaseInsensitiveContains(" web - ") {
            return stripChromePWAPrefix(from: title)
        }

        return title
    }

    private static func isChromePWABundleID(_ bundleID: String) -> Bool {
        chromePWABundlePrefixes.contains { bundleID.hasPrefix($0) }
    }

    private static func stripChromePWAPrefix(from title: String) -> String {
        guard let separatorRange = title.range(of: " - ") else {
            return title
        }

        var stripped = String(title[separatorRange.upperBound...])
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Drop leading unread-count badges (for example "(4) ").
        stripped = stripped.replacingOccurrences(
            of: #"^\(\d+\)\s*"#,
            with: "",
            options: .regularExpression
        )

        return stripped.isEmpty ? title : stripped
    }
}
