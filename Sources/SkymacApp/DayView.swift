import SkymacLook
import SwiftUI

/// The open notch's Day tab: a timer above, the next events below.
struct DayTab: View {
    static let offer = "Today’s and tomorrow’s events can show here."
    static let button = "Show my next events"
    static let denied = "macOS says no. Allow it in System Settings, Privacy & Security, Calendars."
    static let none = "No more events today or tomorrow."
    static let rowHeight: CGFloat = 24

    let look: DayLook
    /// With "Show what skymac is doing" off, nothing is said about why.
    var isQuiet = false
    /// While skymac works there is room for one row of each.
    var isBrief = false
    /// A real notch and two lines above: less of everything.
    var isCompact = false
    var act: (Island.DayAction) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            timer
            events
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var timer: some View {
        switch look.timer {
        case .idle(let minutes):
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    ForEach(NotchTimer.presets, id: \.self) { preset in
                        Button { act(.start(preset)) } label: { Text(verbatim: "\(preset) min").lineLimit(1).frame(maxWidth: .infinity) }
                            .accessibilityLabel("Start a timer of \(preset) minutes")
                    }
                }
                if !isBrief && !isCompact {
                    HStack(spacing: 6) {
                        Button("−") { act(.change(-1)) }.accessibilityLabel("One minute less")
                        Text(verbatim: "\(minutes) min").font(.system(size: 13, weight: .semibold)).monospacedDigit().frame(width: 56)
                        Button("+") { act(.change(1)) }.accessibilityLabel("One minute more")
                        Spacer(minLength: 0)
                        Button("Start") { act(.start(minutes)) }.accessibilityLabel("Start a timer of \(minutes) minutes")
                    }
                }
            }
            .buttonStyle(IslandButton(height: 22, inset: 8))
        case .running(let clock, let spoken): counting(clock, spoken, isPaused: false)
        case .paused(let clock, let spoken): counting(clock, spoken, isPaused: true)
        case .over:
            HStack(spacing: 8) {
                Text("Time is up").font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 0)
                Button("OK") { act(.cancel) }
            }
            .buttonStyle(IslandButton(height: 22))
        }
    }

    private func counting(_ clock: String, _ spoken: String, isPaused: Bool) -> some View {
        HStack(spacing: 6) {
            // VoiceOver says the minutes, not every second.
            Text(verbatim: clock).font(.system(size: 17, weight: .semibold)).monospacedDigit().fixedSize().accessibilityLabel(spoken)
            if isPaused { Text("Paused").font(.system(size: 11)).foregroundStyle(SkyColor.quiet).lineLimit(1).accessibilityHidden(true) }
            Spacer(minLength: 0)
            Button(isPaused ? "Resume" : "Pause") { act(isPaused ? .resume : .pause) }
            Button("+5 min") { act(.addFive) }.accessibilityLabel("Add 5 minutes")
            Button("Cancel") { act(.cancel) }.accessibilityLabel("Cancel the timer")
        }
        .buttonStyle(IslandButton(height: 22, inset: 8))
    }

    private func words(_ text: String) -> some View {
        Text(verbatim: text).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var events: some View {
        switch look.events {
        case .off:
            if !isBrief {
                if !isCompact { words(Self.offer) }
                // Only their own click raises macOS's question.
                RealClickButton(title: Self.button) { act(.showEvents) }.frame(width: 180, height: 28)
            }
        case .denied: if !isBrief { words(Self.denied) }
        case .hidden: words(isQuiet ? "Hidden for now." : "Hidden while skymac works.")
        case .list(let rows):
            if rows.isEmpty {
                words(Self.none)
            } else {
                VStack(spacing: 0) { ForEach(rows.prefix(isCompact ? 1 : DayWatch.most)) { row($0) } }
            }
        }
    }

    private func row(_ event: DayLook.Row) -> some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                Text(verbatim: event.time).font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(SkyColor.quiet).fixedSize()
                Text(verbatim: event.title).font(.system(size: 12)).lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
                if let note = event.note { Text(verbatim: note).font(.system(size: 11)).foregroundStyle(SkyColor.quiet).fixedSize() }
            }
            .accessibilityElement(children: .combine)
            if let host = event.host {
                RealClickButton(title: "Join", label: "Join on \(host)", help: host) { act(.join(event.id)) }.frame(width: 48, height: 22)
            }
        }
        .frame(height: Self.rowHeight)
    }
}
