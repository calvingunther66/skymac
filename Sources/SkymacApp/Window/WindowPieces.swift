import AppKit
import SkymacControl
import SwiftUI

/// A button that only a person's own click presses, drawn and checked as on the approval card.
struct RealClickButton: NSViewRepresentable {
    let title: String
    /// What VoiceOver says, where the title alone does not say what it is for.
    var label: String?
    var isEnabled = true
    let action: () -> Void

    func makeNSView(context _: Context) -> RealButtonView {
        let button = RealButtonView(title, false, action)
        if let label { button.setAccessibilityLabel(label) }
        button.isEnabled = isEnabled
        return button
    }
    func updateNSView(_ button: RealButtonView, context _: Context) { button.isEnabled = isEnabled }
}
