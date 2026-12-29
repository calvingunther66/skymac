import AVFoundation
import AppKit
import SkymacControl
import SkymacCore
import SkymacMCP
import SkymacMemory
import SkymacModel

/// Takes a request, lets a brain work on it in the background, and speaks the answer. What a rule understands
/// is done on this Mac instead, without a brain.
///
/// Each request has an id from `Hands`. Once another is asked, or it is stopped or done, whatever
/// still comes with the old id is refused.
@MainActor
final class Agent {
    static let support = URL.applicationSupportDirectory.appending(path: "io.github.calvingunther66.skymac")

    let hands: Hands
    let tools: MacTools
    private let server: MCPServer
    private var socket: SocketServer?
    let brain: any Brain
    /// A brain for a task beside the others.
    let makeBrain: @MainActor () -> any Brain
    /// The tasks beside the request. See `Tasks.swift`.
    let side = SideTasks()
    /// One of them began or ended. For the island and the Now page. It only reports.
    var onTask: (SideTask) -> Void = { _ in }
    private let dismiss: @MainActor () -> Void
    let voice: any Speaker
    /// What Claude says and asks on the way.
    let conversation: Conversation
    let quick: QuickWork
    private let pointer = WorkPointer()
    let memory: MemoryTools
    let teacher = Teacher()
    /// The owner's own models and Apple's. Nil where there are none to ask, as in a check from a script.
    let models: Models?
    var work: Task<Void, Never>?
    private var session: (id: String, used: Date)?
    /// The name of skymac's conversation, for what is allowed in it. Another for each new one.
    private(set) var talk = UUID().uuidString
    /// Ends what was allowed once the conversation is too old to go on with.
    private var talkOver: Task<Void, Never>?
    /// Whether Claude may ask the person for more. On unless they turned it off.
    nonisolated static let asksKey = "letsClaudeAskForMore"
    /// Their switch as it was last, which Reset All does not turn back on.
    private(set) var mayAskForMore = true
    /// When Claude ended with a question. What comes next is the answer to it.
    private var asked: Date?
    /// What was done here since Claude's last answer. It hears of it with the next request.
    private var meanwhile: [(what: String, when: Date)] = []

    /// The request being worked on, or nil. For the menu bar.
    var current: String? { didSet { onChange() } }
    /// Where it is worked on.
    var place: String
    var onChange: () -> Void = {}
    /// What happens, for the island. It only reports.
    var onIsland: (Island.Event) -> Void = { _ in }
    let questions = Questions()
    /// For the journal. It only listens.
    let notes: RequestNotes
    let journal: Journal?

    /// The log, the skills and the sockets.
    let folder: URL
    let defaults: UserDefaults
    /// The person let other programs use skymac, with a real click since it started, or with a lasting yes. Only `setLetsOutside`
    /// and `resumeOutside` set it.
    var letsOutside = false
    /// Their yes for after a restart too. Only the app has one, so that no test and no check touches theirs.
    var lastingYes: LastingYes?
    /// macOS asks them for it now.
    var keeping: Task<Bool, Never>?
    /// The socket for them, while it is so.
    var door: OutsideDoor?
    /// What runs from outside, and the connection that waits while a conversation is opened for it.
    var outside: OutsideWork?
    var outsideWaits: OutsideSocket.Connection?
    /// The unlock question on the screen is for it.
    var isAskingForOutside = false
    /// The journal's entry of each connection that looks and acts.
    var stretches: [String: (entry: Journal.Entry, details: Details)] = [:]
    /// Seconds without a call after which look and act from outside end.
    var outsideIdle = 60.0
    var isRecording: () -> Bool = { false }
    /// A request of the person's runs.
    var isPersonBusy: Bool { current != nil && outside == nil }

    /// `name` keeps a check run from a script apart from the app. `folder` holds the log, the
    /// skills and the socket. `dismiss` answers no to what `ask` still has open. `brain` gets
    /// the folder and the path of the socket. A test brings a voice and ears that make and hear no sound.
    init(
        name: String = "mcp", folder: URL = Agent.support, ask: @escaping Hands.Approver = ApprovalCard.ask,
        dismiss: @escaping @MainActor () -> Void = ApprovalCard.dismiss, brain: @escaping @MainActor (URL, String) -> any Brain = Agent.claude,
        voice: any Speaker = Voice(), ears: Conversation.Ears = .microphone, journal: Journal? = nil, models: ModelHub? = nil,
        apple: AppleModel? = nil, defaults: UserDefaults = .standard,
        consent: @escaping Hands.Consenter = Agent.noCard, prove: @escaping @MainActor (Consent.Request) async -> Bool = { _ in false }
    ) throws {
        (self.folder, self.defaults, self.journal) = (folder, defaults, journal)
        self.models = models.map { Models($0, apple: apple) }
        self.voice = voice
        let notes = RequestNotes(journal)
        self.notes = notes
        let log = ActionLog(folder.appending(path: "actions.log"))
        let side = side
        let approve: Hands.Approver = { [voice, questions, notes] question in
            // While tasks run beside, cards come one at a time. What a card waits for is counted from when it is shown.
            guard await questions.turn(for: question.task) else { return false }
            questions.open += 1
            defer { questions.open -= 1 }
            var question = question
            // A task beside has its own entry, and its own name on the card.
            let task = side[question.task]
            let notes = task?.notes ?? notes
            question.who = question.model ?? task.map { $0.isOutside ? Agent.outsideName : "Claude" } ?? questions.who
            if let task { question.from = "Task \(task.number), \(question.app)" } else if questions.hasTasks { question.from = "Task 1, \(question.app)" }
            voice.say(question.isPrivate ? "I need your OK in \(question.app)." : "I need your OK to \(question.what).")
            let card = notes.asking(question, isSecond: questions.open > 1)
            let answer = await ask(question)
            // Allow for This Task is not yet a yes: Touch ID may follow. See `onForTask`.
            if answer == .forTask, question.offer != nil { questions.forTask = card } else { notes.answered(card, answer == .yes) }
            return answer
        }
        hands = Hands(log: log, approve: approve)
        questions.hands = hands
        hands.isQueued = { [questions] in questions.isQueued($0) }
        hands.onForTask = { [questions, notes] yes in
            if let card = questions.forTask { notes.answered(card, yes) }
            questions.forTask = nil
        }
        hands.consenter = { [voice, questions] request in
            questions.open += 1
            defer { questions.open -= 1 }
            voice.say("I need your OK for more access.")
            return await consent(request)
        }
        hands.prove = { [questions] request in
            // Nothing may be said or listened to under macOS's question.
            questions.open += 1
            defer { questions.open -= 1 }
            return await prove(request)
        }
        hands.askForTerminal = { [questions, ask = hands.askForTerminal] in
            questions.open += 1
            defer { questions.open -= 1 }
            await ask()
        }
        mayAskForMore = defaults.object(forKey: Self.asksKey) as? Bool ?? true
        hands.shellFolder = folder.appending(path: "Shell")
        hands.onCommand = { [notes, weak hands] request, command, run in notes.command(request, command, run, folder: hands?.commandGrant) }
        hands.onWithdraw = dismiss
        hands.isAskingElse = { [questions] in questions.open > 0 }
        hands.hidden.isAllowed = { defaults.bool(forKey: HiddenDisplay.key) }
        hands.hidden.defaults = defaults
        hands.hidden.onGivenUp = { [weak hands] why in
            defaults.set(false, forKey: HiddenDisplay.key)
            defaults.set(why, forKey: HiddenDisplay.offBecauseKey)
            defaults.set(false, forKey: HiddenDisplay.uncheckedKey)
            hands?.endTasks(why: "working out of sight was switched off")
        }
        hands.hidden.noteURL = folder.appending(path: "hidden.json")
        hands.hidden.bringHomeAfterCrash()
        memory = MemoryTools(skills: SkillStore(folder.appending(path: "skills")), teacher: teacher, log: log, approve: approve)
        quick = QuickWork(hands)
        conversation = Conversation(voice: voice, ears: ears, log: log) { [hands] in try hands.check($0) }
        tools = MacTools(hands, memory, conversation)
        server = MCPServer(host: tools)
        let path = folder.appending(path: "\(name).sock").path
        self.brain = brain(folder, path)
        makeBrain = { brain(folder, path) }
        place = self.brain.place
        self.dismiss = dismiss
        let server = server
        socket = try SocketServer(path: path) { line, request in await server.handle(line, for: request) }
        hands.mayAskConsent = { [weak self] isOutside in
            guard let self else { return false }
            return defaults.object(forKey: Self.asksKey) as? Bool ?? true && (!isOutside || letsOutside)
        }
        hands.onConsent = { [weak self] event in
            guard let self else { return }
            notes.consent(event)
            showAccess()
        }
        hands.onCommandRunning = { [weak self] in self?.showAccess() }
        // At once, since skymac does not always get to quit in order.
        hands.onHold = { defaults.set($0, forKey: Self.outsideHeldKey) }
        hands.onStop = { [weak self] in
            guard let self else { return }
            let id = hands.request
            halt(.stopped)
            if let id { onIsland(.ended(id: id, .stopped, speech: nil)) }
        }
        hands.onStep = { [weak self] in
            if !$2, self?.outside?.id == $0 { self?.outside?.steps += 1 }
            if !$2 { side[$0]?.steps += 1 }
            (side[$0]?.notes ?? notes).step($0, $1, isOver: $2)
            self?.onIsland(.step(id: $0, $1, isOver: $2))
        }
        hands.onRefusal = { (side[$0]?.notes ?? notes).refused($0, $1, app: $2, why: $3) }
        hands.tasksAtOnce = { Hands.tasks(chosen: defaults.integer(forKey: Hands.tasksKey)) }
        hands.onTaskEnd = { [weak self] in self?.taskEnded($0, why: $1) }
        tools.onTask = { [weak self] in self?.taskTool($0, $1, for: $2) ?? ToolReply("skymac is closing", isError: true) }
        notes.session = { [brain = self.brain] in brain.latestSession.flatMap(UUID.init(uuidString:)) }
        memory.onSkill = { notes.skill($0) }
        notes.isApp = { [apps = quick.apps] name in
            apps.all.contains { $0.name == name } || NSWorkspace.shared.runningApplications.contains { $0.localizedName == name }
        }
        tools.onCall = { [weak self] in self?.onIsland(.tool(id: $0, $1)) }
        questions.onChange = { [weak self] in
            // Nothing that is said may seem to answer the card.
            if $0 { self?.conversation.stop() }
            self?.onIsland(.asking($0))
        }
        conversation.isCardOpen = { [questions] in questions.open > 0 }
        conversation.onStop = { [weak self] in self?.stop() }
        voice.onSpeech = { [weak self] id, speech in
            switch speech {
            case .began(let seconds): self?.onIsland(.speechBegan(id, seconds: seconds))
            case .spoken, .ended: self?.onIsland(.speechEnded(id))
            }
            self?.conversation.heard(id, speech)
        }
        hands.onAim = { [pointer] in await pointer.aim(at: $0, $1, of: $2) }
        (tools.models, quick.models) = (self.models, self.models)
        memory.onHistory = { [hands, weak self] in
            hands.knowsHistory = true
            self?.models?.historyWasRead()
        }
        teacher.onChange = { [weak self] in self?.onChange() }
        hands.hidden.onChange = { [weak self] work, _ in self?.onIsland(.away(work?.app)) }
    }

    /// Nobody answers, which is no.
    static func noCard(_: Consent.Request) async -> Set<Int> { [] }

    /// What is open beyond the gate, for the island and the Now page.
    private func showAccess() {
        onIsland(.access(Island.Access(hands.openGrants, commands: hands.commandCount, isRunningOne: hands.isCommandRunning)))
    }

    /// The person turned their switch. Off ends what was allowed.
    func setMayAskForMore(_ on: Bool) {
        mayAskForMore = on
        defaults.set(on, forKey: Self.asksKey)
        if !on { hands.endConsent(.off) }
    }

    /// Why nothing may begin here through a shortcut or a link: a program outside was given more than usual, and what it
    /// runs would count as the person. Until that would have run out, whatever ends it sooner.
    var refusesWaysIn: Bool { hands.closesWaysIn }

    /// That conversation is over, and with it what was allowed in it.
    private func newTalk() {
        hands.endConsent(session: talk, isOutside: false, .conversation)
        talk = UUID().uuidString
    }

    static func claude(_ folder: URL, _ socket: String) -> any Brain {
        ClaudeCode(
            folder: folder.appending(path: "claude"),
            helper: Bundle.main.executableURL!.deletingLastPathComponent().appending(path: "skymac-mcp"), socket: socket)
    }

    /// What a rule makes of it, or nil if it is for the brain.
    func reads(_ request: String) -> QuickRequest? {
        guard let rule = QuickRules.read(request, apps: quick.apps.all) else { return nil }
        // While something runs, stop means Stop.
        if rule == .stop, current != nil || !side.running.isEmpty { return rule }
        // Claude asked them something just now, or they are showing it something. Then even "open Notes" is for Claude.
        if teacher.lesson != nil || asked.map({ $0.timeIntervalSinceNow > -Self.answerTime }) == true { return nil }
        return rule
    }

    /// Puts Claude Code's copies of the conversations away. Only the app's own journal brings one.
    var sessions: SessionFiles? {
        get { (brain as? ClaudeCode)?.sessions }
        set { (brain as? ClaudeCode)?.sessions = newValue }
    }

    /// The next request, if it comes soon, goes on with this conversation, which was just given back.
    /// False while a request runs.
    func resume(_ id: UUID) -> Bool {
        // Their own request never goes on with a conversation from outside.
        guard !isPersonBusy, !isFromOutside(id) else { return false }
        session = (id.uuidString.lowercased(), .now)
        // What was allowed before is not carried into it.
        newTalk()
        // It may have seen the history, so the gate treats it like one that did.
        hands.knowsHistory = true
        asked = nil
        return true
    }

    /// Forgets a conversation that was cleared or removed, and with it what Claude asked there.
    func forgetRemoved() async {
        guard let id = session?.id, await sessions?.isRemoved(id) == true, session?.id == id else { return }
        (session, asked) = (nil, nil)
        newTalk()
    }

    /// Seconds in which a request counts as the answer to Claude's question.
    static let answerTime = 120.0

    /// The person's "Bring it here": the work out of sight ends and they see the app.
    func bringHere() { hands.hidden.bringHere() }

    /// They turned that switch off.
    func stopWorkingOutOfSight() {
        for task in side.running { task.ending = .stopped }
        hands.hidden.switchedOff()
        hands.endTasks(why: "working out of sight was switched off")
    }

    /// They turned to skymac, and will soon ask for something.
    func listenUp() {
        quick.apps.refresh()
        voice.prepare()
    }

    /// The person's own new request also lifts a Stop. One that is still running is replaced.
    /// `front`: the app that was in front when they began to speak or type. `origin`: for the journal, if `typed` does not say it.
    func ask(
        _ request: String, speaking: Bool = true, typed: Bool = false, front: NSRunningApplication? = nil, origin: Journal.Entry.Origin? = nil
    ) {
        let origin = origin ?? (typed ? .typed : .spoken)
        let rule = reads(request)
        if rule == .stop { return stop() }
        // This touches nothing, so what runs goes on. While Claude listens, it would hear skymac.
        if let rule, let answer = QuickRules.answer(rule), isPersonBusy, !conversation.isOpen, !voice.isMuted {
            voice.say(answer)
            notes.answeredAtOnce(request, origin: origin, rule: rule)
            return
        }
        let interrupted = rule == nil || place != brain.place ? nil : current
        halt()
        if let interrupted { note("they broke off “\(interrupted.prefix(200))” before it was done.") }
        let id = hands.begin()
        conversation.begin(isTyped: typed)
        // Nor may this request's entry take the last one's conversation.
        brain.latestSession = nil
        notes.began(request, id: id, origin: origin, rule: rule, model: model)
        begin(request, id, on: rule == nil ? brain.place : QuickWork.place)
        voice.isMuted = !speaking
        if speaking { voice.prepare() }
        if rule.flatMap({ QuickRules.answer($0) }) == nil { voice.chime() }
        work = Task {
            if let rule, hands.request == id {
                let outcome = await quick.run(rule, said: request, in: front, for: id)
                guard hands.request == id else { return }
                if let outcome { return finish(request, id, outcome) }
                // There was nothing to act on, and nothing was done: as if there were no rule.
                notes.passedOn(id, model: model)
                begin(request, id, on: brain.place)
            }
            asked = nil
            models?.began(request)
            let text: String
            let ending: Island.Ending
            do {
                // skymac's own tools report themselves, with their end.
                let answer = try await self.answer(request, id) { [weak self] tool in
                    if !tool.hasPrefix("mcp__skymac__") { self?.onIsland(.tool(id: id, Island.Tool(tool, [:]))) }
                }
                text = answer.text
                notes.tokens(id, answer.tokens)
                ending = answer.isError ? .failed(.other) : .done(isSilent: ClaudeCode.isSilent(text))
            } catch {
                text = "That didn’t work. \(error.localizedDescription)"
                ending = .failed(Island.Failure(error))
            }
            guard hands.request == id else { return }
            notes.end(RequestNotes.ending(ending))
            models?.done()
            end()
            current = nil
            if case .done = ending, text.contains("?") { asked = .now }
            let speech = ClaudeCode.isSilent(text) ? nil : voice.say(text)
            onIsland(.ended(id: id, ending, speech: speech))
        }
    }

    private func begin(_ request: String, _ id: String, on place: String) {
        questions.who = place == QuickWork.place ? "skymac" : brain.place
        self.place = place
        onIsland(.began(id: id, text: request, place: place))
        current = request
    }

    /// For the journal.
    var model: String? { brain is ClaudeCode ? ClaudeCode.model : nil }

    /// Done here, or not. Claude is not asked to try again: something may have been done already.
    private func finish(_ request: String, _ id: String, _ outcome: QuickWork.Outcome) {
        notes.end(outcome.isDone ? .done : .failed)
        end()
        current = nil
        // The time is no news.
        if !outcome.isDone || !outcome.isSpoken { note("they asked “\(request)”, which skymac handled without you: \(outcome.note ?? outcome.says)") }
        let speech = outcome.isSpoken ? voice.say(outcome.says) : nil
        onIsland(.ended(id: id, outcome.isDone ? .done(isSilent: !outcome.isSpoken, says: outcome.says) : .failed(.said(outcome.says)), speech: speech))
    }

    /// For Claude's next request, so that "write a list in it" makes sense after "open Notes".
    func note(_ what: String) { meanwhile = meanwhile.suffix(4) + [(what, .now)] }

    /// For a check from a script, which waits for the answer.
    func answer(_ request: String, onTool: @escaping @MainActor (String) -> Void = { _ in }) async throws -> String {
        giveUpWaiting()
        endOutside(.replaced)
        let id = hands.begin()
        conversation.begin(isTyped: true)
        questions.who = brain.place
        defer { if hands.request == id { end() } }
        return try await answer(request, id, onTool).text
    }

    private func answer(_ request: String, _ id: String, _ onTool: @escaping @MainActor (String) -> Void) async throws -> Answer {
        await forgetRemoved()
        // It may have been replaced before it began.
        try hands.check(id)
        // A request soon after the last one goes on with the same conversation.
        let recent = session.flatMap { $0.used.timeIntervalSinceNow > -600 ? $0.id : nil }
        if recent == nil {
            hands.knowsHistory = false
            newTalk()
        }
        talkOver?.cancel()
        hands.join(talk)
        // Also if this fails: nothing stays open longer than the conversation could.
        defer { endTalkLater() }
        let news = meanwhile.filter { $0.when.timeIntervalSinceNow > -600 }.map(\.what)
        brain.isForOutside = false
        let sent = Date.now
        let answer = try await brain.run(Self.situation(teacher.lesson, news) + request, id: id, continuing: recent, skills: memory.skills.all(), onTool: onTool)
        // An old request must not bring its conversation back.
        if let session = answer.session, !answer.isError, hands.request == id { self.session = (session, .now) }
        // What happened while it ran, such as a task that ended, is still news.
        if !answer.isError, hands.request == id { meanwhile.removeAll { $0.when <= sent } }
        return answer
    }

    private func endTalkLater() {
        talkOver?.cancel()
        talkOver = Task { [weak self] in
            try? await Task.sleep(for: .seconds(600))
            // While another request runs, it says itself whether the conversation goes on.
            if !Task.isCancelled, let self, hands.request == nil { newTalk() }
        }
    }

    /// What Claude cannot know by itself: the time, what happened without it, and whether it is being shown something.
    static func situation(_ lesson: Teacher.Lesson?, _ meanwhile: [String] = [], now: Date = .now) -> String {
        var text = "[skymac: it is \(now.formatted(.dateTime.weekday(.wide))) \(MemoryTools.text(now))."
        if !meanwhile.isEmpty { text += " Since your last answer: \(meanwhile.joined(separator: " Then "))" }
        if let lesson { text += " They have been showing you \(lesson.name.map { "“\($0)”" } ?? "how to do something") since \(MemoryTools.text(lesson.start)). If they are done, call learn with finish." }
        return text + "]\n"
    }

    /// From the menu: starts to watch, or hands what was shown to Claude.
    func watch() {
        if teacher.lesson != nil { return ask("I’m done showing you. Make it a skill.") }
        // What they show must be theirs alone.
        giveUpWaiting()
        hands.endTasks(why: "the person is showing skymac something") { $0 }
        if let id = outside?.id {
            halt()
            onIsland(.ended(id: id, .stopped, speech: nil))
        }
        teacher.begin(nil)
        // An open microphone would hear this.
        conversation.stop()
        voice.say("I’m watching. Show me, then choose Finish Watching in the menu.")
    }

    /// Nothing is learned from what was shown.
    func stopWatching() {
        teacher.cancel()
        voice.quiet()
    }

    func stop() {
        // Stop ends what was allowed, also with nothing at work.
        hands.endConsent(.stopped)
        guard current != nil || outsideWaits != nil || !side.running.isEmpty else { return voice.quiet() }
        hands.stop()
        voice.say("Stopped.")
    }

    /// For when the person starts to talk.
    func quiet() { voice.quiet() }

    /// Settings' button: how the chosen voice sounds. Not while a microphone is or may soon be open, which would hear it.
    func sampleVoice() {
        guard !conversation.isOpen, conversation.panel?.isTaken() != true else { return }
        voice.sample("Hello. This is how I sound when I answer you.")
    }

    func close() {
        talkOver?.cancel()
        keeping?.cancel()
        hands.endConsent(.quit)
        hands.endCommandsNow()
        for task in side.running { task.ending = .quit }
        hands.endTasks(why: "skymac quit")
        halt(.quit)
        closeOutside()
        notes.flush()
        socket?.stop()
        socket = nil
    }

    /// Its card and pointer go with a request: Stop and Escape no longer reach them.
    func end() {
        hands.end()
        conversation.stop()
        // The card of a task beside is not this request's to take away.
        if !hands.isAskingBeside { dismiss() }
        pointer.hide()
    }

    private func halt(_ ending: Journal.Entry.Ending = .replaced) {
        giveUpWaiting()
        endOutside(ending)
        // Before its card goes, so that the card counts as taken away.
        notes.end(ending)
        models?.halt(ending == .stopped ? .stopped : .cancelled)
        end()
        work?.cancel()
        work = nil
        brain.stop()
        voice.quiet()
        if current != nil { current = nil }
    }
}

/// Counts the questions that are with the person. A second one is refused at once, while the first stays. While tasks run
/// beside, it waits for its turn instead.
@MainActor
final class Questions {
    /// Who wants to do what is asked about.
    var who = "Claude"
    var open = 0 { didSet { onChange(open > 0) } }
    /// The journal's card that waits to hear what became of Allow for This Task. Only one card offers it at a time.
    var forTask: Int?
    var onChange: (Bool) -> Void = { _ in }

    weak var hands: Hands?
    var hasTasks: Bool { hands?.tasksBeside.isEmpty == false }
    private var waiting: [(ticket: Int, task: String?)] = []
    private var tickets = 0

    func isQueued(_ task: String) -> Bool { waiting.contains { $0.task == task } }

    /// Returns once no card is up and those asked before have had theirs. False if the one who asks is over by then:
    /// its question is never shown. `task`: the id of a task beside, or nil for the request.
    func turn(for task: String?) async -> Bool {
        guard let hands, !waiting.isEmpty || open > 0 && hasTasks else { return true }
        let request = hands.request
        func holds() -> Bool { !Task.isCancelled && !hands.isStopped && (task.map { hands.isBeside($0) } ?? (hands.request == request)) }
        tickets += 1
        let ticket = tickets
        waiting.append((ticket, task))
        defer { waiting.removeAll { $0.ticket == ticket } }
        while open > 0 || waiting.first?.ticket != ticket {
            guard holds() else { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return holds()
    }
}
