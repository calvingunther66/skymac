import XCTest
@testable import RecorderShared

/// Who may ask for the key, and what an answer means. The keychain here is made up: none of these reads the real one.
final class OpenRouterKeyTests: XCTestCase {
    private typealias Store = OpenRouterKeyStore
    private var defaults: UserDefaults!
    private let suite = "skymac.tests.\(UUID().uuidString)"
    private let keychain = MadeUpKeychain()
    private lazy var store = keychain.store(settings: defaults)

    override func setUpWithError() throws { defaults = try XCTUnwrap(UserDefaults(suiteName: suite)) }
    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    private var earlierKeyWaits: Bool { defaults.bool(forKey: Store.earlierKeyWaitsKey) }

    func testOnlyAKeyThatIsGoneClearsTheSetting() {
        defaults.set(true, forKey: OpenRouterCredentialsManager.hasKeyDefaultsKey)
        for answer in [QuietKeychain.Answer.refused, .notNow, .found(Data("invented".utf8))] {
            OpenRouterCredentialsManager.correctStoredFlag(after: Store.meaning(answer), defaults: defaults)
            XCTAssertTrue(defaults.bool(forKey: OpenRouterCredentialsManager.hasKeyDefaultsKey))
        }
        OpenRouterCredentialsManager.correctStoredFlag(after: Store.meaning(.missing), defaults: defaults)
        XCTAssertFalse(defaults.bool(forKey: OpenRouterCredentialsManager.hasKeyDefaultsKey))
    }

    // MARK: - Background work

    /// Once the person's search has read the key, background work has it without another look at the keychain.
    func testBackgroundWorkWaitsForThePersonAndThenHasTheKey() {
        keychain.set(Store.service, looked: .refused, asked: .found(Data(" invented\n".utf8)))
        XCTAssertEqual(store.readQuietly(), .refused)
        XCTAssertEqual(store.readQuietly(), .refused)
        XCTAssertTrue(store.needsPerson)
        XCTAssertEqual(keychain.looks, 1)
        XCTAssertEqual(keychain.questions, 0)
        XCTAssertEqual(store.read(), .key("invented"))
        XCTAssertFalse(store.needsPerson)
        XCTAssertEqual(store.readQuietly(), .key("invented"))
        XCTAssertEqual(keychain.looks, 1)
    }

    /// A locked keychain can be open the next time.
    func testBackgroundWorkTriesAgainAfterNotNow() {
        keychain.set(Store.service, looked: .notNow)
        XCTAssertEqual(store.readQuietly(), .refused)
        XCTAssertFalse(store.needsPerson)
        keychain.set(Store.service, looked: .missing)
        XCTAssertEqual(store.readQuietly(), .missing)
    }

    // MARK: - The key that Retrace kept

    func testTheEarlierKeyIsCopiedIfNobodyMustBeAsked() {
        keychain.set(Store.earlierService, looked: .found(Data("earlier".utf8)))
        store.adoptEarlierKey()
        XCTAssertEqual(store.readQuietly(), .key("earlier"))
        XCTAssertEqual(keychain.written, ["earlier"])
        XCTAssertFalse(earlierKeyWaits)
    }

    func testAnEarlierKeyWaitsUntilThePersonSaysYes() {
        keychain.set(Store.earlierService, looked: .refused, asked: .refused)
        store.adoptEarlierKey()
        XCTAssertTrue(earlierKeyWaits)
        XCTAssertEqual(store.readQuietly(), .refused)
        XCTAssertTrue(store.needsPerson)
        // No by mistake.
        XCTAssertEqual(store.read(), .refused)
        XCTAssertTrue(earlierKeyWaits)
        keychain.set(Store.earlierService, asked: .found(Data("earlier".utf8)))
        XCTAssertEqual(store.read(), .key("earlier"))
        XCTAssertFalse(earlierKeyWaits)
        XCTAssertEqual(keychain.written, ["earlier"])
    }

    func testAnEarlierKeyIsNotForgottenWhileNothingCanBeRead() {
        keychain.set(Store.service, looked: .notNow)
        keychain.set(Store.earlierService, looked: .notNow)
        store.adoptEarlierKey()
        XCTAssertTrue(earlierKeyWaits)
        // A key of their own ends that.
        XCTAssertNoThrow(try store.save("own"))
        XCTAssertFalse(earlierKeyWaits)
    }

    func testNothingWaitsWithoutAnEarlierKey() {
        store.adoptEarlierKey()
        XCTAssertFalse(earlierKeyWaits)
        XCTAssertEqual(store.readQuietly(), .missing)
        XCTAssertFalse(store.needsPerson)
    }

    // MARK: - An answer that comes late

    func testAnOldAnswerDoesNotUndoADeleteOrASave() async throws {
        for (new, expected) in [(nil, OpenRouterCredentialsManager.KeyRead.missing), ("new", .key("new"))] {
            for answer in [QuietKeychain.Answer.found(Data("old".utf8)), .refused] {
                let keychain = MadeUpKeychain()
                let store = keychain.store(settings: defaults)
                keychain.set(Store.service, asked: answer)
                keychain.holdQuestions()
                async let old = inBackground { store.read() }
                await keychain.questionIsUp()
                try store.save(new)
                keychain.answerQuestions()
                let result = await old
                XCTAssertEqual(result, expected)
                XCTAssertEqual(store.readQuietly(), expected)
                XCTAssertEqual(keychain.written, [new])
            }
        }
    }

    func testAnOldAnswerDoesNotBringTheEarlierKeyBack() async throws {
        defaults.set(true, forKey: Store.earlierKeyWaitsKey)
        keychain.set(Store.earlierService, asked: .found(Data("earlier".utf8)))
        keychain.holdQuestions()
        let store = store
        async let old = inBackground { store.read() }
        await keychain.questionIsUp()
        try store.save("new")
        keychain.answerQuestions()
        let result = await old
        XCTAssertEqual(result, .key("new"))
        XCTAssertEqual(keychain.written, ["new"])
    }

    func testThereIsOneQuestionAtATime() async {
        keychain.set(Store.service, asked: .refused)
        keychain.holdQuestions()
        let store = store
        async let first = inBackground { store.read() }
        await keychain.questionIsUp()
        async let second = inBackground { store.read() }
        async let third = inBackground { store.read() }
        try? await Task.sleep(for: .milliseconds(100))
        keychain.answerQuestions()
        let answers = await [first, second, third]
        XCTAssertEqual(answers, [.refused, .refused, .refused])
        XCTAssertEqual(keychain.questions, 1)
        // Later the person may be asked again.
        _ = store.read()
        XCTAssertEqual(keychain.questions, 2)
    }

    // MARK: - Taking turns

    func testAQuietReadStaysOutOfAQuestion() {
        let during = QuietKeychain.whileAsking { QuietKeychain.whileNobodyIsAsked { .missing } }
        XCTAssertEqual(during, .notNow)
        XCTAssertEqual(QuietKeychain.whileNobodyIsAsked { .missing }, .missing)
    }

    func testAQuestionWaitsForAQuietRead() {
        let (reading, mayEnd, asked) = (DispatchSemaphore(value: 0), DispatchSemaphore(value: 0), DispatchSemaphore(value: 0))
        DispatchQueue.global().async {
            _ = QuietKeychain.whileNobodyIsAsked {
                reading.signal()
                mayEnd.wait()
                return .missing
            }
        }
        reading.wait()
        DispatchQueue.global().async { QuietKeychain.whileAsking { _ = asked.signal() } }
        XCTAssertEqual(asked.wait(timeout: .now() + 0.1), .timedOut)
        mayEnd.signal()
        XCTAssertEqual(asked.wait(timeout: .now() + 5), .success)
    }

    private func inBackground(_ read: @escaping @Sendable () -> OpenRouterCredentialsManager.KeyRead) async -> OpenRouterCredentialsManager.KeyRead {
        await withCheckedContinuation { done in DispatchQueue.global().async { done.resume(returning: read()) } }
    }
}

/// Answers as told. A question can be left open, as a person does.
private final class MadeUpKeychain: @unchecked Sendable {
    private let lock = NSLock()
    private var looked: [String: QuietKeychain.Answer] = [:]
    private var asked: [String: QuietKeychain.Answer] = [:]
    private var counts = (looks: 0, questions: 0)
    private var saved: [String?] = []
    private var held: DispatchSemaphore?

    var looks: Int { lock.withLock { counts.looks } }
    var questions: Int { lock.withLock { counts.questions } }
    var written: [String?] { lock.withLock { saved } }

    func set(_ service: String, looked: QuietKeychain.Answer? = nil, asked: QuietKeychain.Answer? = nil) {
        lock.withLock {
            if let looked { self.looked[service] = looked }
            if let asked { self.asked[service] = asked }
        }
    }

    func holdQuestions() { lock.withLock { held = DispatchSemaphore(value: 0) } }
    func answerQuestions() { lock.withLock { held.take() }?.signal() }
    func questionIsUp() async { while questions == 0 { try? await Task.sleep(for: .milliseconds(2)) } }

    func store(settings: UserDefaults) -> OpenRouterKeyStore {
        OpenRouterKeyStore(
            keychain: .init(
                ask: { [self] service in
                    lock.withLock { counts.questions += 1; return held }?.wait()
                    return lock.withLock { asked[service] ?? .missing }
                },
                look: { [self] service in lock.withLock { counts.looks += 1; return looked[service] ?? .missing } },
                write: { [self] key in lock.withLock { saved.append(key) } }),
            settings: settings)
    }
}
