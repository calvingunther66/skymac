// From DeskDive (macos/DeskDive/VoiceView.swift), copyright (c) 2026 DeskDive contributors,
// MIT OR Apache-2.0. Changed for skymac. See THIRD_PARTY_NOTICES.md.
import SwiftUI

extension Color {
    /// What skymac draws on the screen uses the same orange.
    static let agent = Color(.sRGB, red: 1, green: 107 / 255, blue: 44 / 255)
    /// Dark enough for white text.
    static let agentFill = Color(.sRGB, red: 201 / 255, green: 68 / 255, blue: 30 / 255)
}

extension View {
    /// Glass with a fill, so the words stay readable over any window.
    func voiceSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        return background(Color(nsColor: .textBackgroundColor).opacity(0.7), in: shape)
            .glassEffect(.regular, in: shape)
    }
}

/// Solid capsules. Glass controls on glass blur together, and AppKit fades them
/// while another app is active, which is always the case here.
private struct Capsuled: ButtonStyle {
    var prominent = false
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(prominent ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .padding(.horizontal, 14)
            .frame(height: 34)
            .background(
                prominent ? AnyShapeStyle(Color.agentFill) : AnyShapeStyle(.primary.opacity(0.12)),
                in: .capsule
            )
            .overlay {
                Capsule().fill(
                    .primary.opacity(configuration.isPressed ? 0.16 : hovering ? 0.08 : 0))
            }
            .contentShape(.capsule)
            .onHover { hovering = $0 }
    }
}

private struct KeyHint: View {
    let title: String
    let keys: String

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
            Text(keys).fontWeight(.regular).opacity(0.75).accessibilityHidden(true)
        }
    }
}

struct VoiceView: View {
    @Bindable var model: VoiceModel
    var settings: VoiceSettings?
    @FocusState private var isWriting: Bool

    static let width: CGFloat = 600

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 16) {
                LevelBars(levels: model.levels, active: model.phase == .listening)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 4) {
                    if model.phase == .typing { field } else { words }
                    Text(status)
                        .font(.system(size: 13))
                        .foregroundStyle(.primary.opacity(0.65))
                }
                closeButton
            }
            actions
        }
        .padding(20)
        .frame(width: Self.width, alignment: .leading)
        .animation(.smooth(duration: 0.18), value: model.text)
        .animation(.smooth(duration: 0.18), value: model.phase)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("skymac voice")
    }

    private var words: some View {
        Text(headline)
            .font(.system(size: 22, weight: .medium))
            .foregroundStyle(.primary.opacity(isPlaceholder ? 0.6 : 1))
            .lineLimit(5)
            // The newest words matter most.
            .truncationMode(.head)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentTransition(.opacity)
    }

    private var field: some View {
        TextField(prompt, text: $model.text, axis: .vertical)
            .textFieldStyle(.plain)
            .font(.system(size: 22, weight: .medium))
            .lineLimit(1...5)
            .focused($isWriting)
            .onAppear { isWriting = true }
            .onSubmit { model.send(.agent) }
    }

    /// A failure takes over the line, except when there are words to rescue.
    private var headline: String { model.hasText ? model.text : prompt }

    private var isPlaceholder: Bool {
        if case .failed = model.phase { return false }
        return !model.hasText
    }

    private var prompt: String {
        switch model.phase {
        case .starting: "Starting…"
        case .downloading: "Getting the speech model…"
        case .listening, .typing: "What should Claude do?"
        case .finished: "Stopped listening"
        case .failed(.microphone): "skymac can’t hear you"
        case .failed(.claudeMissing): "Claude Code isn’t installed"
        case .failed(.other): "Transcription stopped"
        }
    }

    private var status: String {
        switch model.phase {
        case .starting: "Opening the microphone"
        case .downloading: "macOS downloads it once for each language"
        case .listening where model.sendingAt != nil: "Asking Claude. Keep talking to add more."
        case .listening: "Listening"
        case .typing: "The microphone is off"
        case .finished where model.sendingAt != nil: "Asking Claude"
        case .finished: "Stopped listening. Your words are ready to send."
        case .failed(.microphone): "Allow the microphone in System Settings"
        case .failed(.claudeMissing): "Install it from claude.com/claude-code, then try again"
        case .failed(.other(let reason)): reason
        }
    }

    private var closeButton: some View {
        Button("Close", systemImage: "xmark") { model.close() }
            .labelStyle(.iconOnly)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 28, height: 28)
            .contentShape(.circle)
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .help("Close (Esc)")
    }

    private var actions: some View {
        HStack(spacing: 8) {
            if let settings { SettingsMenu(model: model, settings: settings) }
            if model.phase != .typing {
                Button("Type instead", systemImage: "keyboard") { model.type() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(Capsuled())
                    .keyboardShortcut("t", modifiers: .command)
                    .help("Type instead (⌘T)")
            }
            Spacer()
            if model.phase == .failed(.microphone) {
                Button("Open System Settings") {
                    Permission.microphone.openSettings()
                    model.close()
                }
                .buttonStyle(Capsuled(prominent: true))
            } else {
                Button {
                    model.send(.code)
                } label: {
                    KeyHint(title: "Claude Code", keys: "⌘↩")
                }
                .buttonStyle(Capsuled())
                .keyboardShortcut(.return, modifiers: .command)
                .help("Start a Claude Code session with this (⌘Return)")
                Button {
                    model.send(.agent)
                } label: {
                    KeyHint(title: "Ask Claude", keys: "↩")
                }
                .buttonStyle(Capsuled(prominent: true))
                .overlay { Countdown(end: model.sendingAt) }
                .clipShape(.capsule)
                .keyboardShortcut(.defaultAction)
                .help("Let Claude do this in the background (Return)")
            }
        }
    }
}

/// Five bars that follow the voice. They rest as dots.
private struct LevelBars: View {
    let levels: [Double]
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The newest sample is in the middle, so the bars move outward from it.
    private var heights: [Double] {
        guard active else { return [0, 0, 0, 0, 0] }
        let newest = levels.reversed().map { $0 }
        return [newest[2], newest[1], newest[0], newest[1], newest[2]]
    }

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(heights.enumerated()), id: \.offset) { _, level in
                Capsule()
                    .fill(active ? Color.agent : Color.secondary.opacity(0.5))
                    .frame(width: 4, height: 4 + 24 * (reduceMotion ? min(level, 0.4) : level))
            }
        }
        .frame(width: 32, height: 28)
        .animation(.linear(duration: 0.08), value: levels)
        .accessibilityHidden(true)
    }
}

/// The time left before a pause sends the text.
private struct Countdown: View {
    let end: Date?

    var body: some View {
        if let end {
            TimelineView(.animation) { timeline in
                let left = end.timeIntervalSince(timeline.date) / VoiceModel.graceSeconds
                GeometryReader { box in
                    Rectangle()
                        .fill(.white.opacity(0.28))
                        .frame(width: box.size.width * (1 - min(max(left, 0), 1)))
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

private struct SettingsMenu: View {
    @Bindable var model: VoiceModel
    @Bindable var settings: VoiceSettings

    var body: some View {
        Menu {
            Toggle("Send When I Pause", isOn: $model.sendsOnPause)
            Picker("Keyboard Shortcut", selection: $settings.hotKey) {
                ForEach(HotKey.Choice.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Toggle("Open at Login", isOn: $settings.opensAtLogin)
            Divider()
            Button("Quit skymac") { NSApp.terminate(nil) }
        } label: {
            Label("Voice settings", systemImage: "gearshape")
                .labelStyle(.iconOnly)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(Capsuled())
        .fixedSize()
        .help("Voice settings")
        // Reading the menu should not race the countdown.
        .simultaneousGesture(TapGesture().onEnded { model.cancelCountdown() })
    }
}
