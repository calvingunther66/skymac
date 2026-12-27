import Darwin
import Foundation

/// The owner's models, for the app: which were added, what each may do, and the sessions with the connected ones.
/// It knows nothing of the screen, the gate or the window. What it gets from a model is a wish and nothing more.
///
/// Its state belongs to one queue. Nothing on that queue waits for a model.
public final class ModelHub: @unchecked Sendable {
    public enum State: Sendable { case neverConnected, wantsIn, connected, notConnected }

    public struct Info: Identifiable, Sendable {
        public let id: String
        public let state: State
        /// The card to show: the one that waits for a yes, or else the one that was agreed to.
        public let card: ModelCard?
        /// For each job that skymac may give it, as agreed. Empty before that.
        public let settings: [ModelJob: JobSetting]
        /// What the model is started with, in SKYMAC_MODEL.
        public let file: URL
    }

    /// Why skymac ends the sessions.
    public enum CloseReason: String, Sendable { case finished, cancelled, stopped }

    private let store: Store
    private let timing: Timing
    private let changed: @Sendable () -> Void
    let queue = DispatchQueue(label: "skymac.models")
    private var entries: [String: Store.Entry]
    private var keys: [String: String]
    private var listener: Listener?
    private var connections: [ObjectIdentifier: Connection] = [:]
    private let connected = Desk.Connected()
    /// What `compared.jsonl` adds up to, once it has been read. The window asks often.
    private var tallied: [String: [ModelJob: Tally]]?

    /// `folder` is the app's support folder. The socket is only open while at least one model was added.
    /// `onChange` is called away from the caller when a model or its state changed.
    public convenience init(folder: URL, onChange: @escaping @Sendable () -> Void = {}) {
        self.init(folder: folder, timing: Timing(), onChange: onChange)
    }

    init(folder: URL, timing: Timing, onChange: @escaping @Sendable () -> Void = {}) {
        (store, self.timing, changed) = (Store(folder: folder), timing, onChange)
        (entries, keys) = store.load()
        queue.sync { try? listen() }
    }

    // MARK: The models

    public func models() -> [Info] {
        queue.sync {
            entries.sorted { $0.key < $1.key }.map { id, entry in
                let state: State =
                    entry.asked != nil ? .wantsIn : connected.ids.contains(id) ? .connected : entry.hasConnected ? .notConnected : .neverConnected
                let settings = Dictionary(uniqueKeysWithValues: entry.settings.compactMap { key, value in ModelJob(rawValue: key).map { ($0, value) } })
                return Info(id: id, state: state, card: entry.asked ?? entry.card, settings: settings, file: store.file(id))
            }
        }
    }

    /// Makes its key and its file, and returns the file.
    @discardableResult
    public func add(_ id: String) throws -> URL {
        try queue.sync {
            guard ModelCard.isID(id) else { throw ModelError.badID }
            guard entries[id] == nil else { throw ModelError.exists }
            try listen(evenIfEmpty: true)
            do {
                let key = Store.newKey()
                try store.make(id, key: key)
                try store.save(entries.merging([id: Store.Entry()]) { _, new in new })
                (entries[id], keys[id]) = (Store.Entry(), key)
            } catch {
                store.delete(id)
                closeIfUnused()
                throw error
            }
            notify()
            return store.file(id)
        }
    }

    /// Ends its connection and deletes its file and what was agreed to.
    public func remove(_ id: String) throws {
        try queue.sync {
            guard entries[id] != nil else { throw ModelError.unknown }
            drop(id)
            store.delete(id)
            store.compared.forget(id)
            tallied?[id] = nil
            (entries[id], keys[id]) = (nil, nil)
            closeIfUnused()
            try store.save(entries)
            notify()
        }
    }

    /// The owner's yes to the card that they were shown. Each job starts at Compare only. The caller sees to it that a person said it.
    public func agree(_ id: String, to card: ModelCard) throws {
        try queue.sync {
            guard var entry = entries[id] else { throw ModelError.unknown }
            guard entry.asked == card else { throw ModelError.cardChanged }
            (entry.card, entry.asked) = (card, nil)
            entry.settings = Dictionary(uniqueKeysWithValues: card.usable.map { ($0.rawValue, .compare) })
            try store.save(entries.merging([id: entry]) { _, new in new })
            entries[id] = entry
            // A connection with the earlier card ends.
            drop(id)
            notify()
        }
    }

    /// Use for one model takes it from any other, which goes on comparing.
    public func set(_ setting: JobSetting, for job: ModelJob, of id: String) throws {
        try queue.sync {
            guard let entry = entries[id] else { throw ModelError.unknown }
            guard entry.settings[job.rawValue] != nil, job.settings.contains(setting) else { throw ModelError.notOffered }
            var new = entries
            if setting == .use {
                for other in new.keys where new[other]?.settings[job.rawValue] == .use { new[other]?.settings[job.rawValue] = .compare }
            }
            new[id]?.settings[job.rawValue] = setting
            try store.save(new)
            entries = new
            for connection in connections.values where connection.desk.id == id {
                connection.desk.jobs = jobs(id)
                if setting == .off {
                    for live in connection.sessions.values where live.job == job { end(connection, live.id, "cancelled") }
                }
            }
            notify()
        }
    }

    /// Reset All: no model is used any more. They stay added and go on comparing.
    public func stopUsing() {
        queue.sync {
            var new = entries
            for id in new.keys { for (job, setting) in new[id]?.settings ?? [:] where setting == .use { new[id]?.settings[job] = .compare } }
            entries = new
            try? store.save(new)
            notify()
        }
    }

    /// Delete All Data: every model, its file, what was agreed to and what was compared.
    public func deleteEverything() {
        stop()
        queue.sync {
            (entries, keys, tallied) = ([:], [:], nil)
            try? FileManager.default.removeItem(at: store.models)
            notify()
        }
    }

    // MARK: Comparing

    /// Kept only for a model that is still added.
    public func record(_ comparison: Comparison) {
        queue.async { [self] in
            guard entries[comparison.model] != nil else { return }
            // When the file starts anew, the oldest ones are gone, and it is read again.
            if store.compared.add(comparison) { tallied = nil } else { tallied?[comparison.model, default: [:]][comparison.job, default: Tally()].add(comparison.same) }
        }
    }

    public func comparisons() -> [String: [ModelJob: Tally]] {
        queue.sync {
            let found = tallied ?? store.compared.tallies()
            tallied = found
            return found
        }
    }

    /// The connected model that the owner lets do this job, if any.
    public func model(using job: ModelJob) -> String? { queue.sync { connectedModels(job, .use).first } }

    /// The connected models that only compare.
    public func models(comparing job: ModelJob) -> [String] { queue.sync { connectedModels(job, .compare) } }

    private func connectedModels(_ job: ModelJob, _ setting: JobSetting) -> [String] {
        connected.ids.filter { entries[$0]?.settings[job.rawValue] == setting }.sorted()
    }

    private func jobs(_ id: String) -> Set<ModelJob> {
        Set((entries[id]?.settings ?? [:]).filter { $0.value != .off }.compactMap { ModelJob(rawValue: $0.key) })
    }

    // MARK: Sessions

    /// Which of `screen.options` is meant by `goal`. Cancelling the task closes the session at once.
    public func choose(_ id: String, goal: String, screen: ModelScreen, timeLimit: Double = 5) async -> ModelAnswer {
        let asked = Asked()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.async {
                    guard !asked.isCancelled, screen.options != nil, let (connection, live) = self.open(id, .choose, goal, timeLimit) else {
                        return continuation.resume(returning: .noAnswer)
                    }
                    live.answer = { continuation.resume(returning: $0) }
                    asked.session = (connection, live.id)
                    self.show(connection, live.id, screen)
                }
            }
        } onCancel: {
            queue.async {
                asked.isCancelled = true
                if let (connection, session) = asked.session { self.end(connection, session, "cancelled") }
            }
        }
    }

    /// A session for one request, which gets screens as they come. Nil if this model cannot have one now.
    public func plan(_ id: String, goal: String, timeLimit: Double = 120) -> PlanSession? {
        queue.sync { open(id, .plan, goal, timeLimit).map { PlanSession(hub: self, connection: $0.0, live: $0.1) } }
    }

    /// Stop, a newer request or the end of one: no session goes on, and no answer counts.
    public func closeSessions(_ reason: CloseReason) {
        queue.sync {
            for connection in connections.values {
                for session in Array(connection.sessions.keys) { end(connection, session, reason.rawValue) }
            }
        }
    }

    private func open(_ id: String, _ job: ModelJob, _ goal: String, _ timeLimit: Double) -> (Connection, Live)? {
        guard jobs(id).contains(job), timeLimit > 0, timeLimit.isFinite,
            let connection = connections.values.first(where: { $0.desk.id == id && !$0.isDeaf })
        else { return nil }
        connection.counter += 1
        let live = Live(id: "s\(connection.counter)", job: job)
        let message: JSON = ["type": "open", "session": .string(live.id), "job": .string(job.rawValue), "goal": .string(goal), "time_limit": .double(timeLimit)]
        let line: Data
        do {
            line = try Messages.write(message)
            try connection.desk.sent(message)
        } catch {
            return nil
        }
        connection.sessions[live.id] = live
        send(connection, .line(line))
        queue.asyncAfter(deadline: .now() + timeLimit) { [weak self, weak connection] in
            if let self, let connection { self.end(connection, live.id, "time_limit") }
        }
        return (connection, live)
    }

    func show(_ connection: Connection, _ session: String, _ screen: ModelScreen) {
        guard let live = connection.sessions[session] else { return }
        live.proposal = nil
        connection.screens.removeAll { $0.session == session }
        connection.screens.append((session, screen))
        connection.wake.signal()
    }

    /// Every session ends with one `close`, also after an answer.
    func end(_ connection: Connection, _ session: String, _ reason: String) {
        guard let live = connection.sessions.removeValue(forKey: session) else { return }
        connection.screens.removeAll { $0.session == session }
        let message: JSON = ["type": "close", "session": .string(session), "reason": .string(reason)]
        _ = try? connection.desk.sent(message)
        if let line = try? Messages.write(message) { send(connection, .line(line)) }
        live.isOpen = false
        live.finish(.noAnswer)
    }

    // MARK: Connections

    private func listen(evenIfEmpty: Bool = false) throws {
        guard listener == nil, evenIfEmpty || !entries.isEmpty else { return }
        listener = try Listener(path: store.socket.path) { [weak self] descriptor in
            if let self { self.accept(descriptor) } else { Darwin.close(descriptor) }
        }
    }

    private func closeIfUnused() {
        guard entries.isEmpty, let listener else { return }
        listener.stop()
        self.listener = nil
        for connection in Array(connections.values) { hangUp(connection) }
    }

    /// Closes the socket and every connection.
    public func stop() {
        queue.sync {
            listener?.stop()
            listener = nil
            for connection in Array(connections.values) { hangUp(connection) }
        }
    }

    private func accept(_ descriptor: Int32) {
        queue.async { [self] in
            // At most 4 may be open without a welcome.
            guard listener != nil, connections.values.filter({ !$0.isWelcome }).count < 4 else {
                Darwin.close(descriptor)
                return
            }
            let desk = Desk(
                choice: { [unowned self] id in
                    entries[id].map { Desk.Choice(key: keys[id] ?? "", card: $0.card, jobs: jobs(id)) }
                }, connected: connected)
            let connection = Connection(descriptor, desk: desk, timing: timing)
            connections[ObjectIdentifier(connection)] = connection
            queue.asyncAfter(deadline: .now() + timing.hello) { [weak self, weak connection] in
                if let self, let connection, !connection.isWelcome, !connection.isDeaf { self.hangUp(connection) }
            }
            Thread.detachNewThread { self.writing(connection) }
            Thread.detachNewThread { self.reading(connection) }
        }
    }

    private func reading(_ connection: Connection) {
        connection.read { line in
            // Read here, so that a long line holds up no one.
            let parsed = Desk.parse(line)
            queue.sync { take(connection, parsed) }
        }
        queue.sync { lost(connection) }
        connection.written.wait()
        Darwin.close(connection.descriptor)
    }

    private func writing(_ connection: Connection) {
        defer { connection.written.signal() }
        while true {
            connection.wake.wait()
            let (next, isGone) = queue.sync { (self.next(connection), connection.isGone) }
            if isGone { return }
            switch next {
            case nil: continue
            case .line(let data) where connection.write(data): continue
            default:
                connection.shut()
                return
            }
        }
    }

    /// What goes out now. A screen gets its number and its results here, when it really goes.
    private func next(_ connection: Connection) -> Connection.Out? {
        if !connection.out.isEmpty { return connection.out.removeFirst() }
        guard !connection.screens.isEmpty else { return nil }
        let (session, screen) = connection.screens.removeFirst()
        guard let live = connection.sessions[session], let state = connection.desk.sessions[session], !state.over else { return nil }
        let message = screen.message(session: session, n: state.shown + 1, at: ProcessInfo.processInfo.systemUptime - live.opened, results: state.owed)
        do {
            try Messages.check(message, from: .skymac)
            let line = try Messages.write(message)
            try connection.desk.sent(message)
            live.sent = (state.shown + 1, ProcessInfo.processInfo.systemUptime)
            return .line(line)
        } catch {
            // A screen that may not be sent ends the question.
            end(connection, live.id, "cancelled")
            return nil
        }
    }

    private func send(_ connection: Connection, _ out: Connection.Out) {
        connection.out.append(out)
        connection.wake.signal()
    }

    private func take(_ connection: Connection, _ parsed: (message: JSON?, bad: Messages.Bad?)) {
        guard !connection.isDeaf, !connection.isGone else { return }
        let ruling = connection.desk.take(parsed)
        let live = ruling.message?["session"]?.string.flatMap { connection.sessions[$0] }

        if ruling.what == "welcome", let id = connection.desk.id {
            connection.isWelcome = true
            entries[id]?.hasConnected = true
            entries[id]?.asked = nil
            try? store.save(entries)
            let jobs = connection.desk.jobs.map(\.rawValue).sorted().map(JSON.string)
            if let line = try? Messages.write(["type": "welcome", "version": .int(Messages.version), "jobs": .array(jobs)]) { send(connection, .line(line)) }
            notify()
        }
        // Only a right key gets as far as the card.
        if ruling.code == "card", let card = ModelCard(ruling.message?["card"]), entries[card.id] != nil, entries[card.id]?.asked != card {
            entries[card.id]?.asked = card
            try? store.save(entries)
            notify()
        }
        if let code = ruling.code {
            var fields: [String: JSON] = ["type": "error", "code": .string(code), "message": .string(String(ruling.why.prefix(500)))]
            if let live { fields["session"] = .string(live.id) }
            let line = try? Messages.write(.object(fields))
            if !connection.isWelcome {
                // Late, so that a program in a loop cannot use up skymac's files.
                connection.isDeaf = true
                queue.asyncAfter(deadline: .now() + timing.refusal) { [self] in
                    if let line { send(connection, .line(line)) }
                    send(connection, .hangUp)
                }
                return
            }
            if let line { send(connection, .line(line)) }
        }
        if let live, ruling.what != "drop", ruling.code == nil, let output = ruling.message { took(connection, live, ruling, output) }
        if let live, let reason = ruling.close { end(connection, live.id, reason) }
        if ruling.hangUp {
            connection.isDeaf = true
            send(connection, .hangUp)
        }
    }

    /// An output that the desk let through.
    private func took(_ connection: Connection, _ live: Live, _ ruling: Desk.Ruling, _ output: JSON) {
        switch live.job {
        case .choose where ruling.what == "take":
            var pick = output["pick"]?.string
            if let scores = output["scores"]?.object, let best = scores.values.compactMap(\.number).max() {
                // Two that are equally high are no answer.
                let top = scores.filter { $0.value.number == best }.keys
                pick = top.count == 1 ? top.first : nil
            }
            live.finish(pick.map { $0 == Messages.none ? .none : .pick($0) } ?? .noAnswer)
        case .plan:
            // Of the last screen only, and the first one for it: that is what is set beside the next step.
            if let step = ModelStep(output), output["seen"]?.int == live.sent.n, live.proposal == nil, !connection.screens.contains(where: { $0.session == live.id }) {
                live.proposal = ModelProposal(step: step, seconds: ProcessInfo.processInfo.systemUptime - live.sent.time)
            }
            // Nothing was done. The result goes with the next screen, not at once: a model that answers every screen would otherwise
            // go round in circles, and 50 steps in a row that were not done end a session.
            if ruling.what == "take", output["propose"] != nil, let n = output["n"]?.int {
                let became = connection.desk.became(live.id, n, "skipped")
                if let reason = became.close { end(connection, live.id, reason) }
            }
        default: break
        }
    }

    private func lost(_ connection: Connection) {
        guard !connection.isGone else { return }
        connection.isGone = true
        for live in connection.sessions.values {
            live.isOpen = false
            live.finish(.noAnswer)
        }
        (connection.sessions, connection.screens, connection.out) = ([:], [], [])
        connection.desk.gone()
        connections[ObjectIdentifier(connection)] = nil
        connection.wake.signal()
        if connection.isWelcome { notify() }
    }

    private func hangUp(_ connection: Connection) {
        connection.shut()
        lost(connection)
    }

    private func drop(_ id: String) {
        for connection in Array(connections.values) where connection.desk.id == id { hangUp(connection) }
    }

    private func notify() { DispatchQueue.global().async(execute: changed) }
}

/// A session as the hub keeps it. Only on the hub's queue.
final class Live: @unchecked Sendable {
    let id: String
    let job: ModelJob
    let opened = ProcessInfo.processInfo.systemUptime
    var isOpen = true
    var answer: ((ModelAnswer) -> Void)?
    var proposal: ModelProposal?
    /// The number of the last screen that went out, and when it did.
    var sent = (n: 0, time: 0.0)

    init(id: String, job: ModelJob) { (self.id, self.job) = (id, job) }

    func finish(_ with: ModelAnswer) {
        answer?(with)
        answer = nil
    }
}

private final class Asked: @unchecked Sendable {
    var isCancelled = false
    var session: (Connection, String)?
}

/// The screens of one request, shown to one model, which acts on nothing.
public final class PlanSession: Sendable {
    private let hub: ModelHub
    private let connection: Connection
    private let live: Live

    init(hub: ModelHub, connection: Connection, live: Live) {
        (self.hub, self.connection, self.live) = (hub, connection, live)
    }

    public var isOpen: Bool { hub.queue.sync { live.isOpen } }

    /// Never waits. A screen that has not gone out yet is replaced by the newer one.
    public func show(_ screen: ModelScreen) {
        hub.queue.async { [self] in
            var screen = screen
            screen.options = nil
            hub.show(connection, live.id, screen)
        }
    }

    /// What the model has proposed for the last screen so far, once. Never waits.
    public func takeProposal() -> ModelProposal? {
        hub.queue.sync {
            defer { live.proposal = nil }
            return live.proposal
        }
    }

    public func close(_ reason: ModelHub.CloseReason = .finished) {
        hub.queue.async { [self] in hub.end(connection, live.id, reason.rawValue) }
    }
}
