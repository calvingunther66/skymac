import Recorder
import SkymacLook
import SkymacMemory
import SwiftUI

/// What is recorded, and whether Claude may read it.
struct HistoryView: View {
    let history: History
    @AppStorage(MemoryTools.historyKey) private var usesHistory = true
    @State private var health: RecordingHealth?
    @State private var problem: String?
    private let recorder = RecorderHost.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("skymac records your screen on this Mac. When you ask Claude about something you saw, or show it how to do something, skymac looks there and sends Claude what it finds.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Toggle("Let Claude look in the history", isOn: $usesHistory)
            row("Screen", isGood: recorder.isRecording && !recorder.isInterrupted, screen) {
                if recorder.isRecording { Button("Open Timeline") { recorder.showTimeline() } }
                else if recorder.state == .ready { Button("Start Recording") { RecordingSwitch.recorder.start() } }
            }
            row("Clicks and keys", isGood: recorder.clicksProblem(health) == nil, clicks) {
                if recorder.state == .ready, !recorder.recordsClicks || !recorder.mayRecordClicks {
                    Button("Turn On") { Task { await recorder.recordClicks() } }
                }
            }
            HStack {
                Text("What you type is never recorded, only how many characters. Apps and sites on your private list, password managers and what you hid in the timeline stay out of every answer.")
                    .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                Button("Settings…") { recorder.showSettings() }.disabled(recorder.state != .ready)
            }
            if let problem { Text(problem).font(.footnote).foregroundStyle(.red) }
        }
        .padding(24)
        .frame(maxWidth: 560, alignment: .leading)
        .task {
            while !Task.isCancelled {
                do { (health, problem) = (try await history.health(), nil) } catch { problem = "Not readable: \(error.localizedDescription)" }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private var screen: String {
        switch recorder.state {
        case .failed(let why): return why
        case .starting: return "Starting."
        case .ready: break
        }
        if !recorder.isRecording {
            return recorder.pauseRemaining.map { "Paused for another \(Duration.seconds($0).formatted(.time(pattern: .minuteSecond)))." } ?? "Off."
        }
        if recorder.isInterrupted { return "It can’t be saved right now. skymac keeps trying." }
        guard let last = health?.lastPicture else { return "Nothing yet." }
        return "Last picture \(last.formatted(.relative(presentation: .named)))."
    }

    private var clicks: String {
        if !recorder.recordsClicks { return "Off. Without them, Claude sees which windows you used, but not what you pressed." }
        if let problem = recorder.clicksProblem(health) { return problem }
        guard let last = health?.lastAction else { return "On. Nothing yet." }
        return "Last one \(last.formatted(.relative(presentation: .named)))."
    }

    private func row(_ title: String, isGood: Bool, _ text: String, @ViewBuilder button: () -> some View) -> some View {
        HStack(spacing: 14) {
            Image(systemName: isGood ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: 20)).foregroundStyle(isGood ? Color.green : Color.agent)
                .accessibilityLabel(isGood ? "Working" : "Needs attention")
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            button()
        }
    }
}
