import Recorder
import SwiftUI

// The adapter to the screens that are still the recorder's own. The next steps redesign them.

extension WindowPage {
    /// The tab of the recorder's settings that this page shows, if it does.
    var recorderTab: SettingsTab? {
        switch self {
        case .recording: .capture
        case .privacy: .privacy
        case .storage: .storage
        case .power: .power
        case .tags: .tags
        case .ai: .ai
        case .general: .general
        case .advanced: .advanced
        case .now, .activity, .skills, .history, .health, .voice, .notch, .claude, .models, .safety, .permissions: nil
        }
    }

    init(_ tab: SettingsTab) {
        self =
            switch tab {
            case .capture: .recording
            case .privacy: .privacy
            case .storage: .storage
            case .power: .power
            case .tags: .tags
            case .ai: .ai
            case .general: .general
            case .advanced: .advanced
            }
    }
}

/// A screen of the recorder, or why there is none.
struct RecorderScreen: View {
    let content: RecorderPage.Content
    @State private var state = RecorderHost.shared.state

    var body: some View {
        Group {
            if state == .ready, let page = RecorderHost.shared.page(content) {
                page
            } else if case .failed(let why) = state {
                ContentUnavailableView("The history is not open", systemImage: "exclamationmark.triangle", description: Text(why))
            } else {
                ContentUnavailableView("Opening the history", systemImage: "clock")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The recorder does not announce it to views. Once it is open or has failed, nothing more is asked.
        .task {
            while !Task.isCancelled, RecorderHost.shared.state == .starting { try? await Task.sleep(for: .milliseconds(300)) }
            state = RecorderHost.shared.state
        }
    }
}
