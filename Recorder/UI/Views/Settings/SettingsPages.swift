import RecorderCore
import RecorderShared
import SwiftUI

// Each tab as its plain page, with what saving a change does.

extension SettingsView {
    @ViewBuilder var page: some View {
        switch shellViewModel.selectedTab {
        case .general: generalPage
        case .capture: recordingPage
        case .storage: storagePage
        case .privacy: privacyPage
        case .power: powerPage
        case .tags: tagsPage
        case .ai: OpenRouterSettingsView(describing: { [coordinator = coordinatorWrapper.coordinator] in await coordinator.getSemanticIndexStatusMessage() })
        case .advanced: advancedPage
        }
    }

    /// What "Reset This Page…" says before it acts. Nil where there is none, or it is elsewhere on the page.
    var resetPrompt: String? {
        switch shellViewModel.selectedTab {
        case .general: "Shortcuts, looks and timeline scrolling go back to their defaults."
        case .capture: "Every choice on this page goes back to its default. Recordings stay."
        case .storage: "Recordings are kept forever again. The folders and Rewind choices stay."
        case .privacy:
            "The excluded apps, chosen words and window patterns are cleared, and private windows are recorded again. Your master key, secret removal, recordings and what was already hidden stay."
        case .power: "Text reading goes back to its defaults, and the app list is cleared."
        case .tags, .ai, .advanced: nil
        }
    }

    func resetPage() {
        switch shellViewModel.selectedTab {
        case .general: resetGeneralSettings()
        case .capture: resetCaptureSettings()
        case .storage: resetStorageSettings()
        case .privacy: resetPrivacySettings()
        case .power: resetPowerSettings()
        case .advanced: resetAdvancedSettings()
        case .tags, .ai: break
        }
    }

    private var recordingPage: some View {
        RecordingPage(
            capturesOnWindowChange: $captureOnWindowChange, capturesOnClick: $captureOnMouseClick, interval: $captureIntervalSeconds,
            logsInput: $inputEventLoggingEnabled, keepsPointer: $captureMousePosition, keepsPointerFrames: $keepFramesOnMouseMovement,
            videoQuality: $videoQuality, deduplication: $deduplicationThreshold, reminderMinutes: $pauseReminderDelayMinutes,
            collectsLinks: $collectInPageURLsExperimental, hasInputMonitoring: hasListenEventAccess, videoQualityText: videoQualityDisplayText,
            deduplicationText: deduplicationThresholdDisplayText, deduplicationMeaning: deduplicationSensitivityText,
            estimate: storageEstimateValueText, estimateDirection: storageEstimateDeltaDirection
        ) {
            inPageURLSetup
        }
        .onAppear {
            syncCaptureTriggerFallbackState()
            hasListenEventAccess = checkListenEventAccess()
            lastObservedStorageEstimateRange = storageEstimateRange
            storageEstimateDeltaDirection = nil
        }
        .onChange(of: storageEstimateRange) { previous, range in
            storageEstimateDeltaDirection = Self.storageEstimateDeltaDirection(previous: lastObservedStorageEstimateRange ?? previous, current: range)
            lastObservedStorageEstimateRange = range
        }
        .onChange(of: captureIntervalSeconds) { _, seconds in updateCaptureIntervalSetting(to: seconds) }
        .onChange(of: captureOnWindowChange) { updateCaptureOnWindowChangeSetting() }
        .onChange(of: captureOnMouseClick) { updateCaptureOnMouseClickSetting() }
        .onChange(of: inputEventLoggingEnabled) { updateInputEventLoggingSetting() }
        .onChange(of: captureMousePosition) { _, enabled in
            if !enabled && keepFramesOnMouseMovement {
                keepFramesOnMouseMovement = false
                updateKeepFramesOnMouseMovementSetting()
                recordInPageURLMetric(type: .mouseMovementDeduplicationToggle, payload: ["enabled": false, "source": "capture_mouse_position_disabled"])
            }
            recordInPageURLMetric(type: .mousePositionCaptureToggle, payload: ["enabled": enabled])
        }
        .onChange(of: keepFramesOnMouseMovement) { _, enabled in
            guard captureMousePosition else { return }
            updateKeepFramesOnMouseMovementSetting()
            recordInPageURLMetric(type: .mouseMovementDeduplicationToggle, payload: ["enabled": enabled])
        }
        .onChange(of: videoQuality) { _, quality in
            updateVideoQualitySetting(to: quality)
            showCompressionUpdateFeedback()
        }
        .onChange(of: deduplicationThreshold) { _, threshold in
            updateDeduplicationThreshold()
            deleteDuplicateFrames = threshold < 1.0
        }
        .onChange(of: pauseReminderDelayMinutes) { _, minutes in
            NotificationCenter.default.post(
                name: PauseReminderSettingsNotification.didChange, object: PauseReminderSettingsSnapshot(delayMinutes: minutes))
        }
        .onChange(of: collectInPageURLsExperimental) { _, enabled in
            recordInPageURLMetric(type: .inPageURLCollectionToggle, payload: ["enabled": enabled])
            if !enabled {
                inPageURLVerificationByBundleID = [:]
                inPageURLVerificationBusyBundleIDs = []
                inPageURLVerificationSummary = nil
            }
        }
    }

    private var privacyPage: some View {
        PrivacyPage(
            excludedApps: excludedApps, removeApp: { removeExcludedApp($0) }, isPickingApp: $excludedAppsPopoverShown,
            blacksOutPrivate: privateWindowRedactionBinding, usesPatterns: $enableCustomPatternWindowRedaction,
            titlePatterns: $redactWindowTitlePatternsRaw, addressPatterns: $redactBrowserURLPatternsRaw,
            scrubsSecrets: Binding(
                get: { scrubsSecrets },
                set: { enabled in
                    guard enabled != scrubsSecrets else { return }
                    scrubsSecrets = enabled
                    recordSecretScrubberToggleMetric(enabled: enabled)
                }),
            hasMasterKey: hasMasterKeyInKeychain, hidesPhrases: phraseLevelRedactionBinding, phraseInput: $phraseLevelRedactionInput,
            phrases: phraseLevelRedactionPhrases, addPhrase: { addPhraseLevelRedactionPhrase() },
            removePhrase: { removePhraseLevelRedactionPhrase($0) }, deleting: isDeleting ? deletingOption : nil,
            quickDelete: { quickDeleteConfirmation = $0 }
        ) {
            privateModeAutomationSetupSection
        } appPicker: {
            AppsFilterPopover(
                apps: installedAppsForExcludedRedaction, otherApps: otherAppsForExcludedRedaction,
                selectedApps: Set(excludedApps.map(\.bundleID)), filterMode: .include, allowMultiSelect: true, showAllOption: false,
                onSelectApp: { toggleExcludedRedactionApp($0) }, onFilterModeChange: nil, onDismiss: { excludedAppsPopoverShown = false })
        }
        .task { loadExcludedAppsForRedaction() }
        .onChange(of: enableCustomPatternWindowRedaction) { updateRedactionRulesConfig() }
        .onChange(of: redactWindowTitlePatternsRaw) { updateRedactionRulesConfig() }
        .onChange(of: redactBrowserURLPatternsRaw) { updateRedactionRulesConfig() }
        .alert(item: $quickDeleteConfirmation) { option in
            Alert(
                title: Text("Delete the \(option.displayName)?"),
                message: Text("Everything recorded in the \(option.displayName) is deleted for good, with its text. Older recordings, Activity, skills and settings stay."),
                primaryButton: .destructive(Text("Delete")) { performQuickDelete(option: option) },
                secondaryButton: .cancel())
        }
    }

    private var storagePage: some View {
        StoragePage(
            retentionDays: Binding(
                get: { retentionDays },
                set: { days in
                    guard days != retentionDays else { return }
                    // Shorter deletes, so it asks first. 0 is forever.
                    if days != 0 && (retentionDays == 0 || days < retentionDays) {
                        pendingRetentionDays = days
                        showRetentionConfirmation = true
                    } else {
                        retentionDays = days
                    }
                }),
            isRetentionPending: retentionSettingChanged, noteShown: { startRetentionChangeTimer() },
            restart: { dismissRetentionChangeNotification(); restartApp() },
            historyFolder: customHistoryLocation ?? AppPaths.defaultStorageRoot, hasHistoryFolder: recorderDBAccessible,
            isRecording: coordinatorWrapper.isRunning, needsRestart: recorderDBLocationChanged, chooseHistoryFolder: { selectRecorderDBLocation() },
            canResetFolders: (customHistoryLocation != nil && !coordinatorWrapper.isRunning)
                || (customHistoryLocation == nil && useRewindData && customRewindDBLocation != nil),
            resetFolders: { resetDatabaseLocations() },
            usesRewind: Binding(get: { useRewindData }, set: { setUsesRewindData($0) }),
            rewindCutoff: Binding(get: { rewindCutoffDateSelection }, set: { applyRewindCutoffDate($0) }),
            rewindCutoffWarning: hasCustomRewindCutoffDate ? customRewindCutoffWarningText : nil, isRefreshingCutoff: isRefreshingRewindCutoff,
            resetCutoff: { applyRewindCutoffDate(SettingsDefaults.rewindCutoffDate) },
            rewindFolder: rewindFolderPath, hasRewindFolder: rewindDBAccessible, chooseRewindFolder: { selectRewindDBLocation() }
        )
        .onDisappear {
            retentionChangeTimer?.invalidate()
            retentionChangeTimer = nil
            retentionSettingChanged = false
        }
        .alert("Keep recordings for a shorter time?", isPresented: $showRetentionConfirmation) {
            Button("Cancel", role: .cancel) { pendingRetentionDays = nil }
            Button("Delete Older Recordings", role: .destructive) {
                if let days = pendingRetentionDays {
                    retentionDays = days
                    retentionSettingChanged = true
                }
                pendingRetentionDays = nil
            }
        } message: {
            Text(retentionConfirmationMessage)
        }
    }

    func setUsesRewindData(_ enabled: Bool) {
        Log.debug("[SettingsView] Rewind data toggle changed to: \(enabled)", category: .ui)
        useRewindData = enabled
        Task {
            await coordinatorWrapper.coordinator.setRewindSourceEnabled(enabled)
            await MainActor.run {
                // What was cached is of the other sources.
                SearchViewModel.clearPersistedSearchCache()
                NotificationCenter.default.post(name: .dataSourceDidChange, object: nil)
            }
        }
    }

    private var powerPage: some View {
        PowerPage(
            isPaused: Binding(get: { !ocrEnabled }, set: { ocrEnabled = !$0 }), onlyPluggedIn: $ocrOnlyWhenPluggedIn,
            waitsInLowPower: $ocrPauseInLowPowerMode, level: $ocrProcessingLevel, fullWhenPluggedIn: $autoMaxOCR,
            isOnPower: currentPowerSource == .ac, isLowPower: isLowPowerModeEnabled, apps: ocrFilteredApps,
            readsOnlyThese: ocrAppFilterMode == .onlyTheseApps, removeApp: { removeOCRFilteredApp($0) }, isPickingApp: $ocrFilteredAppsPopoverShown,
            openHealth: { NotificationCenter.default.post(name: .openSystemMonitor, object: nil) }
        ) {
            AppsFilterPopover(
                apps: installedAppsForOCR, otherApps: [], selectedApps: Set(ocrFilteredApps.map(\.bundleID)),
                filterMode: ocrAppFilterMode == .onlyTheseApps ? .include : .exclude, allowMultiSelect: true, showAllOption: false,
                onSelectApp: { if let bundleID = $0 { toggleOCRFilteredApp(bundleID) } },
                onFilterModeChange: { mode in
                    ocrAppFilterMode = mode == .include ? .onlyTheseApps : .allExceptTheseApps
                    notifyPowerSettingsChanged()
                },
                onDismiss: { ocrFilteredAppsPopoverShown = false })
        }
        .onAppear {
            updatePowerSourceStatus()
            loadOCRFilteredApps()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("PowerSourceDidChange"))) { _ in updatePowerSourceStatus() }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name.NSProcessInfoPowerStateDidChange)) { _ in updatePowerSourceStatus() }
        .onChange(of: ocrEnabled) { notifyPowerSettingsChanged() }
        .onChange(of: ocrOnlyWhenPluggedIn) { notifyPowerSettingsChanged() }
        .onChange(of: ocrPauseInLowPowerMode) { notifyPowerSettingsChanged() }
        .onChange(of: ocrProcessingLevel) { notifyPowerSettingsChanged() }
        .onChange(of: autoMaxOCR) { notifyPowerSettingsChanged() }
    }

    private var tagsPage: some View {
        TagsPage(
            tags: hasLoadedTags ? tagsForSettings.map { TagLine(id: $0.id.value, name: $0.name, segments: tagSegmentCounts[$0.id] ?? 0) } : nil,
            problem: tagsProblem, newName: $newTagName, newColor: $newTagColor, isCreating: isCreatingTag, createProblem: tagCreationError,
            create: { Task { await createTag() } },
            color: { id in
                tagsForSettings.first { $0.id.value == id }.map { tagColorBinding(for: $0) } ?? .constant(.gray)
            },
            delete: { id in
                tagToDelete = tagsForSettings.first { $0.id.value == id }
                showTagDeleteConfirmation = tagToDelete != nil
            }
        )
        .task { await loadTagsForSettings() }
        .alert("Delete Tag", isPresented: $showTagDeleteConfirmation, presenting: tagToDelete) { tag in
            Button("Cancel", role: .cancel) { tagToDelete = nil }
            Button("Delete", role: .destructive) { Task { await deleteTag(tag) } }
        } message: { tag in
            let count = tagSegmentCounts[tag.id] ?? 0
            if count == 0 {
                Text("No session has this tag.")
            } else {
                Text("\(count) session\(count == 1 ? " has" : "s have") this tag. The recordings stay, and lose the tag.")
            }
        }
    }

    private var buildRows: [(label: String, value: String)] {
        var rows = [("Version", BuildInfo.fullVersion), ("Build Type", AdvancedSettingsViewModel.buildTypeText(isDevBuild: BuildInfo.isDevBuild))]
        if AdvancedSettingsViewModel.shouldShowForkRow(isDevBuild: BuildInfo.isDevBuild, forkName: BuildInfo.forkName) {
            rows.append(("Fork", BuildInfo.forkName))
        }
        rows += [("Git Commit", BuildInfo.gitCommit), ("Branch", BuildInfo.gitBranch), ("Build Date", BuildInfo.buildDate), ("Config", BuildInfo.buildConfig)]
        return rows.map { (label: $0.0, value: $0.1) }
    }

    private var advancedPage: some View {
        AdvancedPage(
            showsVideoControls: $showVideoControls, showsFrameCard: $showFrameIDs, searchesFrameIDs: $enableFrameIDSearch,
            buildInfo: buildRows, commitURL: BuildInfo.commitURL, clearCache: { clearAppNameCache() },
            showSchema: {
                loadDatabaseSchema()
                showingDatabaseSchema = true
            },
            resetMasterKey: BuildInfo.isDevBuild ? { isConfirmingMasterKeyReset = true } : nil,
            resetPage: { isConfirmingPageReset = true }, resetAll: { showingResetConfirmation = true },
            deleteAll: { showingDeleteConfirmation = true }
        )
        .sheet(isPresented: $showingDatabaseSchema) {
            DatabaseSchemaView(schemaText: databaseSchemaText, isPresented: $showingDatabaseSchema)
        }
        .confirmationDialog("Reset the master key?", isPresented: $isConfirmingMasterKeyReset) {
            Button("Reset Master Key", role: .destructive) { resetMasterKeyForDebug() }
        } message: {
            Text("The key is removed from your keychain and hiding words is turned off. Without your recovery phrase, what was hidden cannot be read again.")
        }
        .confirmationDialog("Reset this page to its defaults?", isPresented: $isConfirmingPageReset) {
            Button("Reset", role: .destructive) { resetAdvancedSettings() }
        } message: {
            Text("Video controls, the frame card and frame ID search are turned off.")
        }
        .alert("Reset All Settings?", isPresented: $showingResetConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Reset", role: .destructive) { resetAllSettings() }
        } message: {
            Text("Every setting goes back to its default. Excluded apps, chosen words and window patterns are cleared, so those are recorded again. Private windows are recorded again, and secrets and card numbers are no longer removed from text. The folders, Rewind, AI choices and shortcuts are reset, and Open at login is turned off. So are the voice shortcut, Send when I pause and Show what skymac is doing; Claude may look in the history again, and details of activity need unlocking again. Your own models stay, and are only compared until you choose Use again, and Apple’s model is asked only without internet. Recordings, tags, activity and how long it is kept, skills, your master key and your OpenRouter key stay.")
        }
        .alert("Delete All Data?", isPresented: $showingDeleteConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { deleteAllData() }
        } message: {
            Text("This deletes for good all your recordings, your activity, the conversations skymac stored, earlier ones too, your own models with what comparing found and the downloaded voice, and then quits skymac. Settings, skills you taught, skymac’s action log, the keys in your keychain and Rewind’s data stay.")
        }
    }

    private var generalPage: some View {
        let all = [timelineShortcut, dashboardShortcut, recordingShortcut, systemMonitorShortcut, commentShortcut]
        let rows: [(ManagedShortcutKind, String, Binding<SettingsShortcutKey>, Binding<Bool>)] = [
            (.timeline, "Open timeline", $timelineShortcut, $isRecordingTimelineShortcut),
            (.dashboard, "Open skymac’s window", $dashboardShortcut, $isRecordingDashboardShortcut),
            (.recording, "Start or stop recording", $recordingShortcut, $isRecordingRecordingShortcut),
            (.systemMonitor, "Open Health", $systemMonitorShortcut, $isRecordingSystemMonitorShortcut),
            (.comment, "Quick comment", $commentShortcut, $isRecordingCommentShortcut),
        ]
        let slots = rows.enumerated().map { index, row in
            ShortcutSlot(
                kind: row.0, label: row.1, shortcut: row.2, isRecording: row.3,
                others: all.enumerated().filter { $0.offset != index }.map(\.element),
                isUsual: Self.usesDefaultShortcut(row.2.wrappedValue, for: row.0))
        }
        return GeneralPage(
            shortcuts: slots, shortcutProblem: shortcutError,
            record: { startRecordingShortcut($0.isRecording) },
            restore: { slot in
                slot.shortcut.wrappedValue = Self.defaultShortcut(for: slot.kind)
                persistShortcutChange(slot.kind)
            },
            clear: { slot in
                slot.shortcut.wrappedValue = .empty
                persistShortcutChange(slot.kind)
            },
            captured: { persistShortcutChange($0.kind) },
            taken: { shortcutError = "This shortcut is already in use." },
            theme: $theme, fontStyle: $fontStyle, coloredBorders: $timelineColoredBorders,
            orientation: $timelineScrollOrientation, sensitivity: $scrollSensitivity, sensitivityText: scrollSensitivityDisplayText,
            sensitivityMeaning: scrollSensitivityDescriptionText, scrubbing: $scrubbingAnimationDuration,
            scrubbingText: scrubbingAnimationDisplayText, scrubbingMeaning: scrubbingAnimationDescriptionText
        )
        .task { await loadSavedShortcuts() }
        .onChange(of: theme) { _, theme in
            applyTheme(theme)
            DashboardViewModel.recordDeveloperSettingToggle(
                coordinator: coordinatorWrapper.coordinator, source: "settings.appearance", settingKey: "theme", isEnabled: theme != .auto)
        }
        .onChange(of: fontStyle) { _, style in RecorderFont.currentStyle = style }
        .onChange(of: scrubbingAnimationDuration) { showScrubbingAnimationUpdateFeedback() }
    }
}
