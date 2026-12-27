import AppKit

/// What `Hands` keeps for one task, from the start of its request to its end: the one in the foreground, and those beside
/// it, out of sight. Every step brings its id and gets only what is here for that id. See `Tasks.swift`.
@MainActor
final class Work {
    /// Every step has to bring it.
    let id: String
    /// It came from outside skymac.
    let isOutside: Bool
    /// Where it belongs: skymac's conversation, or the connection from outside. Nil for what a rule does, and for a task
    /// beside the others, so that nothing that was allowed beyond the gate counts for it. See `Consent`.
    var session: String?
    /// Its brain has read the screen history. See `Gate.judge`.
    var knowsHistory: Bool
    /// What the person is told: "Task 2". The foreground one is 1.
    var number = 1
    /// The app it works in out of sight, by bundle id and process. No other task gets it.
    var bundleID: String?
    var appName: String?
    var pid: pid_t?
    /// The hidden display of a task beside the others. The foreground one has `Hands.hidden`.
    var display: HiddenDisplay?
    /// The ids of its looks. Nil for the foreground one, which has `Hands.reader`.
    var reader: ScreenReader?
    /// The apps that were asked for their web page. Once is enough.
    var asked: Set<pid_t> = []
    /// Those of them where skymac turned the setting on, and no one else can count on it. The recorder also needs it, in an
    /// app that the person uses, and asks each app only once. So an app that comes to the front is taken out and keeps it.
    var woken: [NSRunningApplication] = []
    /// Apps where a look could not read a picture in time, or none was allowed. The next one would only wait again, so no more is tried.
    var unread: Set<pid_t> = []

    init(id: String, isOutside: Bool, session: String? = nil, knowsHistory: Bool = false) {
        (self.id, self.isOutside, self.session, self.knowsHistory) = (id, isOutside, session, knowsHistory)
    }
}
