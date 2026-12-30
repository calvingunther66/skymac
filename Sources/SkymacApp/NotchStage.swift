import AppKit
import SkymacLook
import SwiftUI

extension EnvironmentValues {
    /// The notch is on its way to another size: the stage draws the edge, along the moving outline.
    @Entry var notchIsMoving = false
}

/// Holds the notch's view in its window and takes both from one size to the next. The window is as large as the larger of the
/// two at once, and what moves is a shape that Core Animation cuts out of it: the text is laid out once and does not jump.
/// What is no longer there, text or button, is gone before anything shrinks.
@MainActor
final class NotchStage: NSView {
    /// Less than the history's cover stays on and than the buttons' guard lasts.
    static let grows = 0.36, shrinks = 0.26

    let host: NSView
    /// Where the notch is, or is going: on the screen, as AppKit counts it.
    private(set) var target: CGRect?
    /// Once it is there.
    var onEnd: () -> Void = {}
    private(set) var isMoving = false
    private var run = 0

    let shape = CAShapeLayer(), edge = CAShapeLayer()
    private let paper = CALayer(), veil = CALayer()

    init(_ host: NSView) {
        self.host = host
        super.init(frame: .zero)
        wantsLayer = true
        autoresizesSubviews = false
        addSubview(host)
        edge.fillRule = .evenOdd
        // Over and under the view, whose layer AppKit puts in between.
        (paper.zPosition, veil.zPosition, edge.zPosition) = (-1, 1, 2)
    }

    @available(*, unavailable) required init?(coder _: NSCoder) { fatalError() }

    /// `moves`: both the old and the new place hang from the top edge, and they have not asked for less motion.
    /// `edge`: whether there was one, and whether there will be.
    func place(_ frame: CGRect, moves: Bool, edge hasEdge: (from: Bool, to: Bool) = (true, true)) {
        guard let window, frame != target else { return }
        let start = isMoving ? now : target
        target = frame
        guard moves, let start, start.maxY == frame.maxY, abs(start.midX - frame.midX) <= 1 else { return arrive() }
        run += 1
        isMoving = true
        let duration = frame.height >= start.height ? Self.grows : Self.shrinks
        let all = start.union(frame)
        let edgeNow = edge.superlayer == nil ? (hasEdge.from ? 1 : 0) : edge.presentation()?.opacity ?? edge.opacity
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self, run] in
            MainActor.assumeIsolated { if let self, self.run == run, self.isMoving { self.arrive(edgeStays: hasEdge.to) } }
        }
        window.setFrame(all, display: false)
        host.frame = frame.offsetBy(dx: -all.minX, dy: -all.minY)
        dress(CGRect(origin: .zero, size: all.size), scale: window.backingScaleFactor)
        let timing = CAMediaTimingFunction(controlPoints: 0.25, 0.4, 0.2, 1)
        func animate(_ layer: CALayer, _ key: String, from: Any, to: Any, after: Double = 0) {
            let animation = CABasicAnimation(keyPath: key)
            (animation.fromValue, animation.toValue) = (from, to)
            (animation.duration, animation.timingFunction) = (duration - after, timing)
            if after > 0 { (animation.beginTime, animation.fillMode) = (layer.convertTime(CACurrentMediaTime(), from: nil) + after, .backwards) }
            layer.setValue(to, forKey: key)
            layer.add(animation, forKey: key)
        }
        animate(shape, "path", from: Self.path(start, in: all), to: Self.path(frame, in: all))
        animate(edge, "path", from: Self.path(start, in: all, isEdge: true), to: Self.path(frame, in: all, isEdge: true))
        animate(edge, "opacity", from: edgeNow, to: hasEdge.to ? 1 : 0)
        // Other contents fade in. A tab or a row more, at the same width, does not blink.
        veil.removeAllAnimations()
        veil.opacity = 0
        if start.width != frame.width { animate(veil, "opacity", from: 1, to: 0, after: 0.05) }
        CATransaction.commit()
    }

    /// The outline as it is on the screen in this moment.
    private var now: CGRect? {
        guard let window, let path = shape.presentation()?.path ?? shape.path else { return target }
        return path.boundingBoxOfPath.offsetBy(dx: window.frame.minX, dy: window.frame.minY)
    }

    /// At its place, with nothing left over. The edge stays a moment, until the view has drawn its own in the same place.
    private func arrive(edgeStays: Bool = false) {
        run += 1
        isMoving = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.mask = nil
        for layer in [shape, edge, paper, veil] {
            layer.removeAllAnimations()
            if layer !== edge || !edgeStays { layer.removeFromSuperlayer() }
        }
        if let window, let target {
            if window.frame != target { window.setFrame(target, display: true) }
            host.frame = CGRect(origin: .zero, size: target.size)
            if edgeStays { (edge.frame, edge.path) = (host.frame, Self.path(target, in: target, isEdge: true)) }
        }
        CATransaction.commit()
        onEnd()
        guard edgeStays else { return }
        Task { [weak self, run] in
            try? await Task.sleep(for: .seconds(0.1))
            if let self, self.run == run { edge.removeFromSuperlayer() }
        }
    }

    private func dress(_ bounds: CGRect, scale: CGFloat) {
        guard let layer else { return }
        for layer in [shape, edge, paper, veil] { (layer.frame, layer.contentsScale) = (bounds, scale) }
        // The notch is dark in both looks.
        NSAppearance(named: .darkAqua)?.performAsCurrentDrawingAppearance {
            (paper.backgroundColor, veil.backgroundColor) = (NSColor(SkyColor.night).cgColor, NSColor(SkyColor.night).cgColor)
            edge.fillColor = NSColor(NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? SkyColor.ink : SkyColor.line).cgColor
        }
        // Below the view in the order too, not only in depth.
        if paper.superlayer !== layer { layer.insertSublayer(paper, at: 0) }
        for part in [veil, edge] where part.superlayer !== layer { layer.addSublayer(part) }
        layer.mask = shape
    }

    /// The notch's outline or edge for a place on the screen, in a window at `window`. Every size has as many points, so one
    /// turns into the other and the steps of the corners keep their size.
    static func path(_ frame: CGRect, in window: CGRect, isEdge: Bool = false) -> CGPath {
        // The shapes count from the top.
        let rect = CGRect(x: frame.minX - window.minX, y: window.maxY - frame.maxY, width: frame.width, height: frame.height)
        let path = isEdge ? SkyNotchEdge().path(in: rect) : SkyNotchShape().path(in: rect)
        return path.applying(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: window.height)).cgPath
    }
}
