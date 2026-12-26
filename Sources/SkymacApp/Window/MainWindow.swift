import AppKit
import Observation
import Recorder
import SwiftUI

/// Which page is shown. It outlives the window's content.
@MainActor
@Observable
final class WindowModel {
    private(set) var page = WindowPage.now
    /// For Screen History: show what is recorded, not the dashboard.
    static let explains = "explains"
    /// A row of the recorder's settings to scroll to.
    private(set) var target: String?
    /// The rows of Activity that are open.
    var openRows: Set<UUID> = []
    /// For the end of a visit to Activity.
    @ObservationIgnored var leftActivity: () -> Void = {}

    func go(_ page: WindowPage, target: String? = nil) {
        if self.page == .activity, page != .activity {
            openRows = []
            leftActivity()
        }
        (self.page, self.target) = (page, target)
    }
}

/// skymac's one window. It has content only while it can be seen, so that no timer or query runs behind it.
@MainActor
final class MainWindow: NSObject, NSWindowDelegate {
    let model = WindowModel()
    private var services: WindowServices
    private var window: NSWindow?
    private var isFilled = false
    private var observers: [any NSObjectProtocol] = []

    /// Makes no window yet. From now on the recorder's ways of opening one lead here.
    init(_ services: WindowServices) {
        self.services = services
        super.init()
        self.services.keepOut = { [weak self] isOut in
            if let window = self?.window { DetailLock.keepOutOfHistory(window, isOut) }
        }
        let journal = services.journal
        model.leftActivity = { journal.details.lock() }
        RecorderHost.shared.host(window: { [weak self] in self?.window }, show: { [weak self] in self?.present() })
        observers = RecorderRoute.observe { [weak self] in self?.follow($0, shows: $1) }
        for (name, isShowing) in [(NSApplication.didHideNotification, false), (NSApplication.didUnhideNotification, true)] {
            observers.append(
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        if !isShowing { self?.empty() } else if self?.window?.isVisible == true { self?.fill() }
                    }
                })
        }
    }

    /// Brings the window forward on a page.
    func open(_ page: WindowPage, target: String? = nil) {
        model.go(page, target: target)
        RecorderHost.shared.showWindow()
    }

    private func follow(_ route: RecorderRoute, shows: Bool) {
        switch route {
        case .dashboard: model.go(.now)
        case .firstSettings: if !model.page.isSettings { model.go(.voice) }
        case .toggleSettings: model.go(model.page.isSettings ? .now : .voice)
        case .settings(let tab, let target):
            // A tab chosen inside the settings only counts while they are the page.
            if shows || model.page.isSettings { model.go(WindowPage(tab), target: target) }
        case .monitor: model.go(.health)
        case .toggleMonitor:
            if model.page == .health, let window, window.isKeyWindow, NSApp.isActive { return window.performClose(nil) }
            return open(.health)
        case .hidden: empty()
        }
        if shows { RecorderHost.shared.showWindow() }
    }

    private func present() {
        let window = self.window ?? make()
        self.window = window
        // The app has no Dock icon, so nothing else would bring it forward.
        NSApp.unhide(nil)
        NSApp.activate()
        fill()
        window.makeKeyAndOrderFront(nil)
    }

    private func make() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1040, height: 720), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: true)
        window.title = "skymac"
        window.contentMinSize = NSSize(width: 760, height: 560)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("skymac")
        return window
    }

    private func fill() {
        guard let window, !isFilled else { return }
        isFilled = true
        let host = NSHostingView(rootView: MainView(model: model, services: services))
        // The window has its own size, whatever the page would like.
        host.sizingOptions = []
        host.sceneBridgingOptions = [.toolbars]
        window.contentView = host
    }

    /// The views go, and with them their tasks. The details are locked. An open sheet keeps the views: it may be
    /// halfway through setting up the master key.
    private func empty() {
        services.journal.details.lock()
        guard let window, isFilled, window.attachedSheet == nil else { return }
        isFilled = false
        let frame = window.frame
        window.contentView = NSView()
        window.setFrame(frame, display: false)
        DetailLock.keepOutOfHistory(window, false)
    }

    func windowWillClose(_ notification: Notification) {
        empty()
        RecorderHost.shared.windowWillClose(notification)
    }

    func windowDidBecomeKey(_: Notification) { fill() }
    func windowDidMiniaturize(_: Notification) { empty() }
    func windowDidDeminiaturize(_: Notification) { fill() }
}
