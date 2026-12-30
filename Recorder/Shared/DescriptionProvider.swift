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

    /// "Only while I'm away", on unless switched off.
    public static let appleAwayOnlyKey = "semanticAppleOnlyWhileAway"
    /// Requests a day to Apple. Its limit is the family's, so skymac leaves most of it.
    public static let appleBudgetKey = "semanticAppleDailyBudget"
    public static let appleBudgets = [10, 20, 30]
    public static let usualAppleBudget = 20

    public static func appleAwayOnly(in settings: UserDefaults) -> Bool {
        settings.object(forKey: appleAwayOnlyKey) as? Bool ?? true
    }

    public static func appleBudget(in settings: UserDefaults) -> Int {
        let stored = settings.integer(forKey: appleBudgetKey)
        return appleBudgets.contains(stored) ? stored : usualAppleBudget
    }

    public static func stored(in settings: UserDefaults) -> DescriptionProvider {
        settings.string(forKey: defaultsKey).flatMap(DescriptionProvider.init(rawValue:)) ?? .openRouter
    }

    public static func shortcutID(in settings: UserDefaults) -> String? {
        settings.string(forKey: shortcutIDKey).flatMap { $0.isEmpty ? nil : $0 }
    }
}
