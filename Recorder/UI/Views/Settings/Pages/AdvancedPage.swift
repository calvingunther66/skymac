import SkymacLook
import SwiftUI

/// Rarely needed, with what cannot be taken back at the bottom. Plain values.
struct AdvancedPage: View {
    @Binding var showsVideoControls: Bool
    @Binding var showsFrameCard: Bool
    @Binding var searchesFrameIDs: Bool
    var buildInfo: [(label: String, value: String)] = []
    var commitURL: URL?
    var clearCache: () -> Void = {}
    var showSchema: () -> Void = {}
    /// Only in development builds.
    var resetMasterKey: (() -> Void)?
    var resetPage: () -> Void = {}
    var resetAll: () -> Void = {}
    var deleteAll: () -> Void = {}

    var body: some View {
        PageSection(title: "Timeline") {
            SettingToggle("Show video controls", help: "A play button that goes on through the pictures.", id: "advanced.videoControls", isOn: $showsVideoControls)
            SettingRow("App name cache", help: "Clear it if an app shows under a wrong or old name.", id: "advanced.clearCache") {
                Button("Clear Cache", action: clearCache)
            }
        }
        PageSection(title: "Developer") {
            SettingToggle("Show the frame card", help: "Frame ids and media facts in the timeline.", id: "advanced.frameCard", isOn: $showsFrameCard)
            SettingToggle("Search by frame ID", help: "In the Go to panel.", id: "advanced.frameIDSearch", isOn: $searchesFrameIDs)
            SettingRow("Database schema", id: "advanced.schema") { Button("Show…", action: showSchema) }
            if let resetMasterKey {
                SettingRow("Master key", help: "Development builds only. What it protects may become unreadable.") {
                    Button("Reset Master Key", role: .destructive, action: resetMasterKey)
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 2) {
                ForEach(buildInfo, id: \.label) { row in
                    GridRow {
                        Text(row.label).foregroundStyle(.secondary)
                        if row.label == "Git Commit", let commitURL {
                            Link(row.value, destination: commitURL)
                        } else {
                            Text(row.value).textSelection(.enabled)
                        }
                    }
                }
            }
            .font(.callout)
        }
        // It resets both sections above.
        Button("Reset This Page…", action: resetPage)
        PageSection(title: "Start over") {
            SettingRow("Reset all settings", help: "Recordings and activity stay. It asks first.", id: "advanced.resetAll") {
                Button("Reset All…", role: .destructive, action: resetAll)
            }
            SettingRow("Delete all data", help: "Recordings, activity and stored conversations, for good. It asks first.", id: "advanced.deleteAll") {
                Button("Delete All…", role: .destructive, action: deleteAll)
            }
        }
    }
}
