import ApplicationServices
import Foundation

/// The window that a title belongs to.
struct TitledWindow: Equatable, @unchecked Sendable {
    let element: AXUIElement
}

/// Some windows change their title all the time: a spinner in a terminal, a clock, a counter. Each change used to take a picture of its own, so
/// a 5 s interval became 1 s. Now the changes of one window share one picture for each interval that was set. The first change is captured at
/// once. A later one waits until its title has stood still for 2 s, as that of a page does and that of a spinner does not, or until the interval
/// ends, unless another picture has shown it by then. A page that was left again within those 2 s can be missed.
///
/// Titles are not looked at: "Chapter 1" and "Chapter 2" can be two pages.
struct TitleChangeLimit {
    struct Waiting {
        let event: WindowChangeEvent
        let changedAt: Date
        /// When it is captured, if no other change comes before.
        let due: Date
    }

    static let standsStill: TimeInterval = 2

    private(set) var waiting: Waiting?
    private var last: (window: TitledWindow, at: Date)?
    private var inFront: (signature: WindowChangeSignature, since: Date)?

    /// Every change is told here, also one that needs no picture.
    mutating func saw(_ signature: WindowChangeSignature, at date: Date) {
        if inFront?.signature != signature { inFront = (signature, date) }
    }

    /// Keeps the change for later if this window had its picture, and says when it is due. Nil means: capture it now.
    mutating func hold(_ event: WindowChangeEvent, now: Date, interval: TimeInterval) -> Date? {
        guard interval > 0, let window = event.titleWindow, let last, last.window == window else { return nil }
        let end = last.at.addingTimeInterval(interval)
        guard now < end, now >= last.at else { return nil }
        let due = min(end, now.addingTimeInterval(Self.standsStill))
        waiting = Waiting(event: event, changedAt: now, due: due)
        return due
    }

    /// A picture for this window's title was asked for.
    mutating func asked(for window: TitledWindow, at date: Date) { last = (window, date) }

    /// That picture failed, so the next change does not have to wait.
    mutating func failed() { last = nil }

    /// A picture was begun at `start`, for `event` if it was a change. Nothing waits any more if the window had time to draw the change, or if the
    /// picture is of a later one. Returns what the picture shows, if that is certain. It is not always what waited: the window may have gone back.
    mutating func captured(from start: Date, settle: TimeInterval, for event: WindowChangeEvent? = nil) -> WindowChangeSignature? {
        guard let waiting else { return nil }
        guard start >= waiting.changedAt.addingTimeInterval(settle) || (event.map { $0.id > waiting.event.id } ?? false) else { return nil }
        self.waiting = nil
        return inFront.flatMap { start >= $0.since.addingTimeInterval(settle) ? $0.signature : nil }
    }
}
