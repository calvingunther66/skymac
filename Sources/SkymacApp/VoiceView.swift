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
                SkyCursor(state: cursor, cell: 3, level: model.levels.last ?? 0)
                    // The words beside it say the same.
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    if let question = model.question {
                        Text("Claude asks").font(.system(size: 13)).foregroundStyle(.primary.opacity(0.65))
                        Text(verbatim: question).font(.system(size: 17, weight: .semibold)).fixedSize(horizontal: false, vertical: true).padding(.bottom, 8)
                    }
                    if model.phase == .typing { field } else { words }
                    Text(status)
                        .font(.system(size: 13))
                        .foregroundStyle(.primary.opacity(0.65))
                        .fixedSize(horizontal: false, vertical: true)
                    if model.phase == .downloading { SkyShimmer(isActive: true).padding(.top, 4) }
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

    private var cursor: SkyState {
        switch model.phase {
        case .listening: .listening
        case .asking: .speaking
        case .starting, .downloading: .thinking
        case .typing, .finished: model.isTeaching ? .watching : .idle
        case .failed: .stopped
        }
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
            // A question comes by itself, so it takes no keys until they turn to it.
            .onAppear { isWriting = model.question == nil || NSApplication.shared.keyWindow != nil }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { if $0.object is VoicePanel { isWriting = true } }
            .onSubmit { model.send() }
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
        case .asking: "Your answer"
        case .listening where model.question != nil, .typing where model.question != nil: "Your answer"
        case .listening, .typing: model.isTeaching ? "Done showing me?" : "What should I do?"
        case .finished: "Stopped listening"
        case .failed(.microphone): "skymac can’t hear you"
        case .failed(.claudeMissing): "Claude Code isn’t installed"
        case .failed(.toolsMissing): "skymac’s tools didn’t start"
        case .failed(.other): "Transcription stopped"
        }
    }

    private var isQuick: Bool { model.hasText && model.isQuick(model.text) }

    /// What is wrong, when the person's words are in its place above.
    private var cause: String { model.hasText ? prompt + ". " : "" }

    var status: String {
        switch model.phase {
        case .starting: "Opening the microphone"
        case .downloading: "macOS downloads it once for each language"
        case .asking: "The microphone opens after the question"
        case .listening where model.question != nil: "Listening, for 20 seconds at most. Your answer goes to Claude."
        case .typing where model.question != nil: "The microphone is off. Click above to answer. It goes to Claude."
        case .listening where model.sendingAt != nil: "\(isQuick ? "Starting on this Mac" : "Starting with Claude"). Keep talking to add more."
        case .listening:
            if let silent = model.silentMicrophone { "Listening with this Mac’s microphone. \(silent) sends no sound." } else { "Listening" }
        case .typing: isQuick ? "The microphone is off. skymac tries this on this Mac first." : "The microphone is off"
        case .finished where model.sendingAt != nil: isQuick ? "Starting on this Mac" : "Starting with Claude"
        case .finished: "Stopped listening. Your words are ready to send."
        case .failed(.microphone): "Allow the microphone in System Settings"
        case .failed(.claudeMissing): cause + "Install it from claude.com/claude-code, then try again"
        case .failed(.toolsMissing): cause + "Quit skymac and open it again. Nothing was sent to Claude."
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
            } else if model.phase != .asking {
                Button {
                    model.send()
                } label: {
                    KeyHint(title: "Send", keys: "↩")
                }
                .buttonStyle(Capsuled(prominent: true))
                .overlay { Countdown(end: model.sendingAt) }
                .clipShape(.capsule)
                .keyboardShortcut(.defaultAction)
                .help(model.question == nil ? "Do this in the background (Return)" : "Give this answer (Return)")
            }
        }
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
