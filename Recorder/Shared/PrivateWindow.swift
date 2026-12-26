import os

/// Set by skymac while a window of its own shows what must not reach the history.
public enum PrivateWindow {
    private static let flag = OSAllocatedUnfairLock(initialState: false)

    public static var isShowing: Bool {
        get { flag.withLock { $0 } }
        set { flag.withLock { $0 = newValue } }
    }
}
