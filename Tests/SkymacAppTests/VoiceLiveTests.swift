import Foundation
import Testing

@testable import SkymacApp

private let environment = ProcessInfo.processInfo.environment

/// Writes each piece to a file and plays nothing.
@MainActor
private final class FileOut: SoundOut {
    let folder: URL
    private(set) var seconds: [Double] = []
    private(set) var first: Date?

    init(_ folder: URL) { self.folder = folder }

    func play(_ samples: [Float], done: @escaping @MainActor (Bool) -> Void) -> Bool {
        first = first ?? .now
        seconds.append(Double(samples.count) / 24_000)
        try? PlayerOut.wave(samples).write(to: folder.appending(path: "piece-\(seconds.count).wav"))
        Task { done(true) }
        return true
    }

    func stop() {}
}

/// Must stay silent: the natural voice says all of it.
@MainActor
private final class NoTalker: Talker {
    private(set) var said: [String] = []
    func say(_ text: String, began _: @escaping @MainActor (Double) -> Void, done: @escaping @MainActor (Voice.Speech) -> Void) {
        said.append(text)
        done(.ended)
    }
    func quiet() {}
}

/// The real model, with SKYMAC_VOICE_TEST=1 and SKYMAC_VOICE_FILES, a folder that holds Models/pocket-tts.
/// SKYMAC_VOICE_OUT keeps what it made. It makes no sound and downloads nothing.
@MainActor
@Suite struct VoiceLiveTests {
    @Test(.enabled(if: environment["SKYMAC_VOICE_TEST"] == "1")) func theModelSpeaksIntoFiles() async throws {
        let files = VoiceFiles(folder: URL(filePath: try #require(environment["SKYMAC_VOICE_FILES"])), fetch: { _, _ in throw URLError(.notConnectedToInternet) })
        // Not `check`, which removes what does not match.
        for file in files.files { try #require(file.matches(files.place(of: file)), "\(file.path)") }
        let kept = environment["SKYMAC_VOICE_OUT"].map { URL(filePath: $0) }
        let folder = kept ?? FileManager.default.temporaryDirectory.appending(path: "skymac-\(UUID().uuidString.prefix(8))")
        defer { if kept == nil { try? FileManager.default.removeItem(at: folder) } }
        let suite = "skymac.tests.voice-live"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var start = Date.now
        let engine = try await PocketEngine.load(files.folder)
        print("Loaded in \(Date.now.timeIntervalSince(start)) s")
        let natural = NaturalVoice(defaults: defaults, isThere: { true }, make: { engine })
        let text = "I need your OK to press Send. You have 3 new messages, and the disk is 45% full. The laptop costs $1,249.99, and there are 1,249 files. "
            + "The report was saved to /Users/someone/Documents/report.pdf, which is a long sentence that goes on for a while, so that it has to be cut in two."
        for name in [NaturalVoice.standard, "stuart_bell"] {
            defaults.set(name, forKey: NaturalVoice.key)
            let own = folder.appending(path: name)
            try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
            let (out, old) = (FileOut(own), NoTalker())
            let voice = Voice(natural: natural, old: old, out: out)
            var end: Voice.Speech?
            voice.onSpeech = { if case .began = $1 {} else { end = $1 } }
            start = .now
            voice.say(text)
            for _ in 0..<6000 where end == nil { try await Task.sleep(for: .milliseconds(10)) }
            #expect(end == .spoken && old.said.isEmpty)
            #expect(out.seconds.count == SpokenText.pieces(SpokenText.plain(text)).count && out.seconds.allSatisfy { $0 > 0.5 })
            print("\(name): first piece after \(out.first.map { $0.timeIntervalSince(start) } ?? -1) s, \(out.seconds.reduce(0, +)) s of speech in \(Date.now.timeIntervalSince(start)) s")
        }
    }
}
