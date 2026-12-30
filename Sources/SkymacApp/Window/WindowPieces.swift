import AppKit
import SkymacControl
import SwiftUI

/// A button that only a person's own click presses, drawn and checked as on the approval card.
struct RealClickButton: NSViewRepresentable {
    let title: String
    /// What VoiceOver says, where the title alone does not say what it is for.
    var label: String?
    var isEnabled = true
    /// Shown under the pointer, and said by VoiceOver.
    var help: String?
    let action: () -> Void

    func makeNSView(context _: Context) -> RealButtonView {
        let button = RealButtonView(title, false, action)
        if let label { button.setAccessibilityLabel(label) }
        button.isEnabled = isEnabled
        (button.toolTip, _) = (help, button.setAccessibilityHelp(help))
        return button
    }
    func updateNSView(_ button: RealButtonView, context _: Context) {
        button.isEnabled = isEnabled
        if let label { button.setAccessibilityLabel(label) }
        if button.toolTip != help { (button.toolTip, _) = (help, button.setAccessibilityHelp(help)) }
    }
}
