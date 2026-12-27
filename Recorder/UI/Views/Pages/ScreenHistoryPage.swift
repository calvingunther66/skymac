import AppKit
import Charts
import SkymacLook
import SwiftUI

/// What was on the screen: time per app, screen time, the days recorded and the room they take.
struct ScreenHistoryPage: View {
    private let state: ScreenHistoryState
    private let actions: ScreenHistoryActions
    @Binding private var showsMap: Bool
    private let icon: (String) -> AnyView
    private let siteIcon: (String) -> AnyView
    /// The app that is open, by its bundle id.
    @State private var open: String?
    /// As `state` has it, for the key monitor, which lives longer than one drawing.
    @State private var isDefaultRange = true
    @State private var isPicking = false
    @State private var customFrom = Date.now
    @State private var customTo = Date.now
    @State private var keys: Any?

    init(
        state: ScreenHistoryState = ScreenHistoryState(), actions: ScreenHistoryActions = ScreenHistoryActions(),
        showsMap: Binding<Bool> = .constant(false), open: String? = nil,
        icon: @escaping (String) -> AnyView = { _ in AnyView(Image(systemName: "app.fill").foregroundStyle(.secondary)) },
        siteIcon: @escaping (String) -> AnyView = { _ in AnyView(Image(systemName: "globe").foregroundStyle(.secondary)) }
    ) {
        (self.state, self.actions, self.icon, self.siteIcon) = (state, actions, icon, siteIcon)
        _showsMap = showsMap
        _open = State(initialValue: open)
    }

    var body: some View {
        PageScroll(title: "Screen History") {
            Button("Open Timeline", action: actions.openTimeline)
        } content: {
            recording
            range
            PageSection(title: "Time per app") { apps }
            PageSection(title: "Screen time per day") { screenTime }
            PageSection(title: "Recorded") { recorded }
            PageSection(title: "Storage") { storage }
        }
        .background {
            Button("Reload", action: actions.reload).keyboardShortcut("r", modifiers: .command).opacity(0).accessibilityHidden(true)
        }
        .onAppear { watchKeys() }
        .onChange(of: state.isDefaultRange, initial: true) { isDefaultRange = state.isDefaultRange }
        .onDisappear {
            if let keys { NSEvent.removeMonitor(keys) }
            keys = nil
        }
    }

    // MARK: - Recording

    private var recording: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                switch state.recording {
                case .recording:
                    // Recording is remembering, so its mark is blue.
                    Circle().fill(SkyColor.remember).frame(width: 8, height: 8).accessibilityHidden(true)
                    Text("Recording").foregroundStyle(SkyColor.remember)
                case .interrupted:
                    Image(systemName: "exclamationmark.triangle").accessibilityHidden(true)
                    Text("The recording can’t be saved right now. skymac keeps trying.")
                case .paused(let seconds):
                    Text("Paused, \(ScreenHistoryWords.duration(TimeInterval(seconds))) left.")
                case .off:
                    Text("Not recording.")
                }
            }
            if let stopped = state.stopped {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle").accessibilityHidden(true)
                    Text(stopped).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 12)
                    Button("Dismiss", action: actions.dismissStopped)
                }
            }
        }
    }

    // MARK: - Range

    private enum Preset: Hashable { case today, week, month, custom }

    private var preset: Preset {
        if state.isDefaultRange { return .week }
        let calendar = Calendar.current
        guard calendar.isDateInToday(state.to) else { return .custom }
        let days = (calendar.dateComponents([.day], from: calendar.startOfDay(for: state.from), to: calendar.startOfDay(for: state.to)).day ?? 0) + 1
        return days == 1 ? .today : days == 30 ? .month : .custom
    }

    private var range: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                picker
                Spacer(minLength: 12)
                stepper
            }
            VStack(alignment: .leading, spacing: 8) {
                picker
                stepper
            }
        }
    }

    private var picker: some View {
        Picker("Range", selection: Binding(get: { preset }, set: { choose($0) })) {
            Text("Today").tag(Preset.today)
            Text("7 days").tag(Preset.week)
            Text("30 days").tag(Preset.month)
            Text("Custom").tag(Preset.custom)
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
        .popover(isPresented: $isPicking) {
            Form {
                DatePicker("From", selection: $customFrom, in: ...Date.now, displayedComponents: .date)
                DatePicker("To", selection: $customTo, in: ...Date.now, displayedComponents: .date)
                Text("\(DashboardViewModel.maxAppUsageRangeDays) days at most.").font(.callout).foregroundStyle(.secondary)
                Button("Show") {
                    isPicking = false
                    actions.custom(customFrom, customTo)
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(16).frame(width: 240)
        }
    }

    private var stepper: some View {
        HStack(spacing: 6) {
            Button { actions.shift(-1) } label: { Image(systemName: "chevron.left") }.accessibilityLabel("Earlier")
            Text(state.rangeLabel).monospacedDigit().fixedSize()
            Button { actions.shift(1) } label: { Image(systemName: "chevron.right") }
                .disabled(!state.canGoForward).accessibilityLabel("Later")
        }
    }

    private func choose(_ preset: Preset) {
        switch preset {
        case .today: actions.lastDays(1)
        case .week: actions.lastDays(7)
        case .month: actions.lastDays(30)
        case .custom:
            (customFrom, customTo) = (state.from, state.to)
            isPicking = true
        }
    }

    /// Arrows, or l and ;, move the range. Command Delete or Escape go back to the last 7 days.
    private func watchKeys() {
        guard keys == nil else { return }
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let window = event.window, window.title == "skymac", window.attachedSheet == nil else { return event }
            if event.keyCode == 53,
                ScreenHistoryRange.shouldResetAppUsageRangeOnEscape(isDatePopoverPresented: isPicking, isDefaultLastSevenDays: isDefaultRange) {
                actions.lastDays(7)
                return nil
            }
            guard let shortcut = ScreenHistoryRange.appUsageRangeKeyboardShortcut(
                keyCode: event.keyCode, charactersIgnoringModifiers: event.charactersIgnoringModifiers, modifiers: event.modifierFlags,
                isDatePopoverPresented: isPicking, isSessionsPresented: false, isTextInputFocused: window.firstResponder is NSTextView)
            else { return event }
            if let direction = shortcut.shiftDirection { actions.shift(direction) } else { actions.lastDays(7) }
            return nil
        }
    }

    // MARK: - Apps

    @ViewBuilder private var apps: some View {
        switch state.usage {
        case .loading: Loading("Reading time per app…")
        case .failed: Failed("Time per app can’t be read.", retry: actions.reload)
        case .ready(let apps) where apps.isEmpty:
            let empty = ScreenHistoryRange.appUsageEmptyStateCopy(
                rangeLabel: state.rangeLabel, hasRecordedActivity: state.days.value.map { $0.count > 0 }, isRecording: state.recording == .recording)
            Text(empty.message.isEmpty ? "\(empty.title)." : "\(empty.title). \(empty.message)").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        case .ready(let apps):
            Picker("Shown as", selection: $showsMap) {
                Text("List").tag(false)
                Text("Map").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            if showsMap {
                AppMap(apps: apps, open: $open, icon: icon)
                if let app = apps.first(where: { $0.appBundleID == open }) {
                    Text("\(app.appName), \(ScreenHistoryWords.duration(app.duration))").font(.headline)
                    AppDetail(app: app, actions: actions, siteIcon: siteIcon).id("\(app.appBundleID) \(state.rangeLabel)")
                }
            } else {
                AppList(apps: apps, range: state.rangeLabel, actions: actions, icon: icon, siteIcon: siteIcon, open: $open)
            }
        }
    }

    // MARK: - Days and storage

    @ViewBuilder private var screenTime: some View {
        switch state.screenTime {
        case .loading: Loading("Reading screen time…")
        case .failed: Failed("Screen time can’t be read.", retry: actions.reload)
        case .ready(let points):
            let total = points.reduce(0) { $0 + $1.value }
            if total == 0 {
                Text("No screen time on these days.").foregroundStyle(.secondary)
            } else {
                Text("\(ScreenHistoryWords.duration(TimeInterval(total / 1000))) in all.").foregroundStyle(.secondary)
                chart(points, unit: "Hours", value: { Double($0) / 3_600_000 }, words: { ScreenHistoryWords.duration(TimeInterval($0 / 1000)) })
            }
        }
    }

    @ViewBuilder private var recorded: some View {
        switch state.days {
        case .loading: Loading("Counting the days…")
        case .failed: Failed("The days recorded can’t be read.", retry: actions.reload)
        case .ready(let days) where days.count == 0: Text("No day is recorded yet.").foregroundStyle(.secondary)
        case .ready(let days):
            let since = days.since.map { ", the first on \($0.formatted(date: .long, time: .omitted))" } ?? ""
            Text("\(days.count) \(days.count == 1 ? "day" : "days") recorded\(since).")
        }
        switch state.captured {
        case .loading: Loading("Adding up the hours…")
        case .failed: Failed("The hours recorded can’t be read.", retry: actions.reload)
        case .ready(let seconds) where seconds == 0: EmptyView()
        case .ready(let seconds): Text("\(ScreenHistoryWords.duration(seconds)) recorded in all.")
        }
    }

    @ViewBuilder private var storage: some View {
        switch state.totalStorage {
        case .loading: Loading("Measuring the history…")
        case .failed: Failed("The size of the history can’t be read.", retry: actions.reload)
        case .ready(let bytes): Text("The history takes \(ScreenHistoryWords.bytes(bytes)).")
        }
        switch state.storageByDay {
        case .loading: Loading("Reading what each day added…")
        case .failed: Failed("What each day added can’t be read.", retry: actions.reload)
        case .ready(let points) where points.allSatisfy({ $0.value == 0 }):
            Text("Nothing was added on these days.").foregroundStyle(.secondary)
        case .ready(let points):
            Text("Added each day, the database part estimated.").font(.callout).foregroundStyle(.secondary)
            chart(points, unit: "MB", value: { Double($0) / 1_000_000 }, words: { ScreenHistoryWords.bytes($0) })
            if let growth = ScreenHistoryWords.growth(points) { Text(growth).foregroundStyle(.secondary) }
        }
    }

    private func chart(
        _ points: [DailyDataPoint], unit: String, value: @escaping (Int64) -> Double, words: @escaping (Int64) -> String
    ) -> some View {
        Chart(points) { point in
            BarMark(x: .value("Day", point.date, unit: .day), y: .value(unit, value(point.value)))
                .foregroundStyle(SkyColor.remember)
                .accessibilityLabel(point.date.formatted(date: .abbreviated, time: .omitted))
                .accessibilityValue(words(point.value))
        }
        .chartYAxisLabel(unit)
        .frame(height: 120)
    }
}

/// A read that is still running, in its own place.
struct Loading: View {
    private let words: String
    init(_ words: String) { self.words = words }

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(words).foregroundStyle(.secondary)
        }
    }
}

struct Failed: View {
    private let words: String
    private let retry: (() -> Void)?
    init(_ words: String, retry: (() -> Void)?) { (self.words, self.retry) = (words, retry) }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle").accessibilityHidden(true)
            Text(words).fixedSize(horizontal: false, vertical: true)
            if let retry { Button("Try Again", action: retry) }
        }
    }
}
