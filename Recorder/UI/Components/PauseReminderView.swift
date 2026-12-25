import SwiftUI

/// A floating notification view that appears in the top-right corner
/// when capturing has been paused for 5 minutes
/// Design matches Rewind AI's pause notification style
public struct PauseReminderView: View {

    // MARK: - Properties

    let title: String
    let onResumeCapturing: () -> Void
    let onRemindMeLater: () -> Void
    let onEditIntervalInSettings: () -> Void
    let onDismiss: () -> Void

    @State private var isHovering = false

    // MARK: - Body

    public var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            // Close button
            HStack {
                Spacer()
                Button(action: onDismiss) {
                    RecorderSymbol("xmark", size: 10, weight: .medium)
                        .foregroundColor(.recorderInk2)
                        .frame(width: 20, height: 20)
                        .background(isHovering ? Color.recorderSurfaceHover : Color.recorderSurfaceSunken)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
                .onHover { hovering in
                    isHovering = hovering
                }
            }
            .padding(.trailing, 12)
            .padding(.top, 12)

            // Main content
            VStack(spacing: 16) {
                // Status text
                Text(title)
                    .font(.recorderCalloutMedium)
                    .foregroundColor(.recorderInk)

                // Primary action button
                Button(action: onResumeCapturing) {
                    Text("Resume Capturing")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(RecorderButtonStyle(.primary))

                // Secondary action button
                Button(action: onRemindMeLater) {
                    Text("Remind Me Later")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(RecorderButtonStyle(.secondary))

                // Settings shortcut link
                Button(action: onEditIntervalInSettings) {
                    Text("Edit interval in Settings")
                        .font(.recorderCaption2)
                        .foregroundColor(.recorderAccent)
                        .underline()
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
        .frame(width: 220)
        .background(
            RoundedRectangle(cornerRadius: .radiusMd, style: .continuous)
                .fill(Color.recorderSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: .radiusMd, style: .continuous)
                .stroke(Color.recorderBorder, lineWidth: 1)
        )
        .recorderElevation(.md)
    }
}

// MARK: - Preview

#if DEBUG
struct PauseReminderView_Previews: PreviewProvider {
    static var previews: some View {
        ZStack {
            Color.recorderPage
                .ignoresSafeArea()

            VStack {
                HStack {
                    Spacer()
                    PauseReminderView(
                        title: "skymac is paused.",
                        onResumeCapturing: {},
                        onRemindMeLater: {},
                        onEditIntervalInSettings: {},
                        onDismiss: {}
                    )
                    .padding()
                }
                Spacer()
            }
        }
        .frame(width: 400, height: 300)
    }
}
#endif
