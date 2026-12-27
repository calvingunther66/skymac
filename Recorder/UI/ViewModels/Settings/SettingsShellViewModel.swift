import SwiftUI

/// Which page is shown, and the row to scroll to on it.
@MainActor
final class SettingsShellViewModel: ObservableObject {
    @Published var selectedTab: SettingsTab
    @Published var pendingScrollTargetID: String?

    init(initialTab: SettingsTab? = nil, initialScrollTargetID: String? = nil) {
        selectedTab = initialTab ?? .general
        pendingScrollTargetID = initialScrollTargetID
    }

    /// A row's id leads to its page too.
    func go(to targetID: String) {
        if let tab = SettingsCatalog.tab(of: targetID) { selectedTab = tab }
        pendingScrollTargetID = targetID
    }
}
