import Foundation

/// The two players that are heard. No other app is listened to or told anything.
enum MusicApp: String, CaseIterable, Sendable {
    case music, spotify

    var bundleID: String { self == .music ? "com.apple.Music" : "com.spotify.client" }
    var name: String { self == .music ? "Music" : "Spotify" }
    /// What it posts when a track starts, pauses or stops. Not documented.
    var notification: String { self == .music ? "com.apple.Music.playerInfo" : "com.spotify.client.PlaybackStateChanged" }
}

/// The three buttons.
enum MusicCommand: CaseIterable, Sendable { case previous, playPause, next }

/// What a notification said, as strings. Anyone can post one, so none of it is trusted.
struct HeardTrack: Equatable, Sendable {
    var title, artist, state: String?
}

/// What the notch's row shows.
struct Playing: Equatable {
    var app: MusicApp
    var title: String
    var artist = ""
    var isPlaying = true
    /// macOS said no to skymac controlling it.
    var isRefused = false
}

/// Where the notifications come from. A test has a pretend one.
@MainActor
protocol PlayerFeed: AnyObject {
    func start(heard: @escaping @MainActor (MusicApp, HeardTrack) -> Void, quit: @escaping @MainActor (String) -> Void)
    func stop()
}

/// What Music and Spotify play, held in memory only, and the one way to their buttons. With nothing heard there is nothing.
/// It has no timer: two observers and the notice that an app quit.
@MainActor
final class MusicWatch {
    /// The most of a title or an artist that is kept, in characters and in Unicode scalars.
    static let longest = 200, mostScalars = 800
    /// What macOS answers when they have not allowed it.
    static let notPermitted = OSStatus(errAEEventNotPermitted)

    private struct Track { var shown: Playing; var heard: Int }

    private var tracks: [MusicApp: Track] = [:]
    private var refused: Set<MusicApp> = []
    /// The line that says so has been on the screen.
    private var wasRefusalSeen = false
    /// An event to it is on its way: no second one until it is back.
    private var sending: Set<MusicApp> = []
    private var count = 0
    var onChange: () -> Void = {}

    private let feed: any PlayerFeed
    /// The process of an app by its bundle id, or nil while it does not run.
    private let running: @MainActor (String) -> pid_t?
    /// Blocks until the app answers, so it has a thread of its own.
    private let sender: @Sendable (pid_t, MusicCommand, MusicApp) -> OSStatus

    /// Without a sender nothing is sent: only the app itself has the real one.
    init(feed: any PlayerFeed, running: @escaping @MainActor (String) -> pid_t?, sender: @escaping @Sendable (pid_t, MusicCommand, MusicApp) -> OSStatus = { _, _, _ in noErr }) {
        (self.feed, self.running, self.sender) = (feed, running, sender)
    }

    /// Off, nothing is observed and nothing is held.
    var isOn = false {
        didSet {
            guard isOn != oldValue else { return }
            if isOn {
                feed.start(heard: { [weak self] in self?.heard($0, $1) }, quit: { [weak self] in self?.quit($0) })
            } else {
                feed.stop()
                (tracks, refused, wasRefusalSeen) = ([:], [], false)
            }
        }
    }

    /// One that plays before one that is paused, and then the one heard last.
    var playing: Playing? {
        let best = tracks.values.max { ($0.shown.isPlaying ? 1 : 0, $0.heard) < ($1.shown.isPlaying ? 1 : 0, $1.heard) }
        guard var shown = best?.shown else { return nil }
        shown.isRefused = refused.contains(shown.app)
        return shown
    }

    private func heard(_ app: MusicApp, _ track: HeardTrack) {
        // Also for a stop: only what runs is listened to.
        guard isOn, running(app.bundleID) != nil else { return }
        let title = Self.clean(track.title ?? "")
        let new: Playing?
        switch track.state {
        case "Playing", "Paused":
            new = title.isEmpty ? nil : Playing(app: app, title: title, artist: Self.clean(track.artist ?? ""), isPlaying: track.state == "Playing")
        case "Stopped": new = nil
        default: return
        }
        // Anyone can post the same words over and over: that is not heard again, and nothing is drawn for it.
        guard new != tracks[app]?.shown else { return }
        let before = playing
        if let new { count += 1 }
        tracks[app] = new.map { Track(shown: $0, heard: count) }
        if playing != before { onChange() }
    }

    private func quit(_ bundleID: String) {
        guard let app = MusicApp.allCases.first(where: { $0.bundleID == bundleID }) else { return }
        tracks[app] = nil
        refused.remove(app)
        onChange()
    }

    /// Their click, and nothing else. It goes to the process that runs now, so that nothing is ever launched.
    func press(_ command: MusicCommand, _ app: MusicApp) {
        guard isOn, tracks[app] != nil, !refused.contains(app), !sending.contains(app) else { return }
        guard let pid = running(app.bundleID) else { return quit(app.bundleID) }
        sending.insert(app)
        Thread.detachNewThread { [sender, weak self] in
            let status = sender(pid, command, app)
            Task { @MainActor in self?.sent(app, status) }
        }
    }

    private func sent(_ app: MusicApp, _ status: OSStatus) {
        sending.remove(app)
        guard isOn, status == Self.notPermitted else { return }
        refused.insert(app)
        onChange()
    }

    var isSending: Bool { !sending.isEmpty }

    /// The row with macOS's no was drawn.
    func sawRefusal() { wasRefusalSeen = true }

    /// The notch shut after that: the buttons are tried again, since it may have been allowed since. Only a click sends.
    func forgetRefusal() {
        guard wasRefusalSeen else { return }
        (refused, wasRefusalSeen) = ([], false)
    }

    /// One line, with nothing that controls or turns the text around, and cut.
    static func clean(_ text: String) -> String {
        var kept = String.UnicodeScalarView()
        for scalar in text.unicodeScalars.prefix(mostScalars) {
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator, .spaceSeparator: kept.append(" ")
            // The two joiners hold emoji and some scripts together. The rest turn text around or cannot be seen.
            case .format: if scalar == "\u{200C}" || scalar == "\u{200D}" { kept.append(scalar) }
            case .surrogate, .privateUse, .unassigned: break
            default: kept.append(scalar)
            }
        }
        let line = String(kept).split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        // Only joiners are nothing to show.
        guard line.unicodeScalars.contains(where: { $0.properties.generalCategory != .format && $0 != " " }) else { return "" }
        return String(line.prefix(longest))
    }
}
