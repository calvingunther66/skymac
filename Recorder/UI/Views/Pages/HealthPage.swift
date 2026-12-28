import RecorderShared
import SkymacLook
import SwiftUI

/// Whether skymac does its background work, and what it costs.
struct HealthPage<Processes: View>: View {
    private let state: HealthState
    private let actions: HealthActions
    /// The other programs on the Mac. Built only when it is opened.
    private let processes: () -> Processes
    @State private var showsProcesses = false

    init(state: HealthState = HealthState(), actions: HealthActions = HealthActions(), @ViewBuilder processes: @escaping () -> Processes) {
        (self.state, self.actions, self.processes) = (state, actions, processes)
    }

    var body: some View {
        PageScroll("Health") {
            HStack(spacing: 10) {
                if state.verdict.isTrouble { Image(systemName: "exclamationmark.triangle").accessibilityHidden(true) }
                Text(state.verdict.words).font(.title3).fixedSize(horizontal: false, vertical: true)
            }
            PageSection(title: "Background work") {
                textReading
                Divider()
                labels
                Divider()
                video
                Divider()
                redaction
                Divider()
                descriptions
            }
            PageSection(title: "skymac itself") {
                Text("The app and its helper that reads text.").font(.callout).foregroundStyle(.secondary)
                use("Memory", state.memory, now: state.memoryNow) { ScreenHistoryWords.bytes(Int64($0)) }
                use("Processor", state.processor, now: state.processorNow, scale: 100) {
                    "\($0.formatted(.number.precision(.fractionLength(1))))% of the Mac"
                }
            }
            DisclosureGroup("Other processes", isExpanded: $showsProcesses) {
                if showsProcesses {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Spacer()
                            Button("Start Measuring Again", action: actions.resetMeasures)
                        }
                        processes()
                    }
                    .padding(.top, 8)
                }
            }
        }
    }

    // MARK: - Rows

    private func row(_ title: String, _ words: String) -> some View { row(title, words) { EmptyView() } }

    private func row<More: View>(_ title: String, _ words: String, @ViewBuilder more: () -> More) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(title).frame(width: 110, alignment: .leading)
                Text(words).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            more()
        }
    }

    @ViewBuilder private func hours(_ bars: Loadable<[Int]>, what: String) -> some View {
        switch bars {
        case .loading: Loading("Reading the last 12 hours…")
        case .failed: Failed("The last 12 hours can’t be read.", retry: nil)
        case .ready(let values) where values.allSatisfy({ $0 == 0 }):
            Text("No screens \(what) in the last 12 hours.").font(.callout).foregroundStyle(.secondary)
        case .ready(let values):
            Text("\(values.reduce(0, +).formatted()) screens \(what) in the last 12 hours.").font(.callout).foregroundStyle(.secondary)
            ActivityBarChart(
                values: values, tint: SkyColor.think, spoken: ("Screens \(what), last 12 hours", values.reduce(0, +).formatted())
            ) { index in
                let ago = (values.count - 1 - index) * HealthState.barMinutes
                return "\(values[index]) \(what), \(ScreenHistoryWords.duration(TimeInterval(ago * 60))) ago"
            }
        }
    }

    /// The queue's own words for why it waits may already count the older screens.
    private var saysOlder: Bool {
        if case .waiting(let why) = state.text { why.contains("older screen") } else { false }
    }

    private var textWords: String {
        // Not twice the same number.
        let isCounted = saysOlder && state.unread <= state.olderWaiting
        let waiting = state.unread > 0 && !isCounted ? " \(state.unread.formatted()) \(state.unread == 1 ? "screen" : "screens") to read." : ""
        return switch state.text {
        case .checking: "Checking…"
        case .unreadable: "Can’t be read."
        case .off: "Turned off. New screens are kept but can’t be searched." + waiting
        case .upToDate: "Up to date."
        case .reading: "Reading." + waiting + (state.textLeft.map { " " + $0 } ?? "")
        case .waiting(let why): why + waiting
        case .stopped(let why): "Stopped. " + why + waiting
        }
    }

    private var textReading: some View {
        row("Text reading", textWords) {
            if state.olderWaiting > 0, !saysOlder {
                Text("\(state.olderWaiting) older \(state.olderWaiting == 1 ? "screen waits" : "screens wait") for power or an idle Mac.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if case .stopped = state.text {
                HStack {
                    if state.restart == .needsRelaunch {
                        Text("Starting it again did not help.")
                        Button("Restart skymac", action: actions.relaunch)
                    } else {
                        Button(state.restart == .inFlight ? "Starting…" : "Start Reading Again", action: actions.restartReading)
                            .disabled(state.restart == .inFlight)
                    }
                }
            }
            if state.text == .off { Button("Power Settings…", action: actions.powerSettings) }
            if case .waiting = state.text { Button("Power Settings…", action: actions.powerSettings) }
            if state.wantsPriority {
                HStack {
                    Text("Many screens wait. A higher reading priority would help.")
                    Button("Power Settings…", action: actions.prioritySettings)
                }
            }
            hours(state.textHours, what: "read")
        }
    }

    private var labels: some View {
        let words =
            switch state.labels {
            case .checking: "Checking…"
            case .off: "Turned off."
            case .noModel: "Not set up: there is no model on this Mac."
            case .running: "Running."
            case .waiting(let why): why
            }
        let count =
            switch state.labelled {
            case .loading: ""
            case .failed: " The number labelled can’t be read."
            // With nothing to label them with, none is not news.
            case .ready(0) where state.labels == .off || state.labels == .noModel: ""
            case .ready(let count): " \(count.formatted()) \(count == 1 ? "screen" : "screens") labelled so far."
            }
        return row("Labels", words + count)
    }

    private var video: some View {
        let words =
            switch state.buffered {
            case .loading: "Checking…"
            case .failed: "Can’t be read."
            case .ready(0): "Saved."
            case .ready(let count):
                "\(count) \(count == 1 ? "screen" : "screens") waiting to be written." + (state.videoLeft.map { " " + $0 } ?? "")
            }
        return row("Video", words) { hours(state.savedHours, what: "saved") }
    }

    private var redaction: some View {
        let words =
            switch state.redactions {
            case .loading: "Checking…"
            case .failed: "Can’t be read."
            case .ready(0): "Nothing to black out."
            case .ready(let count):
                "\(count) \(count == 1 ? "screen" : "screens") to black out." + (state.redactionLeft.map { " " + $0 } ?? "")
            }
        return row("Redaction", words) { hours(state.redactedHours, what: "blacked out") }
    }

    @ViewBuilder private var descriptions: some View {
        switch state.descriptions {
        case .loading: row("Descriptions", "Checking…")
        case .failed: row("Descriptions", "Can’t be read.")
        case .ready(let stats) where !stats.isEnabled:
            row("Descriptions", "Turned off.") { Button("AI Settings…", action: actions.aiSettings) }
        case .ready(let stats):
            row("Descriptions", "\(Self.words(stats.status)). \(stats.indexed.formatted()) of \(stats.eligibleTotal.formatted()) screens described.") {
                if let message = stats.statusMessage, !message.isEmpty {
                    Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                Text("\(stats.deepIndexedCount) screens described in depth. Today \(stats.backfillRequestsToday) of \(stats.dailyBackfillBudget) requests for descriptions and \(stats.searchRequestsToday) of \(stats.dailySearchBudget) for AI search.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                // Restarting them is there, with the rest about them.
                Button("AI Settings…", action: actions.aiSettings)
            }
        }
    }

    private static func words(_ status: SemanticIndexStatus) -> String {
        switch status {
        case .running: "Running"
        case .idle: "Idle"
        case .budgetExhausted: "Daily cap reached"
        case .rateLimited: "Rate limited"
        case .error: "Failing"
        case .awaitingKey: "No key"
        case .needsPermission: "Needs your OK"
        case .needsShortcut: "No shortcut"
        case .waiting: "Waiting after failures"
        case .disabled: "Off"
        case .restarting: "Restarting"
        case .pausedForPressure: "Paused until there is more free memory"
        }
    }

    /// `scale`: what one unit of `words` is in `now`.
    private func use(
        _ title: String, _ use: Loadable<HealthState.Use>, now: [Int], scale: Double = 1, words: @escaping (Double) -> String
    ) -> some View {
        let line =
            switch use {
            case .loading: "Measuring…"
            case .failed: "Not measured."
            case .ready(let use):
                "\(words(use.now)) now. Average \(words(use.average)), peak \(words(use.peak)) over \(ScreenHistoryWords.duration(state.measured))."
            }
        return row(title, line) {
            if now.count > 1 {
                let spoken = "\(words(Double(now.last ?? 0) / scale)) latest, \(words(Double(now.max() ?? 0) / scale)) at most"
                ActivityBarChart(
                    values: now, tint: SkyColor.think, ends: ("Since this page opened", "now"),
                    spoken: ("\(title) since this page opened", spoken), words: { words(Double(now[$0]) / scale) })
            }
        }
    }
}
