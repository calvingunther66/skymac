import AppKit
import SkymacLook
import SwiftUI

/// What the Files tab shows.
struct ShelfLook: Equatable {
    var rows: [ShelfRow] = []
    /// While skymac works, the names are not in the view tree.
    var isHidden = false
    /// Why something was not done.
    var note: String?
    var canAirDrop = false
    /// Promised files that have not arrived.
    var receiving = 0
}

struct FilesTab: View {
    static let empty = "Drag files here and pick them up again later. Your files stay where they are."
    static let kept = "✕ and Clear only take files off the shelf."
    static let keptCopies = "✕ and Clear take files off the shelf. skymac’s own copies go to the Trash."
    static let rowHeight: CGFloat = 28, removeWidth: CGFloat = 24

    let look: ShelfLook
    /// With "Show what skymac is doing" off, nothing is said about why.
    var isQuiet = false
    /// The most rows shown at once: fewer while extra access, work out of sight or a real notch takes room above.
    var most = 5
    var remove: (Int) -> Void = { _ in }
    var show: (Int) -> Void = { _ in }
    var clear: () -> Void = {}
    var airDrop: () -> Void = {}
    /// For a drag: one row's file, or all.
    var files: (Int?) -> [URL] = { _ in [] }
    var dragging: (Bool) -> Void = { _ in }

    /// Why something was not done, or else what is on its way.
    private var status: String? {
        look.note ?? (look.receiving == 0 ? nil : "Receiving \(look.receiving) file\(look.receiving == 1 ? "" : "s")…")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if look.isHidden {
                words(isQuiet ? "Hidden for now." : "Hidden while skymac works.")
            } else if look.rows.isEmpty {
                words(status ?? Self.empty)
            } else {
                ScrollView {
                    VStack(spacing: 0) { ForEach(look.rows) { row($0) } }
                }
                .frame(height: CGFloat(min(look.rows.count, most)) * Self.rowHeight)
                Text(verbatim: status ?? (look.rows.contains(where: \.isCopy) ? Self.keptCopies : Self.kept))
                    .font(.system(size: 11)).foregroundStyle(look.note == nil ? SkyColor.quiet : SkyColor.ink).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Text("Drag all").font(.system(size: 12, weight: .semibold)).padding(.horizontal, 12).frame(height: 22)
                        .background(.primary.opacity(0.12), in: .capsule)
                        .overlay { ShelfDragArea(files: { files(nil) }, dragging: dragging) }
                        // A drag cannot be made with VoiceOver: each row can be shown in the Finder.
                        .accessibilityHidden(true)
                    if look.canAirDrop { RealClickButton(title: "AirDrop…", action: airDrop).frame(width: 90, height: 22) }
                    Spacer(minLength: 0)
                    Button("Clear", action: clear).fixedSize().help(look.rows.contains(where: \.isCopy) ? Self.keptCopies : Self.kept)
                }
                .buttonStyle(IslandButton(height: 22))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func words(_ text: String) -> some View {
        Text(verbatim: text).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ file: ShelfRow) -> some View {
        HStack(spacing: 0) {
            Button { show(file.id) } label: {
                HStack(spacing: 8) {
                    Image(nsImage: NSWorkspace.shared.icon(for: file.type)).resizable().frame(width: 20, height: 20).opacity(file.isMissing ? 0.4 : 1)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: file.name).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                        Text(verbatim: file.detail).font(.system(size: 10)).foregroundStyle(SkyColor.quiet).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .frame(height: Self.rowHeight)
                .contentShape(Rectangle())
            }
            // It takes the mouse. VoiceOver presses the button below it.
            .overlay { if !file.isMissing { ShelfDragArea(files: { files(file.id) }, dragging: dragging, click: { show(file.id) }).accessibilityHidden(true) } }
            .accessibilityLabel(file.name)
            .accessibilityValue(file.detail)
            // A file that is not found can only be removed.
            .accessibilityRemoveTraits(file.isMissing ? .isButton : [])
            .accessibilityHint(file.isMissing ? "" : "Show in Finder")
            .accessibilityActions {
                if !file.isMissing { Button("Show in Finder") { show(file.id) } }
                Button("Remove") { remove(file.id) }
            }
            Button { remove(file.id) } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).foregroundStyle(SkyColor.quiet)
                    .frame(width: Self.removeWidth, height: Self.rowHeight, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Remove")
            .help(file.isCopy ? "Moves skymac’s copy to the Trash." : "Takes it off the shelf. The file itself stays.")
        }
        .buttonStyle(.plain)
    }
}
