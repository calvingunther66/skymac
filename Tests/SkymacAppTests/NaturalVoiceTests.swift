import Foundation
import Testing

@testable import SkymacApp

/// No model: what it "makes" of a text is set by the test.
private final class PretendEngine: SpeechEngine, @unchecked Sendable {
    enum Make {
        case frames(Int), fail, hang, stop(after: Int), breaks(after: Int), slow
    }

    private let lock = NSLock()
    private var plan: [String: Make] = [:]
    private var asked: [String] = []
    var texts: [String] { lock.withLock { asked } }
    func set(_ text: String, _ make: Make) { lock.withLock { plan[text] = make } }

    func frames(_ text: String, voice _: String) async throws -> AsyncThrowingStream<[Float], any Error> {
        let make = lock.withLock {
            asked.append(text)
            return plan[text] ?? .frames(3)
        }
        if case .fail = make { throw CocoaError(.featureUnsupported) }
        let (stream, out) = AsyncThrowingStream.makeStream(of: [Float].self)
        let frame = [Float](repeating: 0, count: 1920)
        switch make {
        case .frames(let count):
            for _ in 0..<count { out.yield(frame) }
            out.finish()
        case .stop(let count):
            for _ in 0..<count { out.yield(frame) }
        case .breaks(let count):
            for _ in 0..<count { out.yield(frame) }
            out.finish(throwing: CocoaError(.featureUnsupported))
        // A frame now and then, never a stall and never an end.
        case .slow:
            let work = Task {
                while !Task.isCancelled {
                    out.yield(frame)
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            out.onTermination = { _ in work.cancel() }
        case .hang, .fail: break
        }
        return stream
    }
}

/// Makes no sound. A piece is played to its end when the test says so.
@MainActor
private final class PretendOut: SoundOut {
    var starts = true
    private(set) var played: [Int] = []
    private var done: (@MainActor (Bool) -> Void)?
    var isPlaying: Bool { done != nil }
    /// Kept after `stop`, as a late report of a real player is.
    private(set) var last: (@MainActor (Bool) -> Void)?

    func play(_ samples: [Float], done: @escaping @MainActor (Bool) -> Void) -> Bool {
        guard starts else { return false }
        played.append(samples.count)
        (self.done, last) = (done, done)
        return true
    }

    func end(_ isWhole: Bool = true) {
        let done = done
        self.done = nil
        done?(isWhole)
    }

    func stop() { done = nil }
}

@MainActor
private final class PretendTalker: Talker {
    private(set) var said: [String] = []
    private var done: (@MainActor (Voice.Speech) -> Void)?
    var isSaying: Bool { done != nil }

    func say(_ text: String, began: @escaping @MainActor (Double) -> Void, done: @escaping @MainActor (Voice.Speech) -> Void) {
        said.append(text)
        self.done = done
        began(1)
    }

    func end() {
        let done = done
        self.done = nil
        done?(.spoken)
    }

    func quiet() { done = nil }
}

@MainActor
private final class Rig {
    let engine = PretendEngine()
    let out = PretendOut()
    let old = PretendTalker()
    let suite = "skymac.tests.voice-\(UUID().uuidString)"
    let defaults: UserDefaults
    var isThere = true
    var loads = 0
    var loadFails = false
    var loadHangs = false
    var natural: NaturalVoice!
    var voice: Voice!
    private(set) var reports: [(id: UUID, speech: Voice.Speech)] = []
    /// Without the estimates.
    var ends: [Voice.Speech] { reports.map(\.speech).filter { if case .began = $0 { false } else { true } } }

    init(times: NaturalVoice.Times = .init(ready: .seconds(2), stall: .seconds(2), longest: .seconds(5), idle: .seconds(60))) {
        defaults = UserDefaults(suiteName: suite)!
        natural = NaturalVoice(times: times, defaults: defaults, isThere: { [weak self] in self?.isThere == true }) { [weak self, engine] in
            let (fails, hangs) = await MainActor.run {
                self?.loads += 1
                return (self?.loadFails == true, self?.loadHangs == true)
            }
            if hangs { try await Task.sleep(for: .seconds(600)) }
            if fails { throw CocoaError(.featureUnsupported) }
            return engine
        }
        voice = Voice(natural: natural, old: old, out: out)
        voice.onSpeech = { [weak self] in self?.reports.append(($0, $1)) }
    }

    isolated deinit {
        voice.onSpeech = { _, _ in }
        voice.quiet()
        natural.letGo()
        defaults.removePersistentDomain(forName: suite)
    }

    func until(_ isTrue: @MainActor () -> Bool, _ location: SourceLocation = #_sourceLocation) async throws {
        for _ in 0..<500 where !isTrue() { try await Task.sleep(for: .milliseconds(10)) }
        try #require(isTrue(), sourceLocation: location)
    }
}

private let short = NaturalVoice.Times(ready: .seconds(1), stall: .milliseconds(600), longest: .seconds(4), idle: .milliseconds(100))

@MainActor
@Suite struct NaturalVoiceTests {
    @Test func saysSentenceBySentenceAndReportsOneEnd() async throws {
        let rig = Rig()
        let id = try #require(rig.voice.say("**One** is here. Two is there."))
        try await rig.until { rig.out.isPlaying }
        #expect(rig.ends.isEmpty)
        rig.out.end()
        try await rig.until { rig.out.isPlaying }
        #expect(rig.ends.isEmpty)
        rig.out.end()
        try await rig.until { !rig.ends.isEmpty }
        #expect(rig.ends == [.spoken] && rig.reports.allSatisfy { $0.id == id })
        // An estimate for each piece, and the last one's is its length.
        #expect(rig.reports.count == 3 && rig.reports[1].speech == .began(seconds: 0.24))
        #expect(rig.engine.texts == ["One is here.", "Two is there."] && rig.old.said.isEmpty)
    }

    @Test func aNewerOneReplacesAndQuietSilences() async throws {
        let rig = Rig()
        let first = try #require(rig.voice.say("First."))
        try await rig.until { rig.out.isPlaying }
        let late = rig.out.last
        let second = try #require(rig.voice.say("Second."))
        #expect(rig.ends == [.ended] && rig.reports.last?.id == first)
        try await rig.until { rig.out.isPlaying }
        // What the stopped player says late counts for nothing.
        late?(true)
        #expect(rig.ends.count == 1)
        rig.voice.quiet()
        rig.voice.quiet()
        #expect(rig.ends == [.ended, .ended] && rig.reports.last?.id == second && !rig.out.isPlaying)
        try await Task.sleep(for: .milliseconds(100))
        #expect(rig.ends.count == 2 && rig.old.said.isEmpty)
    }

    @Test func quietWhileItIsMadePlaysNothing() async throws {
        let rig = Rig()
        rig.engine.set("Wait.", .hang)
        rig.voice.say("Wait.")
        try await rig.until { !rig.engine.texts.isEmpty }
        rig.voice.quiet()
        try await Task.sleep(for: .milliseconds(100))
        #expect(rig.ends == [.ended] && rig.out.played.isEmpty && rig.old.said.isEmpty)
        // And before it began at all.
        rig.voice.say("Wait.")
        rig.voice.quiet()
        rig.voice.say("Then this.")
        try await rig.until { rig.out.isPlaying }
        rig.out.end()
        try await rig.until { rig.ends.count == 3 }
        #expect(rig.ends == [.ended, .ended, .spoken])
    }

    /// Each of these leaves it all to macOS's voice.
    @Test(arguments: ["late", "fails", "breaks", "stalls", "no load", "slow load", "runs on", "no player"])
    func macOSTakesOver(_ how: String) async throws {
        let rig = Rig(times: short)
        let text = "I need your OK to press Send. **Now.**"
        let first = "I need your OK to press Send."
        switch how {
        case "late": rig.engine.set(first, .hang)
        case "fails": rig.engine.set(first, .fail)
        case "breaks": rig.engine.set(first, .breaks(after: 5))
        case "stalls": rig.engine.set(first, .stop(after: 5))
        case "no load": rig.loadFails = true
        case "slow load": rig.loadHangs = true
        // Eight words may take 125 frames.
        case "runs on": rig.engine.set(first, .frames(125))
        default: rig.out.starts = false
        }
        rig.voice.say(text)
        try await rig.until { rig.old.isSaying }
        #expect(rig.old.said == ["I need your OK to press Send. Now."] && rig.out.played.isEmpty && rig.ends.isEmpty)
        rig.old.end()
        #expect(rig.ends == [.spoken])
    }

    @Test func takesOverInTheMiddleWithNothingTwice() async throws {
        let rig = Rig(times: short)
        rig.engine.set("Two.", .breaks(after: 2))
        rig.voice.say("One. Two. Three.")
        try await rig.until { rig.out.isPlaying }
        try await Task.sleep(for: .milliseconds(300))
        // Not over what still plays.
        #expect(!rig.old.isSaying)
        rig.out.end()
        try await rig.until { rig.old.isSaying }
        #expect(rig.old.said == ["Two. Three."] && rig.out.played.count == 1 && rig.ends.isEmpty)
        rig.old.end()
        #expect(rig.ends == [.spoken])
    }

    @Test func aFirstPieceThatIsMadeTooSlowlyIsNotWaitedFor() async throws {
        let rig = Rig(times: .init(ready: .seconds(1), first: .milliseconds(1500), stall: .seconds(1), longest: .seconds(60), idle: .seconds(60)))
        rig.engine.set("Wait.", .slow)
        rig.voice.say("Wait.")
        // Far sooner than `longest`.
        try await rig.until { rig.old.isSaying }
        #expect(rig.old.said == ["Wait."] && rig.out.played.isEmpty)
    }

    @Test func aLoadThatRunsIsNotStartedAgain() async throws {
        let rig = Rig()
        rig.loadHangs = true
        rig.natural.prepare()
        try await rig.until { rig.loads == 1 }
        rig.natural.memoryIsShort()
        #expect(!rig.natural.isLoaded)
        rig.natural.prepare()
        try await Task.sleep(for: .milliseconds(100))
        #expect(rig.natural.isLoaded && rig.loads == 1)
    }

    @Test func aPieceThatIsCutOffWasNotSpoken() async throws {
        let rig = Rig()
        rig.voice.say("One. Two.")
        try await rig.until { rig.out.isPlaying }
        rig.out.end(false)
        try await rig.until { !rig.ends.isEmpty }
        #expect(rig.ends == [.ended] && rig.old.said.isEmpty)
    }

    @Test func usesMacOSByChoiceAndWithoutTheFiles() {
        let rig = Rig()
        #expect(rig.natural.chosen == "michael" && NaturalVoice.voices.first == NaturalVoice.standard)
        rig.defaults.set("jane", forKey: NaturalVoice.key)
        #expect(rig.natural.chosen == "jane")
        rig.defaults.set("somebody", forKey: NaturalVoice.key)
        #expect(rig.natural.chosen == "michael")
        rig.defaults.set(NaturalVoice.system, forKey: NaturalVoice.key)
        rig.natural.prepare()
        rig.voice.say("Hello.")
        #expect(rig.natural.chosen == nil && !rig.natural.isLoaded && rig.old.said == ["Hello."])
        rig.defaults.removeObject(forKey: NaturalVoice.key)
        rig.isThere = false
        rig.natural.prepare()
        #expect(rig.natural.chosen == nil && !rig.natural.isLoaded && rig.loads == 0)
    }

    @Test func saysNothingWhenMutedAndSamplesAnyway() async throws {
        let rig = Rig()
        rig.voice.isMuted = true
        #expect(rig.voice.say("Hello.") == nil && rig.reports.isEmpty && !rig.natural.isLoaded)
        rig.voice.sample("Hello.")
        #expect(rig.voice.isMuted)
        try await rig.until { rig.out.isPlaying }
    }

    @Test func loadsWhenNeededAndLetsGo() async throws {
        let rig = Rig(times: short)
        #expect(!rig.natural.isLoaded)
        rig.natural.prepare()
        rig.natural.prepare()
        try await rig.until { rig.loads == 1 }
        // Unused for a while.
        try await rig.until { !rig.natural.isLoaded }
        rig.natural.prepare()
        rig.natural.memoryIsShort()
        #expect(!rig.natural.isLoaded)
        // Not in the middle of what is said.
        rig.voice.say("One. Two.")
        try await rig.until { rig.out.isPlaying }
        rig.natural.memoryIsShort()
        try await Task.sleep(for: .milliseconds(250))
        #expect(rig.natural.isLoaded)
        rig.out.end()
        try await rig.until { rig.out.isPlaying }
        rig.out.end()
        try await rig.until { !rig.natural.isLoaded }
        #expect(rig.ends == [.spoken])
    }

    @Test func aLoadThatFailedIsTriedAgain() async throws {
        let rig = Rig()
        rig.loadFails = true
        rig.natural.prepare()
        try await rig.until { rig.loads == 1 && !rig.natural.isLoaded }
        rig.loadFails = false
        rig.natural.prepare()
        try await rig.until { rig.loads == 2 }
        #expect(rig.natural.isLoaded)
    }

    @Test func writesAWaveFile() {
        let data = PlayerOut.wave([0, 1, -1, 2])
        #expect(data.count == 52 && data.prefix(4) == Data("RIFF".utf8) && data.suffix(8) == Data([0, 0, 0xff, 0x7f, 0x01, 0x80, 0xff, 0x7f]))
    }
}
