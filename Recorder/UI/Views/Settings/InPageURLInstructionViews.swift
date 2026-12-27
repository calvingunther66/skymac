import SwiftUI

struct InPageURLInstructionsDisclosure<Content: View>: View {
    let title: String
    @Binding var isExpanded: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        DisclosureGroup(title, isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 8) { content() }
                .font(.callout)
                .padding(.top, 6)
        }
    }
}

struct InPageURLSecurityWarning: View {
    let showSafariSpecificLine: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Important security warning", systemImage: "exclamationmark.triangle").font(.callout.weight(.semibold))
            if showSafariSpecificLine {
                SettingNote("Safari may show a very severe warning when you enable this setting.")
            }
            SettingNote("After turning this on, be very careful which apps you grant Automation permission to. Granting it to untrusted apps can expose you to account takeover or data theft.")
            SettingNote("skymac only uses this access to extract in-page browser URLs, mouse position, and video playback position.")
        }
    }
}
