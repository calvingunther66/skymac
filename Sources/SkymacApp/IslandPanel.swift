import AppKit
import RecorderShared
import SwiftUI

/// Where the island goes, and whether something full screen is in its way.
enum IslandPlace {
    static let gap: CGFloat = 4
    /// An auto-hidden menu bar leaves no trace in `visible`, so its height is the least that is kept free.
    static let menuBar: CGFloat = 30

    /// The height of the menu bar's band at the top of a screen, which the notch fills.
    static func band(screen: CGRect, visible: CGRect, safeTop: CGFloat = 0) -> CGFloat {
        let band = max(screen.maxY - visible.maxY, safeTop)
        return band > 0 ? band : menuBar
    }

    /// An auto-hidden menu bar leaves no room below the top of the screen.
    static func isMenuBarHidden(screen: CGRect, visible: CGRect) -> Bool { screen.maxY - visible.maxY <= 0 }

    /// Hanging from the top edge, in the middle.
    static func notchFrame(size: CGSize, screen: CGRect) -> CGRect {
        CGRect(x: (screen.midX - size.width / 2).rounded(.down), y: screen.maxY - size.height, width: size.width, height: size.height)
    }

    /// With its edges: a pointer pushed to the top of the screen is at its `maxY`.
    static func holds(_ frame: CGRect, _ point: CGPoint) -> Bool {
        point.x >= frame.minX && point.x <= frame.maxX && point.y >= frame.minY && point.y <= frame.maxY
    }

    static func frame(_ size: CGSize, screen: CGRect, visible: CGRect, safeTop: CGFloat = 0) -> CGRect {
        let top = screen.maxY - max(screen.maxY - visible.maxY, menuBar, safeTop) - gap
        let width = min(size.width, screen.width - 2 * gap)
        // Not the middle of `visible`: the Dock moves that.
        return CGRect(x: (screen.midX - width / 2).rounded(.down), y: (top - size.height).rounded(.down), width: width, height: size.height)
    }

    struct Window {
        var frame: CGRect
        var layer = 0
        var alpha = 1.0
        var isOurs = false
    }

    /// `screen` and the frames count from the top left. An ordinary window cannot reach under the menu bar.
    static func isFullScreen(_ windows: [Window], screen: CGRect, safeTop: CGFloat = 0) -> Bool {
        windows.contains {
            $0.layer == 0 && $0.alpha > 0 && !$0.isOurs && $0.frame.intersects(screen)
                && $0.frame.minY <= screen.minY + safeTop + 0.5 && $0.frame.height >= screen.height - safeTop - 1
        }
    }

    static func windows() -> [Window] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { window in
            guard let bounds = window[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return Window(
                frame: frame, layer: window[kCGWindowLayer as String] as? Int ?? 0, alpha: window[kCGWindowAlpha as String] as? Double ?? 1,
                isOurs: window[kCGWindowOwnerPID as String] as? pid_t == getpid())
        }
    }
}

/// The Notch page's switches.
enum NotchSettings {
    static let shows = "showsNotch", opensOnClick = "notchOpensOnClick", isSmall = "notchIsSmall", battery = "notchShowsBattery"

    private static func isOn(_ key: String, _ standard: Bool, _ defaults: UserDefaults) -> Bool { defaults.object(forKey: key) as? Bool ?? standard }

    static var isShown: Bool {
        get { isOn(shows, true, .standard) }
        set { UserDefaults.standard.set(newValue, forKey: shows) }
    }

    static var showsBattery: Bool { isOn(battery, true, .standard) }

    /// Nil while it is switched off.
    static func notch(_ defaults: UserDefaults = .standard) -> Island.Notch? {
        guard isOn(shows, true, defaults) else { return nil }
        return Island.Notch(opensOnHover: !isOn(opensOnClick, false, defaults), isSmall: isOn(isSmall, false, defaults))
    }
}

/// Never takes the keyboard.
final class IslandWindow: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        // Closing the dashboard hides the app, but not this.
        canHide = false
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        // The request stays out of screenshots, screen sharing and skymac's own recording.
        sharingType = .none
        title = "skymac status"
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// The timeline's share button lifts every other window over the approval cards. An always-there notch must stay below them.
    override var level: NSWindow.Level {
        get { super.level }
        set { super.level = .statusBar }
    }

    /// It sits in the menu bar's band.
    override func constrainFrameRect(_ frame: NSRect, to _: NSScreen?) -> NSRect { frame }
}

/// Takes the first click, and says when the pointer comes and goes. SwiftUI's own way is not
/// proven in a panel that is never key.
final class IslandHost: NSHostingView<IslandView> {
    var pointer: (Island.Event) -> Void = { _ in }
    private var area: NSTrackingArea?

    required init(rootView: IslandView) {
        super.init(rootView: rootView)
        sizingOptions = .intrinsicContentSize
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        self.area = area
    }

    @available(*, unavailable) required init?(coder _: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        if event.trackingArea === area { pointer(.entered) }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        // A new size can end the tracking while the pointer is still on it.
        if event.trackingArea === area, window.map({ IslandPlace.holds($0.frame, NSEvent.mouseLocation) }) != true { pointer(.left) }
    }
}

/// Puts `Island` on the screen. It has a window and observers while the notch is on or something happens, and a timer only
/// while something is due.
@MainActor
final class IslandPanel {
    private static let key = "showsIsland"
    /// The person's switch, in the status menu.
    static var isWanted: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    private(set) var island = Island()
    private(set) var window: IslandWindow?
    private var host: IslandHost?
    private var timer: Task<Void, Never>?
    private var secondLook: Task<Void, Never>?
    private var observers: [(NotificationCenter, any NSObjectProtocol)] = []
    /// While it is open: clicks anywhere else.
    private var monitors: [Any] = []
    private var mask: HistoryMask?
    private let power: PowerFeed
    private let clips: ClipWatcher?
    /// The rows as they were when the Clipboard tab was clicked. Held no longer than the list is shown.
    private(set) var rows: [Clip]?
    private var isCopied = false
    /// The one under the pointer when it appeared, until it goes.
    private var display: CGDirectDisplayID?

    private let voice: () -> VoiceModel?
    private let turnedHere: () -> Void
    private let stop: (Island.Target) -> Void
    private let finish: () -> Void
    private let bring: () -> Void
    private let endAccess: () -> Void
    private let showFiles: () -> Void
    private let endTask: (String) -> Void

    init(
        voice: @escaping () -> VoiceModel?, turnedHere: @escaping () -> Void, stop: @escaping (Island.Target) -> Void, finish: @escaping () -> Void,
        bring: @escaping () -> Void = {}, endAccess: @escaping () -> Void = {}, endTask: @escaping (String) -> Void = { _ in },
        showFiles: @escaping () -> Void = {}, power: PowerFeed = PowerFeed(), clips: ClipWatcher? = nil
    ) {
        (self.voice, self.turnedHere, self.stop, self.finish, self.bring, self.endAccess, self.endTask) = (voice, turnedHere, stop, finish, bring, endAccess, endTask)
        (self.showFiles, self.power, self.clips) = (showFiles, power, clips)
        power.onChange = { [weak self] in self?.send(.tick) }
        clips?.onChange = { [weak self] in self?.send(.tick) }
        clips?.onCleared = { [weak self] in
            guard let self, rows != nil else { return }
            (rows, isCopied) = ([], false)
            send(.tick)
        }
        clips?.onAway = { [weak self] in self?.send(.dismissed) }
    }

    isolated deinit { tearDown() }

    /// Nothing exists and nothing is left running.
    var isAtRest: Bool { window == nil && isQuiet && observers.isEmpty }
    /// Nothing is due.
    var isQuiet: Bool { timer == nil && secondLook == nil }

    func send(_ event: Island.Event) {
        let now = Date.now
        var effects = island.take(event, at: now)
        guard island.notch != nil || island.isOn && !island.isIdle else {
            tearDown()
            return run(effects)
        }
        if island.notch != nil {
            power.start()
            clips?.start()
            // They may have allowed it since it was last looked at.
            if case .tab(.clipboard) = event { clips?.lookAgain() }
            // At the start, and when it is switched on while the pill shows.
            let isSwitched = if case .notch = event { true } else { false }
            if observers.isEmpty || isSwitched { effects += island.take(.crowded(isCrowded), at: now) }
        } else {
            power.stop()
            clips?.stop()
        }
        // While nothing was shown, nobody looked for a full-screen app.
        if window == nil, island.shape != .none || observers.isEmpty { effects += island.take(.covered(isCovered), at: now) }
        observe()
        show()
        run(effects)
        // It may have shrunk away from under the pointer.
        if island.isInside, let window, !IslandPlace.holds(window.frame, NSEvent.mouseLocation) { return send(.left) }
        timer?.cancel()
        timer = island.wake.map { wake in
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(wake.timeIntervalSinceNow, 0)))
                if !Task.isCancelled { self?.send(.tick) }
            }
        }
    }

    private func run(_ effects: [Island.Effect]) {
        for effect in effects {
            switch effect {
            case .turnedHere: turnedHere()
            case .announce(let word): AccessibilityNotification.Announcement(word).post()
            case .stop(let target): stop(target)
            case .finish: finish()
            case .bring: bring()
            case .endAccess: endAccess()
            case .showFiles: showFiles()
            case .endTask(let id): endTask(id)
            case .keepClips:
                rows = nil
                clips?.keep(true)
            case .pickClip(let id):
                guard let clip = rows?.first(where: { $0.id == id }) else { break }
                clips?.put(clip.text)
                isCopied = true
                send(.tick)
            case .removeClip(let id):
                guard let clip = rows?.first(where: { $0.id == id }) else { break }
                rows?.removeAll { $0.id == id }
                clips?.remove(clip.text)
                send(.tick)
            case .skipClip(let on): clips?.skip(on)
            case .clearClips: clips?.clear()
            }
        }
    }

    /// What the Clipboard tab shows. The list is taken when it first shows, and dropped when it goes.
    func clipLook() -> ClipLook {
        let isHidden = !island.showsClipboardList
        if isHidden { rows = nil } else if rows == nil { rows = clips?.rows }
        if !island.isOpen { isCopied = false }
        return ClipLook(
            state: clips?.state ?? .off, rows: rows ?? [], now: .now, minutes: clips?.minutes ?? 60, isHidden: isHidden, isCopied: isCopied,
            isSkipping: clips?.isSkipping == true, hidesText: clips?.hidesText == true)
    }

    // MARK: The window

    private func show() {
        guard island.shape != .none, let screen else { return hide() }
        let visible = screen.visibleFrame, safeTop = screen.safeAreaInsets.top
        let notch = island.isAtTop ? NotchLook(screen: screen, power: power.facts) : nil
        let view = IslandView(
            island: island.shown, voice: voice(), notch: notch, clips: clipLook(), keep: { [weak self] in self?.send(.keepClips) },
            pick: { [weak self] in self?.send(.pickClip($0)) }, remove: { [weak self] in self?.send(.removeClip($0)) },
            skip: { [weak self] in self?.send(.skipClip($0)) }, clear: { [weak self] in self?.send(.clearClips) }, tab: { [weak self] in self?.send(.tab($0)) },
            click: { [weak self] in self?.send(.clicked) },
            stop: { [weak self, target = island.target] in if let target { self?.send(.stop(target)) } }, finish: { [weak self] in self?.send(.finish) },
            bring: { [weak self] in self?.send(.bring) }, endAccess: { [weak self] in self?.send(.endAccess) },
            showFiles: { [weak self] in self?.send(.showFiles) }, endTask: { [weak self] in self?.send(.endTask($0)) })
        let host = host ?? IslandHost(rootView: view)
        host.rootView = view
        var size = host.fittingSize
        if island.shape == .open { size.height = (size.height / 4).rounded(.up) * 4 }
        let frame = island.isAtTop ? IslandPlace.notchFrame(size: size, screen: screen.frame)
            : IslandPlace.frame(size, screen: screen.frame, visible: visible, safeTop: safeTop)
        let isNew = self.window == nil
        let window = self.window ?? IslandWindow()
        if isNew {
            window.contentView = host
            host.pointer = { [weak self] in self?.send($0) }
            (self.window, self.host, display, mask) = (window, host, screen.id, HistoryMask())
        }
        // Before anything is drawn or grows: the history paints over it. At rest and as a lip it has no words.
        mask?.words(in: [.lip, .rest].contains(island.shape) ? nil : frame, window: window.windowNumber)
        if window.frame != frame { window.setFrame(frame, display: true) }
        // Never the key window: the app in front keeps the keyboard.
        if isNew { window.orderFrontRegardless() }
        watchClicks()
    }

    private func hide() {
        window?.orderOut(nil)
        window?.contentView = nil
        if let window { mask?.words(in: nil, window: window.windowNumber) }
        (window, host, display, mask) = (nil, nil, nil, nil)
        (rows, isCopied) = (nil, false)
        watchClicks()
    }

    /// Only while the notch is open, a click anywhere else shuts it. Mouse monitors need no permission.
    private func watchClicks() {
        guard island.notch != nil, island.isOpen, window != nil else {
            monitors.forEach(NSEvent.removeMonitor)
            monitors = []
            return
        }
        guard monitors.isEmpty else { return }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        // A global one does not see clicks on skymac's own windows.
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in MainActor.assumeIsolated { self?.send(.dismissed) } },
            NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
                MainActor.assumeIsolated { if let self, event.window !== self.window { self.send(.dismissed) } }
                return event
            },
        ].compactMap(\.self)
    }

    private func tearDown() {
        hide()
        power.stop()
        clips?.stop()
        timer?.cancel()
        secondLook?.cancel()
        (timer, secondLook) = (nil, nil)
        for (center, observer) in observers { center.removeObserver(observer) }
        observers = []
    }

    private var screen: NSScreen? {
        // The notch stays on the main screen.
        if island.notch != nil { return NSScreen.seen.first }
        let mouse = NSEvent.mouseLocation
        return NSScreen.seen.first { $0.id == display } ?? NSScreen.seen.first { $0.frame.contains(mouse) } ?? .seenMain
    }

    // MARK: Full screen

    private var isCovered: Bool {
        guard let screen, let id = screen.id else { return false }
        return IslandPlace.isFullScreen(IslandPlace.windows(), screen: CGDisplayBounds(id), safeTop: screen.safeAreaInsets.top)
    }

    private var isCrowded: Bool {
        guard let screen = NSScreen.seen.first else { return false }
        let frame = screen.frame
        if IslandPlace.isMenuBarHidden(screen: frame, visible: screen.visibleFrame) { return true }
        let band = IslandPlace.band(screen: frame, visible: screen.visibleFrame, safeTop: screen.safeAreaInsets.top)
        // Around a real notch macOS keeps the menus clear.
        guard screen.safeAreaInsets.top == 0 else { return false }
        return MenuReach.isCrowded(menuEnd: MenuReach.menuEnd(), rest: IslandPlace.notchFrame(size: CGSize(width: NotchView.restWidth, height: band), screen: frame))
    }

    private func observe() {
        guard observers.isEmpty else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        let names: [(NotificationCenter, Notification.Name)] = [
            (workspace, NSWorkspace.activeSpaceDidChangeNotification), (workspace, NSWorkspace.didActivateApplicationNotification),
            (.default, NSApplication.didChangeScreenParametersNotification), (workspace, NSWorkspace.didWakeNotification),
        ]
        observers = names.map { center, name in
            let isSpace = name == NSWorkspace.activeSpaceDidChangeNotification, isApp = name == NSWorkspace.didActivateApplicationNotification
            return (center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // The new app's menus can take a moment too.
                MainActor.assumeIsolated { self?.look(again: isSpace || isApp && self?.island.notch != nil) }
            })
        }
    }

    /// `again`: a Space goes on sliding for a moment after macOS says that it has changed.
    private func look(again: Bool) {
        if island.notch != nil { send(.crowded(isCrowded)) }
        send(.covered(isCovered))
        guard again, !observers.isEmpty else { return }
        secondLook?.cancel()
        secondLook = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.7))
            guard !Task.isCancelled, let self else { return }
            secondLook = nil
            if island.notch != nil { send(.crowded(isCrowded)) }
            send(.covered(isCovered))
        }
    }
}

extension NSScreen {
    fileprivate var id: CGDirectDisplayID? { deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID }
}
