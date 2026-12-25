import SwiftUI

// MARK: - Design-system components
//
// SwiftUI counterparts of the light / dark components: Badge, Meter, Switch, Field, Tile and a section
// header. Buttons and cards live in AppTheme.swift (`RecorderButtonStyle`, `.recorderCard()`).

// MARK: Badge

public enum RecorderBadgeTone: Sendable {
    case neutral, accent, good, warning, critical
}

/// Small status pill. Always carries a word; never rely on color alone.
public struct RecorderBadge: View {
    let text: String
    let tone: RecorderBadgeTone

    public init(_ text: String, tone: RecorderBadgeTone = .neutral) {
        self.text = text
        self.tone = tone
    }

    public var body: some View {
        Text(text)
            .font(.recorderLabel)
            .foregroundColor(foreground)
            .padding(.horizontal, 10)
            .padding(.vertical, 2)
            .background(Capsule(style: .continuous).fill(background))
    }

    private var foreground: Color {
        switch tone {
        case .neutral: return .recorderInk2
        case .accent: return .recorderInk
        case .good: return .recorderGood
        case .warning: return .recorderWarningText
        case .critical: return .recorderCritical
        }
    }

    private var background: Color {
        switch tone {
        case .neutral: return .recorderSurfaceSunken
        case .accent: return .recorderAccentWash
        case .good: return .recorderGoodBg
        case .warning: return .recorderWarningBg
        case .critical: return .recorderCriticalBg
        }
    }
}

// MARK: Meter

/// Progress or capacity as a smooth pill with a single solid accent fill.
public struct RecorderMeter: View {
    let value: Double
    let label: String
    var tint: Color = .recorderAccent

    public init(value: Double, label: String, tint: Color = .recorderAccent) {
        self.value = value
        self.label = label
        self.tint = tint
    }

    public var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule(style: .continuous).fill(Color.recorderSurfaceSunken)
                Capsule(style: .continuous)
                    .fill(tint)
                    .frame(width: max(0, min(1, value / 100)) * proxy.size.width)
                    .animation(.easeOut(duration: 0.4), value: value)
            }
            .overlay(Capsule(style: .continuous).stroke(Color.recorderBorder, lineWidth: 1))
            .clipShape(Capsule(style: .continuous))
        }
        .frame(height: 8)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue("\(Int(max(0, min(100, value)))) percent")
    }
}

// MARK: Switch

/// Toggles one setting immediately. Track uses `border-strong` when off and `accent` when on.
public struct RecorderSwitchStyle: ToggleStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 10) {
                RecorderSwitchTrack(isOn: configuration.isOn)
                configuration.label
                    .font(.recorderCallout)
                    .foregroundColor(.recorderInk)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
    }
}

struct RecorderSwitchTrack: View {
    let isOn: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule(style: .continuous)
                .fill(isOn ? Color.recorderAccent : Color.recorderSurface)
            Capsule(style: .continuous)
                .stroke(isOn ? Color.recorderAccent : Color.recorderBorderStrong, lineWidth: 1)
            Circle()
                .fill(isOn ? Color.recorderOnAccent : Color.recorderBorderStrong)
                .frame(width: 14, height: 14)
                .padding(3)
        }
        .frame(width: 38, height: 22)
        .opacity(isEnabled ? 1 : 0.5)
        .animation(.easeOut(duration: 0.18), value: isOn)
        .recorderFocusRing(cornerRadius: 11)
    }
}

extension View {
    /// Applies the design-system switch to `Toggle`.
    public func recorderSwitch() -> some View {
        self.toggleStyle(RecorderSwitchStyle())
    }
}

// MARK: Field

/// Text input: `surface` fill, `border-strong` edge, `radius-sm`, accent focus ring.
public struct RecorderFieldStyle: TextFieldStyle {
    public init() {}

    public func _body(configuration: TextField<Self._Label>) -> some View {
        RecorderFieldBody(content: configuration)
    }
}

private struct RecorderFieldBody<Content: View>: View {
    let content: Content
    @Environment(\.isEnabled) private var isEnabled
    @FocusState private var isFocused: Bool

    var body: some View {
        content
            .textFieldStyle(.plain)
            .font(.recorderCallout)
            .foregroundColor(.recorderInk)
            .focused($isFocused)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: .radiusSm, style: .continuous).fill(Color.recorderSurface))
            .overlay(
                RoundedRectangle(cornerRadius: .radiusSm, style: .continuous)
                    .stroke(isFocused ? Color.recorderAccent : Color.recorderBorderStrong, lineWidth: isFocused ? 2 : 1)
            )
            .recorderElevation(.sm)
            .opacity(isEnabled ? 1 : 0.5)
    }
}

/// Labeled field with optional hint and error. The error replaces the hint.
public struct RecorderField: View {
    let label: String
    @Binding var text: String
    var placeholder: String = ""
    var hint: String?
    var error: String?

    public init(_ label: String, text: Binding<String>, placeholder: String = "", hint: String? = nil, error: String? = nil) {
        self.label = label
        self._text = text
        self.placeholder = placeholder
        self.hint = hint
        self.error = error
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.recorderLabel)
                .recorderLabelTracking()
                .foregroundColor(.recorderInk2)
            TextField(placeholder, text: $text)
                .textFieldStyle(RecorderFieldStyle())
            if let error {
                Text(error).font(.recorderCaption).foregroundColor(.recorderCritical)
            } else if let hint {
                Text(hint).font(.recorderMeta).foregroundColor(.recorderMuted)
            }
        }
    }
}

// MARK: Tile

/// One stat: a label, a mono value and an optional hint in caption.
public struct RecorderTile: View {
    let label: String
    let value: String
    var hint: String?

    public init(label: String, value: String, hint: String? = nil) {
        self.label = label
        self.value = value
        self.hint = hint
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.recorderLabel)
                .recorderLabelTracking()
                .foregroundColor(.recorderInk2)
            Text(value)
                .font(.recorderLargeNumber)
                .monospacedDigit()
                .foregroundColor(.recorderInk)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .padding(.top, 2)
            if let hint {
                Text(hint)
                    .font(.recorderMeta)
                    .foregroundColor(.recorderMuted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .recorderCard()
    }
}

// MARK: Section header

/// `section-title` with an optional italic caption underneath, joined metadata style.
public struct RecorderSectionHeader: View {
    let title: String
    var subtitle: String?

    public init(_ title: String, subtitle: String? = nil) {
        self.title = title
        self.subtitle = subtitle
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.recorderTitle2).foregroundColor(.recorderInk)
            if let subtitle {
                Text(subtitle).font(.recorderMeta).foregroundColor(.recorderMuted)
            }
        }
    }
}
