import AppKit
import CryptoKit
import LocalAuthentication
import Observation
import Recorder
import Security

/// What one request said and did, by name. It is only ever kept sealed.
struct Details: Codable, Sendable, Equatable {
    struct Step: Codable, Sendable, Equatable {
        var kind: String
        var name: String?
        var app: String?
    }
    var words: String
    var steps: [Step]
    /// What was asked for beyond the gate, in full.
    var access: [String]? = nil
    /// Each command with what it printed.
    var commands: [String]? = nil
}

/// Asks the person to prove that they are there. A test puts its own in this place.
@MainActor
protocol Authenticator {
    /// True if they did. `context` is new for each question, and invalidating it takes the question away.
    func authenticate(_ context: LAContext, reason: String) async -> Bool
}

/// Touch ID, or the Mac's password.
struct TouchIDOrPassword: Authenticator {
    func authenticate(_ context: LAContext, reason: String) async -> Bool {
        guard let access = try? EnclaveKeys.access(locked: true) else { return false }
        return await withCheckedContinuation { done in
            context.evaluateAccessControl(access, operation: .useKeyKeyExchange, localizedReason: reason) { yes, _ in done.resume(returning: yes) }
        }
    }
}

/// Where the two keys come from. `data` is what is kept in a file.
protocol DetailKeys: Sendable {
    var isAvailable: Bool { get }
    /// `locked`: using the private half takes Touch ID or the password.
    func make(locked: Bool) throws -> (data: Data, publicKey: P256.KeyAgreement.PublicKey)
    func publicKey(_ data: Data) throws -> P256.KeyAgreement.PublicKey
    func open(_ box: Data, secret: Data, with data: Data, context: LAContext) throws -> Data
}

private let suite = HPKE.Ciphersuite.P256_SHA256_AES_GCM_256
private let info = Data("skymac activity details".utf8)

/// Keys that never leave the Secure Enclave. No keychain item, so never a keychain prompt.
struct EnclaveKeys: DetailKeys {
    static func access(locked: Bool) throws -> SecAccessControl {
        var error: Unmanaged<CFError>?
        let flags: SecAccessControlCreateFlags = locked ? [.privateKeyUsage, .userPresence] : [.privateKeyUsage]
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, flags, &error) else {
            throw error!.takeRetainedValue() as Error
        }
        return access
    }

    var isAvailable: Bool { SecureEnclave.isAvailable }

    func make(locked: Bool) throws -> (data: Data, publicKey: P256.KeyAgreement.PublicKey) {
        let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: Self.access(locked: locked))
        return (key.dataRepresentation, key.publicKey)
    }

    func publicKey(_ data: Data) throws -> P256.KeyAgreement.PublicKey {
        try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: data).publicKey
    }

    func open(_ box: Data, secret: Data, with data: Data, context: LAContext) throws -> Data {
        let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: data, authenticationContext: context)
        var recipient = try HPKE.Recipient(privateKey: key, ciphersuite: suite, info: info, encapsulatedKey: secret)
        return try recipient.open(box)
    }
}

/// Keys in plain memory, for tests and pictures. They protect nothing.
struct SoftKeys: DetailKeys {
    var isAvailable: Bool { true }

    func make(locked _: Bool) throws -> (data: Data, publicKey: P256.KeyAgreement.PublicKey) {
        let key = P256.KeyAgreement.PrivateKey()
        return (key.rawRepresentation, key.publicKey)
    }

    func publicKey(_ data: Data) throws -> P256.KeyAgreement.PublicKey { try P256.KeyAgreement.PrivateKey(rawRepresentation: data).publicKey }

    func open(_ box: Data, secret: Data, with data: Data, context _: LAContext) throws -> Data {
        let key = try P256.KeyAgreement.PrivateKey(rawRepresentation: data)
        var recipient = try HPKE.Recipient(privateKey: key, ciphersuite: suite, info: info, encapsulatedKey: secret)
        return try recipient.open(box)
    }
}

/// The lock on the details of past requests.
///
/// There are two keys. Details sealed to the locked one open only after Touch ID or the password, once for a visit.
/// Those sealed to the open one open without, and there are such only while the person's switch is on.
@MainActor @Observable
final class DetailLock {
    static let showsFreelyKey = "showsActivityDetails"

    enum State: Equatable { case locked, asking, open, unavailable }

    private(set) var state: State
    private(set) var showsFreely: Bool

    @ObservationIgnored private let folder: URL?
    @ObservationIgnored private let authenticator: any Authenticator
    @ObservationIgnored private let keys: any DetailKeys
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let lifetime: Duration
    /// The keys, when there is no folder.
    @ObservationIgnored private var memory: [Journal.Entry.Sealed.Key: Data] = [:]
    /// The question that is open, and the answer that counts for this visit.
    @ObservationIgnored private var asking: LAContext?
    @ObservationIgnored private var context: LAContext?
    /// Goes up with every question and every lock, so that a late answer counts for nothing.
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var timer: Task<Void, Never>?
    /// What was opened. It goes when the lock closes.
    @ObservationIgnored private var opened: [UUID: (sealed: Journal.Entry.Sealed, details: Details)] = [:]
    @ObservationIgnored private var observers: [(NotificationCenter, any NSObjectProtocol)] = []
    /// Whether skymac is in front. A test says it itself.
    @ObservationIgnored private let isFront: @MainActor () -> Bool
    /// The front was lost while the question was up.
    @ObservationIgnored private var wasLeft = false

    /// `folder` nil: throwaway keys, for tests. The window calls `lock` when the page is left, or it closes or hides.
    /// The other ends of a visit are watched here.
    init(
        folder: URL?, authenticator: any Authenticator = TouchIDOrPassword(), keys: (any DetailKeys)? = nil,
        defaults: UserDefaults = .standard, lifetime: Duration = .seconds(120),
        workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
        everywhere: NotificationCenter = DistributedNotificationCenter.default(), app: NotificationCenter = .default,
        isFront: @escaping @MainActor () -> Bool = { NSApplication.shared.isActive }
    ) {
        self.isFront = isFront
        let keys: any DetailKeys = keys ?? (folder == nil ? SoftKeys() as any DetailKeys : EnclaveKeys())
        (self.folder, self.authenticator, self.keys, self.defaults, self.lifetime) = (folder, authenticator, keys, defaults, lifetime)
        // The stored switch alone opens nothing. The open key is only made after Touch ID or the password.
        let isFree = folder.map { FileManager.default.fileExists(atPath: $0.appending(path: Self.file(.open)).path) } == true
            && defaults.bool(forKey: Self.showsFreelyKey)
        showsFreely = isFree
        state = !keys.isAvailable ? .unavailable : isFree ? .open : .locked
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            watch(workspace, name) { $0.lock() }
        }
        watch(everywhere, Notification.Name("com.apple.screenIsLocked")) { $0.lock() }
        // The question itself can take the front, so then it is only noted, and looked at after the answer.
        watch(app, NSApplication.didResignActiveNotification) { if $0.state == .asking { $0.wasLeft = true } else { $0.lock() } }
    }

    isolated deinit {
        timer?.cancel()
        for (center, observer) in observers { center.removeObserver(observer) }
    }

    private func watch(_ center: NotificationCenter, _ name: Notification.Name, _ then: @escaping @MainActor (DetailLock) -> Void) {
        let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { then(self) } }
        }
        observers.append((center, observer))
    }

    /// For the window that shows details: screen captures, and so the history, leave it out. See `CGWindowListCapture`.
    static func keepOutOfHistory(_ window: NSWindow, _ isOut: Bool) {
        window.sharingType = isOut ? .none : .readOnly
        RecorderHost.showsPrivateWindow(isOut)
    }

    // MARK: Asking

    /// Asks the person, every time it is called while locked. Only for their own click.
    func unlock() async -> Bool {
        switch state {
        case .open: return true
        case .asking, .unavailable: return false
        case .locked: break
        }
        guard let answer = await ask("show the details of past requests") else { return false }
        context = answer
        state = .open
        timer = Task { [weak self, lifetime] in
            try? await Task.sleep(for: lifetime)
            if !Task.isCancelled { self?.lock() }
        }
        return true
    }

    /// Before a conversation is given back: with the switch off it asks again, also in a visit that is open.
    func unlockAnew() async -> Bool {
        if state == .open, !showsFreely { lock() }
        return await unlock()
    }

    /// For a program outside skymac, which brings no click of theirs: it always asks, also with the switch on.
    /// `reason` says who asks. `lock` after use.
    func unlockForOutside(_ reason: String) async -> Bool {
        guard state == .locked || state == .open else { return false }
        guard let answer = await ask(reason) else {
            // With the switch on it is open again. A question that came after this one stays.
            if state == .locked { lock() }
            return false
        }
        context = answer
        state = .open
        return true
    }

    /// Before the switch is turned on. Nil if they said no. What it returns opens locked details, this once.
    func askToShowFreely() async -> LAContext? {
        guard state == .locked || state == .open else { return nil }
        let answer = await ask("let the details of past requests be read without asking")
        if answer != nil { state = .locked }
        return answer
    }

    private func ask(_ reason: String) async -> LAContext? {
        close()
        let question = LAContext()
        (asking, state, wasLeft) = (question, .asking, false)
        let mine = turn
        let yes = await authenticator.authenticate(question, reason: reason)
        // Locked meanwhile.
        guard mine == turn else { return nil }
        if yes, wasLeft {
            // The front comes back a moment after the question closes, unless they went to another app.
            for _ in 0..<20 where !isFront() { try? await Task.sleep(for: .milliseconds(50)) }
            guard mine == turn else { return nil }
            guard isFront() else {
                lock()
                return nil
            }
        }
        asking = nil
        guard yes else {
            question.invalidate()
            state = .locked
            return nil
        }
        // One question was enough. Nothing later may bring up another.
        question.interactionNotAllowed = true
        return question
    }

    func lock() {
        close()
        if state != .unavailable { state = showsFreely ? .open : .locked }
    }

    private func close() {
        turn += 1
        timer?.cancel()
        timer = nil
        asking?.invalidate()
        context?.invalidate()
        (asking, context, opened) = (nil, nil, [:])
    }

    // MARK: Sealing and opening

    /// Needs no question.
    func seal(_ details: Details) throws -> Journal.Entry.Sealed {
        var details = details
        details.words = Journal.line(details.words)
        details.steps = Array(details.steps.prefix(200))
        details.access = details.access.map { $0.prefix(50).map(Journal.line) }
        return try box(JSONEncoder().encode(details), showsFreely ? .open : .locked)
    }

    /// Nil unless open, or if it cannot be read on this Mac.
    func details(of entry: Journal.Entry) -> Details? {
        guard state == .open, let sealed = entry.sealed else { return nil }
        if let known = opened[entry.id], known.sealed == sealed { return known.details }
        guard let plain = read(sealed, context), let details = try? JSONDecoder().decode(Details.self, from: plain) else { return nil }
        opened[entry.id] = (sealed, details)
        return details
    }

    /// The small key of a kept conversation, sealed like the details. Needs no question.
    func seal(_ data: Data) throws -> Journal.Entry.Sealed { try box(data, showsFreely ? .open : .locked) }

    /// Nil unless open.
    func open(_ sealed: Journal.Entry.Sealed) -> Data? { state == .open ? read(sealed, context) : nil }

    /// The same details for the other key. Nil if they cannot be opened or sealed.
    func reseal(_ sealed: Journal.Entry.Sealed, to key: Journal.Entry.Sealed.Key, with context: LAContext?) -> Journal.Entry.Sealed? {
        read(sealed, context).flatMap { try? box($0, key) }
    }

    /// The same as `reseal`, for away from the main actor: many details take the Secure Enclave seconds. Makes the
    /// target key if it is missing, so only ask with something to reseal. Nil if there can be no such key.
    func resealer(to key: Journal.Entry.Sealed.Key, with context: LAContext?) -> (@Sendable ([Journal.Entry.Sealed]) -> [Journal.Entry.Sealed?])? {
        guard let target = try? publicKey(key) else { return nil }
        let data = [Journal.Entry.Sealed.Key.locked: every(.locked), .open: every(.open)]
        let keys = keys
        // LAContext may be used from any thread, and only one batch runs at a time.
        nonisolated(unsafe) let answer = context
        return { many in
            many.map { sealed in
                let asker: LAContext
                if sealed.key == .locked {
                    guard let answer else { return nil }
                    asker = answer
                } else {
                    asker = LAContext()
                    asker.interactionNotAllowed = true
                }
                guard let plain = (data[sealed.key] ?? []).lazy.compactMap({ try? keys.open(sealed.box, secret: sealed.secret, with: $0, context: asker) }).first,
                      var sender = try? HPKE.Sender(recipientKey: target, ciphersuite: suite, info: info),
                      let box = try? sender.seal(plain)
                else { return nil }
                return Journal.Entry.Sealed(key: key, secret: sender.encapsulatedKey, box: box)
            }
        }
    }

    private func box(_ plain: Data, _ key: Journal.Entry.Sealed.Key) throws -> Journal.Entry.Sealed {
        do {
            var sender = try HPKE.Sender(recipientKey: publicKey(key), ciphersuite: suite, info: info)
            let box = try sender.seal(plain)
            if state == .unavailable { state = showsFreely ? .open : .locked }
            return Journal.Entry.Sealed(key: key, secret: sender.encapsulatedKey, box: box)
        } catch {
            close()
            state = .unavailable
            throw error
        }
    }

    /// Never asks. A locked one needs the person's answer.
    private func read(_ sealed: Journal.Entry.Sealed, _ answer: LAContext?) -> Data? {
        let context: LAContext
        if sealed.key == .locked {
            guard let answer else { return nil }
            context = answer
        } else {
            context = LAContext()
            context.interactionNotAllowed = true
        }
        return every(sealed.key).lazy.compactMap { try? self.keys.open(sealed.box, secret: sealed.secret, with: $0, context: context) }.first
    }

    // MARK: Keys

    private static func file(_ key: Journal.Entry.Sealed.Key) -> String { "details-\(key.rawValue).key" }

    /// The files of one kind of key: the one in use, then those set aside.
    private func files(_ key: Journal.Entry.Sealed.Key) -> [URL] {
        guard let folder else { return [] }
        let name = Self.file(key)
        let found = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return found.filter { $0 == name || $0.hasPrefix(name + ".old-") }.sorted().map { folder.appending(path: $0) }
    }

    private func every(_ key: Journal.Entry.Sealed.Key) -> [Data] {
        if folder == nil { return memory[key].map { [$0] } ?? [] }
        return files(key).compactMap { try? Data(contentsOf: $0) }
    }

    /// The key that is there, or a new one if it is missing or broken. One that cannot be used is set aside and not
    /// written over: it may only have failed this once, and then what is sealed to it opens again. One that cannot
    /// be read is left as it is, and nothing is sealed.
    private func publicKey(_ key: Journal.Entry.Sealed.Key) throws -> P256.KeyAgreement.PublicKey {
        guard let folder else {
            if let data = memory[key], let found = try? keys.publicKey(data) { return found }
            let new = try keys.make(locked: key == .locked)
            memory[key] = new.data
            return new.publicKey
        }
        let file = folder.appending(path: Self.file(key))
        let isThere = FileManager.default.fileExists(atPath: file.path)
        if isThere, let found = try? keys.publicKey(Data(contentsOf: file)) { return found }
        // Throws if it is there and cannot be read.
        if isThere { _ = try Data(contentsOf: file) }
        let new = try keys.make(locked: key == .locked)
        if isThere { try FileManager.default.moveItem(at: file, to: folder.appending(path: "\(Self.file(key)).old-\(UUID().uuidString)")) }
        try Journal.write(new.data, to: file)
        return new.publicKey
    }

    // MARK: For the journal

    /// Stores the switch. Turning it on only after `askToShowFreely`. False if no key could be made.
    func keepShowing(_ on: Bool) -> Bool {
        if on, (try? publicKey(.open)) == nil { return false }
        defaults.set(on, forKey: Self.showsFreelyKey)
        showsFreely = on
        lock()
        return true
    }

    func holds(_ key: Journal.Entry.Sealed.Key) -> Bool { !every(key).isEmpty }

    /// Removes a key, and those set aside. Only once nothing is sealed to it: no entry and no kept conversation.
    func forget(_ key: Journal.Entry.Sealed.Key) {
        memory[key] = nil
        for file in files(key) { try? FileManager.default.removeItem(at: file) }
    }
}

extension DetailLock: SessionSeal {}
