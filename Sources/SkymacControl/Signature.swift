import Foundation
import Security

/// Who signed an app: "apple", or the team that did. Nil if that cannot be told, or the signature does not hold.
/// What has no team, such as a build signed for one Mac only, cannot be told apart from a copy, so it is nil too.
enum Signature {
    static func signer(running pid: pid_t) -> String? {
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: pid] as CFDictionary, [], &code) == errSecSuccess, let code else { return nil }
        return signer { SecCodeCheckValidity(code, [], $0) == errSecSuccess } information: {
            var still: SecStaticCode?
            return SecCodeCopyStaticCode(code, [], &still) == errSecSuccess ? still : nil
        }
    }

    /// Of an app that need not run. Its files are not all read: the one that runs is checked again at each step.
    static func signer(at url: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        let flags = SecCSFlags(rawValue: kSecCSDoNotValidateResources)
        return signer { SecStaticCodeCheckValidity(code, flags, $0) == errSecSuccess } information: { code }
    }

    private static func signer(holds: (SecRequirement) -> Bool, information: () -> SecStaticCode?) -> String? {
        func meets(_ text: String) -> Bool {
            var requirement: SecRequirement?
            guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else { return false }
            return holds(requirement)
        }
        if meets("anchor apple") { return "apple" }
        var found: CFDictionary?
        guard meets("anchor apple generic"), let code = information(),
            SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &found) == errSecSuccess
        else { return nil }
        return (found as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }
}
