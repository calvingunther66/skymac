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
    /// The action of a need that has no page.
    var act: (Need) -> Void = { _ in }
    var putAway: (Need) -> Void = { _ in }
    var openEntry: (Journal.Entry) -> Void = { _ in }
    /// Seconds. Nil: until they start it again.
    var pause: (TimeInterval?) -> Void = { _ in }
    var record: () -> Void = {}
    var timeline: () -> Void = {}
    /// A Stop holds back what comes from outside skymac.
    var isHeld = false
    var letGoOn: () -> Void = {}
    var bringHere: () -> Void = {}
    var endAccess: () -> Void = {}
    var showFiles: () -> Void = {}
    var endTask: (String) -> Void = { _ in }
    var bringTaskHere: (String) -> Void = { _ in }

    var body: some View {
        PageScroll("Now") {
            HStack(spacing: 14) {
                SkyCursor(state: state.cursor, cell: 3).accessibilityHidden(true)
                Text(state.sentence).font(.title3).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                if state.away != nil { Button("Bring it here", action: bringHere) }
                if state.canStop { Button("Stop", action: stop) }
            }
            if let access = state.access {
                HStack(spacing: 12) {
                    Text(verbatim: access).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 12)
                    if state.hasFiles { RealClickButton(title: "Show Files", action: showFiles).frame(width: 100, height: 28) }
                    Button("End", action: endAccess).accessibilityLabel("End extra access")
                }
            }
            if !state.beside.isEmpty {
                PageSection(title: "Tasks out of sight") {
                    ForEach(state.beside.prefix(Island.mostBeside)) { task in
                        HStack(spacing: 10) {
                            Text(verbatim: task.line).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 12)
                            if task.isAway { Button("Bring it here") { bringTaskHere(task.id) }.accessibilityLabel("Bring task \(task.number) here") }
                            Button("End") { endTask(task.id) }.accessibilityLabel("End task \(task.number)")
                        }
                    }
                }
            }
            if isHeld {
                HStack(spacing: 12) {
                    Text("Since the Stop, Claude Code and the command line wait for you.").fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 12)
                    Button("Let it go on", action: letGoOn)
                }
            }
            if !needs.isEmpty {
                PageSection(title: "Needs you") {
                    ForEach(needs) { need in
                        HStack(spacing: 10) {
                            Image(systemName: "exclamationmark.triangle").accessibilityHidden(true)
                            Text(need.text).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 12)
                            Button(need.action) {
                                if let page = need.page { go(page) } else { act(need) }
                            }
                            if needs.contains(where: \.canBePutAway) {
                                Button { putAway(need) } label: { Image(systemName: "xmark").frame(width: 14) }
                                    .buttonStyle(.borderless).accessibilityLabel("Dismiss: \(need.text)")
                                    .opacity(need.canBePutAway ? 1 : 0).disabled(!need.canBePutAway).accessibilityHidden(!need.canBePutAway)
                            }
                        }
                    }
                }
            }
            PageSection(title: "Today") { todayRow }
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

    /// One row of figures, which wraps when the window is small.
    @ViewBuilder private var todayRow: some View {
        let figures = [
            ("Requests", today.requests), ("Without Claude", today.withoutClaude), ("Steps taken", today.steps), ("Times you said yes", today.yes),
            ("Times you said no", today.no), ("Steps skymac refused", today.refused),
        ]
        if figures.allSatisfy({ $0.1 == 0 }) {
            Text("Nothing asked yet today.").foregroundStyle(.secondary)
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 28) {
                    ForEach(figures.indices, id: \.self) { figure(figures[$0].0, figures[$0].1).fixedSize() }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .topLeading)], alignment: .leading, spacing: 12) {
                    ForEach(figures.indices, id: \.self) { figure(figures[$0].0, figures[$0].1) }
                }
            }
        }
    }

    private func figure(_ title: String, _ value: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value, format: .number).font(.title2).monospacedDigit().foregroundStyle(value == 0 ? .secondary : .primary)
            Text(title).font(.callout).foregroundStyle(.secondary)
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
