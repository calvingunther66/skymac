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
    func floatingStorageEstimateCard(
        valueText: String,
        deltaDirection: StorageEstimateDeltaDirection?
    ) -> some View {
        HStack(alignment: .center, spacing: 14) {
            RecorderSymbol("externaldrive.fill", size: 15, weight: .semibold)
                .foregroundColor(.recorderOnAccent)
                .frame(width: 34, height: 34)
                .background(Color.recorderAccent)
                .clipShape(RoundedRectangle(cornerRadius: .radiusMd, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text("Estimated Storage")
                    .font(.recorderLabel)
                    .recorderLabelTracking()
                    .foregroundColor(.recorderInk2)

                HStack(spacing: 6) {
                    Text(valueText)
                        .font(.recorderMono)
                        .monospacedDigit()
                        .foregroundColor(.recorderInk)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)

                    if let deltaDirection {
                        RecorderSymbol(deltaDirection == .increase ? "arrowtriangle.up.fill" : "arrowtriangle.down.fill", size: 10, weight: .bold)
                            .foregroundColor(deltaDirection == .increase ? .recorderSuccess : .recorderDanger)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .background(
            RoundedRectangle(cornerRadius: .radiusMd, style: .continuous)
                .fill(Color.recorderSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: .radiusMd, style: .continuous)
                .stroke(Color.recorderBorder, lineWidth: 1)
        )
        .fixedSize(horizontal: true, vertical: false)
        .recorderElevation(.md)
    }

    var captureSettings: some View {
        VStack(alignment: .leading, spacing: 20) {
            captureRateCard
            compressionCard
            Color.clear
                .frame(height: 0)
                .id(Self.pauseReminderCardAnchorID)
            pauseReminderCard
            inPageURLCollectionCard
        }
    }

    // MARK: - Capture Cards

    @ViewBuilder
    var captureRateCard: some View {
        ModernSettingsCard(title: "Capture Rate", icon: "gauge.with.dots.needle.50percent") {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Capture interval")
                        .font(.recorderCalloutMedium)
                        .foregroundColor(.recorderPrimary)
                    Spacer()
                    RecorderBadge(captureIntervalDisplayText, tone: .accent)
                }

                CaptureIntervalPicker(selectedInterval: $captureIntervalSeconds)
                    .onAppear {
                        syncCaptureTriggerFallbackState()
                    }
                    .onChange(of: captureIntervalSeconds) { newValue in
                        updateCaptureIntervalSetting(to: newValue)
                    }

                if captureIntervalSeconds != SettingsDefaults.captureIntervalSeconds {
                    HStack {
                        Spacer()

                        Button(action: {
                            captureIntervalSeconds = SettingsDefaults.captureIntervalSeconds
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

                Divider().overlay(Color.recorderBorder)

                HStack {
                    ModernToggleRow(
                        title: "Capture on window change",
                        subtitle: "Instantly capture when switching apps or windows",
                        isOn: $captureOnWindowChange
                    )
                    .onChange(of: captureOnWindowChange) { _ in
                        updateCaptureOnWindowChangeSetting()
                    }
                }

                Divider().overlay(Color.recorderBorder)

                ModernToggleRow(
                    title: "Capture on mouse click",
                    subtitle: hasListenEventAccess
                        ? "Capture shortly after a left click so the frame matches the post-click window metadata."
                        : "Capture shortly after a left click so the frame matches the post-click window metadata. Requires Input Monitoring permission.",
                    isOn: $captureOnMouseClick
                )
                .onChange(of: captureOnMouseClick) { _ in
                    updateCaptureOnMouseClickSetting()
                }

                Divider().overlay(Color.recorderBorder)

                ModernToggleRow(
                    title: "Log input events",
                    subtitle: "Record clicks, scrolls, keyboard shortcuts and typing counts (never the characters you type), each linked to the frames just before and after, for building action datasets. Takes an extra frame on every click. Requires Input Monitoring; Accessibility lets skymac record what was clicked. Secure fields, excluded apps and private windows are never logged.",
                    isOn: $inputEventLoggingEnabled
                )
                .onChange(of: inputEventLoggingEnabled) { _ in
                    updateInputEventLoggingSetting()
                }

                Divider().overlay(Color.recorderBorder)

                ModernToggleRow(
                    title: "Capture mouse position",
                    subtitle: "Store pointer coordinates for each frame and render them in timeline playback. Estimated storage increases while this is enabled.",
                    isOn: $captureMousePosition
                )
                .onChange(of: captureMousePosition) { enabled in
                    if !enabled && keepFramesOnMouseMovement {
                        keepFramesOnMouseMovement = false
                        updateKeepFramesOnMouseMovementSetting()
                        recordInPageURLMetric(
                            type: .mouseMovementDeduplicationToggle,
                            payload: ["enabled": false, "source": "capture_mouse_position_disabled"]
                        )
                    }

                    recordInPageURLMetric(
                        type: .mousePositionCaptureToggle,
                        payload: ["enabled": enabled]
                    )
                }
            }
        }
    }

    @ViewBuilder
    var compressionCard: some View {
        ModernSettingsCard(title: "Compression", icon: "archivebox") {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Video quality")
                        .font(.recorderCalloutMedium)
                        .foregroundColor(.recorderPrimary)
                    Spacer()
                    RecorderBadge(videoQualityDisplayText, tone: .accent)
                }

                ModernSlider(value: $videoQuality, range: 0...1, step: 0.05)
                    .onChange(of: videoQuality) { newValue in
                        updateVideoQualitySetting(to: newValue)
                        showCompressionUpdateFeedback()
                    }

                if videoQuality != SettingsDefaults.videoQuality {
                    HStack {
                        Spacer()

                        Button(action: {
                            videoQuality = SettingsDefaults.videoQuality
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

                Divider().overlay(Color.recorderBorder)

                HStack {
                    Text("Similar Frames Deduplication Threshold")
                        .font(.recorderCalloutMedium)
                        .foregroundColor(.recorderPrimary)
                    Spacer()
                    RecorderBadge(deduplicationThresholdDisplayText, tone: .accent)
                }

                ModernSlider(
                    value: $deduplicationThreshold,
                    range: 0.98...1.0,
                    step: Self.deduplicationThresholdSliderStep
                )
                    .onChange(of: deduplicationThreshold) { newValue in
                        updateDeduplicationThreshold()
                        deleteDuplicateFrames = newValue < 1.0
                    }

                HStack(alignment: .top) {
                    Text(deduplicationSensitivityText)
                        .font(.recorderMeta)
                        .foregroundColor(.recorderMuted)

                    Spacer()

                    if deduplicationThreshold != SettingsDefaults.deduplicationThreshold {
                        Button(action: {
                            deduplicationThreshold = SettingsDefaults.deduplicationThreshold
                            deleteDuplicateFrames = SettingsDefaults.deleteDuplicateFrames
                            updateDeduplicationThreshold()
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

                Divider().overlay(Color.recorderBorder)

                ModernToggleRow(
                    title: "Keep frames on mouse movement",
                    subtitle: captureMousePosition
                        ? "Keep duplicate frames even if only the mouse moved between captures."
                        : "Enable \"Capture mouse position\" in Capture Rate to use this setting.",
                    isOn: $keepFramesOnMouseMovement
                )
                .disabled(!captureMousePosition)
                .opacity(captureMousePosition ? 1.0 : 0.6)
                .onChange(of: keepFramesOnMouseMovement) { enabled in
                    guard captureMousePosition else { return }
                    updateKeepFramesOnMouseMovementSetting()
                    recordInPageURLMetric(
                        type: .mouseMovementDeduplicationToggle,
                        payload: ["enabled": enabled]
                    )
                }
            }
        }
    }

    @ViewBuilder
    var pauseReminderCard: some View {
        ModernSettingsCard(title: "Recording Stopped Reminder", icon: "bell.badge") {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("\"Remind Me Later\" interval")
                        .font(.recorderCalloutMedium)
                        .foregroundColor(.recorderPrimary)
                    Spacer()
                    RecorderBadge(pauseReminderDisplayText, tone: .accent)
                }

                PauseReminderDelayPicker(selectedMinutes: $pauseReminderDelayMinutes)
                    .onChange(of: pauseReminderDelayMinutes) { newValue in
                        NotificationCenter.default.post(
                            name: PauseReminderSettingsNotification.didChange,
                            object: PauseReminderSettingsSnapshot(delayMinutes: newValue)
                        )
                    }

                HStack {
                    Text("How long to wait before reminding you again when recording is stopped")
                        .font(.recorderMeta)
                        .foregroundColor(.recorderMuted)

                    Spacer()

                    if pauseReminderDelayMinutes != SettingsDefaults.pauseReminderDelayMinutes {
                        Button(action: {
                            pauseReminderDelayMinutes = SettingsDefaults.pauseReminderDelayMinutes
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
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: .radiusMd, style: .continuous)
                .stroke(
                    Color.recorderAccent.opacity(shellViewModel.isPauseReminderCardHighlighted ? 1 : 0),
                    lineWidth: shellViewModel.isPauseReminderCardHighlighted ? 2 : 0
                )
                .animation(.easeInOut(duration: 0.2), value: shellViewModel.isPauseReminderCardHighlighted)
        }
    }
}

