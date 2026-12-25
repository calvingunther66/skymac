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
    var storageSettings: some View {
        VStack(alignment: .leading, spacing: 20) {
            rewindDataCard
            databaseLocationsCard
            retentionPolicyCard
        }
    }

    // MARK: - Storage Cards (extracted for search)

    @ViewBuilder
    var rewindDataCard: some View {
        ModernSettingsCard(title: "Rewind Data") {
            RewindSettingsLogoIcon()
        } content: {
            VStack(alignment: .leading, spacing: 16) {
                ModernToggleRow(
                    title: "Use Rewind data",
                    subtitle: "Show your old Rewind recordings in the timeline",
                    isOn: Binding(
                        get: { useRewindData },
                        set: { newValue in
                            Log.debug("[SettingsView] Rewind data toggle changed to: \(newValue)", category: .ui)
                            useRewindData = newValue
                            Task {
                                Log.debug("[SettingsView] Calling setRewindSourceEnabled(\(newValue))", category: .ui)
                                await coordinatorWrapper.coordinator.setRewindSourceEnabled(newValue)
                                Log.debug("[SettingsView] setRewindSourceEnabled completed", category: .ui)
                                // Increment data source version to invalidate timeline cache
                                // This ensures any cached frames are discarded when timeline reopens
                                await MainActor.run {
                                    // Clear persisted search cache so search results are cleared
                                    SearchViewModel.clearPersistedSearchCache()
                                    // Notify any live timeline instances to reload
                                    NotificationCenter.default.post(name: .dataSourceDidChange, object: nil)
                                    Log.debug("[SettingsView] dataSourceDidChange notification posted", category: .ui)
                                }
                            }
                        }
                    )
                )

                Divider().overlay(Color.recorderBorder)

                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Rewind cutoff date")
                                .font(.recorderCalloutMedium)
                                .foregroundColor(.recorderPrimary)
                            Text("Only Rewind frames before this date are shown. We use the start of the selected day. Default is \(defaultRewindCutoffDateDescription).")
                                .font(.recorderMeta)
                                .foregroundColor(.recorderMuted)
                        }

                        Spacer()

                        RewindCutoffCalendarTrigger(
                            selectedDate: rewindCutoffDateSelection,
                            isDisabled: isRefreshingRewindCutoff
                        ) { newValue in
                            applyRewindCutoffDate(newValue)
                        }
                    }

                    if hasCustomRewindCutoffDate {
                        HStack(alignment: .top, spacing: 10) {
                            RecorderSymbol("exclamationmark.triangle.fill", size: 12)
                                .foregroundColor(.recorderWarning)
                                .padding(.top, 1)

                            Text(customRewindCutoffWarningText)
                                .font(.recorderMeta)
                                .foregroundColor(.recorderInk2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: .radiusMd, style: .continuous)
                                .fill(Color.recorderWarningBg)
                                .overlay(
                                    RoundedRectangle(cornerRadius: .radiusMd, style: .continuous)
                                        .strokeBorder(Color.recorderWarningText.opacity(0.4), lineWidth: 1)
                                )
                        )
                    }

                    HStack {
                        if hasCustomRewindCutoffDate {
                            Button(action: {
                                applyRewindCutoffDate(SettingsDefaults.rewindCutoffDate)
                            }) {
                                HStack(spacing: 4) {
                                    RecorderSymbol("arrow.counterclockwise", size: 10)
                                    Text("Reset to Default")
                                        .font(.recorderCaption2)
                                }
                                .foregroundColor(.recorderInk2)
                            }
                            .buttonStyle(.plain)
                            .disabled(isRefreshingRewindCutoff)
                        }

                        if isRefreshingRewindCutoff {
                            ProgressView()
                                .controlSize(.small)
                            Text("Updating...")
                                .font(.recorderMeta)
                                .foregroundColor(.recorderMuted)
                        }

                        Spacer()
                    }
                }
            }
        }
    }

    @ViewBuilder
    var databaseLocationsCard: some View {
        ModernSettingsCard(title: "Database Locations", icon: "externaldrive") {
                VStack(alignment: .leading, spacing: 16) {
                    // Warning when recording is active (only for skymac)
                    if coordinatorWrapper.isRunning {
                        HStack(spacing: 8) {
                            RecorderSymbol("exclamationmark.triangle.fill", size: 12)
                                .foregroundColor(.recorderWarningText)
                            Text("Stop recording to change skymac database location")
                                .font(.recorderMeta)
                                .foregroundColor(.recorderInk2)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.recorderWarningBg)
                        .clipShape(RoundedRectangle(cornerRadius: .radiusSm, style: .continuous))
                    }

                    // skymac Database Location
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 6) {
                                    Text("skymac Database Folder")
                                        .font(.recorderCalloutMedium)
                                        .foregroundColor(.recorderPrimary)
                                    PingDotView(
                                        color: recorderDBAccessible ? .recorderGood : .recorderWarningText,
                                        size: 8,
                                        isAnimating: recorderDBAccessible
                                    )
                                }
                                HStack(spacing: 4) {
                                    Text(customHistoryLocation ?? AppPaths.defaultStorageRoot)
                                        .font(.recorderMonoSmall)
                                        .foregroundColor(recorderDBAccessible ? .recorderSecondary : .recorderWarningText)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    if !recorderDBAccessible {
                                        Text("(not found)")
                                            .font(.recorderCaption2)
                                            .foregroundColor(.recorderWarningText)
                                    }
                                }
                            }
                            Spacer()
                            Button("Choose Folder...") {
                                selectRecorderDBLocation()
                            }
                            .buttonStyle(RecorderButtonStyle(.secondary, size: .md))
                            .disabled(coordinatorWrapper.isRunning)
                            .help(coordinatorWrapper.isRunning ? "Stop recording to change skymac database location" : "Select a folder to store the skymac database")
                        }
                        Text("Select a folder where retrace.db will be stored")
                            .font(.recorderMeta)
                            .foregroundColor(.recorderMuted)

                        // Restart prompt directly under skymac Database if it changed
                        if recorderDBLocationChanged {
                            HStack(spacing: 8) {
                                Text("Restart the app to apply skymac database changes")
                                    .font(.recorderMeta)
                                    .foregroundColor(.recorderInk2)
                                Spacer()
                                Button(action: restartApp) {
                                    HStack(spacing: 4) {
                                        RecorderSymbol("arrow.clockwise", size: 10)
                                        Text("Restart")
                                            .font(.recorderCaption)
                                    }
                                }
                                .buttonStyle(RecorderButtonStyle(.primary, size: .sm))
                            }
                            .padding(10)
                            .background(Color.recorderAccentWash)
                            .clipShape(RoundedRectangle(cornerRadius: .radiusSm, style: .continuous))
                        }
                    }

                    // Rewind Database Folder (only shown when Use Rewind data is enabled)
                    if useRewindData {
                        Divider().overlay(Color.recorderBorder)

                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text("Rewind Database Folder")
                                            .font(.recorderCalloutMedium)
                                            .foregroundColor(.recorderPrimary)
                                        PingDotView(
                                            color: rewindDBAccessible ? .recorderGood : .recorderWarningText,
                                            size: 8,
                                            isAnimating: rewindDBAccessible
                                        )
                                    }
                                    HStack(spacing: 4) {
                                        Text(rewindFolderPath)
                                            .font(.recorderMonoSmall)
                                            .foregroundColor(rewindDBAccessible ? .recorderSecondary : .recorderWarningText)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        if !rewindDBAccessible {
                                            Text("(not found)")
                                                .font(.recorderCaption2)
                                                .foregroundColor(.recorderWarningText)
                                        }
                                    }
                                }
                                Spacer()
                                Button("Choose Folder...") {
                                    selectRewindDBLocation()
                                }
                                .buttonStyle(RecorderButtonStyle(.secondary, size: .md))
                                .help("Select the folder containing Rewind's db-enc.sqlite3 file")
                            }
                            Text("Select the folder containing db-enc.sqlite3 (chunks folder should be in the same directory)")
                                .font(.recorderMeta)
                                .foregroundColor(.recorderMuted)
                        }
                    }

                    if customHistoryLocation != nil || (useRewindData && customRewindDBLocation != nil) {
                        Divider().overlay(Color.recorderBorder)

                        Button(action: resetDatabaseLocations) {
                            HStack(spacing: 6) {
                                RecorderSymbol("arrow.counterclockwise", size: 12)
                                Text("Reset to Defaults")
                                    .font(.recorderCalloutMedium)
                            }
                        }
                        .buttonStyle(RecorderButtonStyle(.secondary, size: .sm))
                        .disabled(coordinatorWrapper.isRunning && customHistoryLocation != nil)
                        .help(coordinatorWrapper.isRunning && customHistoryLocation != nil ? "Stop recording to reset skymac database location" : "")
                    }
                }
        }
    }

    @ViewBuilder
    var retentionPolicyCard: some View {
        ModernSettingsCard(title: "Retention Policy", icon: "calendar.badge.clock") {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Keep recordings for")
                            .font(.recorderCalloutMedium)
                                .foregroundColor(.recorderPrimary)
                            if useRewindData {
                                Text("Only applies to skymac data, not Rewind data.")
                                    .foregroundColor(.recorderSecondary)
                                    .font(.recorderCaption)
                            }
                        }
                        Spacer()
                        RecorderBadge(retentionDisplayTextFor(previewRetentionDays ?? retentionDays), tone: .accent)
                    }

                    RetentionPolicyPicker(
                        displayDays: previewRetentionDays ?? retentionDays,
                        onPreviewChange: { newDays in
                            previewRetentionDays = newDays
                        },
                        onSelectionEnd: { newDays in
                            if newDays != retentionDays {
                                // Check if new policy is MORE restrictive (would delete data)
                                // More restrictive = shorter retention period
                                // Note: 0 means "Forever" (least restrictive)
                                let isMoreRestrictive: Bool
                                if retentionDays == 0 {
                                    // Going from Forever to any limit is more restrictive
                                    isMoreRestrictive = true
                                } else if newDays == 0 {
                                    // Going to Forever is less restrictive
                                    isMoreRestrictive = false
                                } else {
                                    // Both are limited: smaller number = more restrictive
                                    isMoreRestrictive = newDays < retentionDays
                                }

                                if isMoreRestrictive {
                                    // Show confirmation before deleting data
                                    pendingRetentionDays = newDays
                                    showRetentionConfirmation = true
                                } else {
                                    // Less restrictive (keeping more data) - apply directly without confirmation
                                    retentionDays = newDays
                                    previewRetentionDays = nil
                                }
                            } else {
                                // User dragged back to original value, just reset preview
                                previewRetentionDays = nil
                            }
                        }
                    )

                    // Reset to default button (default is Forever = 0)
                    if retentionDays != SettingsDefaults.retentionDays {
                        HStack {
                            Spacer()
                            Button(action: {
                                retentionDays = SettingsDefaults.retentionDays
                                previewRetentionDays = nil
                                retentionSettingChanged = true
                                startRetentionChangeTimer()
                            }) {
                                HStack(spacing: 4) {
                                    RecorderSymbol("arrow.counterclockwise", size: 10)
                                    Text("Reset to Default")
                                        .font(.recorderCaption2)
                                }
                                .foregroundColor(.recorderInk2)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if retentionSettingChanged {
                        VStack(spacing: 8) {
                            HStack {
                                Text("Changes will take effect within an hour or on next launch")
                                    .font(.recorderMeta)
                                    .foregroundColor(.recorderInk2)
                                Spacer()
                                Button("Restart Now") {
                                    dismissRetentionChangeNotification()
                                    restartApp()
                                }
                                .buttonStyle(RecorderButtonStyle(.primary, size: .sm))
                            }

                            // Auto-dismiss progress bar (Cloudflare-style)
                            GeometryReader { geometry in
                                ZStack(alignment: .leading) {
                                    // Background track
                                    Capsule(style: .continuous)
                                        .fill(Color.recorderSurfaceSunken)
                                        .frame(height: 3)

                                    // Progress fill
                                    Capsule(style: .continuous)
                                        .fill(Color.recorderAccent)
                                        .frame(width: geometry.size.width * retentionChangeProgress, height: 3)
                                }
                            }
                            .frame(height: 3)
                        }
                        .onAppear {
                            startRetentionChangeTimer()
                        }
                        .onDisappear {
                            retentionChangeTimer?.invalidate()
                            retentionChangeTimer = nil
                        }
                        .onChange(of: retentionDays) { _ in
                            // Restart the timer if retention value changes while notification is showing
                            startRetentionChangeTimer()
                        }
                    }

                    Divider().overlay(Color.recorderBorder)
                        .padding(.vertical, 4)

                    // TODO: Re-enable retention exclusions in a future version
                    // Retention Exclusions - data from these won't be auto-deleted
                    // VStack(alignment: .leading, spacing: 12) {
                    //     HStack(spacing: 8) {
                    //         Text("Retention Exclusions")
                    //             .font(.recorderCalloutMedium)
                    //             .foregroundColor(.recorderPrimary)
                    //     }
                    //
                    //     Text(retentionDays == 0
                    //         ? "When a retention period is set, data from these apps and tags will be kept forever."
                    //         : "Data from these apps and tags will be kept forever, even when older data is deleted.")
                    //         .font(.recorderCaption)
                    //         .foregroundColor(.recorderSecondary)
                    //
                    //     // Apps and Tags in horizontal layout
                    //     HStack(spacing: 12) {
                    //         // Apps exclusion
                    //         VStack(alignment: .leading, spacing: 6) {
                    //             Text("Excluded Apps")
                    //                 .font(.recorderCaption)
                    //                 .foregroundColor(.recorderSecondary)
                    //
                    //             RetentionAppsChip(
                    //                 selectedApps: retentionExcludedApps,
                    //                 isPopoverShown: $retentionExcludedAppsPopoverShown
                    //             ) {
                    //                 AppsFilterPopover(
                    //                     apps: installedAppsForRetention,
                    //                     otherApps: otherAppsForRetention,
                    //                     selectedApps: retentionExcludedApps.isEmpty ? nil : retentionExcludedApps,
                    //                     filterMode: .include,
                    //                     allowMultiSelect: true,
                    //                     showAllOption: false,
                    //                     onSelectApp: { bundleID in
                    //                         toggleRetentionExcludedApp(bundleID)
                    //                     },
                    //                     onFilterModeChange: nil,
                    //                     onDismiss: { retentionExcludedAppsPopoverShown = false }
                    //                 )
                    //             }
                    //         }
                    //
                    //         // Tags exclusion
                    //         VStack(alignment: .leading, spacing: 6) {
                    //             Text("Excluded Tags")
                    //                 .font(.recorderCaption)
                    //                 .foregroundColor(.recorderSecondary)
                    //
                    //             RetentionTagsChip(
                    //                 selectedTagIds: retentionExcludedTagIds,
                    //                 availableTags: availableTagsForRetention,
                    //                 isPopoverShown: $retentionExcludedTagsPopoverShown
                    //             ) {
                    //                 TagsFilterPopover(
                    //                     tags: availableTagsForRetention,
                    //                     selectedTags: retentionExcludedTagIds.isEmpty ? nil : retentionExcludedTagIds,
                    //                     filterMode: .include,
                    //                     allowMultiSelect: true,
                    //                     showAllOption: false,
                    //                     onSelectTag: { tagID in
                    //                         toggleRetentionExcludedTag(tagID)
                    //                     },
                    //                     onFilterModeChange: nil,
                    //                     onDismiss: { retentionExcludedTagsPopoverShown = false }
                    //                 )
                    //             }
                    //         }
                    //
                    //         // Hidden items chip
                    //         VStack(alignment: .leading, spacing: 6) {
                    //             Text("Hidden")
                    //                 .font(.recorderCaption)
                    //                 .foregroundColor(.recorderSecondary)
                    //
                    //             Button(action: {
                    //                 retentionExcludeHidden.toggle()
                    //             }) {
                    //                 HStack(spacing: 8) {
                    //                     RecorderSymbol("eye.slash.fill", size: 13)
                    //                         .font(.recorderCaption2)
                    //                     Text(retentionExcludeHidden ? "Excluded" : "Not excluded")
                    //                         .font(.recorderCaptionMedium)
                    //                     RecorderSymbol(retentionExcludeHidden ? "checkmark" : "plus", size: 13)
                    //                         .font(RecorderFont.font(size: 10, weight: .bold))
                    //                 }
                    //                 .padding(.horizontal, 12)
                    //                 .padding(.vertical, 8)
                    //                 .background(
                    //                     RoundedRectangle(cornerRadius: .radiusSm, style: .continuous)
                    //                         .fill(retentionExcludeHidden ? Color.recorderAccentWash : Color.white.opacity(0.08))
                    //                 )
                    //                 .overlay(
                    //                     RoundedRectangle(cornerRadius: .radiusSm, style: .continuous)
                    //                         .stroke(Color.recorderBorderStrong, lineWidth: 1)
                    //                 )
                    //             }
                    //             .buttonStyle(.plain)
                    //         }
                    //
                    //         Spacer()
                    //
                    //         if !retentionExcludedApps.isEmpty || !retentionExcludedTagIds.isEmpty || retentionExcludeHidden {
                    //             Button(action: {
                    //                 clearRetentionExclusions()
                    //                 retentionExcludeHidden = false
                    //             }) {
                    //                 RecorderSymbol("xmark.circle", size: 13)
                    //                     .font(.recorderCallout)
                    //                     .foregroundColor(.recorderSecondary)
                    //             }
                    //             .buttonStyle(.plain)
                    //             .help("Clear all exclusions")
                    //         }
                    //     }
                    // }
                }
        }
        // .onAppear {
        //     loadRetentionExclusionData()
        // }
        .alert("Change Retention Policy?", isPresented: $showRetentionConfirmation) {
            Button("Cancel", role: .cancel) {
                // Reset preview to original value
                previewRetentionDays = nil
                pendingRetentionDays = nil
            }
            Button("Confirm", role: .destructive) {
                if let newDays = pendingRetentionDays {
                    retentionDays = newDays
                    retentionSettingChanged = true
                }
                previewRetentionDays = nil
                pendingRetentionDays = nil
            }
        } message: {
            Text(retentionConfirmationMessage)
        }
    }

    // MARK: - Export & Data Settings
}

private struct RewindSettingsLogoIcon: View {
    var body: some View {
        RewindLogoIcon(color: .recorderInk2)
            .frame(width: 18, height: 12)
    }
}

private struct RewindCutoffCalendarTrigger: View {
    let selectedDate: Date
    let isDisabled: Bool
    let onApply: (Date) -> Void

    @State private var isPresented = false
    @State private var draftSelection: Date
    @State private var displayedMonth: Date

    private let calendar = Calendar.current
    private let panelWidth: CGFloat = 296

    private static let monthFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.dateFormat = "MMM yyyy"
        return formatter
    }()

    private static let weekdayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = .current
        return formatter
    }()

    init(
        selectedDate: Date,
        isDisabled: Bool,
        onApply: @escaping (Date) -> Void
    ) {
        self.selectedDate = selectedDate
        self.isDisabled = isDisabled
        self.onApply = onApply

        let calendar = Calendar.current
        let clampedSelection = min(selectedDate, Date())
        let monthAnchor =
            calendar.date(from: calendar.dateComponents([.year, .month], from: clampedSelection))
            ?? clampedSelection

        _draftSelection = State(initialValue: clampedSelection)
        _displayedMonth = State(initialValue: monthAnchor)
    }

    var body: some View {
        Button(action: openCalendar) {
            HStack(spacing: 10) {
                RecorderSymbol("calendar", size: 13.5)

                Text(selectedDate.formatted(date: .abbreviated, time: .omitted))
                    .font(.recorderMono)
                    .foregroundColor(.recorderInk)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: .radiusMd, style: .continuous)
                    .fill(Color.recorderSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: .radiusMd, style: .continuous)
                    .stroke(isPresented ? Color.recorderAccent : Color.recorderBorderStrong, lineWidth: 1)
            )
            .opacity(isDisabled ? 0.5 : 1)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            browserPanel
        }
        .onChange(of: selectedDate) { newValue in
            guard !isPresented else { return }
            let clampedSelection = clamp(newValue)
            draftSelection = clampedSelection
            displayedMonth = monthAnchor(for: clampedSelection)
        }
    }

    private var browserPanel: some View {
        VStack(spacing: 0) {
            calendarPane
            Divider().overlay(Color.recorderBorder)

            HStack {
                Button("Today") {
                    let today = clamp(Date())
                    draftSelection = today
                    displayedMonth = monthAnchor(for: today)
                }
                .buttonStyle(.plain)
                .font(.recorderTinyBold)
                .foregroundColor(.recorderInk2)

                Spacer()

                Button("Cancel") {
                    closeWithoutSaving()
                }
                .buttonStyle(.plain)
                .font(.recorderTinyBold)
                .foregroundColor(.recorderInk2)

                Button("Apply") {
                    commitSelection()
                }
                .buttonStyle(.plain)
                .font(.recorderTinyBold)
                .foregroundColor(.recorderOnAccent)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: .radiusSm, style: .continuous)
                        .fill(Color.recorderAccent)
                )
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: .radiusLg, style: .continuous)
                    .fill(Color.recorderSurface)

                RoundedRectangle(cornerRadius: .radiusLg, style: .continuous)
                    .stroke(Color.recorderBorder, lineWidth: 1)
            }
        )
        .recorderElevation(.lg)
        .frame(width: panelWidth)
        .padding(2)
    }

    private var calendarPane: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Text("Choose Cutoff Date")
                    .font(.recorderCalloutBold)
                    .foregroundColor(.recorderInk)
                Spacer()
            }
            .padding(.top, 14)
            .padding(.bottom, 12)

            HStack {
                Button(action: { changeMonth(by: -1) }) {
                    RecorderSymbol("chevron.left", size: 12, weight: .semibold)
                        .foregroundColor(.recorderInk2)
                        .frame(width: 28, height: 28)
                        .background(Color.recorderSurfaceSunken)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Previous month")

                Spacer()

                Text(monthYearString)
                    .font(.recorderMeta)
                    .foregroundColor(.recorderMuted)

                Spacer()

                Button(action: { changeMonth(by: 1) }) {
                    RecorderSymbol("chevron.right", size: 12, weight: .semibold)
                        .foregroundColor(canAdvanceMonth ? .recorderInk2 : .recorderMuted)
                        .frame(width: 28, height: 28)
                        .background(canAdvanceMonth ? Color.recorderSurfaceSunken : Color.clear)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Next month")
                .disabled(!canAdvanceMonth)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)

            HStack(spacing: 0) {
                ForEach(weekdaySymbols, id: \.self) { day in
                    Text(day)
                        .font(.recorderTinyMedium)
                        .foregroundColor(.recorderMuted)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 2) {
                ForEach(daysInMonth(), id: \.self) { day in
                    dayCell(for: day)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 18)
        }
    }

    private var maximumSelectableDate: Date {
        calendar.startOfDay(for: Date())
    }

    private var monthYearString: String {
        Self.monthFormatter.string(from: displayedMonth)
    }

    private var weekdaySymbols: [String] {
        let symbols = Self.weekdayFormatter.shortStandaloneWeekdaySymbols
            ?? Self.weekdayFormatter.shortWeekdaySymbols
            ?? []
        guard !symbols.isEmpty else { return ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"] }

        let firstWeekdayIndex = max(0, min(symbols.count - 1, calendar.firstWeekday - 1))
        return (Array(symbols[firstWeekdayIndex...]) + Array(symbols[..<firstWeekdayIndex]))
            .map { String($0.prefix(3)) }
    }

    private var canAdvanceMonth: Bool {
        guard let nextMonth = calendar.date(byAdding: .month, value: 1, to: displayedMonth) else {
            return false
        }

        let maxMonth = monthAnchor(for: maximumSelectableDate)
        return nextMonth <= maxMonth
    }

    private func openCalendar() {
        let clampedSelection = clamp(selectedDate)
        draftSelection = clampedSelection
        displayedMonth = monthAnchor(for: clampedSelection)
        isPresented = true
    }

    private func closeWithoutSaving() {
        draftSelection = clamp(selectedDate)
        displayedMonth = monthAnchor(for: draftSelection)
        isPresented = false
    }

    private func commitSelection() {
        onApply(clamp(draftSelection))
        isPresented = false
    }

    private func clamp(_ date: Date) -> Date {
        min(calendar.startOfDay(for: date), maximumSelectableDate)
    }

    private func monthAnchor(for date: Date) -> Date {
        calendar.date(from: calendar.dateComponents([.year, .month], from: date)) ?? date
    }

    private func changeMonth(by value: Int) {
        guard let newMonth = calendar.date(byAdding: .month, value: value, to: displayedMonth) else {
            return
        }

        if newMonth <= monthAnchor(for: maximumSelectableDate) {
            withAnimation(.easeInOut(duration: 0.2)) {
                displayedMonth = newMonth
            }
        }
    }

    private func daysInMonth() -> [Date?] {
        guard let monthInterval = calendar.dateInterval(of: .month, for: displayedMonth),
              let firstWeek = calendar.dateInterval(of: .weekOfMonth, for: monthInterval.start) else {
            return []
        }

        var days: [Date?] = []
        var currentDate = firstWeek.start

        for _ in 0..<42 {
            days.append(currentDate)
            currentDate = calendar.date(byAdding: .day, value: 1, to: currentDate) ?? currentDate
        }

        return days
    }

    @ViewBuilder
    private func dayCell(for day: Date?) -> some View {
        Group {
            if let day {
                let normalizedDay = calendar.startOfDay(for: day)
                let isToday = calendar.isDateInToday(normalizedDay)
                let isSelected = calendar.isDate(normalizedDay, inSameDayAs: draftSelection)
                let isCurrentMonth = calendar.isDate(normalizedDay, equalTo: displayedMonth, toGranularity: .month)
                let isFuture = normalizedDay > calendar.startOfDay(for: maximumSelectableDate)

                Button(action: {
                    selectDay(normalizedDay)
                }) {
                    Text("\(calendar.component(.day, from: normalizedDay))")
                        .font(RecorderFont.mono(size: 12.5, weight: isToday ? .medium : .regular))
                        .foregroundColor(
                            isFuture
                                ? Color.recorderMuted.opacity(0.5)
                                : (isSelected
                                    ? .recorderOnAccent
                                    : (isCurrentMonth ? .recorderInk : .recorderMuted))
                        )
                        .frame(width: 32, height: 32)
                        .background(
                            ZStack {
                                if isSelected {
                                    Circle()
                                        .fill(Color.recorderAccent)
                                } else if isToday {
                                    Circle()
                                        .stroke(Color.recorderAccent, lineWidth: 1.5)
                                }
                            }
                        )
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isFuture)
            } else {
                Color.clear
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
        }
    }

    private func selectDay(_ day: Date) {
        draftSelection = clamp(day)
        displayedMonth = monthAnchor(for: day)
    }
}
