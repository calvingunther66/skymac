import Charts
import SkymacControl
import SkymacLook
import SwiftUI

/// What the sealed details of a row may show, and how to ask for them. Plain, so that the page can be drawn with made-up data.
struct DetailAccess {
    var state = DetailLock.State.locked
    var showsFreely = false
    /// The switch is being turned, and what is kept sealed again.
    var isTurning = false
    /// Nil unless the lock is open.
    var details: (Journal.Entry) -> Details? = { _ in nil }
    var show: () -> Void = {}
    var turn: (Bool) -> Void = { _ in }
    /// The conversations that are still there to go on with.
    var continuable: Set<UUID> = []
    var resume: (UUID) -> Void = { _ in }
}

/// What Claude and the quick rules did, by day, newest first.
struct ActivityPage: View {
    let entries: [Journal.Entry]
    var access = DetailAccess()
    var clear: () -> Void = {}
    var now = Date.now
    @Binding var open: Set<UUID>
    /// "Keep activity for", in days. 0 is forever.
    var keeps = 30
    var stored: [SessionFiles.Kept] = []
    var keep: (Int) -> Void = { _ in }
    var remove: (UUID) -> Void = { _ in }
    /// By folder id, for the open entries whose commands had one.
    var files: [String: Hands.KeptFiles] = [:]
    /// The person's Show Files, with the folder's id.
    var showFiles: (String) -> Void = { _ in }
    /// A shorter length that waits for a yes.
    @State private var shorter: Int?
    @State private var removing: UUID?
    @State private var filter = ActivityFilter.all
    @State private var isClearing = false

    var body: some View {
        PageScroll(title: "Activity") {
            Button("Clear Activity…") { isClearing = true }.disabled(entries.isEmpty)
        } content: {
            DetailsSwitch(access: access)
            keeping
            if entries.isEmpty {
                Text("Nothing yet. What you ask of skymac is listed here, in general words, \(ActivityWords.kept(keeps)).")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                chart
                list
            }
            earlier
        }
        .confirmationDialog("Clear Activity?", isPresented: $isClearing) {
            Button("Clear Activity", role: .destructive, action: clear)
        } message: {
            Text("This removes every entry here, its details and its stored conversation. Earlier conversations stay until you remove them. It cannot be undone.")
        }
        .confirmationDialog("Keep activity for a shorter time?", isPresented: Binding(get: { shorter != nil }, set: { if !$0 { shorter = nil } }), presenting: shorter) { days in
            Button("Remove and Keep \(ActivityWords.length(days: days))", role: .destructive) { keep(days) }
        } message: { days in
            let lost = losing(days)
            Text(ActivityWords.removal(requests: lost.requests, conversations: lost.conversations))
        }
        .confirmationDialog("Remove this conversation?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { id in
            Button("Remove", role: .destructive) { remove(id) }
        } message: { _ in
            Text("This removes what skymac and Claude Code keep of it on this Mac. It cannot be undone.")
        }
    }

    /// What a shorter length would remove. Earlier conversations are only removed by the person.
    private func losing(_ days: Int) -> (requests: Int, conversations: Int) {
        let oldest = Journal.cutoff(days, now: now)
        let staying = Set(entries.filter { $0.ended > oldest }.compactMap(\.session))
        return (entries.count { $0.ended <= oldest }, stored.count { !$0.isEarlier && $0.used <= oldest && !staying.contains($0.id) })
    }

    private var keeping: some View {
        VStack(alignment: .leading, spacing: 4) {
            // Longer acts at once. Shorter asks first, if it would remove anything.
            Picker(
                "Keep activity for",
                selection: Binding(
                    get: { keeps },
                    set: { days in
                        let lost = losing(days)
                        if lost.requests + lost.conversations > 0 { shorter = days } else { keep(days) }
                    })
            ) {
                ForEach(Journal.lengths, id: \.self) { Text(ActivityWords.length(days: $0)).tag($0) }
            }
            .fixedSize()
            Text("Stored conversations open only on this Mac, and are lost if it is erased. \(storedSize) What was sent to Claude is also kept by Anthropic under your account settings, which this does not change.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var storedSize: String {
        let bytes = stored.reduce(0) { $0 + $1.bytes }
        return bytes == 0 ? "None are stored yet." : "They take \(bytes.formatted(.byteCount(style: .file)))."
    }

    @ViewBuilder private var earlier: some View {
        let conversations = stored.filter(\.isEarlier)
        if !conversations.isEmpty {
            PageSection(title: "Earlier conversations") {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(conversations) { conversation in
                        HStack(spacing: 10) {
                            Text(conversation.used.formatted(date: .abbreviated, time: .shortened))
                            Text(conversation.bytes.formatted(.byteCount(style: .file))).foregroundStyle(.secondary)
                            Spacer(minLength: 12)
                            ContinueButton(access: access, id: conversation.id)
                            Button("Remove…") { removing = conversation.id }
                        }
                    }
                }
            }
        }
    }

    /// As many days as are kept, and thirty at most.
    private var days: Int { keeps == 0 ? 30 : min(keeps, 30) }

    private var chart: some View {
        PageSection(title: "Requests in the last \(days) days") {
            Chart(ActivityBar.bars(entries, now: now, length: days)) { bar in
                BarMark(x: .value("Day", bar.day, unit: .day), y: .value("Requests", bar.count))
                    .foregroundStyle(by: .value("By", ActivityWords.maker(bar.maker)))
                    .accessibilityLabel("\(bar.day.formatted(date: .abbreviated, time: .omitted)), \(ActivityWords.maker(bar.maker))")
                    .accessibilityValue(ActivityWords.count(bar.count, "request"))
            }
            .chartForegroundStyleScale(["Claude": SkyColor.think, "On this Mac": SkyColor.remember])
            .chartXScale(domain: span)
            .chartLegend(position: .bottom, alignment: .leading)
            .frame(height: 120)
        }
    }

    /// Whole days, today the last.
    private var span: ClosedRange<Date> {
        let today = Calendar.current.startOfDay(for: now)
        return today.addingTimeInterval(Double(1 - days) * 86_400)...today.addingTimeInterval(86_400)
    }

    @ViewBuilder private var list: some View {
        Picker("Show", selection: $filter) {
            ForEach(ActivityFilter.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented).fixedSize()
        let shown = ActivityDay.days(entries.filter(filter.has))
        if shown.isEmpty { Text("Nothing of that kind.").foregroundStyle(.secondary) }
        // Rows and headings in one lazy stack, so that a long list stays quick.
        LazyVStack(alignment: .leading, spacing: 8) {
            ForEach(shown) { day in
                Section {
                    ForEach(day.entries) { entry in
                        VStack(alignment: .leading, spacing: 8) {
                            Button {
                                if open.remove(entry.id) == nil { open.insert(entry.id) }
                            } label: {
                                ActivityRow(entry: entry, isOpen: open.contains(entry.id))
                            }
                            .buttonStyle(.plain)
                            .accessibilityValue(open.contains(entry.id) ? "Open" : "Closed")
                            if open.contains(entry.id) { ActivityFacts(entry: entry, access: access, files: files, showFiles: showFiles).padding(.leading, 20).padding(.bottom, 8) }
                            Divider()
                        }
                    }
                } header: {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(day.day.formatted(.dateTime.weekday(.wide).day().month(.wide))).font(.headline).accessibilityAddTraits(.isHeader)
                        Divider()
                    }
                    .padding(.top, 16)
                }
            }
        }
    }
}

/// The owner's switch: with it off, the details ask for Touch ID or the password each time.
struct DetailsSwitch: View {
    let access: DetailAccess

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Text("Show details without unlocking")
                    .accessibilityHidden(true)
                Spacer(minLength: 12)
                // An ordinary switch, for the keyboard and VoiceOver too: turning it on asks for Touch ID or the password.
                Toggle("Show details without unlocking", isOn: Binding(get: { access.showsFreely }, set: { access.turn($0) }))
                    .toggleStyle(.switch).labelsHidden()
                    // Turning it off needs no question, so it stays possible when details cannot be read.
                    .disabled(access.isTurning || access.state == .asking || (access.state == .unavailable && !access.showsFreely))
            }
            if access.isTurning, access.state != .asking {
                Text("Sealing the kept details again…").font(.callout).foregroundStyle(.secondary)
            }
            Text(explanation)
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("Claude Code keeps its own record of your requests. It is not locked until the conversation is over. Then skymac moves it away and seals it.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var explanation: String {
        if access.state == .unavailable { return "Details can’t be read on this Mac." }
        return access.showsFreely
            ? "On: the words of your requests and their steps can be read here without asking. Other programs that run as you could read them too."
            : "Off: the words of your requests and their steps need Touch ID or your password, each time."
    }
}

/// With the switch off, Touch ID or the password follows, so it is an ordinary button, for the keyboard and
/// VoiceOver too. With it on nothing follows, and only a real click sends an old conversation to Claude again.
struct ContinueButton: View {
    let access: DetailAccess
    let id: UUID

    var body: some View {
        if access.showsFreely {
            RealClickButton(title: "Continue…", action: { access.resume(id) }).frame(width: 110, height: 30)
        } else {
            Button("Continue…") { access.resume(id) }.disabled(access.isTurning)
        }
    }
}

/// One request in one line, or two where the window is narrow.
struct ActivityRow: View {
    let entry: Journal.Entry
    var isOpen: Bool?
    /// Where no heading says which day it is, an earlier one shows its date in place of the time.
    var saysDay = false

    private var when: Date.FormatStyle {
        saysDay && !Calendar.current.isDateInToday(entry.started) ? .dateTime.month(.abbreviated).day() : .dateTime.hour().minute()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if let isOpen { Image(systemName: isOpen ? "chevron.down" : "chevron.right").imageScale(.small).frame(width: 10).accessibilityHidden(true) }
            Text(entry.started, format: when).monospacedDigit().foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    Text(ActivityWords.title(entry)).lineLimit(1).fixedSize()
                    Spacer(minLength: 12)
                    facts
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(ActivityWords.title(entry)).fixedSize(horizontal: false, vertical: true)
                    facts
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private var facts: some View {
        Text("\(ActivityWords.maker(entry.by)) · \(ActivityWords.ending(entry)) · \(ActivityWords.length(entry))")
            .font(.callout).foregroundStyle(.secondary).lineLimit(1)
    }
}

/// An open row: the general facts, and below them the details or the way to them.
private struct ActivityFacts: View {
    let entry: Journal.Entry
    let access: DetailAccess
    var files: [String: Hands.KeptFiles] = [:]
    var showFiles: (String) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !entry.steps.isEmpty { fact("Steps", [ActivityWords.steps(entry.steps)]) }
            if !entry.apps.isEmpty { fact("Apps", [ActivityWords.unique(entry.apps).joined(separator: ", ")]) }
            if !entry.skills.isEmpty { fact("Skills used", [entry.skills.joined(separator: ", ")]) }
            if !entry.approvals.isEmpty { fact("Asked you", entry.approvals.map(ActivityWords.answer)) }
            if !entry.refusals.isEmpty { fact("Refused", entry.refusals.map(ActivityWords.refusal)) }
            if let extra = entry.access { fact("Extra access", extra.map(ActivityWords.access)) }
            if let commands = entry.commands { fact("Commands", ActivityWords.commands(commands)) }
            ForEach(folders, id: \.id) { folder in
                HStack(spacing: 10) {
                    if case .kept(_, let canOpen) = folder.files {
                        RealClickButton(title: "Show Files", isEnabled: canOpen, action: { showFiles(folder.id) }).frame(width: 100, height: 28).id(folder.id)
                    }
                    Text(ActivityWords.files(folder.files)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let model = entry.model, entry.by == .claude { fact("Model", [entry.tokens.map { "\(model), \($0.formatted()) tokens" } ?? model]) }
            details
            if let id = entry.session, access.continuable.contains(id) { ContinueButton(access: access, id: id) }
        }
    }

    /// The folders that are still there, or one line to say that all are gone.
    private var folders: [(id: String, files: Hands.KeptFiles)] {
        let all = (entry.commandFolders ?? []).compactMap { id in files[id].map { (id: id, files: $0) } }
        let there = all.filter { $0.files != .gone }
        return there.isEmpty ? Array(all.prefix(1)) : there
    }

    private func fact(_ title: String, _ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(Array(lines.enumerated()), id: \.offset) { Text(verbatim: $0.element).font(.callout).fixedSize(horizontal: false, vertical: true) }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var details: some View {
        if entry.sealed == nil {
            note("No details were kept for this request.")
        } else if let details = access.details(entry) {
            fact("You asked", [details.words])
            if let extra = details.access { fact("Extra access, in full", extra) }
            if let commands = details.commands { fact("Commands, in full", commands) }
            if !details.steps.isEmpty {
                fact("Each step", details.steps.map { step in
                    [ActivityWords.step(step.kind), step.name.map { "“\($0)”" }, step.app].compactMap(\.self).joined(separator: " · ")
                })
            }
        } else if access.isTurning, access.state != .asking {
            note("Sealing the kept details again…")
        } else {
            switch access.state {
            case .locked:
                Button("Show Details…", action: access.show)
            case .asking:
                note("Waiting for Touch ID or your password.")
            case .open where access.showsFreely && entry.sealed?.key == .locked:
                // Turning the switch was cut off before it got to this one.
                note("Still locked. Turn the switch above off to read it with Touch ID or your password.")
            case .open, .unavailable:
                note("Details can’t be read on this Mac.")
            }
        }
    }

    private func note(_ text: String) -> some View { Text(text).font(.callout).foregroundStyle(.secondary) }
}
