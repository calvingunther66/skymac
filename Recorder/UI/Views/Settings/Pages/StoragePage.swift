import SkymacLook
import SwiftUI

/// How long recordings stay and where. Plain values.
struct StoragePage: View {
    static let retentionOptions: [(days: Int, label: String)] = [
        (3, "3 days"), (7, "1 week"), (14, "2 weeks"), (30, "1 month"), (60, "2 months"), (90, "3 months"), (180, "6 months"), (365, "1 year"),
        (0, "Forever"),
    ]

    @Binding var retentionDays: Int
    /// The length was changed, and takes a while to act.
    var isRetentionPending = false
    var noteShown: () -> Void = {}
    var restart: () -> Void = {}
    var historyFolder: String
    var hasHistoryFolder = true
    var isRecording = false
    var needsRestart = false
    var chooseHistoryFolder: () -> Void = {}
    var canResetFolders = false
    var resetFolders: () -> Void = {}
    @Binding var usesRewind: Bool
    @Binding var rewindCutoff: Date
    var rewindCutoffWarning: String?
    var isRefreshingCutoff = false
    var resetCutoff: () -> Void = {}
    var rewindFolder: String
    var hasRewindFolder = true
    var chooseRewindFolder: () -> Void = {}

    var body: some View {
        PageSection(title: "How long") {
            SettingRow("Keep recordings for", help: usesRewind ? "Rewind’s own data is not touched." : nil, id: "storage.retention") {
                Picker("Keep recordings for", selection: $retentionDays) {
                    ForEach(Self.retentionOptions, id: \.days) { Text($0.label).tag($0.days) }
                    if !Self.retentionOptions.contains(where: { $0.days == retentionDays }) { Text("\(retentionDays) days").tag(retentionDays) }
                }
                .labelsHidden()
                .fixedSize()
            }
            if isRetentionPending {
                HStack {
                    SettingNote("Takes effect within an hour, or at the next launch.")
                    Spacer(minLength: 12)
                    Button("Restart Now", action: restart)
                }
                .onAppear(perform: noteShown)
            }
        }
        PageSection(title: "Where") {
            SettingRow(
                "History folder", help: isRecording ? "Stop recording to change it." : "Where skymac keeps the recordings and their database.",
                id: "storage.historyFolder"
            ) {
                Button("Choose Folder…", action: chooseHistoryFolder).disabled(isRecording)
            }
            path(historyFolder, found: hasHistoryFolder)
            if needsRestart {
                HStack {
                    SettingNote("Restart skymac to use this folder.")
                    Spacer(minLength: 12)
                    Button("Restart", action: restart)
                }
            }
            if canResetFolders {
                Button("Use the Usual Folders", action: resetFolders)
            }
        }
        PageSection(title: "From Rewind") {
            SettingToggle("Show recordings from Rewind", help: "Your old Rewind recordings appear in the timeline.", id: "storage.useRewind", isOn: $usesRewind)
            if usesRewind {
                SettingRow("Show Rewind recordings from before", help: "From the start of that day.", id: "storage.rewindCutoff") {
                    HStack {
                        if isRefreshingCutoff { ProgressView().controlSize(.small).accessibilityLabel("Updating") }
                        DatePicker("Show Rewind recordings from before", selection: $rewindCutoff, in: ...Date(), displayedComponents: .date)
                            .labelsHidden()
                            .disabled(isRefreshingCutoff)
                    }
                }
                if let rewindCutoffWarning {
                    HStack(alignment: .firstTextBaseline) {
                        Label(rewindCutoffWarning, systemImage: "exclamationmark.triangle").font(.callout).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 12)
                        Button("Use the Usual Date", action: resetCutoff).disabled(isRefreshingCutoff)
                    }
                }
                SettingRow("Rewind folder", help: "The folder with db-enc.sqlite3 and its chunks.", id: "storage.rewindFolder") {
                    Button("Choose Folder…", action: chooseRewindFolder)
                }
                path(rewindFolder, found: hasRewindFolder)
            }
        }
    }

    private func path(_ path: String, found: Bool) -> some View {
        HStack(spacing: 6) {
            Text(path).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            if !found { Label("Not found", systemImage: "exclamationmark.triangle").font(.callout) }
        }
    }
}
