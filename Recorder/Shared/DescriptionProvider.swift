import Foundation

/// Who describes recorded screens in the cloud. OpenRouter until the person picks another; the switch rules both.
public enum DescriptionProvider: String, Sendable, CaseIterable {
    case openRouter
    /// Apple's Cloud Pro, through a shortcut of the person's.
    case apple

    public static let defaultsKey = "semanticDescriptionProvider"
    /// The shortcut the person picked. None is guessed.
    public static let shortcutIDKey = "semanticAppleShortcutID"
    public static let shortcutNameKey = "semanticAppleShortcutName"

    public static func stored(in settings: UserDefaults) -> DescriptionProvider {
        settings.string(forKey: defaultsKey).flatMap(DescriptionProvider.init(rawValue:)) ?? .openRouter
    }

    public static func shortcutID(in settings: UserDefaults) -> String? {
        settings.string(forKey: shortcutIDKey).flatMap { $0.isEmpty ? nil : $0 }
    }
}
