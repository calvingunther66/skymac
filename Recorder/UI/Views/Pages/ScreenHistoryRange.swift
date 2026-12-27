import AppKit

/// What the date range of Screen History does: its words, its keys, and when there is nothing to show.
enum ScreenHistoryRange {
    enum AppUsageRangeKeyboardShortcut: Equatable {
        case previousArrow
        case nextArrow
        case previousLetter
        case nextLetter
        case reset

        var shiftDirection: Int? {
            switch self {
            case .previousArrow, .previousLetter:
                return -1
            case .nextArrow, .nextLetter:
                return 1
            case .reset:
                return nil
            }
        }

    }

    struct AppUsageEmptyStateCopy: Equatable {
        let title: String
        let message: String
        let symbolName: String
    }

    static func appUsageEmptyStateCopy(
        rangeLabel: String,
        hasRecordedActivity: Bool?,
        isRecording: Bool
    ) -> AppUsageEmptyStateCopy {
        // Not known: claim nothing about the rest of the history.
        guard let hasRecordedActivity else {
            return AppUsageEmptyStateCopy(title: "Nothing was recorded for this range", message: "", symbolName: "tray")
        }
        if hasRecordedActivity {
            return AppUsageEmptyStateCopy(
                title: "No app usage found",
                message: "Nothing was recorded for \(rangeLabel). Use the arrows or date picker above to try another range.",
                symbolName: "tray"
            )
        }

        return AppUsageEmptyStateCopy(
            title: "No activity recorded yet",
            message: isRecording ? "Time per app shows here as you use your Mac." : "Start recording to see time per app.",
            symbolName: "clock.badge.questionmark"
        )
    }

    static func appUsageRangeControlLabel(
        selectedRangeLabel: String,
        isDefaultLastSevenDays: Bool
    ) -> String {
        isDefaultLastSevenDays ? "Last 7 Days" : selectedRangeLabel
    }

    static func isAppUsageRangeResetEnabled(isDefaultLastSevenDays: Bool) -> Bool {
        !isDefaultLastSevenDays
    }

    static func shouldResetAppUsageRangeOnEscape(
        isDatePopoverPresented: Bool,
        isDefaultLastSevenDays: Bool
    ) -> Bool {
        !isDatePopoverPresented && !isDefaultLastSevenDays
    }

    static func appUsageRangeKeyboardShortcut(
        keyCode: UInt16,
        charactersIgnoringModifiers: String?,
        modifiers: NSEvent.ModifierFlags,
        isDatePopoverPresented: Bool,
        isSessionsPresented: Bool,
        isTextInputFocused: Bool
    ) -> AppUsageRangeKeyboardShortcut? {
        guard !isDatePopoverPresented,
              !isSessionsPresented,
              !isTextInputFocused else {
            return nil
        }

        let normalizedModifiers = modifiers.intersection([.command, .shift, .option, .control])
        if normalizedModifiers == [.command] && (keyCode == 51 || keyCode == 117) {
            return .reset
        }
        guard normalizedModifiers.isEmpty else {
            return nil
        }

        switch keyCode {
        case 123:
            return .previousArrow
        case 124:
            return .nextArrow
        default:
            break
        }

        guard let key = charactersIgnoringModifiers?.lowercased(),
              key.count == 1 else {
            return nil
        }

        switch key {
        case "l":
            return .previousLetter
        case ";":
            return .nextLetter
        default:
            return nil
        }
    }
}
