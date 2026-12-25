import SwiftUI

struct InPageURLInstructionsDisclosure<Content: View>: View {
    let title: String
    @Binding var isExpanded: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: {
                withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
                    isExpanded.toggle()
                }
            }) {
                HStack(spacing: 10) {
                    Text(title)
                        .font(.recorderCaption2Bold)
                        .foregroundColor(.recorderPrimary)

                    Spacer()

                    RecorderSymbol("chevron.down", size: 10, weight: .semibold)
                        .foregroundColor(.recorderSecondary)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 10) {
                    content()
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(Color.recorderSurfaceSunken)
        .overlay(
            RoundedRectangle(cornerRadius: .radiusMd, style: .continuous)
                .stroke(Color.recorderBorder, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: .radiusMd, style: .continuous))
    }
}

struct InPageURLSecurityWarning: View {
    let showSafariSpecificLine: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            RecorderSymbol("exclamationmark.triangle.fill", size: 12)
                .foregroundColor(.recorderWarningText)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 4) {
                Text("Important security warning")
                    .font(.recorderCaption2Bold)
                    .foregroundColor(.recorderWarningText)

                if showSafariSpecificLine {
                    Text("Safari may show a very severe warning when you enable this setting.")
                        .font(.recorderMeta)
                        .foregroundColor(.recorderInk2)
                }

                Text("After turning this on, be very careful which apps you grant Automation permission to. Granting it to untrusted apps can expose you to account takeover or data theft.")
                    .font(.recorderMeta)
                    .foregroundColor(.recorderInk2)

                Text("skymac only uses this access to extract in-page browser URLs, mouse position, and video playback position.")
                    .font(.recorderMeta)
                    .foregroundColor(.recorderInk2)
            }
        }
        .padding(10)
        .background(Color.recorderWarningBg)
        .clipShape(RoundedRectangle(cornerRadius: .radiusSm, style: .continuous))
    }
}
