import Foundation
import Security

/// Reads a saved secret without macOS ever showing a prompt, for work the person did not start.
///
/// Secrets are in the login keychain, a file, and there the documented ways do not hold back the prompt: `kSecUseAuthenticationUI` and an
/// `LAContext` without interaction were tried on macOS 27.4 with an item of another program, and all of them asked. Switching interaction off for
/// the process does work, except for a locked keychain, which macOS asks to unlock all the same. So locked ones are left out of the search. That
/// matters only for the one where skymac saves its secrets: the keychain of the system is in the list too, and always locked.
/// `docs/merge-plan.md` has the test.
public enum QuietKeychain {
    public enum Answer: Equatable, Sendable {
        case found(Data)
        case missing
        /// It is there, but macOS wants to ask the person first.
        case refused
        /// The keychain is locked, or the person is being asked something right now. Another try later can work.
        case notNow
    }

    /// The switch is for the whole process, so a read that may ask has to stay out of the moment in which it is off.
    private static let turn = NSCondition()
    private static var asking = 0
    private static var quiet = false

    public static func read(service: String, account: String) -> Answer {
        var list: CFArray?
        guard SecKeychainCopySearchList(&list) == errSecSuccess, let keychains = list as? [SecKeychain] else { return .refused }
        var home: SecKeychain?
        SecKeychainCopyDefault(&home)
        return read(service: service, account: account, in: keychains, home: home)
    }

    /// `home` is where a new secret is saved. While it is locked, nobody can say that a secret is missing.
    static func read(service: String, account: String, in keychains: [SecKeychain], home: SecKeychain?) -> Answer {
        let open = keychains.filter(isOpen)
        let nothingFound = home.map(isOpen) == true ? Answer.missing : .notNow
        // An empty list would mean "all of them".
        guard !open.isEmpty else { return nothingFound }
        return whileNobodyIsAsked {
            var before = DarwinBoolean(true)
            guard SecKeychainGetUserInteractionAllowed(&before) == errSecSuccess,
                SecKeychainSetUserInteractionAllowed(false) == errSecSuccess
            else { return .refused }
            defer { SecKeychainSetUserInteractionAllowed(before.boolValue) }

            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne,
                kSecMatchSearchList as String: open,
            ]
            var item: CFTypeRef?
            switch SecItemCopyMatching(query as CFDictionary, &item) {
            case errSecSuccess: return (item as? Data).map(Answer.found) ?? .refused
            case errSecItemNotFound: return nothingFound
            default: return .refused
            }
        }
    }

    /// Runs a read that must not ask, or answers `notNow` while the person is being asked.
    static func whileNobodyIsAsked(_ body: () -> Answer) -> Answer {
        turn.lock()
        // An answer to a prompt can take minutes, so this does not wait for one.
        guard asking == 0, !quiet else {
            turn.unlock()
            return .notNow
        }
        quiet = true
        turn.unlock()
        defer {
            turn.lock()
            quiet = false
            turn.broadcast()
            turn.unlock()
        }
        return body()
    }

    /// Runs a read that may ask the person. Every read of a secret in this process goes through here or through `read`.
    public static func whileAsking<Result>(_ body: () throws -> Result) rethrows -> Result {
        turn.lock()
        while quiet { turn.wait() }
        asking += 1
        turn.unlock()
        defer {
            turn.lock()
            asking -= 1
            turn.unlock()
        }
        return try body()
    }

    private static func isOpen(_ keychain: SecKeychain) -> Bool {
        var status: SecKeychainStatus = 0
        return SecKeychainGetStatus(keychain, &status) == errSecSuccess && status & kSecUnlockStateStatus != 0
    }
}
