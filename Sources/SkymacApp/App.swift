// From DeskDive (macos/DeskDive/App.swift), copyright (c) 2026 DeskDive contributors,
// MIT OR Apache-2.0. Changed for skymac. See THIRD_PARTY_NOTICES.md.
import AppKit
import SkymacSenses
import SwiftUI

@main
enum Main {
    @MainActor
    static func main() {
        if let check = Check(CommandLine.arguments) { check.run() }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.delegate = AppDelegate.shared
        app.run()
    }
}

/// Floats over every Space and full-screen app. It takes keys for Return and
/// Escape without activating skymac, so the app in front stays in front.
final class VoicePanel: NSPanel {
    init(_ model: VoiceModel, settings: VoiceSettings?) {
        super.init(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
            defer: true)
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        animationBehavior = .utilityWindow
        title = "skymac voice"
        // What is said here stays out of screenshots and screen sharing.
        sharingType = .none
        let host = NSHostingView(
            rootView: VoiceView(model: model, settings: settings)
                .voiceSurface()
                // Room for the glass's own shadow.
                .padding(24)
                .fixedSize()
                .onGeometryChange(for: CGSize.self, of: \.size) { [weak self] in self?.fit($0) })
        host.sizingOptions = .intrinsicContentSize
        contentView = host
    }

    override var canBecomeKey: Bool { true }

    /// The text grows upward, so the buttons stay under the pointer.
    private func fit(_ size: CGSize) {
        guard isVisible, size != frame.size else { return }
        setFrame(NSRect(origin: frame.origin, size: size), display: true)
    }

    func show() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let area = screen?.visibleFrame, let content = contentView else { return }
        let size = content.fittingSize
        setFrame(
            NSRect(
                x: area.midX - size.width / 2, y: area.minY + 40, width: size.width,
                height: size.height), display: false)
        makeKeyAndOrderFront(nil)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static let shared = AppDelegate()

    private var agent: Agent?
    private var settings: VoiceSettings?
    private var statusMenu: StatusMenu?
    private var panel: VoicePanel?
    private var model: VoiceModel?
    private var listener: Listener?
    private var reading: Task<Void, Never>?
    private lazy var permissions = ToolWindow("Permissions") { PermissionsView() }
    private lazy var dryRun = ToolWindow("Dry Run") { [unowned self] in
        DryRunView { self.permissions.show() }
    }

    func applicationDidFinishLaunching(_: Notification) {
        do { agent = try Agent() } catch { NSLog("skymac's tools did not start: \(error)") }
        settings = VoiceSettings { [weak self] in self?.hotKey() }
        statusMenu = StatusMenu(
            talk: { [weak self] in self?.talk() },
            stop: { [weak self] in self?.agent?.stop() },
            dryRun: { [weak self] in self?.dryRun.show() },
            permissions: { [weak self] in self?.permissions.show() })
        agent?.onChange = { [weak self] in self?.statusMenu?.show(self?.agent?.current) }
    }

    /// Opened by a person, and not to run a shortcut or at login.
    func applicationOpenUntitledFile(_: NSApplication) -> Bool {
        guard !launchedAtLogin else { return true }
        // The first time, say what is needed before macOS asks for it. Without
        // Accessibility nothing can be done, so say that before listening.
        if UserDefaults.standard.bool(forKey: "sawPermissions"), Permission.accessibility.isGranted {
            talk()
        } else {
            UserDefaults.standard.set(true, forKey: "sawPermissions")
            permissions.show()
        }
        return true
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        talk()
        return false
    }

    func applicationWillTerminate(_: Notification) {
        listener?.stop()
        agent?.close()
    }

    private var launchedAtLogin: Bool {
        let event = NSAppleEventManager.shared().currentAppleEvent
        return event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue
                == keyAELaunchedAsLogInItem
    }

    /// The shortcut that starts listening also finishes.
    private func hotKey() {
        guard let model else { return talk() }
        if model.hasText { model.send(.agent) } else { model.close() }
    }

    /// For actions that bring their own text.
    func hand(_ text: String, to destination: Destination) throws {
        finish()
        guard deliver(text, to: destination) else { throw ClaudeMissing() }
    }

    /// False if there is no Claude to take it.
    private func deliver(_ text: String, to destination: Destination) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch destination {
        case .code: return NSWorkspace.shared.open(Destination.codeLink(text))
        case .agent:
            guard let agent, ClaudeCode.program != nil else { return false }
            if !text.isEmpty { agent.ask(text) }
            return true
        }
    }

    func talk() {
        agent?.quiet()
        if let panel {
            panel.show()
            return
        }
        let model = VoiceModel()
        model.close = { [weak self] in self?.finish() }
        model.stopListening = { [weak self] in self?.stopListening() }
        model.send = { [weak self, weak model] destination in
            // Return can reach the text field and the button. Only the first one counts.
            guard let self, let model, self.model === model else { return }
            model.cancelCountdown()
            if deliver(model.text, to: destination) {
                finish()
            } else {
                stopListening()
                model.phase = .failed(.claudeMissing)
            }
        }
        self.model = model
        let panel = VoicePanel(model, settings: settings)
        self.panel = panel
        panel.show()

        let listener = Listener()
        self.listener = listener
        reading = Task {
            for await event in listener.events { model.receive(event) }
        }
    }

    private func stopListening() {
        reading?.cancel()
        reading = nil
        listener?.stop()
        listener = nil
    }

    private func finish() {
        stopListening()
        model?.stopTimers()
        model = nil
        panel?.orderOut(nil)
        panel = nil
    }
}
