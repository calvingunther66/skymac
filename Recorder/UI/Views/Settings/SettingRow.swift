import SkymacLook
import SwiftUI

// The one plain row of the settings pages: the label, a short help below, and the control at the right.

private struct ShownSettingKey: EnvironmentKey { static let defaultValue: String? = nil }

extension EnvironmentValues {
    /// The row that a search or a link just led to.
    var shownSetting: String? {
        get { self[ShownSettingKey.self] }
        set { self[ShownSettingKey.self] = newValue }
    }
}

/// A settings page that scrolls to one of its rows and marks it for a moment.
public struct SettingsScroll<Content: View>: View {
    private let title: String
    private let target: String?
    private let arrived: () -> Void
    private let content: Content
    @State private var shown: String?

    public init(_ title: String, target: String? = nil, arrived: @escaping () -> Void = {}, @ViewBuilder content: () -> Content) {
        (self.title, self.target, self.arrived, self.content) = (title, target, arrived, content())
    }

    public var body: some View {
        ScrollViewReader { proxy in
            PageScroll(title) { content }
                .environment(\.shownSetting, shown)
                .task(id: target) {
                    guard let target else { return }
                    // One layout pass, so that the row is there.
                    try? await Task.sleep(for: .milliseconds(60))
                    guard !Task.isCancelled else { return }
                    proxy.scrollTo(target, anchor: .center)
                    shown = target
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled else { return }
                    shown = nil
                    arrived()
                }
        }
    }
}

public struct SettingRow<Control: View>: View {
    private let label: String
    private let help: String?
    private let id: String?
    private let control: Control
    @Environment(\.shownSetting) private var shown

    public init(_ label: String, help: String? = nil, id: String? = nil, @ViewBuilder control: () -> Control) {
        (self.label, self.help, self.id, self.control) = (label, help, id, control())
    }

    public var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 24) {
                words.frame(minWidth: 220, idealWidth: 280, maxWidth: .infinity, alignment: .leading)
                control.fixedSize()
            }
            VStack(alignment: .leading, spacing: 6) {
                words
                control
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(id != nil && shown == id ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .padding(.horizontal, -6)
        .id(id ?? "row:" + label)
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).fixedSize(horizontal: false, vertical: true)
            if let help { SettingNote(help) }
        }
    }
}

/// A switch in a row. The label says what happens when it is on.
public struct SettingToggle: View {
    private let label: String
    private let help: String?
    private let id: String?
    @Binding private var isOn: Bool

    public init(_ label: String, help: String? = nil, id: String? = nil, isOn: Binding<Bool>) {
        (self.label, self.help, self.id, _isOn) = (label, help, id, isOn)
    }

    public var body: some View {
        SettingRow(label, help: help, id: id) {
            Toggle(label, isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }
}

/// A slider in a row, with its value and unit beside it. It moves in steps without drawing them.
struct SettingSlider: View {
    let label: String
    var help: String? = nil
    var id: String? = nil
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let text: String

    var body: some View {
        SettingRow(label, help: help, id: id) {
            HStack(spacing: 10) {
                Slider(
                    value: Binding(get: { value }, set: { value = min(range.upperBound, range.lowerBound + (($0 - range.lowerBound) / step).rounded() * step) }),
                    in: range
                )
                .frame(width: 180)
                .accessibilityLabel(label)
                .accessibilityValue(text)
                Text(text).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 64, alignment: .trailing)
            }
        }
    }
}

public struct SettingNote: View {
    private let text: String

    public init(_ text: String) { self.text = text }

    public var body: some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
