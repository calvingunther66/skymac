import SkymacLook
import SwiftUI

/// What Music or Spotify plays, between the recording and the battery: a note, the title and artist, and three buttons.
/// The words are anyone's, so they are only shown.
struct PlayingRow: View {
    /// Its height and the space before it are two of the lines below.
    static let height: CGFloat = 34, lines = 2
    static let refused = "macOS says no. See Privacy & Security, Automation, skymac."

    let playing: Playing
    var control: (MusicCommand) -> Void = { _ in }

    /// Each in its own direction, so that one does not turn the other around.
    static func words(_ playing: Playing) -> String {
        [playing.title, playing.artist].filter { !$0.isEmpty }.map { "\u{2068}\($0)\u{2069}" }.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "music.note").font(.system(size: 11)).foregroundStyle(SkyColor.quiet).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: Self.words(playing)).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.tail)
                    .accessibilityLabel("\(playing.isPlaying ? "Playing" : "Paused") in \(playing.app.name): \([playing.title, playing.artist].filter { !$0.isEmpty }.joined(separator: ", "))")
                if playing.isRefused { Text(verbatim: Self.refused).font(.system(size: 11)).foregroundStyle(SkyColor.quiet).lineLimit(1).minimumScaleFactor(0.8) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !playing.isRefused {
                button(.previous, "backward.fill", "Previous track")
                button(.playPause, playing.isPlaying ? "pause.fill" : "play.fill", playing.isPlaying ? "Pause" : "Play")
                button(.next, "forward.fill", "Next track")
            }
        }
        .frame(height: Self.height)
    }

    /// Only a real click: it makes another app do something. The symbol lies over it and takes no click.
    private func button(_ command: MusicCommand, _ symbol: String, _ label: String) -> some View {
        RealClickButton(title: "", label: "\(label) in \(playing.app.name)") { control(command) }
            .frame(width: 34, height: 24)
            // Made anew for another app.
            .id(playing.app)
            .overlay { Image(systemName: symbol).font(.system(size: 10)).allowsHitTesting(false).accessibilityHidden(true) }
    }
}
