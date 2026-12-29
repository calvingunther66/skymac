import AppKit
import RecorderShared
import SwiftUI

/// Where the island goes, and whether something full screen is in its way.
enum IslandPlace {
    static let gap: CGFloat = 4
    /// An auto-hidden menu bar leaves no trace in `visible`, so its height is the least that is kept free.
    static let menuBar: CGFloat = 30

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

/// Never takes the keyboard, and is only there while something happens.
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
        if event.trackingArea === area, window?.frame.contains(NSEvent.mouseLocation) != true { pointer(.left) }
    }
}

/// Puts `Island` on the screen. It has a window, a timer and observers only while something happens.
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
        showFiles: @escaping () -> Void = {}
    ) {
        (self.voice, self.turnedHere, self.stop, self.finish, self.bring, self.endAccess, self.endTask) = (voice, turnedHere, stop, finish, bring, endAccess, endTask)
        self.showFiles = showFiles
    }

    isolated deinit { rest() }

    /// Nothing is left running.
    var isAtRest: Bool { window == nil && timer == nil && secondLook == nil && observers.isEmpty }

    func send(_ event: Island.Event) {
        let now = Date.now
        var effects = island.take(event, at: now)
        guard island.isOn, !island.isIdle else {
            rest()
            return run(effects)
        }
        // While nothing was shown, nobody looked for a full-screen app.
        if window == nil, island.shape != .none || observers.isEmpty { effects += island.take(.covered(isCovered), at: now) }
        observe()
        show()
        run(effects)
        // It may have shrunk away from under the pointer.
        if island.isInside, let window, !window.frame.contains(NSEvent.mouseLocation) { return send(.left) }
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
            }
        }
    }

    // MARK: The window

    private func show() {
        guard island.shape != .none, let screen else { return hide() }
        let view = IslandView(
            island: island, voice: voice(), click: { [weak self] in self?.send(.clicked) },
            stop: { [weak self, target = island.target] in if let target { self?.send(.stop(target)) } }, finish: { [weak self] in self?.send(.finish) },
            bring: { [weak self] in self?.send(.bring) }, endAccess: { [weak self] in self?.send(.endAccess) },
            showFiles: { [weak self] in self?.send(.showFiles) }, endTask: { [weak self] in self?.send(.endTask($0)) })
        let host = host ?? IslandHost(rootView: view)
        host.rootView = view
        var size = host.fittingSize
        if island.shape == .open { size.height = (size.height / 4).rounded(.up) * 4 }
        let frame = IslandPlace.frame(size, screen: screen.frame, visible: screen.visibleFrame, safeTop: screen.safeAreaInsets.top)
        if let window {
            if window.frame != frame { window.setFrame(frame, display: true) }
            return
        }
        let window = IslandWindow()
        window.contentView = host
        window.setFrame(frame, display: true)
        host.pointer = { [weak self] in self?.send($0) }
        (self.window, self.host, display) = (window, host, screen.id)
        // Never the key window: the app in front keeps the keyboard.
        window.orderFrontRegardless()
    }

    private func hide() {
        window?.orderOut(nil)
        window?.contentView = nil
        (window, host, display) = (nil, nil, nil)
    }

    private func rest() {
        hide()
        timer?.cancel()
        secondLook?.cancel()
        (timer, secondLook) = (nil, nil)
        for (center, observer) in observers { center.removeObserver(observer) }
        observers = []
    }

    private var screen: NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.seen.first { $0.id == display } ?? NSScreen.seen.first { $0.frame.contains(mouse) } ?? .seenMain
    }

    // MARK: Full screen

    private var isCovered: Bool {
        guard let screen, let id = screen.id else { return false }
        return IslandPlace.isFullScreen(IslandPlace.windows(), screen: CGDisplayBounds(id), safeTop: screen.safeAreaInsets.top)
    }

    private func observe() {
        guard observers.isEmpty else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        let names: [(NotificationCenter, Notification.Name)] = [
            (workspace, NSWorkspace.activeSpaceDidChangeNotification), (workspace, NSWorkspace.didActivateApplicationNotification),
            (.default, NSApplication.didChangeScreenParametersNotification),
        ]
        observers = names.map { center, name in
            let isSpace = name == NSWorkspace.activeSpaceDidChangeNotification
            return (center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.look(again: isSpace) }
            })
        }
    }

    /// `again`: a Space goes on sliding for a moment after macOS says that it has changed.
    private func look(again: Bool) {
        send(.covered(isCovered))
        guard again, !observers.isEmpty else { return }
        secondLook?.cancel()
        secondLook = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.7))
            guard !Task.isCancelled, let self else { return }
            secondLook = nil
            send(.covered(isCovered))
        }
    }
}

extension NSScreen {
    fileprivate var id: CGDirectDisplayID? { deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID }
}
