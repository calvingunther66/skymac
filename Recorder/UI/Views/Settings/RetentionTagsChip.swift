import SwiftUI
import RecorderShared

struct RetentionTagsChip<PopoverContent: View>: View {
    let selectedTagIds: Set<Int64>
    let availableTags: [Tag]
    @Binding var isPopoverShown: Bool
    @ViewBuilder var popoverContent: () -> PopoverContent

    @State private var isHovered = false

    private var selectedTags: [Tag] {
        availableTags.filter { selectedTagIds.contains($0.id.value) }
    }

    private var isActive: Bool {
        !selectedTagIds.isEmpty
    }

    var body: some View {
        Button(action: {
            isPopoverShown.toggle()
        }) {
            HStack(spacing: 6) {
                RecorderSymbol("tag.fill", size: 12)

                if selectedTags.count == 1 {
                    Text(selectedTags[0].name)
                        .font(.recorderCaption)
                        .lineLimit(1)
                } else if selectedTags.count > 1 {
                    Text("\(selectedTags.count) tags")
                        .font(.recorderCaption)
                } else {
                    Text("None")
                        .font(.recorderCaption)
                }

                RecorderSymbol("chevron.down", size: 10, weight: .semibold)
                    .rotationEffect(.degrees(isPopoverShown ? 180 : 0))
            }
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: selectedTagIds)
            .foregroundColor(isActive ? .recorderInk : .recorderInk2)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: .radiusSm, style: .continuous)
                    .fill(isActive ? Color.recorderAccentWash : (isHovered ? Color.recorderSurfaceHover : Color.recorderSurfaceSunken))
                    .overlay(
                        RoundedRectangle(cornerRadius: .radiusSm, style: .continuous)
                            .stroke(isActive ? Color.recorderAccent : Color.recorderBorderStrong, lineWidth: 1)
                    )
            )
            .recorderFocusRing(cornerRadius: .radiusSm)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
            if hovering { NSCursor.pointingHand.push() } else { NSCursor.pop() }
        }
        .popover(isPresented: $isPopoverShown, arrowEdge: .bottom) {
            popoverContent()
        }
    }
}
