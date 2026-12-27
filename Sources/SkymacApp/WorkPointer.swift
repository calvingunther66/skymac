import AppKit
import RecorderShared
import SkymacLook
import SwiftUI

/// skymac's own pointer. It glides to what is about to be pressed and says its name. Clicks go
/// straight through it, and the person's pointer stays theirs.
@MainActor
final class WorkPointer {
    private static let cell: CGFloat = 2
    private static let size = NSSize(width: 300, height: 62)
    private var panel: NSPanel?
    private var hiding: Task<Void, Never>?

    /// `frame`: global, from the top left of the main display. Returns when the pointer is there.
    func aim(at frame: CGRect, _ name: String, of pid: pid_t) async {
        let point = CGPoint(x: frame.midX, y: frame.midY)
        // Behind another window there is nothing to point at.
        // Nor is it drawn where the person does not look.
        guard Self.owner(at: point) == pid, let top = NSScreen.seen.first?.frame.maxY,
            NSScreen.seen.contains(where: { $0.frame.contains(CGPoint(x: point.x, y: top - point.y)) })
        else { return hide() }
        hiding?.cancel()
        // The tip is one cell in.
        let place = NSPoint(x: point.x - Self.cell, y: top - point.y + Self.cell - Self.size.height)
        let isNew = panel == nil
        let panel = panel ?? make()
        self.panel = panel
        panel.contentView = NSHostingView(rootView: PointerView(name: name, cell: Self.cell))
        let distance = hypot(panel.frame.minX - place.x, panel.frame.minY - place.y)
        if isNew || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.setFrameOrigin(place)
            panel.orderFrontRegardless()
            try? await Task.sleep(for: .milliseconds(180))
        } else {
            let seconds = min(0.2 + distance * 0.0005, 0.55)
            glide(panel, to: place, seconds)
            try? await Task.sleep(for: .seconds(seconds))
        }
        hiding = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { self?.hide() }
        }
    }

    private func glide(_ panel: NSPanel, to place: NSPoint, _ seconds: Double) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = seconds
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(NSRect(origin: place, size: Self.size), display: true)
        }
    }

    func hide() {
        hiding?.cancel()
        panel?.orderOut(nil)
        panel = nil
    }

    func make() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.isReleasedWhenClosed = false
        panel.sharingType = .none
        return panel
    }

    /// The app whose ordinary window is on top there.
    private static func owner(at point: CGPoint) -> pid_t? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.first { window in
            guard window[kCGWindowLayer as String] as? Int == 0, let bounds = window[kCGWindowBounds as String] as? NSDictionary else { return false }
            return CGRect(dictionaryRepresentation: bounds)?.contains(point) == true
        }?[kCGWindowOwnerPID as String] as? pid_t
    }
}

private struct PointerView: View {
    let name: String
    let cell: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SkyCursor(state: .acting, cell: cell)
            Text(name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                .foregroundStyle(.white).padding(.horizontal, 7).padding(.vertical, 4)
                .background(SkyColor.actFill).padding(.leading, 15 * cell)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
