import AppKit
import RecorderCore
import SwiftUI
import RecorderShared

/// Shows, hides and toggles skymac's window, which the app hosts in place of the recorder's old one.
@MainActor
public class DashboardWindowController: NSObject {

    // MARK: - Singleton

    public static let shared = DashboardWindowController()

    // MARK: - Properties

    private(set) var window: NSWindow?
    /// skymac's own window. See `RecorderHost.host`.
    var elsewhere: (window: () -> NSWindow?, show: () -> Void)?

    /// Whether the dashboard window is currently visible
    public private(set) var isVisible = false

    // MARK: - Initialization

    private override init() {
        super.init()
        setupNotifications()
    }

    private func setupNotifications() {
        NotificationCenter.default.addObserver(
            forName: .toggleDashboard,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.toggle()
            }
        }
    }

    /// Nothing is built here any more; the recorder still calls it.
    public func configure(coordinator _: AppCoordinator) {}

    // MARK: - Closing

    nonisolated static func shouldPerformCloseSideEffects(isApplicationTerminating: Bool) -> Bool {
        !isApplicationTerminating
    }

    // MARK: - Show/Hide

    /// Show the dashboard window
    public func show() {
        Log.info("[DashboardWindowController] show requested state=\(windowStateSnapshot())", category: .ui)

        guard let elsewhere else {
            Log.error("[DashboardWindowController] Cannot show - no window is hosted", category: .ui)
            return
        }
        let wasVisible = isVisible && window?.isVisible == true
        elsewhere.show()
        window = elsewhere.window()
        isVisible = true
        if !wasVisible { NotificationCenter.default.post(name: .dashboardDidOpen, object: nil) }
    }

    /// Hide the dashboard window
    public func hide() {
        Log.info("[DashboardWindowController] hide requested state=\(windowStateSnapshot())", category: .ui)
        guard let window = window, isVisible else {
            Log.info("[DashboardWindowController] hide skipped (no visible dashboard)", category: .ui)
            return
        }

        window.orderOut(nil)
        isVisible = false
        Log.info("[DashboardWindowController] hide completed state=\(windowStateSnapshot())", category: .ui)
        hideAppIfNoForegroundWindows(ignoring: window)

        // Post notification
        NotificationCenter.default.post(name: .dashboardDidClose, object: nil)
    }

    /// Toggle dashboard visibility
    /// - If hidden: show and bring to front
    /// - If visible but behind other windows: bring to front
    /// - If visible and frontmost: hide
    public func toggle() {
        if isVisible {
            // Check if window is frontmost (key window and app is active)
            // OR if a modal sheet is attached (sheet becomes key window, not parent window)
            if let window = window, (window.isKeyWindow || window.attachedSheet != nil) && NSApp.isActive {
                hide()
            } else {
                bringToFront()
            }
        } else {
            show()
        }
    }

    /// Bring dashboard window to front if visible
    public func bringToFront() {
        Log.info("[DashboardWindowController] bringToFront requested state=\(windowStateSnapshot())", category: .ui)
        guard let window = window else { return }

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        Log.info("[DashboardWindowController] bringToFront completed state=\(windowStateSnapshot())", category: .ui)
    }

    /// Show the dashboard window and route to the main dashboard view.
    public func showDashboard() {
        show()
        NotificationCenter.default.post(name: .openDashboard, object: nil)
    }

    // MARK: - Navigate to View

    /// Navigate to settings view within the dashboard
    public func showSettings() {
        show()
        NotificationCenter.default.post(name: .dashboardShowSettings, object: nil)
    }

    /// Toggle between settings and dashboard views
    /// If on dashboard or window not visible: show settings
    /// If on settings: go back to dashboard
    public func toggleSettings() {
        show()
        NotificationCenter.default.post(name: .toggleSettings, object: nil)
    }

}

// MARK: - NSWindowDelegate

extension DashboardWindowController: NSWindowDelegate {
    public func windowWillClose(_ notification: Notification) {
        Log.info("[DashboardWindowController] windowWillClose state(before)=\(windowStateSnapshot())", category: .ui)
        isVisible = false
        Log.info("[DashboardWindowController] windowWillClose state(after)=\(windowStateSnapshot())", category: .ui)

        if !Self.shouldPerformCloseSideEffects(isApplicationTerminating: RecorderHost.isTerminating) {
            Log.info("[DashboardWindowController] windowWillClose skipping app-hide/close-notification during termination", category: .ui)
            return
        }

        hideAppIfNoForegroundWindows(ignoring: window)
        NotificationCenter.default.post(name: .dashboardDidClose, object: nil)
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        // Post notification so dashboard can refresh its stats
        NotificationCenter.default.post(name: .dashboardDidBecomeKey, object: nil)
    }
}

private extension DashboardWindowController {
    func hideAppIfNoForegroundWindows(ignoring dashboardWindow: NSWindow?) {
        guard Self.shouldPerformCloseSideEffects(isApplicationTerminating: RecorderHost.isTerminating) else {
            Log.info("[DashboardWindowController] skipping app hide while application is terminating", category: .ui)
            return
        }

        let hasOtherForegroundWindows = NSApp.windows.contains { candidate in
            isForegroundAppWindow(candidate, ignoring: dashboardWindow)
        }

        guard !hasOtherForegroundWindows else {
            Log.info("[DashboardWindowController] keeping app active after dashboard hide (other foreground windows visible)", category: .ui)
            return
        }

        Log.info("[DashboardWindowController] hiding app after dashboard hide (no foreground windows visible)", category: .ui)
        NSApp.hide(nil)
    }

    func isForegroundAppWindow(_ candidate: NSWindow, ignoring ignoredWindow: NSWindow?) -> Bool {
        guard candidate !== ignoredWindow else { return false }
        guard candidate.isVisible, !candidate.isMiniaturized else { return false }
        guard candidate.alphaValue > 0.01 else { return false }

        return candidate.canBecomeKey
            || candidate.canBecomeMain
            || candidate.isKeyWindow
            || candidate.isMainWindow
    }

    func windowStateSnapshot() -> String {
        let windowExists = window != nil
        let windowVisible = window?.isVisible ?? false
        let windowKey = window?.isKeyWindow ?? false
        let windowMain = window?.isMainWindow ?? false
        let windowMini = window?.isMiniaturized ?? false

        return "controllerVisible=\(isVisible) windowExists=\(windowExists) windowVisible=\(windowVisible) windowKey=\(windowKey) windowMain=\(windowMain) windowMini=\(windowMini) appHidden=\(NSApp.isHidden) appActive=\(NSApp.isActive)"
    }
}

// MARK: - Notifications

extension Notification.Name {
    static let dashboardDidOpen = Notification.Name("dashboardDidOpen")
    static let dashboardDidClose = Notification.Name("dashboardDidClose")
    static let dashboardShowSettings = Notification.Name("dashboardShowSettings")
    static let dashboardDidBecomeKey = Notification.Name("dashboardDidBecomeKey")
    static let toggleSettings = Notification.Name("toggleSettings")
    static let settingsSelectedTabDidChange = Notification.Name("settingsSelectedTabDidChange")
}
