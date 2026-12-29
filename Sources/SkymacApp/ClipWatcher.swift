import AppKit
import Carbon.HIToolbox
import Security
import SkymacCore

/// The pasteboard as far as the history needs it, so that the tests have one of their own.
@MainActor
protocol ClipBoard: AnyObject {
    /// Not a read.
    var changeCount: Int { get }
    var access: NSPasteboard.AccessBehavior { get }
    /// The types of all items.
    func types() -> Set<String>
    func string(_ type: String) -> String?
    /// Returns the change count afterwards.
    func put(_ text: String) -> Int
}

final class SystemClipBoard: ClipBoard {
    private let board: NSPasteboard
    init(_ board: NSPasteboard = .general) { self.board = board }

    var changeCount: Int { board.changeCount }
    var access: NSPasteboard.AccessBehavior { board.accessBehavior }
    func types() -> Set<String> { Set((board.pasteboardItems ?? []).flatMap(\.types).map(\.rawValue)) }
    func string(_ type: String) -> String? { board.string(forType: .init(type)) }

    /// It stays on this Mac, and says that it is from here.
    func put(_ text: String) -> Int {
        board.prepareForNewContents(with: .currentHostOnly)
        board.setString(text, forType: .string)
        board.setString(Bundle.main.bundleIdentifier ?? "io.github.calvingunther66.skymac", forType: .init(ClipFilter.source))
        board.setString("", forType: .init(ClipFilter.ours))
        return board.changeCount
    }
}

/// What the clipboard history can do now.
enum ClipState: Equatable {
    case off, on, paused
    /// macOS would ask, or says no.
    case blocked
    /// macOS or skymac changed since it was switched on, so a read could raise an alert that nobody clicked for.
    case stale
}

/// Reads the clipboard into `ClipHistory` while it is switched on. A read can raise macOS's alert, so none is made
/// without their switch, and none after an update until they switch it on again.
@MainActor
final class ClipWatcher {
    static let keepsKey = "keepsClipboard", minutesKey = "clipboardMinutes", probedKey = "clipboardProbedOn", hidesKey = "clipboardHidesText"
    /// "Skip next copy" is over by itself after this long.
    static let skipLasts: TimeInterval = 120

    /// Something that is shown changed. And the history was emptied. And the Mac was locked, slept or changed users.
    var onChange: () -> Void = {}
    var onCleared: () -> Void = {}
    var onAway: () -> Void = {}

    private var history = ClipHistory()
    private let board: any ClipBoard
    private let defaults: UserDefaults
    private let identity: () -> String
    private let isSecureInput: () -> Bool
    private let front: () -> String?
    private let workspace, everywhere: NotificationCenter
    private var observers: [(NotificationCenter, any NSObjectProtocol)] = []
    private var timer: Timer?
    private var seen = 0
    /// While the next copy is not to be kept: when that is over.
    private var skipsUntil: Date?
    /// Why they are away. Nothing is read meanwhile.
    private var away: Set<String> = []
    private(set) var isRunning = false
    var isPolling: Bool { timer != nil }

    init(
        board: any ClipBoard = SystemClipBoard(), defaults: UserDefaults = .standard, identity: @escaping () -> String = ClipWatcher.signature,
        isSecureInput: @escaping () -> Bool = ClipWatcher.isPasswordTyped,
        front: @escaping () -> String? = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier },
        workspace: NotificationCenter = NSWorkspace.shared.notificationCenter, everywhere: NotificationCenter = DistributedNotificationCenter.default()
    ) {
        (self.board, self.defaults, self.identity, self.isSecureInput, self.front) = (board, defaults, identity, isSecureInput, front)
        (self.workspace, self.everywhere) = (workspace, everywhere)
    }

    isolated deinit { stop() }

    var isKept: Bool { defaults.bool(forKey: Self.keepsKey) }
    var minutes: Int { defaults.object(forKey: Self.minutesKey) as? Int ?? 60 }
    var hidesText: Bool { defaults.bool(forKey: Self.hidesKey) }
    var isSkipping: Bool { skipsUntil != nil }

    var rows: [Clip] {
        history.prune(at: .now, keeping: Double(minutes) * 60)
        return history.clips
    }

    var state: ClipState {
        guard isKept else { return .off }
        if [.ask, .alwaysDeny].contains(board.access) { return .blocked }
        guard mayRead else { return .stale }
        return isSecureInput() ? .paused : .on
    }

    /// `.default` has shown no alert yet, so the next read may: only as long as nothing changed since their switch.
    private var mayRead: Bool {
        switch board.access {
        case .alwaysAllow: true
        case .default: defaults.string(forKey: Self.probedKey) == identity()
        default: false
        }
    }

    /// The history's switch. On reads once, which is when macOS may ask: it is their click. Without a lasting "Allow" a
    /// read that found no text proves nothing, since macOS had nothing to ask about.
    func keep(_ on: Bool) {
        defaults.set(on, forKey: Self.keepsKey)
        if on {
            let wasRead = board.string(ClipFilter.plain) != nil
            if board.access == .alwaysAllow || board.access == .default && wasRead { defaults.set(identity(), forKey: Self.probedKey) } else { defaults.removeObject(forKey: Self.probedKey) }
            arm()
        } else {
            disarm()
            clear()
        }
        onChange()
    }

    /// They may have allowed it in System Settings meanwhile. Asking for that is not a read.
    func lookAgain() { arm() }

    /// One row. The clipboard itself is not touched.
    func remove(_ text: String) { history.remove(text) }

    /// Their button, and its Cancel.
    func skip(_ on: Bool, at now: Date = .now) {
        // What was copied before the press is taken first, so that it is not what gets skipped.
        if on { tick(at: now) }
        skipsUntil = on && timer != nil ? now + Self.skipLasts : nil
        onChange()
    }

    func clear() {
        skipsUntil = nil
        history.clear()
        onCleared()
    }

    /// Reset All took the switch with it.
    func wasReset() {
        disarm()
        clear()
        arm()
        onChange()
    }

    /// While the notch is there to show it.
    func start() {
        guard !isRunning else { return }
        isRunning = true
        watch(workspace, NSWorkspace.willSleepNotification, leaves: "sleep")
        watch(workspace, NSWorkspace.didWakeNotification, returns: "sleep")
        watch(workspace, NSWorkspace.screensDidSleepNotification, leaves: "screens")
        watch(workspace, NSWorkspace.screensDidWakeNotification, returns: "screens")
        watch(workspace, NSWorkspace.sessionDidResignActiveNotification, leaves: "session")
        watch(workspace, NSWorkspace.sessionDidBecomeActiveNotification, returns: "session")
        watch(everywhere, Notification.Name("com.apple.screenIsLocked"), leaves: "lock")
        watch(everywhere, Notification.Name("com.apple.screenIsUnlocked"), returns: "lock")
        arm()
    }

    /// Without the notch nothing is kept.
    func stop() {
        isRunning = false
        disarm()
        history.clear()
        for (center, observer) in observers { center.removeObserver(observer) }
        (observers, away) = ([], [])
    }

    private func watch(_ center: NotificationCenter, _ name: Notification.Name, leaves: String? = nil, returns: String? = nil) {
        let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let leaves {
                    self.away.insert(leaves)
                    self.disarm()
                    self.clear()
                    self.onAway()
                } else if let returns {
                    self.away.remove(returns)
                    self.arm()
                }
            }
        }
        observers.append((center, observer))
    }

    /// What was copied before is not taken.
    private func arm() {
        guard timer == nil, isRunning, isKept, away.isEmpty, mayRead else { return }
        seen = board.changeCount
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func disarm() {
        skipsUntil = nil
        timer?.invalidate()
        timer = nil
    }

    func tick(at now: Date = .now) {
        history.prune(at: now, keeping: Double(minutes) * 60)
        guard timer != nil else { return }
        let count = board.changeCount
        // The skip runs out only while nothing has changed: a copy first seen after its end may have been made before it.
        guard count != seen else {
            if let skipsUntil, now >= skipsUntil {
                self.skipsUntil = nil
                onChange()
            }
            return
        }
        guard mayRead else {
            disarm()
            return onChange()
        }
        // The copy they asked to have skipped: neither its types nor its text are read.
        if skipsUntil != nil {
            (skipsUntil, seen) = (nil, count)
            return onChange()
        }
        // What is copied while a password field is active is dropped unread.
        let isSecure = isSecureInput()
        guard !isSecure else { return seen = count }
        let types = board.types()
        // The marks first: a marked copy is not read at all.
        guard ClipFilter.reason(types: types, source: nil, isSecureInput: false) == nil else { return seen = count }
        let named = types.contains(ClipFilter.source) ? board.string(ClipFilter.source) : nil
        let source = named?.isEmpty == false ? named : front(), ignored = IgnoredApps.ids(defaults.string(forKey: IgnoredApps.key) ?? "")
        guard ClipFilter.reason(types: types, source: source, isSecureInput: isSecure, ignored: ignored) == nil, let text = board.string(ClipFilter.plain)
        else { return seen = count }
        // It changed while it was read: the next tick takes the new one.
        guard board.changeCount == count else { return }
        seen = count
        if ClipFilter.reason(text: text) == nil { history.add(text, at: now) }
    }

    /// Onto the clipboard again, for their own ⌘V.
    func put(_ text: String) { seen = board.put(text) }

    /// Whether secure input stands for a password field. A terminal has it on all the time with Secure Keyboard Entry, so
    /// there it says nothing about what is copied. Anyone else's counts, and so does one whose holder is not known.
    nonisolated static func isPasswordField(holder: String?, front: String?) -> Bool {
        guard let holder, holder == front else { return true }
        return !Gate.isTerminal(AppContext(name: "", bundleID: holder))
    }

    nonisolated static func isPasswordTyped() -> Bool {
        guard IsSecureEventInputEnabled() else { return false }
        let pid = (CGSessionCopyCurrentDictionary() as? [String: Any])?["kCGSSessionSecureInputPID"] as? pid_t
        let holder = pid.flatMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }
        return isPasswordField(holder: holder, front: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    }

    /// The version of macOS and how skymac is signed: a change of either can make macOS ask again.
    nonisolated static func signature() -> String { signed }

    /// Neither changes while skymac runs, and it is asked often.
    private nonisolated static let signed: String = {
        var code: SecCode?, onDisk: SecStaticCode?, requirement: SecRequirement?, text: CFString?
        if SecCodeCopySelf([], &code) == errSecSuccess, let code, SecCodeCopyStaticCode(code, [], &onDisk) == errSecSuccess, let onDisk,
            SecCodeCopyDesignatedRequirement(onDisk, [], &requirement) == errSecSuccess, let requirement
        {
            SecRequirementCopyString(requirement, [], &text)
        }
        return "\(ProcessInfo.processInfo.operatingSystemVersionString) \(text as String? ?? "")"
    }()
}
