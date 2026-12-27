import AppKit
import RecorderShared
import SkymacCore
import SkymacLook
import SwiftUI

/// Outlines the control of a planned click for a few seconds. Clicks and keys go
/// straight through it.
@MainActor
final class PlannedClickMarker {
    private var panel: NSPanel?
    private var hiding: Task<Void, Never>?

    func show(_ click: PlannedClick) {
        hide()
        let point = Self.toAppKit(click.point)
        guard let screen = NSScreen.seen.first(where: { $0.frame.contains(point) }) else { return }
        let panel = NSPanel(
            contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        // Global points with a top-left origin, moved to this screen's corner.
        let corner = Self.toAppKit(CGPoint(x: screen.frame.minX, y: screen.frame.maxY))
        panel.contentView = NSHostingView(
            rootView: MarkerView(click: click, origin: corner, size: screen.frame.size))
        panel.orderFrontRegardless()
        self.panel = panel
        hiding = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { self?.hide() }
        }
    }

    func hide() {
        hiding?.cancel()
        panel?.orderOut(nil)
        panel = nil
    }

    /// Between AppKit's bottom-left origin and the top-left one. Works both ways.
    static func toAppKit(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: (NSScreen.seen.first?.frame.height ?? 0) - point.y)
    }
}

private struct MarkerView: View {
    let click: PlannedClick
    let origin: CGPoint
    let size: CGSize

    var body: some View {
        let frame = click.element.frame.offsetBy(dx: -origin.x, dy: -origin.y).insetBy(dx: -4, dy: -4)
        let point = CGPoint(x: click.point.x - origin.x, y: click.point.y - origin.y)
        let isLow = frame.maxY + 40 > size.height
        ZStack(alignment: .topLeading) {
            Color.clear
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.agent, lineWidth: 3)
                .frame(width: frame.width, height: frame.height)
                .position(x: frame.midX, y: frame.midY)
            Circle()
                .fill(Color.agent)
                .stroke(.white, lineWidth: 2)
                .frame(width: 12, height: 12)
                .position(point)
            Text("Would click “\(click.element.name)” in \(click.app). Nothing was pressed.")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.agentFill, in: .capsule)
                .fixedSize()
                .position(
                    x: min(max(frame.midX, 200), size.width - 200),
                    y: isLow ? frame.minY - 22 : frame.maxY + 22)
        }
        .frame(width: size.width, height: size.height)
    }
}
