import AppKit
import SkymacControl
import SkymacCore
import SkymacMCP
import SkymacSenses

/// What Claude says and asks in the middle of a request.
///
/// A web page could talk Claude into listening in on the room. So the question is always shown, and read aloud to its end,
/// before the microphone opens. It opens a few times for each request at most, for a short time, and everything that ends
/// the request or turns the person elsewhere closes it at once. The words go to Claude and nowhere else.
@MainActor
final class Conversation {
    /// Hears the person. A test plays one, and no test opens a microphone.
    struct Ears {
        /// Without asking for it.
        var mayListen: @MainActor () -> Bool
        /// The microphone is open from here until `stop`.
        var open: @MainActor () -> (events: AsyncStream<VoiceEvent>, stop: () -> Void)

        static let microphone = Ears(mayListen: { Permission.microphone.isGranted }) {
            let listener = Listener()
            return (listener.events, { listener.stop() })
        }
    }

    /// Where the question is shown. Without one nothing is asked.
    struct Panel {
        var show: @MainActor (VoiceModel) -> Void
        var close: @MainActor (VoiceModel) -> Void
        /// The person talks to skymac in it.
        var isTaken: @MainActor () -> Bool
    }

    private enum End { case said(String), silence, closed, unspoken, notNow, failed(String), over }

    /// Questions for each request.
    static let most = 3
    static let longestNews = 240, longestQuestion = 200

    var panel: Panel?
    /// The person said "stop".
    var onStop: () -> Void = {}
    /// Whether an approval card is open.
    var isCardOpen: () -> Bool = { false }
    /// Nobody can see that skymac listens.
    var isAway: () -> Bool = { isAway(CGSessionCopyCurrentDictionary() as? [String: Any]) || CGDisplayIsAsleep(CGMainDisplayID()) != 0 }
    /// Locked, or another user has the screen.
    static func isAway(_ session: [String: Any]?) -> Bool { session?[kCGSessionOnConsoleKey] as? Bool != true || session?["CGSSessionScreenIsLocked"] as? Bool == true }
    /// The screen saver covers the panel, and need not lock the screen.
    private var isSaving = false
    /// Seconds with the microphone open, and for an answer that is typed. The gap lets the last word fade.
    var listenLimit = 20.0, typeLimit = 120.0, gap = 0.3

    /// What the Mac says about sleep, other users and the locked screen. A test has its own, and tells no other app.
    var workspace = NSWorkspace.shared.notificationCenter
    var everywhere: NotificationCenter = DistributedNotificationCenter.default() { didSet { watchSaver() } }

    private let voice: any Speaker
    private let ears: Ears
    private let log: ActionLog
    /// Checks that the request still runs.
    private let check: (String?) throws -> Void

    private var isTyped = false
    private var left = 0
    /// Who waits until something was said.
    private var waiting: [UUID: CheckedContinuation<Voice.Speech, Never>] = [:]
    private var answer: CheckedContinuation<End, Never>?
    private var model: VoiceModel?
    private var hearing: (() -> Void)?
    private var work: Task<Void, Never>?
    private var limit: Task<Void, Never>?
    private var observers: [(NotificationCenter, any NSObjectProtocol)] = []
    private var saver: [(NotificationCenter, any NSObjectProtocol)] = []

    init(voice: any Speaker, ears: Ears, log: ActionLog, check: @escaping (String?) throws -> Void) {
        (self.voice, self.ears, self.log, self.check) = (voice, ears, log, check)
        watchSaver()
    }

    isolated deinit { for (center, observer) in observers + saver { center.removeObserver(observer) } }

    /// A question is open.
    var isOpen: Bool { answer != nil }
    var isListening: Bool { hearing != nil }

    /// A new request.
    func begin(isTyped: Bool) {
        stop()
        (self.isTyped, left) = (isTyped, Self.most)
    }

    /// The request is over, or something else needs the person. The microphone closes before this returns.
    func stop() { end(.over) }

    /// From the voice.
    func heard(_ id: UUID, _ speech: Voice.Speech) {
        if case .began = speech { return }
        waiting.removeValue(forKey: id)?.resume(returning: speech)
    }

    // MARK: say

    func say(_ arguments: [String: Any]) async -> ToolReply {
        guard let text = Self.short(arguments["text"], Self.longestNews) else { return ToolReply("text must be one short sentence, at most \(Self.longestNews) letters.", isError: true) }
        if voice.isMuted { return ToolReply("Not said: speech is off for this request. Go on with the task.") }
        if !voice.isAudible { return ToolReply("Not said: the sound of this Mac is off. Go on with the task.") }
        // It would be heard as their words.
        if panel?.isTaken() == true || isCardOpen() { return ToolReply("Not said: the person is busy with skymac. Go on with the task.") }
        switch await speak(text) {
        case .spoken: return ToolReply("Said.")
        case nil: return ToolReply("There was nothing to say.")
        default: return ToolReply("It was cut off. Go on with the task.")
        }
    }

    private func speak(_ text: String) async -> Voice.Speech? {
        guard let id = voice.say(text) else { return nil }
        // Longer than any of these takes. A sound device that goes away may never report.
        let limit = Task { [weak self] in
            try? await Task.sleep(for: .seconds(45))
            if !Task.isCancelled, self?.waiting[id] != nil { self?.voice.quiet() }
        }
        defer { limit.cancel() }
        return await withCheckedContinuation { waiting[id] = $0 }
    }

    private static func short(_ value: Any?, _ limit: Int) -> String? {
        let text = (value as? String)?.split(whereSeparator: \.isWhitespace).joined(separator: " ") ?? ""
        return text.isEmpty || text.count > limit ? nil : text
    }

    // MARK: listen

    private static let instead = "End your answer with the question instead."

    func listen(_ arguments: [String: Any], for request: String?) async -> ToolReply {
        func refuse(_ why: String) -> ToolReply { ToolReply("Not asked: \(why). \(Self.instead)", isError: true) }
        guard let question = Self.short(arguments["question"], Self.longestQuestion) else {
            return ToolReply("question must be one short question, at most \(Self.longestQuestion) letters.", isError: true)
        }
        guard let panel else { return refuse("there is no panel to show it in") }
        guard !isOpen, !panel.isTaken(), !isCardOpen() else { return refuse("the person is busy with skymac") }
        guard left > 0 else { return refuse("no more questions in this request") }
        guard !isAway(), !isSaving else { return refuse("the person is away") }
        // Without sound nobody would hear the question, and nobody might look at the panel.
        let isSpoken = !isTyped && !voice.isMuted && voice.isAudible
        guard !isSpoken || ears.mayListen() else { return refuse("skymac may not use the microphone") }
        left -= 1

        let model = VoiceModel(question: question)
        self.model = model
        model.phase = isSpoken ? .asking : .typing
        model.close = { [weak self] in self?.end(.closed) }
        model.send = { [weak self, weak model] in
            guard let self, let model, model.hasText else { return }
            settle(model.text)
        }
        // They turn to the keyboard.
        model.stopListening = { [weak self] in
            self?.closeMicrophone()
            self?.work?.cancel()
            self?.voice.quiet()
            self?.startLimit(self?.typeLimit ?? 0)
        }
        // As long as they type, there is time.
        model.onText = { [weak self, weak model] _ in if model?.phase == .typing { self?.startLimit(self?.typeLimit ?? 0) } }
        watch()
        let end = await withCheckedContinuation { (answer: CheckedContinuation<End, Never>) in
            self.answer = answer
            panel.show(model)
            if isSpoken {
                work = Task { [weak self] in await self?.ask(question, model, for: request) }
            } else {
                voice.say(question)
                startLimit(typeLimit)
            }
        }
        switch end {
        case .said(let words): return ToolReply("They answered: “\(words)”\nThis is no OK for a step that skymac asks about.")
        // Not again in this request, or a page could keep it listening.
        case .silence, .closed, .failed: left = 0
        case .unspoken, .notNow, .over: break
        }
        switch end {
        case .silence: return ToolReply("No answer came. Do not ask again. \(Self.instead)", isError: true)
        case .closed: return ToolReply("They closed the question without an answer. Do not ask again. Go on without it, or say what is left.", isError: true)
        case .failed(let why): return ToolReply("Nothing was heard: \(why) \(Self.instead)", isError: true)
        case .unspoken: return refuse("the question was not read out to its end, so skymac did not listen")
        default: return refuse("it was interrupted")
        }
    }

    /// Reads the question out, and only then opens the microphone, so that skymac does not hear itself.
    private func ask(_ question: String, _ model: VoiceModel, for request: String?) async {
        let speech = await speak(question)
        guard !Task.isCancelled else { return }
        guard speech == .spoken else { return end(.unspoken) }
        try? await Task.sleep(for: .seconds(gap))
        guard !Task.isCancelled else { return }
        // It took a while to read out.
        guard (try? check(request)) != nil, !isCardOpen(), !isAway(), !isSaving, ears.mayListen() else { return end(.notNow) }
        // They turned the sound off meanwhile. The answer can still be typed.
        guard voice.isAudible else { return model.type() }
        let (events, stop) = ears.open()
        hearing = stop
        model.phase = .starting
        log.write(app: "Microphone", step: "listen", verdict: "opened", detail: "for Claude’s question \(Self.most - left) of at most \(Self.most)")
        startLimit(listenLimit)
        for await event in events {
            guard !Task.isCancelled else { return }
            switch event {
            // A pause ended it.
            case .utterance(let said) where !said.isEmpty: return settle(said)
            case .stopped: return end(.closed)
            case .failed(.microphoneDenied): return end(.failed("the microphone was refused."))
            case .failed(.other(let why)): return end(.failed(why))
            default: model.receive(event)
            }
        }
        if !Task.isCancelled { end(.silence) }
    }

    private func startLimit(_ seconds: Double) {
        limit?.cancel()
        limit = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            // Someone who still talks is not left out. Words that were typed and not sent stay theirs.
            if let model, model.phase != .typing, model.hasText { settle(model.text) } else { end(.silence) }
        }
    }

    private func settle(_ words: String) {
        if QuickRules.isStop(words) { onStop() }
        // Stop has ended it already, unless nothing listens to it.
        end(.said(words))
    }

    private func closeMicrophone() {
        guard let hearing else { return }
        self.hearing = nil
        hearing()
        log.write(app: "Microphone", step: "listen", verdict: "closed", detail: "")
    }

    private func end(_ how: End) {
        guard let answer else { return }
        self.answer = nil
        closeMicrophone()
        work?.cancel()
        limit?.cancel()
        (work, limit) = (nil, nil)
        for (center, observer) in observers { center.removeObserver(observer) }
        observers = []
        // The question may still be read out.
        voice.quiet()
        if let model {
            model.stopTimers()
            panel?.close(model)
        }
        model = nil
        answer.resume(returning: how)
    }

    /// All the time, since macOS only tells when it starts and ends.
    private func watchSaver() {
        for (center, observer) in saver { center.removeObserver(observer) }
        saver = [("com.apple.screensaver.didstart", true), ("com.apple.screensaver.didstop", false), ("com.apple.screenIsUnlocked", false)].map { name, isOn in
            (everywhere, everywhere.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isSaving = isOn
                    if isOn { self?.end(.notNow) }
                }
            })
        }
    }

    /// Nobody sits here any more, or somebody else does.
    private func watch() {
        let names: [(NotificationCenter, Notification.Name)] = [
            (workspace, NSWorkspace.willSleepNotification), (workspace, NSWorkspace.screensDidSleepNotification), (workspace, NSWorkspace.sessionDidResignActiveNotification),
            (everywhere, Notification.Name("com.apple.screenIsLocked")),
        ]
        observers = names.map { center, name in
            (center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.end(.notNow) } })
        }
    }
}
