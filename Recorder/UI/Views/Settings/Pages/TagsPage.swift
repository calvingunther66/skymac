import SkymacLook
import SwiftUI

struct TagLine: Identifiable {
    let id: Int64
    let name: String
    let segments: Int
}

/// The tags of the history. Plain values.
struct TagsPage: View {
    /// Nil while they are being read.
    let tags: [TagLine]?
    var problem: String?
    @Binding var newName: String
    @Binding var newColor: Color
    var isCreating = false
    var createProblem: String?
    var create: () -> Void = {}
    var color: (Int64) -> Binding<Color> = { _ in .constant(.gray) }
    var delete: (Int64) -> Void = { _ in }

    var body: some View {
        PageSection(title: "Your tags") {
            SettingRow("New tag", id: "tags.manage") {
                HStack {
                    TextField("Name", text: $newName).textFieldStyle(.roundedBorder).frame(width: 180).onSubmit(create)
                    ColorPicker("Tag color", selection: $newColor, supportsOpacity: false).labelsHidden()
                    Button(isCreating ? "Creating…" : "Create", action: create)
                        .disabled(isCreating || newName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .disabled(isCreating)
            }
            if let createProblem { Label(createProblem, systemImage: "exclamationmark.triangle").font(.callout) }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle").fixedSize(horizontal: false, vertical: true)
            } else if let tags {
                if tags.isEmpty { SettingNote("No tags yet.") }
                ForEach(tags) { tag in
                    HStack(spacing: 10) {
                        ColorPicker("Color of \(tag.name)", selection: color(tag.id), supportsOpacity: false).labelsHidden()
                        Text(tag.name)
                        Text("\(tag.segments) session\(tag.segments == 1 ? "" : "s")").font(.callout).foregroundStyle(.secondary)
                        Spacer(minLength: 12)
                        Button("Delete…") { delete(tag.id) }.accessibilityLabel("Delete \(tag.name)")
                    }
                }
            } else {
                SettingNote("Loading…")
            }
        }
    }
}
