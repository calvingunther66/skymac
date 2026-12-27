import AppKit
import SkymacLook
import SkymacMemory
import SwiftUI

/// How often the journal saw a skill read, and when last. It only knows what is kept.
struct SkillUse: Equatable {
    var times = 0
    var last = Date.distantPast

    static func uses(_ entries: [Journal.Entry]) -> [String: SkillUse] {
        entries.reduce(into: [:]) { uses, entry in
            for id in Set(entry.skills) {
                var use = uses[id, default: SkillUse()]
                use.times += 1
                use.last = max(use.last, entry.started)
                uses[id] = use
            }
        }
    }

    /// `keeps`: how many days the journal goes back. 0 is forever.
    func text(_ keeps: Int) -> String {
        let span = keeps == 0 ? "" : keeps == 365 ? " in the last year" : " in the last \(keeps) days"
        return "Used \(ActivityWords.count(times, "time"))\(span), last on \(last.formatted(date: .abbreviated, time: .omitted))"
    }
}

/// What the person taught.
struct SkillsPage: View {
    var skills: [Skill] = []
    var uses: [String: SkillUse] = [:]
    var keeps = 30
    var problem: String?
    var trash: (Skill) -> Void = { _ in }
    var watch: () -> Void = {}
    @State private var query = ""

    private var shown: [Skill] {
        query.isEmpty ? skills : skills.filter { "\($0.id.replacing("-", with: " ")) \($0.summary) \($0.steps)".localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        VStack(spacing: 0) {
            SkyDissolve().scaleEffect(y: -1)
            PageScroll(title: "Skills") {
                Button("Watch Me", action: watch)
            } content: {
                Text("To teach one, choose Watch Me, or say “watch me file an expense”. Do it once. Then say “done”.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let problem { Label(problem, systemImage: "exclamationmark.triangle") }
                if skills.isEmpty {
                    VStack(spacing: 14) {
                        SkyCursor(state: .watching, cell: 4).accessibilityHidden(true)
                        Text("Nothing learned yet").font(.title3.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 40)
                } else {
                    TextField("Search skills", text: $query).textFieldStyle(.roundedBorder).frame(maxWidth: 320)
                    if shown.isEmpty { Text("No skill has those words.").foregroundStyle(.secondary) }
                    VStack(spacing: 14) { ForEach(shown) { card($0) } }
                }
            }
        }
    }

    private func card(_ skill: Skill) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(skill.id.replacing("-", with: " ")).font(.headline).accessibilityAddTraits(.isHeader)
            Text(skill.summary).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            DisclosureGroup("Steps") {
                Text(skill.steps).font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
            }
            if let learned = skill.learned { Text("Learned \(learned.formatted(date: .abbreviated, time: .omitted))").font(.footnote).foregroundStyle(.secondary) }
            if let use = uses[skill.id] { Text(use.text(keeps)).font(.footnote).foregroundStyle(.secondary) }
            HStack {
                Spacer()
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([skill.file]) }
                Button("Move to Trash") { trash(skill) }
            }
            .controlSize(.small)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .skyCard(.learned)
    }
}
