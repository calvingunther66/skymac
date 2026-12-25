import Recorder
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
                else if recorder.state == .ready { Button("Start Recording") { recorder.startRecording() } }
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
        .frame(width: 520)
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

/// What the person taught.
struct SkillsView: View {
    let store: SkillStore
    @State private var skills: [Skill] = []
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 0) {
            SkyDissolve().scaleEffect(y: -1)
            if skills.isEmpty {
                VStack(spacing: 14) {
                    SkyCursor(state: .watching, cell: 4).accessibilityHidden(true)
                    Text("Nothing learned yet").font(.title3.weight(.semibold))
                    Text("Choose Watch Me in skymac’s menu, or say “watch me file an expense”. Do it once. Then say “done”.")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 340)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 14) { ForEach(skills) { card($0) } }.padding(20)
                }
            }
            if let problem { Text(problem).font(.footnote).foregroundStyle(.red).padding(8) }
        }
        .frame(width: 560, height: 460)
        // Claude can add one while this is open.
        .task {
            while !Task.isCancelled {
                let now = store.all()
                if now != skills { skills = now }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func card(_ skill: Skill) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(skill.id.replacing("-", with: " ")).font(.headline)
            Text(skill.summary).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            DisclosureGroup("Steps") {
                Text(skill.steps).font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
            }
            HStack {
                if let learned = skill.learned { Text("Learned \(learned.formatted(date: .abbreviated, time: .omitted))").font(.footnote).foregroundStyle(.secondary) }
                Spacer()
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([skill.file]) }
                Button("Move to Trash") {
                    do {
                        try store.remove(skill.id)
                        (skills, problem) = (store.all(), nil)
                    } catch { problem = error.localizedDescription }
                }
            }
            .controlSize(.small)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .skyCard(.learned)
    }
}
