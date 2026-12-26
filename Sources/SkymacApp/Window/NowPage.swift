import SkymacLook
import SwiftUI

/// What is going on. It never shows the details of a request.
struct NowPage: View {
    var state = NowState()
    var needs: [Need] = []
    var today = DaySummary()
    /// The last five.
    var recent: [Journal.Entry] = []
    var history = HistoryLine()
    var stop: () -> Void = {}
    var go: (WindowPage) -> Void = { _ in }
    var openEntry: (Journal.Entry) -> Void = { _ in }
    /// Seconds. Nil: until they start it again.
    var pause: (TimeInterval?) -> Void = { _ in }
    var record: () -> Void = {}
    var timeline: () -> Void = {}

    var body: some View {
        PageScroll("Now") {
            HStack(spacing: 14) {
                SkyCursor(state: state.cursor, cell: 3).accessibilityHidden(true)
                Text(state.sentence).font(.title3).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                if state.canStop { Button("Stop", action: stop) }
            }
            if !needs.isEmpty {
                PageSection(title: "Needs you") {
                    ForEach(needs) { need in
                        HStack(spacing: 10) {
                            Image(systemName: "exclamationmark.triangle").accessibilityHidden(true)
                            Text(need.text).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 12)
                            Button(need.action) { go(need.page) }
                        }
                    }
                }
            }
            PageSection(title: "Today") {
                Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
                    figure("Requests", today.requests)
                    figure("Without Claude", today.withoutClaude)
                    figure("Steps taken", today.steps)
                    figure("Times you said yes", today.yes)
                    figure("Times you said no", today.no)
                    figure("Steps skymac refused", today.refused)
                }
            }
            PageSection(title: "Last requests") {
                if recent.isEmpty { Text("Nothing yet.").foregroundStyle(.secondary) }
                ForEach(recent.prefix(5)) { entry in
                    Button { openEntry(entry) } label: { ActivityRow(entry: entry, saysDay: true) }.buttonStyle(.plain)
                }
                if !recent.isEmpty { Button("All Activity") { go(.activity) }.buttonStyle(.link) }
            }
            PageSection(title: "Screen history") { historyRow }
        }
    }

    private func figure(_ title: String, _ value: Int) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value, format: .number).monospacedDigit().gridColumnAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }

    private var historyRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                historyText.fixedSize()
                Spacer(minLength: 12)
                historyButtons
            }
            VStack(alignment: .leading, spacing: 8) {
                historyText
                HStack(spacing: 10) { historyButtons }
            }
        }
    }

    private var historyText: some View {
        HStack(spacing: 8) {
            // Recording is remembering, so its mark is blue, and the words say it too.
            if case .on = history.recording { Circle().fill(SkyColor.remember).frame(width: 8, height: 8).accessibilityHidden(true) }
            Text(history.text)
        }
    }

    @ViewBuilder private var historyButtons: some View {
        switch history.recording {
        case .on, .interrupted:
            Menu("Pause") {
                Button("For 5 Minutes") { pause(5 * 60) }
                Button("For 30 Minutes") { pause(30 * 60) }
                Button("For an Hour") { pause(60 * 60) }
                Button("Until I Start It Again") { pause(nil) }
            }
            .fixedSize()
        case .off, .paused:
            Button("Start Recording", action: record)
        case .starting, .closed: EmptyView()
        }
        Button("Open Timeline", action: timeline).disabled(history.recording == .closed || history.recording == .starting)
    }
}
