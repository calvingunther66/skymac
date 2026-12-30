// From DeskDive (macos/DeskDive/App.swift), copyright (c) 2026 DeskDive contributors,
// MIT OR Apache-2.0. Changed for skymac. See THIRD_PARTY_NOTICES.md.
import AppKit
import Recorder
import RecorderShared
import SkymacMemory
import SkymacModel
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
    /// What is said here is painted over in skymac's own history too.
    private let mask = HistoryMask()
    private var moved: (any NSObjectProtocol)?

    init(_ model: VoiceModel, settings: VoiceSettings?) {
        super.init(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
            // It has its number at once, so that it is covered before it shows anything.
            defer: false)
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
        // It can be dragged.
        moved = NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: self, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self, self.isVisible { self.mask.words(in: self.frame, window: self.windowNumber) } }
        }
    }

    isolated deinit {
        if let moved { NotificationCenter.default.removeObserver(moved) }
    }

    override var canBecomeKey: Bool { true }

    override func setFrame(_ frame: NSRect, display: Bool) {
        if !frame.isEmpty { mask.words(in: frame, window: windowNumber) }
        super.setFrame(frame, display: display)
    }

    override func orderOut(_ sender: Any?) {
        super.orderOut(sender)
        mask.words(in: nil, window: windowNumber)
    }

    /// The text grows upward, so the buttons stay under the pointer.
    private func fit(_ size: CGSize) {
        guard isVisible, size != frame.size else { return }
        setFrame(NSRect(origin: frame.origin, size: size), display: true)
    }

    func show(takesKeys: Bool = true) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.seen.first { $0.frame.contains(mouse) } ?? .seenMain
        guard let area = screen?.visibleFrame, let content = contentView else { return }
        let size = content.fittingSize
        setFrame(
            NSRect(
                x: area.midX - size.width / 2, y: area.minY + 40, width: size.width,
                height: size.height), display: false)
        if takesKeys { makeKeyAndOrderFront(nil) } else { orderFrontRegardless() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static let shared = AppDelegate()

    private var agent: Agent?
    private let journal = Journal.standard()
    /// The owner's own models. Its socket is only open once one was added.
    private let models = ModelHub(folder: Agent.support)
    /// Apple's model and when to ask it. Nothing of it is loaded until a question.
    private let apple = AppleModel()
    private var window: MainWindow?
    /// Asked for before the window could be made: macOS opens the app before it has finished launching.
    private var wanted: WindowPage?
    private var settings: VoiceSettings?
    private var statusMenu: StatusMenu?
    private var panel: VoicePanel?
    private var island: IslandPanel?
    /// Reads nothing until they switch it on.
    private let clips = ClipWatcher()
    /// The files they put down at the notch. Nothing outside the notch and the Notch page reaches it.
    private let shelf = FileShelf(folder: Agent.support)
    /// What Music and Spotify play. The one place that can send them anything, and only the notch's buttons ask it to.
    private let music = MusicWatch(feed: SystemPlayerFeed(), running: SystemPlayerFeed.process, sender: MusicEvent.send)
    /// Reads and speaks.
    private lazy var voice = Voice(natural: .shared)
    /// The notch's timer and next events. The one place with the real calendar and the real sound.
    private lazy var day = DayWatch(
        source: EventKitSource(), chime: SystemChime(), open: { NSWorkspace.shared.open($0) },
        canSound: { [weak self] in
            guard let self else { return false }
            let isLocked = Conversation.isAway(CGSessionCopyCurrentDictionary() as? [String: Any])
            return !isLocked && !voice.isSaying && island?.island.allowsSound != false
        },
        isAway: { Conversation.isAway(CGSessionCopyCurrentDictionary() as? [String: Any]) || CGDisplayIsAsleep(CGMainDisplayID()) != 0 },
        workspace: NSWorkspace.shared.notificationCenter)
    private var model: VoiceModel?
    private var listener: Listener?
    private var reading: Task<Void, Never>?
    /// The app that was in front when they began to speak or type.
    private var front: NSRunningApplication?
    private var isQuitting = false
    private lazy var dryRun = ToolWindow("Dry Run") { [unowned self] in
        DryRunView { self.open(.permissions) }
    }

    func applicationDidFinishLaunching(_: Notification) {
        // Before the journal is read. It holds them also when skymac's tools do not start, so that no key goes too early.
        journal.sessions = SessionFiles.standard(seal: journal.details)
        do {
            agent = try Agent(voice: voice, journal: journal, models: models, apple: apple, consent: ConsentCard.ask, prove: ConsentCard.prove)
        } catch { NSLog("skymac's tools did not start: \(error)") }
        agent?.sessions = journal.sessions
        WaysIn.agent = agent
        agent?.isRecording = { RecorderHost.shared.isRecording && !RecorderHost.shared.isInterrupted }
        NotificationCenter.default.addObserver(forName: .skymacSettingsWereReset, object: nil, queue: .main) { [weak self, journal = journal] _ in
            MainActor.assumeIsolated {
                self?.agent?.settingsWereReset()
                self?.models.stopUsing()
                self?.apple.watch()
                self?.settings?.wasReset()
                self?.clips.wasReset()
                self?.day.wasReset()
                self?.emptyShelf()
                self?.showIsland()
                _ = Task { await journal.settingsWereReset() }
            }
        }
        // Delete All Data quits right after. What runs ends first, so that it leaves nothing behind.
        AppData.delete = { [weak self, journal = journal, models = models] in
            // Also their yes for after a restart.
            self?.agent?.setLetsOutside(false)
            self?.agent?.close()
            self?.clips.clear()
            self?.day.wasReset()
            self?.emptyShelf()
            await self?.agent?.hands.removeCommandFolders()
            models.deleteEverything()
            NaturalVoice.shared.letGo()
            VoiceFiles.standard.remove()
            await journal.deleteEverything()
        }
        settings = VoiceSettings { [weak self] in self?.hotKey() }
        statusMenu = StatusMenu(opened: { [weak self] in self?.agent?.teacher.personTurnedHere() }) { [weak self] in self?.choose($0) }
        island = IslandPanel(
            voice: { [weak self] in self?.model }, turnedHere: { [weak self] in self?.agent?.teacher.personTurnedHere() },
            stop: { [weak self] in self?.stop($0) }, finish: { [weak self] in self?.agent?.watch() }, bring: { [weak self] in self?.agent?.bringHere() },
            endAccess: { [weak self] in self?.agent?.hands.endConsent() }, endTask: { [weak self] in self?.agent?.endTask($0) },
            showFiles: { [weak self] in self?.showCommandFiles() }, clips: clips, shelf: shelf, day: day,
            talk: { [weak self] in self?.choose(.talk) }, recording: .recorder,
            battery: BatteryWatch(read: BatteryHealth.registry, hold: { await RecorderHost.shared.oldScreensHold() }), music: music)
        island?.send(.on(IslandPanel.isWanted))
        island?.send(.notch(NotchSettings.notch()))
        window = MainWindow(
            WindowServices(
                journal: journal, skills: agent?.memory.skills ?? SkillStore(), history: agent?.memory.history ?? History(), settings: settings,
                voiceFiles: .standard, hearVoice: { [weak self] in self?.agent?.sampleVoice() },
                island: { [weak self] in self?.island?.island ?? Island() },
                stop: { [weak self] in if let target = self?.island?.island.target { self?.stop(target) } },
                watch: { [weak self] in self?.choose(.watch) },
                islandChanged: { [weak self] in self?.showIsland() },
                isBusy: { [weak self] in self?.agent?.isPersonBusy == true },
                resume: { [weak self] in self?.agent?.resume($0) ?? false },
                forgot: { [weak self] in await self?.agent?.forgetRemoved() }, models: models, apple: apple,
                letsOutside: { [weak self] in self?.agent?.letsOutside == true },
                remindsOfOutside: { [weak self] in self?.agent?.remindsOfOutside == true },
                setLetsOutside: { [weak self] in self?.agent?.setLetsOutside($0) ?? false },
                staysOutside: { [weak self] in self?.agent?.staysOutside == true },
                keepOutside: { [weak self] in await self?.agent?.keepOutside() ?? false },
                isOutsideHeld: { [weak self] in self?.agent?.isOutsideHeld == true },
                letOutsideGoOn: { [weak self] in self?.agent?.letOutsideGoOn() },
                bringHere: { [weak self] in self?.agent?.bringHere() },
                stopWorkingOutOfSight: { [weak self] in self?.agent?.stopWorkingOutOfSight() },
                endAccess: { [weak self] in self?.agent?.hands.endConsent() },
                showFiles: { [weak self] in self?.showCommandFiles() },
                keptFiles: { [weak self] in self?.agent?.hands.keptFiles($0) },
                showKeptFiles: { [weak self] in self?.showKeptFiles($0) },
                asksForMore: { [weak self] in self?.agent?.mayAskForMore ?? true },
                setAsksForMore: { [weak self] in self?.agent?.setMayAskForMore($0) },
                endTask: { [weak self] in self?.agent?.endTask($0) }, bringTaskHere: { [weak self] in self?.agent?.bringTaskHere($0) },
                clipboard: { [clips] in
                    clips.lookAgain()
                    return clips.state
                },
                keepClipboard: { [clips] in clips.keep($0) }, clearClipboard: { [clips] in clips.clear() },
                clearShelf: { [shelf] in shelf.clear() ? nil : shelf.note },
                nextEvents: { [weak self] in self.map { NextEvents(access: $0.day.access, calendars: $0.day.calendars(), isAsking: $0.day.isAsking) } ?? NextEvents() },
                showNextEvents: { [weak self] on, done in self?.day.showEvents(on, done: done) },
                dayChanged: { [weak self] in self?.day.reload() }))
        if let wanted { window?.open(wanted) }
        // What a crash left running.
        Task { [weak self] in await self?.agent?.hands.cleanUpCommands() }
        // At launch, and then once a day.
        Task { [weak self, journal = journal] in
            while !Task.isCancelled {
                await journal.tidy()
                await self?.agent?.hands.tidyCommandFolders()
                try? await Task.sleep(for: .seconds(86_400))
            }
        }
        agent?.onIsland = { [weak self] in self?.island?.send($0) }
        agent?.onChange = { [weak self] in
            self?.showMenu()
            self?.island?.send(.lesson(self?.agent?.teacher.lesson))
        }
        agent?.onTask = { [weak self] _ in self?.showMenu() }
        agent?.conversation.panel = Conversation.Panel(
            show: { [weak self] in self?.present($0, settings: nil, takesKeys: false) }, close: { [weak self] in if self?.model === $0 { self?.dismiss() } },
            isTaken: { [weak self] in self?.model.map { $0.question == nil } ?? false })
        agent?.lastingYes = .standard
        agent?.resumeOutside()
        let recorder = RecorderHost.shared
        recorder.onChange = { [weak self] in
            self?.statusMenu?.showRecording()
            self?.showRecording()
        }
        showRecording()
        Task { await recorder.start() }
    }

    /// The person's Show Files: the folder that the open commands write in, in Finder.
    private func showCommandFiles() {
        if let folder = agent?.hands.shownFolder { NSWorkspace.shared.open(folder) }
    }

    /// Show Files on an entry of Activity: looked up anew at the click.
    private func showKeptFiles(_ id: String) {
        if let folder = agent?.hands.keptFolder(id) { NSWorkspace.shared.open(folder) }
    }

    /// For Reset All and Delete All Data, after which skymac quits: so what stays is said at once.
    private func emptyShelf() {
        guard !shelf.empty() else { return }
        let alert = NSAlert()
        alert.messageText = "A copy on the file shelf stays"
        alert.informativeText = "The Trash did not take it. It is in skymac’s folder “\(FileShelf.folderName)” in Application Support."
        alert.runModal()
    }

    /// The history is put away first. macOS waits for that, but never for long.
    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        guard !isQuitting else { return .terminateLater }
        isQuitting = true
        // No microphone stays open meanwhile, and no question opens one.
        finish()
        agent?.close()
        var hasReplied = false
        func reply() {
            guard !hasReplied else { return }
            hasReplied = true
            app.reply(toApplicationShouldTerminate: true)
        }
        Task {
            await RecorderHost.shared.shutDown()
            // If there is time. What is left goes at the next launch.
            await journal.sessions?.putAway(all: true)
            reply()
        }
        Task {
            try? await Task.sleep(for: .seconds(6))
            reply()
        }
        return .terminateLater
    }

    /// skymac://timeline and the like.
    func application(_: NSApplication, open urls: [URL]) {
        guard (try? WaysIn.check()) != nil else { return }
        urls.forEach(RecorderHost.shared.open)
    }

    private func showMenu() {
        statusMenu?.show(request: agent?.current, place: agent?.place ?? "Claude", lesson: agent?.teacher.lesson, tasks: agent?.side.running.count ?? 0)
    }

    private func showRecording() { island?.send(.recording(RecorderHost.shared.isRecording && !RecorderHost.shared.isInterrupted)) }

    /// Stop on the island ends what it shows.
    private func stop(_ target: Island.Target) {
        switch target {
        case .microphone: finish()
        case .lesson: agent?.stopWatching()
        case .request, .tasks: agent?.stop()
        }
    }

    /// A page of skymac's window.
    func open(_ page: WindowPage, target: String? = nil) {
        if let window { window.open(page, target: target) } else { wanted = page }
    }

    private func showIsland() {
        statusMenu?.showIsland()
        island?.send(.on(IslandPanel.isWanted))
        island?.send(.notch(NotchSettings.notch()))
    }

    private func choose(_ choice: StatusMenu.Choice) {
        switch choice {
        case .talk: talk()
        case .stop: agent?.stop()
        // Nothing can be shown while nothing is recorded.
        case .watch:
            if !RecorderHost.shared.isRecording || !MemoryTools.usesHistory { open(.history, target: WindowModel.explains) } else { agent?.watch() }
        case .skills: open(.skills)
        case .timeline: RecorderHost.shared.showTimeline()
        case .search: RecorderHost.shared.showSearch()
        case .dashboard: open(.now)
        case .record: RecordingSwitch.recorder.start()
        case .history: open(.history, target: WindowModel.explains)
        case .settings: open(.voice)
        case .key: RecorderHost.shared.showKeySettings()
        case .dryRun: dryRun.show()
        case .permissions: open(.permissions)
        case .island:
            IslandPanel.isWanted.toggle()
            showIsland()
        case .notch:
            NotchSettings.isShown.toggle()
            showIsland()
        }
    }

    /// `open -g Skymac.app --args --quiet`, for the start after an update: nothing comes up over what the person does.
    private static var startsQuietly: Bool { CommandLine.arguments.contains("--quiet") }

    /// Opened by a person, and not to run a shortcut, at login or after a crash. It shows its window and never listens by itself:
    /// that takes the shortcut or Talk in the menu.
    func applicationOpenUntitledFile(_: NSApplication) -> Bool {
        guard !launchedAtLogin, !RecorderHost.isStartAfterCrash, !Self.startsQuietly else { return true }
        // The first time, say what is needed before macOS asks for it. Without Accessibility nothing can be done.
        if UserDefaults.standard.bool(forKey: "sawPermissions"), Permission.accessibility.isGranted {
            open(.now)
        } else {
            UserDefaults.standard.set(true, forKey: "sawPermissions")
            open(.permissions)
        }
        return true
    }

    /// A click in the Dock, or opened again. The window comes forward on the page it was on.
    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        if let window { window.open(window.model.page, target: window.model.target) } else { wanted = .now }
        return false
    }

    func applicationWillTerminate(_: Notification) {
        listener?.stop()
        agent?.close()
        models.stop()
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
        // They turn to a question, to type the answer.
        if model.question != nil, model.phase == .typing, let panel, !panel.isKeyWindow { return panel.makeKey() }
        if model.hasText { model.send() } else { model.close() }
    }

    /// For actions that bring their own text.
    func hand(_ text: String) throws {
        finish()
        front = Self.appInFront
        // Nobody spoke, so Claude may not listen.
        switch deliver(text, typed: true, origin: .shortcut) {
        case nil: return
        case .toolsMissing: throw ToolsMissing()
        case .some: throw ClaudeMissing()
        }
    }

    /// Nil if it was taken, otherwise why not.
    private func deliver(_ text: String, typed: Bool, origin: Journal.Entry.Origin? = nil) -> VoiceModel.Problem? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // What a rule understands needs no Claude.
        if let problem = Self.problem(hasTools: agent != nil, hasClaude: ClaudeCode.program != nil || agent?.reads(text) != nil) { return problem }
        if !text.isEmpty { agent?.ask(text, typed: typed, front: front, origin: origin) }
        return nil
    }

    /// Not skymac itself.
    private static var appInFront: NSRunningApplication? { NSWorkspace.shared.frontmostApplication.flatMap { $0 == .current ? nil : $0 } }

    static func problem(hasTools: Bool, hasClaude: Bool) -> VoiceModel.Problem? {
        if !hasTools { return .toolsMissing }
        return hasClaude ? nil : .claudeMissing
    }

    func talk() {
        guard !isQuitting else { return }
        // Claude's question goes on, and now takes the keys.
        if let panel, model?.question != nil { return panel.show() }
        agent?.quiet()
        agent?.teacher.personTurnedHere()
        if let panel {
            panel.show()
            return
        }
        agent?.listenUp()
        let model = VoiceModel()
        // The panel can stay open while they go to another app. The first word counts.
        model.onText = { [weak self] in if $0.isEmpty { self?.front = Self.appInFront } }
        model.isQuick = { [weak self] in self?.agent?.reads($0) != nil }
        model.isTeaching = agent?.teacher.lesson != nil
        model.close = { [weak self] in self?.finish() }
        model.stopListening = { [weak self] in self?.stopListening() }
        model.send = { [weak self, weak model] in
            // Return can reach the text field and the button. Only the first one counts.
            guard let self, let model, self.model === model else { return }
            model.cancelCountdown()
            if let problem = deliver(model.text, typed: model.isTyped) {
                stopListening()
                model.phase = .failed(problem)
            } else {
                finish()
            }
        }
        present(model, settings: settings)

        let listener = Listener()
        self.listener = listener
        reading = Task {
            for await event in listener.events { model.receive(event) }
        }
    }

    /// `takesKeys`: not for a question that comes by itself, or it would get what they are typing elsewhere.
    private func present(_ model: VoiceModel, settings: VoiceSettings?, takesKeys: Bool = true) {
        model.onPhase = { [weak self, weak model] in
            // One that is closed says nothing more.
            guard let self, let model, self.model === model else { return }
            island?.send(.microphone(model.isHearing))
        }
        self.model = model
        let panel = VoicePanel(model, settings: settings)
        self.panel = panel
        panel.show(takesKeys: takesKeys)
    }

    private func stopListening() {
        reading?.cancel()
        reading = nil
        listener?.stop()
        listener = nil
        island?.send(.microphone(false))
    }

    private func finish() {
        // Claude's question closes itself.
        if let model, model.question != nil { model.close() } else { dismiss() }
    }

    private func dismiss() {
        stopListening()
        model?.stopTimers()
        model = nil
        panel?.orderOut(nil)
        panel = nil
    }
}
