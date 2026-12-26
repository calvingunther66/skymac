// From DeskDive (macos/DeskDive/App.swift), copyright (c) 2026 DeskDive contributors,
// MIT OR Apache-2.0. Changed for skymac. See THIRD_PARTY_NOTICES.md.
import AppKit
import Recorder
import SkymacMemory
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
        app.mainMenu = MainMenu.make()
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
        // Closing the dashboard hides the app, but not this.
        canHide = false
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
    private var island: IslandPanel?
    private var model: VoiceModel?
    private var listener: Listener?
    private var reading: Task<Void, Never>?
    private var isQuitting = false
    private lazy var permissions = ToolWindow("Permissions") { PermissionsView() }
    private lazy var dryRun = ToolWindow("Dry Run") { [unowned self] in
        DryRunView { self.permissions.show() }
    }

    private lazy var skills = ToolWindow("Skills") { [unowned self] in SkillsView(store: agent?.memory.skills ?? SkillStore()) }
    private lazy var history = ToolWindow("History") { [unowned self] in HistoryView(history: agent?.memory.history ?? History()) }

    func applicationDidFinishLaunching(_: Notification) {
        do { agent = try Agent() } catch { NSLog("skymac's tools did not start: \(error)") }
        settings = VoiceSettings { [weak self] in self?.hotKey() }
        statusMenu = StatusMenu(opened: { [weak self] in self?.agent?.teacher.personTurnedHere() }) { [weak self] in self?.choose($0) }
        island = IslandPanel(
            voice: { [weak self] in self?.model }, turnedHere: { [weak self] in self?.agent?.teacher.personTurnedHere() },
            stop: { [weak self] in self?.stop($0) }, finish: { [weak self] in self?.agent?.watch() })
        island?.send(.on(IslandPanel.isWanted))
        agent?.onIsland = { [weak self] in self?.island?.send($0) }
        agent?.onChange = { [weak self] in
            self?.statusMenu?.show(request: self?.agent?.current, lesson: self?.agent?.teacher.lesson)
            self?.island?.send(.lesson(self?.agent?.teacher.lesson))
        }
        let recorder = RecorderHost.shared
        recorder.onChange = { [weak self] in
            self?.statusMenu?.showRecording()
            self?.showRecording()
        }
        showRecording()
        Task { await recorder.start() }
    }

    /// The history is put away first. macOS waits for that, but never for long.
    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        guard !isQuitting else { return .terminateLater }
        isQuitting = true
        var hasReplied = false
        func reply() {
            guard !hasReplied else { return }
            hasReplied = true
            app.reply(toApplicationShouldTerminate: true)
        }
        Task {
            await RecorderHost.shared.shutDown()
            reply()
        }
        Task {
            try? await Task.sleep(for: .seconds(6))
            reply()
        }
        return .terminateLater
    }

    /// skymac://timeline and the like.
    func application(_: NSApplication, open urls: [URL]) { urls.forEach(RecorderHost.shared.open) }

    private func showRecording() { island?.send(.recording(RecorderHost.shared.isRecording && !RecorderHost.shared.isInterrupted)) }

    /// Stop on the island ends what it shows.
    private func stop(_ target: Island.Target) {
        switch target {
        case .microphone: finish()
        case .lesson: agent?.stopWatching()
        case .request: agent?.stop()
        }
    }

    private func choose(_ choice: StatusMenu.Choice) {
        switch choice {
        case .talk: talk()
        case .stop: agent?.stop()
        // Nothing can be shown while nothing is recorded.
        case .watch: if !RecorderHost.shared.isRecording || !MemoryTools.usesHistory { history.show() } else { agent?.watch() }
        case .skills: skills.show()
        case .timeline: RecorderHost.shared.showTimeline()
        case .search: RecorderHost.shared.showSearch()
        case .dashboard: RecorderHost.shared.showDashboard()
        case .record: RecorderHost.shared.startRecording()
        case .history: history.show()
        case .settings: RecorderHost.shared.showSettings()
        case .key: RecorderHost.shared.showKeySettings()
        case .dryRun: dryRun.show()
        case .permissions: permissions.show()
        case .island:
            IslandPanel.isWanted.toggle()
            statusMenu?.showIsland()
            island?.send(.on(IslandPanel.isWanted))
        }
    }

    /// Opened by a person, and not to run a shortcut, at login or after a crash.
    func applicationOpenUntitledFile(_: NSApplication) -> Bool {
        guard !launchedAtLogin, !RecorderHost.isStartAfterCrash else { return true }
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
        if model.hasText { model.send() } else { model.close() }
    }

    /// For actions that bring their own text.
    func hand(_ text: String) throws {
        finish()
        switch deliver(text) {
        case nil: return
        case .toolsMissing: throw ToolsMissing()
        case .some: throw ClaudeMissing()
        }
    }

    /// Nil if it was taken, otherwise why not.
    private func deliver(_ text: String) -> VoiceModel.Problem? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = Self.problem(hasTools: agent != nil, hasClaude: ClaudeCode.program != nil) { return problem }
        if !text.isEmpty { agent?.ask(text) }
        return nil
    }

    static func problem(hasTools: Bool, hasClaude: Bool) -> VoiceModel.Problem? {
        if !hasTools { return .toolsMissing }
        return hasClaude ? nil : .claudeMissing
    }

    func talk() {
        agent?.quiet()
        agent?.teacher.personTurnedHere()
        if let panel {
            panel.show()
            return
        }
        let model = VoiceModel()
        model.isTeaching = agent?.teacher.lesson != nil
        model.close = { [weak self] in self?.finish() }
        model.stopListening = { [weak self] in self?.stopListening() }
        model.send = { [weak self, weak model] in
            // Return can reach the text field and the button. Only the first one counts.
            guard let self, let model, self.model === model else { return }
            model.cancelCountdown()
            if let problem = deliver(model.text) {
                stopListening()
                model.phase = .failed(problem)
            } else {
                finish()
            }
        }
        model.onPhase = { [weak self, weak model] in
            // One that is closed says nothing more.
            guard let self, let model, self.model === model else { return }
            island?.send(.microphone(model.phase == .listening))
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
        island?.send(.microphone(false))
    }

    private func finish() {
        stopListening()
        model?.stopTimers()
        model = nil
        panel?.orderOut(nil)
        panel = nil
    }
}
