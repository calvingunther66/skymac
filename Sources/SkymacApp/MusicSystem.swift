import AppKit

/// The real notifications of Music and Spotify, and the notice that an app quit. No permission, and nothing is polled.
@MainActor
final class SystemPlayerFeed: NSObject, PlayerFeed {
    private var heard: @MainActor (MusicApp, HeardTrack) -> Void = { _, _ in }
    private var quit: @MainActor (String) -> Void = { _ in }
    private var observer: (any NSObjectProtocol)?

    func start(heard: @escaping @MainActor (MusicApp, HeardTrack) -> Void, quit: @escaping @MainActor (String) -> Void) {
        (self.heard, self.quit) = (heard, quit)
        // At once: macOS holds these back from an app that is not in front, which skymac seldom is.
        for app in MusicApp.allCases {
            DistributedNotificationCenter.default().addObserver(self, selector: #selector(changed(_:)), name: Notification.Name(app.notification), object: nil, suspensionBehavior: .deliverImmediately)
        }
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let id = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier else { return }
            MainActor.assumeIsolated { self?.quit(id) }
        }
    }

    func stop() {
        DistributedNotificationCenter.default().removeObserver(self)
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
    }

    @objc private nonisolated func changed(_ note: Notification) {
        guard let app = MusicApp.allCases.first(where: { $0.notification == note.name.rawValue }) else { return }
        let info = note.userInfo
        let track = HeardTrack(title: info?["Name"] as? String, artist: info?["Artist"] as? String, state: info?["Player State"] as? String)
        DispatchQueue.main.async { MainActor.assumeIsolated { self.heard(app, track) } }
    }

    static func process(_ bundleID: String) -> pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first { !$0.isTerminated }?.processIdentifier
    }
}

/// One Apple event for one button, by its codes: no script, and no text of a notification is in it. macOS asks once for
/// each app. Addressed to a process, so it cannot launch anything.
enum MusicEvent {
    /// The time the app has to answer, in seconds.
    static let limit: TimeInterval = 30

    static func code(_ text: String) -> FourCharCode { text.utf8.reduce(0) { $0 << 8 | FourCharCode($1) } }

    /// The class and id from the two apps' own scripting dictionaries.
    static func codes(_ command: MusicCommand, _ app: MusicApp) -> (suite: String, id: String) {
        let id =
            switch command {
            case .previous: "Prev"
            case .playPause: "PlPs"
            case .next: "Next"
            }
        return (app == .music ? "hook" : "spfy", id)
    }

    static func descriptor(_ command: MusicCommand, _ app: MusicApp, to pid: pid_t) -> NSAppleEventDescriptor {
        let (suite, id) = codes(command, app)
        return NSAppleEventDescriptor(
            eventClass: code(suite), eventID: code(id), targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid),
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
    }

    /// Blocks while the app answers, or macOS asks. Never on the main thread.
    static func send(_ pid: pid_t, _ command: MusicCommand, _ app: MusicApp) -> OSStatus {
        do {
            let reply = try descriptor(command, app, to: pid).sendEvent(options: .waitForReply, timeout: limit)
            return OSStatus(reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber))?.int32Value ?? 0)
        } catch {
            return OSStatus((error as NSError).code)
        }
    }
}
