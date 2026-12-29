import CoreGraphics
import os

/// Set by skymac while a window of its own shows what must not reach the history.
public enum PrivateWindow {
    private static let flag = OSAllocatedUnfairLock(initialState: false)
    private static let covered = OSAllocatedUnfairLock(initialState: [CGWindowID: CGRect]())

    public static var isShowing: Bool {
        get { flag.withLock { $0 } }
        set { flag.withLock { $0 = newValue } }
    }

    /// Windows of skymac's that show words, at any level: the pill, the open notch, the voice panel. Each with the largest
    /// frame that held them of late, in global points from the top left. They are painted over in the history's pictures.
    public static var overlays: [CGWindowID: CGRect] { covered.withLock { $0 } }

    /// Nil takes it off the list.
    public static func setOverlay(_ id: CGWindowID, _ rect: CGRect?) { covered.withLock { $0[id] = rect } }
}
