import AppKit
import SwiftUI

/// What a drag onto the notch carries.
@MainActor
enum ShelfDrop {
    static let types: [NSPasteboard.PasteboardType] = [.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { .init($0) }

    /// One per item: where the file is, or else the promise of it.
    static func read(_ board: NSPasteboard) -> (files: [URL], promises: [any ShelfPromise]) {
        let found = board.readObjects(forClasses: [NSURL.self, NSFilePromiseReceiver.self], options: [.urlReadingFileURLsOnly: true]) ?? []
        return (found.compactMap { $0 as? URL }, found.compactMap { $0 as? NSFilePromiseReceiver })
    }

    /// What skymac answers. It never moves anything, so what only allows a move is refused.
    static func operation(_ offered: NSDragOperation) -> NSDragOperation { offered.contains(.copy) ? .copy : offered.contains(.link) ? .link : [] }
}

extension NSFilePromiseReceiver: ShelfPromise {
    private static let queue = OperationQueue()

    func receive(into folder: URL, done: @escaping @Sendable (URL, (any Error)?) -> Void) {
        receivePromisedFiles(atDestination: folder, options: [:], operationQueue: Self.queue) { done($0, $1) }
    }
}

/// Over a row or "Drag all": takes the files along, and a click without a drag is a click.
struct ShelfDragArea: NSViewRepresentable {
    /// Asked when the drag starts.
    var files: () -> [URL]
    var dragging: (Bool) -> Void = { _ in }
    var click: () -> Void = {}

    func makeNSView(context _: Context) -> ShelfDragView { ShelfDragView() }

    func updateNSView(_ view: ShelfDragView, context _: Context) { (view.files, view.dragging, view.click) = (files, dragging, click) }
}

final class ShelfDragView: NSView, NSDraggingSource {
    var files: () -> [URL] = { [] }
    var dragging: (Bool) -> Void = { _ in }
    var click: () -> Void = {}
    private var down: NSPoint?

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { down = event.locationInWindow }

    override func mouseUp(with event: NSEvent) {
        if down != nil, bounds.contains(convert(event.locationInWindow, from: nil)) { click() }
        down = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let down, hypot(event.locationInWindow.x - down.x, event.locationInWindow.y - down.y) > 3 else { return }
        self.down = nil
        let start = convert(event.locationInWindow, from: nil)
        let items = files().enumerated().map { index, url in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            // Only an icon: a name in the drag picture would be outside what the history paints over.
            let icon = NSWorkspace.shared.icon(for: ShelfRow(id: 0, name: url.lastPathComponent).type)
            item.setDraggingFrame(NSRect(x: start.x - 16 + CGFloat(min(index, 4) * 4), y: start.y - 16, width: 32, height: 32), contents: icon)
            return item
        }
        guard !items.isEmpty else { return }
        dragging(true)
        beginDraggingSession(with: items, event: event, source: self)
    }

    /// Copy and never move, so that no app and not the Finder takes the original away.
    nonisolated static func offered(_ context: NSDraggingContext) -> NSDragOperation { context == .outsideApplication ? .copy : [] }

    func draggingSession(_: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { Self.offered(context) }
    /// ⌘ must not turn it into a move.
    func ignoreModifierKeys(for _: NSDraggingSession) -> Bool { true }
    func draggingSession(_: NSDraggingSession, endedAt _: NSPoint, operation _: NSDragOperation) { dragging(false) }
}
