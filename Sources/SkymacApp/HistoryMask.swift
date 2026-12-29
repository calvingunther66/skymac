import AppKit
import Recorder
import RecorderShared

/// Tells the screen history what to paint over: one window of skymac's while it shows words. See `CGWindowListCapture`.
/// The history also reads where the window is. This covers a window that shrank or went while its picture was taken.
@MainActor
final class HistoryMask {
    /// How long a larger or gone window stays covered.
    static let keeps = 0.5

    private let tell: @MainActor (CGWindowID, CGRect?) -> Void
    private var held: CGRect?
    private var wanted: CGRect?
    private var release: Task<Void, Never>?

    init(tell: @escaping @MainActor (CGWindowID, CGRect?) -> Void = { RecorderHost.masksWindow($0, over: $1) }) { self.tell = tell }

    /// `frame` as AppKit counts it, or nil once it shows no words. Call it before the window shows them or grows.
    func words(in frame: CGRect?, window number: Int) {
        guard number > 0, let id = CGWindowID(exactly: number) else { return }
        let frame = frame.map { Self.global($0, top: NSScreen.seen.first?.frame.maxY ?? 0) }
        if let frame, held.map(frame.contains) ?? true {
            release?.cancel()
            release = nil
            (held, wanted) = (frame, frame)
            return tell(id, frame)
        }
        guard let held, frame != wanted || release == nil else { return }
        let union = frame.map(held.union) ?? held
        (self.held, wanted) = (union, frame)
        tell(id, union)
        release?.cancel()
        // It holds itself, so that the cover also goes once the window and its owner are gone.
        release = Task {
            try? await Task.sleep(for: .seconds(Self.keeps))
            guard !Task.isCancelled else { return }
            self.release = nil
            self.held = frame
            self.tell(id, frame)
        }
    }

    /// The same place counted from the top left of the first screen, as the window server does.
    static func global(_ frame: CGRect, top: CGFloat) -> CGRect { CGRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height) }
}
