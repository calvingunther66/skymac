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
    @ViewBuilder
    func cardView(for entry: SettingsSearchEntry) -> some View {
        switch entry.id {
        case "general.shortcuts": keyboardShortcutsCard
        case "general.startup": startupCard
        case "general.appearance": appearanceCard
        case "capture.rate": captureRateCard
        case "capture.compression": compressionCard
        case "capture.pauseReminder": pauseReminderCard
        case "capture.inPageURLs": inPageURLCollectionCard
        case "storage.rewindData": rewindDataCard
        case "storage.databaseLocations": databaseLocationsCard
        case "storage.retentionPolicy": retentionPolicyCard
        case "exportData.comingSoon": comingSoonCard
        case "privacy.excludedApps": appLevelRedactionCard
        case "privacy.frameRedaction": windowLevelRedactionCard
        case "privacy.phraseRedaction": phraseLevelRedactionCard
        case "privacy.quickDelete": quickDeleteCard
        case "privacy.permissions": permissionsCard
        case "power.ocrProcessing": ocrProcessingCard
        case "power.powerEfficiency": powerEfficiencyCard
        case "power.appFilter": appFilterCard
        case "tags.manageTags": manageTagsCard
        case "advanced.cache": cacheCard
        case "advanced.timeline": timelineCard
        case "advanced.developer": developerCard
        case "advanced.dangerZone": dangerZoneCard
        default: EmptyView()
        }
    }

    // MARK: - Settings Search Overlay

    @ViewBuilder
    var settingsSearchOverlay: some View {
        if shellViewModel.showSettingsSearch {
            ZStack {
                // Backdrop
                Color.recorderScrim
                    .ignoresSafeArea()
                    .onTapGesture { dismissSettingsSearch() }

                // Search panel
                VStack(spacing: 0) {
                    // Search bar
                    HStack(spacing: 12) {
                        RecorderSymbol("magnifyingglass", size: 18, label: "")
                            .foregroundColor(.recorderMuted)

                        SettingsSearchField(
                            text: $shellViewModel.settingsSearchQuery,
                            onEscape: { dismissSettingsSearch() }
                        )
                        .frame(height: 24)

                        Text("esc")
                            .font(RecorderFont.mono(size: 10, weight: .medium))
                            .foregroundColor(.recorderInk2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Color.recorderSurfaceSunken)
                            .clipShape(RoundedRectangle(cornerRadius: .radiusSm, style: .continuous))
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)

                    Divider().overlay(Color.recorderBorder)

                    // Results
                    let results = SettingsShellViewModel.searchResults(for: shellViewModel.settingsSearchQuery)

                    if shellViewModel.settingsSearchQuery.isEmpty {
                        VStack(spacing: 8) {
                            Text("Search settings...")
                                .font(.recorderCallout)
                                .foregroundColor(.recorderInk2)
                            Text("Type to find settings like \"OCR\", \"retention\", \"privacy\"")
                                .font(.recorderMeta)
                                .foregroundColor(.recorderMuted)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                    } else if results.isEmpty {
                        VStack(spacing: 8) {
                            RecorderSymbol("magnifyingglass", size: 32)
                                .foregroundColor(.recorderMuted)
                            Text("No settings found for \"\(shellViewModel.settingsSearchQuery)\"")
                                .font(.recorderCallout)
                                .foregroundColor(.recorderInk2)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 40)
                    } else {
                        ScrollView(showsIndicators: true) {
                            VStack(alignment: .leading, spacing: 16) {
                                ForEach(results) { entry in
                                    VStack(alignment: .leading, spacing: 8) {
                                        // Breadcrumb
                                        HStack(spacing: 6) {
                                            RecorderSymbol(entry.tab.icon, size: 10, label: "")
                                                .foregroundColor(.recorderAccent)
                                            Text(entry.breadcrumb)
                                                .font(.recorderMeta)
                                                .foregroundColor(.recorderMuted)

                                            Spacer()

                                            // Navigate button
                                            Button(action: {
                                                dismissSettingsSearch()
                                                shellViewModel.selectedTab = entry.tab
                                            }) {
                                                HStack(spacing: 4) {
                                                    Text("Go to")
                                                        .font(.recorderTiny)
                                                    RecorderSymbol("arrow.right", size: 8, weight: .semibold, label: "")
                                                }
                                                .foregroundColor(.recorderAccent)
                                            }
                                            .buttonStyle(.plain)
                                        }

                                        // Actual settings card with working controls
                                        cardView(for: entry)
                                    }
                                }
                            }
                            .padding(20)
                        }
                        .frame(maxHeight: 500)
                    }
                }
                .frame(width: 600)
                .background(
                    RoundedRectangle(cornerRadius: .radiusLg, style: .continuous)
                        .fill(Color.recorderPage)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: .radiusLg, style: .continuous)
                        .stroke(Color.recorderBorder, lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: .radiusLg, style: .continuous))
                .recorderElevation(.lg)
            }
            .transition(.opacity)
            .onExitCommand { dismissSettingsSearch() }
        }
    }

    func dismissSettingsSearch() {
        withAnimation(.easeOut(duration: 0.15)) {
            shellViewModel.showSettingsSearch = false
        }
        shellViewModel.scheduleSettingsSearchReset()
    }

    func openSettingsSearch(source: String) {
        if !shellViewModel.showSettingsSearch {
            DashboardViewModel.recordSettingsSearchOpened(
                coordinator: coordinatorWrapper.coordinator,
                source: source
            )
        }

        shellViewModel.cancelSettingsSearchReset()
        withAnimation(.easeOut(duration: 0.15)) {
            shellViewModel.showSettingsSearch = true
        }
    }
}
