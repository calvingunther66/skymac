import AppKit
import EventKit

/// The real calendar, read only. `EKEventStore` is not made before it may be read, or their click asks to.
@MainActor
final class EventKitSource: EventSource {
    var onChange: () -> Void = {}
    private var observer: (any NSObjectProtocol)?
    /// The store was asked with a no, and a yes may come later in System Settings.
    private var wasRefused = false
    private lazy var store: EKEventStore = {
        let store = EKEventStore()
        observer = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.onChange() }
        }
        return store
    }()

    var access: CalendarAccess {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: .granted
        case .notDetermined: .unasked
        default: .denied
        }
    }

    func ask(_ done: @escaping @MainActor @Sendable () -> Void) {
        store.requestFullAccessToEvents { @Sendable [weak self] _, _ in
            Task { @MainActor in
                // It was made before the answer.
                self?.store.reset()
                self?.wasRefused = self?.access != .granted
                done()
            }
        }
    }

    private var isReadable: Bool {
        guard access == .granted else { return false }
        if wasRefused {
            wasRefused = false
            store.reset()
        }
        return true
    }

    func calendars() -> [DayCalendar] {
        guard isReadable else { return [] }
        return store.calendars(for: .event).map { DayCalendar(id: $0.calendarIdentifier, title: $0.title) }.sorted { $0.title < $1.title }
    }

    func events(from start: Date, to end: Date) -> [DayEvent] {
        guard isReadable else { return [] }
        return store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil)).map { event in
            DayEvent(
                // Each time of one that repeats has an id of its own.
                id: "\(event.eventIdentifier ?? "")|\(event.startDate.timeIntervalSinceReferenceDate)", calendar: event.calendar?.calendarIdentifier ?? "",
                title: event.title ?? "", start: event.startDate, end: event.endDate, isAllDay: event.isAllDay,
                isDeclined: event.attendees?.contains { $0.isCurrentUser && $0.participantStatus == .declined } == true,
                isCancelled: event.status == .canceled, texts: [event.url?.absoluteString, event.location, event.notes].compactMap(\.self))
        }
    }
}

/// One soft sound of macOS. Like the chime of a request, never through Bluetooth headphones.
@MainActor
final class SystemChime: Chime {
    private var sound: NSSound?

    func play() {
        sound = NSSound(named: "Glass")
        sound?.playbackDeviceIdentifier = OutputDevice.best()
        sound?.volume = 0.6
        sound?.play()
    }
}
