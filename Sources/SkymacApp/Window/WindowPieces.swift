import AppKit
import SkymacControl
import SwiftUI

/// A quiet page: a title, then sections apart by space and hairlines.
struct PageScroll<Content: View, Trailing: View>: View {
    private let title: String
    private let trailing: Trailing
    private let content: Content

    init(title: String, @ViewBuilder trailing: () -> Trailing, @ViewBuilder content: () -> Content) {
        (self.title, self.trailing, self.content) = (title, trailing(), content())
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.title.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 12)
                    trailing
                }
                content
            }
            .padding(28)
            .frame(maxWidth: 860, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }
}

extension PageScroll where Trailing == EmptyView {
    init(_ title: String, @ViewBuilder content: () -> Content) { self.init(title: title, trailing: { EmptyView() }, content: { content() }) }
}

struct PageSection<Content: View>: View {
    private let title: String
    private let content: Content

    init(title: String, @ViewBuilder content: () -> Content) { (self.title, self.content) = (title, content()) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Divider()
            content
        }
    }
}

/// A button that only a person's own click presses, drawn and checked as on the approval card.
struct RealClickButton: NSViewRepresentable {
    let title: String
    let action: () -> Void

    func makeNSView(context _: Context) -> RealButtonView { RealButtonView(title, false, action) }
    func updateNSView(_: RealButtonView, context _: Context) {}
}

/// A switch that only a person's own click turns. It shows what it is told, and asks for the change.
struct RealClickSwitch: NSViewRepresentable {
    let label: String
    let isOn: Bool
    let turn: (Bool) -> Void

    func makeNSView(context _: Context) -> RealSwitchView { RealSwitchView() }

    func updateNSView(_ view: RealSwitchView, context _: Context) {
        view.state = isOn ? .on : .off
        view.turn = turn
        view.setAccessibilityLabel(label)
    }
}

/// It never passes a click or a key on to NSSwitch, which would turn by itself.
final class RealSwitchView: NSSwitch {
    var turn: (Bool) -> Void = { _ in }
    private var isDown = false

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
    override func accessibilityPerformPress() -> Bool { false }
    override func performClick(_: Any?) {}
    /// Tab moves on. Space and the rest do nothing.
    override func keyDown(with event: NSEvent) { if event.keyCode == 48 { super.keyDown(with: event) } }
    override func mouseDown(with event: NSEvent) { isDown = RealClick.made(event) }
    override func mouseDragged(with _: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        let pressed = isDown && RealClick.made(event) && bounds.contains(convert(event.locationInWindow, from: nil))
        isDown = false
        if pressed { turn(state != .on) }
    }
}
