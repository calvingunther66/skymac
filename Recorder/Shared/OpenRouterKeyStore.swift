import Foundation

/// The OpenRouter key in memory, and who may bring up macOS's question about it. The keychain comes in from outside, so tests need none.
final class OpenRouterKeyStore: @unchecked Sendable {
    typealias KeyRead = OpenRouterCredentialsManager.KeyRead

    struct Keychain: Sendable {
        /// macOS may ask the person first, and this waits for the answer.
        let ask: @Sendable (_ service: String) -> QuietKeychain.Answer
        /// Never brings up a question.
        let look: @Sendable (_ service: String) -> QuietKeychain.Answer
        /// Replaces skymac's own key, or deletes it.
        let write: @Sendable (_ key: String?) throws -> Void
    }

    static let service = OpenRouterCredentialsManager.keychainService
    /// The key that Retrace kept.
    static let earlierService = "io.retrace.app.openrouter"
    static let earlierKeyWaitsKey = "earlierOpenRouterKeyWaits"

    private let keychain: Keychain
    private let settings: UserDefaults
    /// One change of the saved key at a time.
    private let writing = NSLock()
    /// Guards everything below. Never held while macOS may ask.
    private let state = NSCondition()
    private var key: String?
    private var waitsForPerson = false
    /// Counts what the person saved and deleted, so that a read that began earlier cannot bring an old key back.
    private var changes = 0
    private var isAsking = false
    private var answers = 0
    private var lastAnswer = KeyRead.refused

    init(keychain: Keychain, settings: UserDefaults) { (self.keychain, self.settings) = (keychain, settings) }

    /// True if background work was refused the key and the person has not done anything about it yet.
    var needsPerson: Bool { state.withLock { waitsForPerson } }

    // MARK: - Reading

    /// For something the person just did. Whoever comes while macOS is asking waits for the same answer, so there is one question at a time.
    func read() -> KeyRead {
        state.lock()
        if key == nil, isAsking {
            let before = answers
            while key == nil, answers == before { state.wait() }
            defer { state.unlock() }
            return key.map(KeyRead.key) ?? lastAnswer
        }
        if let key {
            state.unlock()
            return .key(key)
        }
        isAsking = true
        let before = changes
        state.unlock()

        var found = Self.meaning(keychain.ask(Self.service))
        let isEarlier = found == .missing && earlierKeyWaits
        if isEarlier { found = Self.meaning(keychain.ask(Self.earlierService)) }
        found = takeOver(found, isEarlier: isEarlier, since: before)
        state.withLock {
            isAsking = false
            answers += 1
            lastAnswer = found
            state.broadcast()
        }
        return found
    }

    /// For work the person did not start. Once it was refused, the keychain is left alone until the person did something that read or saved the key.
    func readQuietly() -> KeyRead {
        let (known, before): (KeyRead?, Int) = state.withLock { (key.map(KeyRead.key) ?? (waitsForPerson ? .refused : nil), changes) }
        if let known { return known }
        let answer = keychain.look(Self.service)
        let found = Self.meaning(answer)
        let needsPerson = answer == .refused || (found == .missing && earlierKeyWaits)
        return state.withLock {
            guard changes == before, key == nil else { return current }
            if case .key(let new) = found { key = new }
            waitsForPerson = needsPerson
            return needsPerson ? .refused : found
        }
    }

    static func meaning(_ answer: QuietKeychain.Answer) -> KeyRead {
        switch answer {
        case .found(let data):
            guard let key = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else { return .missing }
            return .key(key)
        case .missing: return .missing
        case .refused, .notNow: return .refused
        }
    }

    /// What is known after a save or a delete. Only with `state` locked.
    private var current: KeyRead { key.map(KeyRead.key) ?? .missing }

    /// Keeps what a read found, unless the person saved or deleted the key while it ran.
    private func takeOver(_ found: KeyRead, isEarlier: Bool, since before: Int) -> KeyRead {
        writing.lock()
        defer { writing.unlock() }
        let outdated: KeyRead? = state.withLock {
            guard changes == before else { return current }
            if case .key(let new) = found { key = new }
            if found != .refused { waitsForPerson = false }
            return nil
        }
        if let outdated { return outdated }
        guard found != .refused else { return found }
        if isEarlier, case .key(let new) = found {
            do {
                try keychain.write(new)
                settings.set(true, forKey: OpenRouterCredentialsManager.hasKeyDefaultsKey)
            } catch {
                // It works for this run, and the next one tries again.
                Log.error("[OpenRouterKeyStore] The earlier key was not saved: \(error)", category: .app)
                settings.set(true, forKey: Self.earlierKeyWaitsKey)
                return found
            }
        }
        settings.removeObject(forKey: Self.earlierKeyWaitsKey)
        return found
    }

    // MARK: - The key that Retrace kept

    private var earlierKeyWaits: Bool { settings.bool(forKey: Self.earlierKeyWaitsKey) }

    /// Copies it if macOS allows that without asking. Otherwise it waits until the person needs a key and says yes, or saves another one.
    func adoptEarlierKey() {
        let before = state.withLock { changes }
        let own = readQuietly()
        if case .key = own { return }
        let earlier = Self.meaning(keychain.look(Self.earlierService))
        if earlier == .missing { return }
        if own == .missing, case .key = earlier {
            _ = takeOver(earlier, isEarlier: true, since: before)
        } else if state.withLock({ changes == before }) {
            settings.set(true, forKey: Self.earlierKeyWaitsKey)
        }
    }

    // MARK: - Saving

    /// Saves a key, or deletes it. It counts from now on, whatever is still being read.
    func save(_ new: String?) throws {
        writing.lock()
        defer { writing.unlock() }
        state.withLock { changes += 1 }
        let result = Result { try keychain.write(new) }
        state.withLock {
            // A key that could not be deleted is not used any more either.
            if case .failure = result, new != nil { return }
            key = new
            waitsForPerson = false
            state.broadcast()
        }
        try result.get()
        settings.removeObject(forKey: Self.earlierKeyWaitsKey)
    }
}
