import Foundation
import Security

/// Keychain-backed storage and retrieval for OpenRouter API keys.
public enum OpenRouterCredentialsManager {
    public static let settingsSuiteName = "io.github.calvingunther66.skymac"
    public static let keychainService = "io.github.calvingunther66.skymac.openrouter"
    public static let keychainAccount = "api-key"
    public static let hasKeyDefaultsKey = "hasConfiguredOpenRouterKey"
    public static let selectedModelDefaultsKey = "openRouterSelectedModel"
    public static let maxContextFramesDefaultsKey = "openRouterMaxContextFrames"

    /// Model used for AI visual semantic indexing (must support image input) — deliberately
    /// separate from `selectedModelDefaultsKey` (the interactive "Ask AI" chat model), since
    /// the two are not required to be the same model and often shouldn't be (indexing needs
    /// vision support; chat does not).
    public static let indexingModelDefaultsKey = "openRouterIndexingModel"
    public static let defaultIndexingModel = "nvidia/nemotron-3-nano-omni-30b-a3b-reasoning:free"

    /// Whether AI visual semantic indexing is enabled. Opt-in (default false): this feature
    /// uploads downscaled screenshots to OpenRouter, which is a meaningfully different privacy
    /// posture than local-only OCR.
    public static let semanticIndexingEnabledDefaultsKey = "semanticIndexingEnabled"

    // MARK: - Key Retrieval & Storage

    /// What a read of the saved key found. `refused` says nothing about whether the key is still there.
    public enum KeyRead: Equatable, Sendable {
        case key(String)
        case missing
        case refused
    }

    private static let store = OpenRouterKeyStore(
        keychain: .init(
            ask: { service in
                let query: [String: Any] = [
                    kSecClass as String: kSecClassGenericPassword,
                    kSecAttrService as String: service,
                    kSecAttrAccount as String: keychainAccount,
                    kSecReturnData as String: true,
                    kSecMatchLimit as String: kSecMatchLimitOne,
                ]
                var item: CFTypeRef?
                switch QuietKeychain.whileAsking({ SecItemCopyMatching(query as CFDictionary, &item) }) {
                case errSecSuccess: return (item as? Data).map(QuietKeychain.Answer.found) ?? .refused
                case errSecItemNotFound: return .missing
                default: return .refused
                }
            },
            look: { QuietKeychain.read(service: $0, account: keychainAccount) },
            write: write),
        settings: settings)

    /// The key, for something the person just did. macOS may ask them first, and this waits for the answer: not for the main thread.
    public static func getAPIKey() -> String? {
        if case .key(let key) = store.read() { return key }
        return nil
    }

    /// The same without holding up the caller.
    public static func askForKey() async -> KeyRead {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: store.read()) }
        }
    }

    /// The key for work that the person did not start. macOS never shows a prompt for it.
    public static func getAPIKeyQuietly() -> KeyRead { store.readQuietly() }

    /// Background work was refused the key, and waits for the person.
    public static var keyNeedsPerson: Bool { store.needsPerson }

    /// The key that Retrace kept still waits to be copied.
    public static var earlierKeyWaits: Bool { settings.bool(forKey: OpenRouterKeyStore.earlierKeyWaitsKey) }

    /// Copies the key that Retrace kept, if macOS allows it without asking. Otherwise that waits until the person needs a key.
    public static func adoptEarlierKey() { store.adoptEarlierKey() }

    private static var settings: UserDefaults { UserDefaults(suiteName: settingsSuiteName) ?? .standard }

    // MARK: - Is there a key?

    /// Corrects the setting that remembers a key. Only a key that is really gone clears it: a refused read proves nothing.
    public static func correctStoredFlag(after result: KeyRead, defaults: UserDefaults? = nil) {
        let defaults = defaults ?? settings
        guard result == .missing, defaults.bool(forKey: hasKeyDefaultsKey) else { return }
        defaults.set(false, forKey: hasKeyDefaultsKey)
        Log.warning("[OpenRouterCredentials] The key is gone from the keychain: cleared the setting that remembers it", category: .app)
    }

    /// Saves or updates the OpenRouter API key in Keychain.
    @discardableResult
    public static func saveAPIKey(_ apiKey: String, defaults: UserDefaults? = nil) throws -> Bool {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            try deleteAPIKey(defaults: defaults)
            return false
        }
        try store.save(trimmed)
        (defaults ?? settings).set(true, forKey: hasKeyDefaultsKey)
        return true
    }

    /// Deletes the OpenRouter API key from Keychain.
    @discardableResult
    public static func deleteAPIKey(defaults: UserDefaults? = nil) throws -> Bool {
        defer { (defaults ?? settings).set(false, forKey: hasKeyDefaultsKey) }
        try store.save(nil)
        return true
    }

    /// Replaces the key in the keychain, or deletes it.
    private static func write(_ key: String?) throws {
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
        let deleted = SecItemDelete(item as CFDictionary)
        guard let key else {
            guard deleted == errSecItemNotFound || deleted == errSecSuccess else { throw failure("delete", deleted) }
            return
        }
        let added = SecItemAdd(item.merging([
            kSecValueData as String: Data(key.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecAttrSynchronizable as String: false
        ]) { $1 } as CFDictionary, nil)
        guard added == errSecSuccess else { throw failure("store", added) }
    }

    private static func failure(_ what: String, _ status: OSStatus) -> NSError {
        NSError(domain: "OpenRouterCredentialsManager", code: Int(status), userInfo: [
            NSLocalizedDescriptionKey: "Failed to \(what) the OpenRouter API key in Keychain (status: \(status))"
        ])
    }
}
