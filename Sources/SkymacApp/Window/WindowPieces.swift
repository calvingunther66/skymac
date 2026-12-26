import AppKit
import SkymacControl
import SwiftUI

/// A button that only a person's own click presses, drawn and checked as on the approval card.
struct RealClickButton: NSViewRepresentable {
    let title: String
    let action: () -> Void

    func makeNSView(context _: Context) -> RealButtonView { RealButtonView(title, false, action) }
    func updateNSView(_: RealButtonView, context _: Context) {}
}
