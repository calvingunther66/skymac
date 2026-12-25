import SwiftUI
import RecorderShared
import AppKit
import RecorderCore
import RecorderDatabase
import Carbon.HIToolbox
import ScreenCaptureKit
import SQLCipher
import ServiceManagement
import Darwin
import Carbon
import UniformTypeIdentifiers

extension SettingsView {
    var exportDataSettings: some View {
        VStack(alignment: .leading, spacing: 20) {
            comingSoonCard
        }
    }

    // MARK: - Export & Data Cards (extracted for search)

    @ViewBuilder
    var comingSoonCard: some View {
        ModernSettingsCard(title: "Coming Soon", icon: "clock") {
            VStack(alignment: .leading, spacing: 8) {
                Text("These settings will be provided in the next update!")
                    .font(.recorderCalloutMedium)
                    .foregroundColor(.recorderPrimary)

                Text("Major exporting and importing flexibility")
                    .font(.recorderMeta)
                    .foregroundColor(.recorderMuted)
            }
        }
    }

    // MARK: - Privacy Settings
}
