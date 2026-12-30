import AppKit
import SkymacLook
import SwiftUI
import Testing

@testable import SkymacApp

/// No window is shown: it is only given its size.
@MainActor
@Suite struct NotchStageTests {
    private let small = CGRect(x: 722, y: 994, width: 192, height: 30), large = CGRect(x: 638, y: 724, width: 360, height: 300)

    private func stage(at frame: CGRect) -> (IslandWindow, NotchStage) {
        let window = IslandWindow(), stage = NotchStage(NSView())
        window.contentView = stage
        stage.place(frame, moves: false)
        return (window, stage)
    }

    private func points(_ path: CGPath) -> Int {
        var count = 0
        path.applyWithBlock { _ in count += 1 }
        return count
    }

    private func wait(_ done: () -> Bool) async throws {
        let end = Date.now + 20
        while !done(), .now < end { try await Task.sleep(for: .milliseconds(20)) }
    }

    @Test func itOpensAtOnceForTheViewAndOnlyTheShapeMoves() async throws {
        let (window, stage) = stage(at: small)
        #expect(window.frame == small && !stage.isMoving && stage.layer?.mask == nil && stage.host.frame.size == small.size)
        var ends = 0
        stage.onEnd = { ends += 1 }
        stage.place(large, moves: true, edge: (false, true))
        #expect(stage.isMoving && stage.target == large && window.frame == large)
        // Laid out once, at the size it will have.
        #expect(stage.host.frame == CGRect(origin: .zero, size: large.size))
        #expect(stage.layer?.mask === stage.shape && stage.shape.animation(forKey: "path") != nil)
        try await wait { !stage.isMoving }
        #expect(ends == 1 && window.frame == large && stage.layer?.mask == nil)
        try await wait { stage.layer?.sublayers?.count == 1 }
        #expect(stage.layer?.sublayers?.count == 1, "Only the view is left.")
    }

    @Test func itShutsWithTheSmallViewAlreadyInPlace() async throws {
        let (window, stage) = stage(at: large)
        stage.place(small, moves: true, edge: (true, false))
        #expect(stage.isMoving && stage.target == small && window.frame == large)
        // In the middle of the top edge, where it stays.
        #expect(stage.host.frame == CGRect(x: 84, y: 270, width: 192, height: 30))
        try await wait { !stage.isMoving }
        #expect(window.frame == small && stage.host.frame == CGRect(origin: .zero, size: small.size))
    }

    @Test func theSamePlaceAgainStartsNothingAnew() {
        let (_, stage) = stage(at: small)
        stage.place(large, moves: true)
        let first = stage.shape.animation(forKey: "path")
        stage.place(large, moves: true)
        #expect(stage.shape.animation(forKey: "path") === first)
        stage.place(small, moves: true)
        #expect(stage.isMoving && stage.target == small)
        // Less motion, or a card's place below the menus: there at once.
        stage.place(large, moves: false)
        #expect(!stage.isMoving && stage.window?.frame == large && stage.layer?.mask == nil)
        let below = CGRect(x: 638, y: 900, width: 360, height: 40)
        stage.place(below, moves: true)
        #expect(!stage.isMoving && stage.window?.frame == below)
    }

    @Test func oneOutlineTurnsIntoTheOther() {
        let window = small.union(large)
        for isEdge in [false, true] {
            let counts = [small, large, CGRect(x: 786, y: 1018, width: 64, height: 6)].map { points(NotchStage.path($0, in: window, isEdge: isEdge)) }
            #expect(Set(counts).count == 1)
        }
        // At the top, as the window has it: its layers count from below.
        #expect(NotchStage.path(small, in: window).boundingBoxOfPath == CGRect(x: 84, y: 270, width: 192, height: 30))
    }

    /// The history's cover stays on longer than anything shrinks, and no button takes a click before it stands still.
    @Test func itIsOverBeforeTheCoverGoesAndBeforeAButtonIsTaken() {
        #expect(NotchStage.shrinks + 0.1 < HistoryMask.keeps && NotchStage.grows + 0.1 < 0.6)
    }

    /// `SKYMAC_WINDOW_PICTURES=<folder>`: the outline at some moments between shut and open.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SKYMAC_WINDOW_PICTURES"] != nil)) func pictures() async throws {
        let folder = URL(filePath: try #require(ProcessInfo.processInfo.environment["SKYMAC_WINDOW_PICTURES"]))
        for (name, from, to) in [("open", small, large), ("shut", large, small)] {
            let window = IslandWindow(), stage = NotchStage(NSView())
            window.contentView = stage
            stage.place(from, moves: false)
            stage.place(to, moves: true)
            for step in [0.0, 0.3, 0.7, 1] {
                func mid(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * step }
                let rect = CGRect(x: mid(from.minX, to.minX), y: mid(from.minY, to.minY), width: mid(from.width, to.width), height: mid(from.height, to.height))
                stage.shape.path = NotchStage.path(rect, in: window.frame)
                stage.edge.path = NotchStage.path(rect, in: window.frame, isEdge: true)
                let size = window.frame.size
                let context = try #require(CGContext(data: nil, width: Int(size.width) * 2, height: Int(size.height) * 2, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.setFillColor(CGColor(red: 0.6, green: 0.8, blue: 0.6, alpha: 1))
                context.fill([CGRect(x: 0, y: 0, width: 2000, height: 2000)])
                context.scaleBy(x: 2, y: 2)
                stage.layer?.render(in: context)
                let png = NSBitmapImageRep(cgImage: try #require(context.makeImage())).representation(using: .png, properties: [:])
                try png?.write(to: folder.appending(path: "motion-\(name)-\(Int(step * 10)).png"))
            }
        }
    }
}
