import AppKit
import SkymacLook
import SwiftUI

/// What the views need to draw the notch: the room at the top of its screen, and what it shows of the power.
struct NotchLook: Equatable {
    /// The menu bar's height.
    var band: CGFloat = IslandPlace.menuBar
    /// Of a real notch, and its width. Zero without one.
    var safeTop: CGFloat = 0, cutout: CGFloat = 0
    var showsBattery = true
    var power = PowerFacts()

    var rest: CGSize { safeTop > 0 ? CGSize(width: cutout + 128, height: safeTop) : CGSize(width: NotchView.restWidth, height: band) }
    var lip: CGSize { safeTop > 0 ? CGSize(width: cutout, height: safeTop) : NotchView.lip }
    /// Of a row that says what skymac does. Below a real notch.
    var rowHeight: CGFloat { safeTop > 0 ? safeTop + 30 : band }
}

extension NotchLook {
    @MainActor init(screen: NSScreen, power: PowerFacts) {
        let safeTop = screen.safeAreaInsets.top
        let cutout = safeTop > 0 ? screen.frame.width - (screen.auxiliaryTopLeftArea?.width ?? 0) - (screen.auxiliaryTopRightArea?.width ?? 0) : 0
        self.init(
            band: IslandPlace.band(screen: screen.frame, visible: screen.visibleFrame, safeTop: safeTop), safeTop: safeTop, cutout: cutout,
            showsBattery: NotchSettings.showsBattery, power: power)
    }
}

/// The notch's own surface: dark in both looks, hanging from the top edge.
struct NotchSurface: ViewModifier {
    var isLip = false
    /// Around what is live or open.
    var hasEdge = false
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = isLip ? SkyNotchShape(cell: 2, steps: 1) : SkyNotchShape()
        content
            .foregroundStyle(SkyColor.ink, SkyColor.quiet)
            .background(SkyColor.night, in: shape)
            .overlay {
                if (hasEdge || contrast == .increased) && !isLip {
                    SkyNotchEdge().fill(contrast == .increased ? SkyColor.ink : SkyColor.line, style: FillStyle(eoFill: true))
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .contentShape(shape)
            .environment(\.colorScheme, .dark)
    }
}

/// The notch with nothing to say: the cursor and the battery, or only a lip below the menus.
struct NotchView: View {
    nonisolated static let restWidth: CGFloat = 192
    nonisolated static let lip = CGSize(width: 64, height: 6)

    let isLip: Bool
    let isRecording: Bool
    let look: NotchLook
    var click: () -> Void = {}

    var body: some View {
        let size = isLip ? look.lip : look.rest
        content
            .frame(idealWidth: size.width, maxWidth: .infinity, idealHeight: size.height, maxHeight: .infinity)
            .modifier(NotchSurface(isLip: isLip))
            .onTapGesture(perform: click)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("skymac notch")
            .accessibilityValue([look.power.spoken, isRecording ? "recording" : nil].compactMap(\.self).joined(separator: ", "))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, click)
    }

    @ViewBuilder private var content: some View {
        if isLip {
            Color.clear
        } else {
            HStack(spacing: 4) {
                SkyCursor(state: .idle, cell: 1)
                if isRecording { Rectangle().fill(SkyColor.cellBlue).frame(width: 4, height: 4) }
                Spacer(minLength: 0)
                if look.showsBattery, let percent = look.power.percent {
                    BatteryCells(percent: percent, isCharging: look.power.isCharging)
                    Text(verbatim: "\(percent)%").font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(SkyColor.quiet)
                }
            }
            .padding(.horizontal, 12)
        }
    }
}

/// A battery in cells of 2 points, 16 by 8, with a bolt before it while it charges. Low is not orange: nothing is live.
struct BatteryCells: View {
    let percent: Int
    let isCharging: Bool

    var body: some View {
        HStack(spacing: 2) {
            if isCharging { cells([(2, 0), (1, 1), (0, 2), (1, 2), (2, 2), (1, 3), (0, 4)], width: 6, height: 10) }
            cells(outline + fill, width: 16)
        }
        .accessibilityHidden(true)
    }

    private var outline: [(Int, Int)] { (0..<7).flatMap { [($0, 0), ($0, 3)] } + [(0, 1), (0, 2), (6, 1), (6, 2), (7, 1), (7, 2)] }
    private var fill: [(Int, Int)] { (0..<Int((Double(percent) / 20).rounded())).flatMap { [($0 + 1, 1), ($0 + 1, 2)] } }

    private func cells(_ cells: [(Int, Int)], width: CGFloat, height: CGFloat = 8) -> some View {
        Canvas { context, _ in
            var path = Path()
            for (x, y) in cells { path.addRect(CGRect(x: x * 2, y: y * 2, width: 2, height: 2)) }
            context.fill(path, with: .color(SkyColor.quiet))
        }
        .frame(width: width, height: height)
    }
}

/// The two tabs of the open notch.
struct NotchTabs: View {
    let tab: Island.Tab
    var choose: (Island.Tab) -> Void = { _ in }

    var body: some View {
        HStack(spacing: 8) {
            button("Power", .power)
            button("Clipboard", .clipboard)
        }
    }

    private func button(_ title: String, _ value: Island.Tab) -> some View {
        Button { choose(value) } label: { Text(title).frame(maxWidth: .infinity) }
            .buttonStyle(IslandButton(isSelected: tab == value))
            .accessibilityAddTraits(tab == value ? .isSelected : [])
    }
}

struct PowerTab: View {
    let power: PowerFacts
    /// While skymac works there is room for one line.
    var isBrief = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: power.headline).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            if !isBrief {
                ForEach(power.lines, id: \.self) { Text(verbatim: $0).font(.system(size: 12)).lineLimit(1) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What the Clipboard tab shows.
struct ClipLook: Equatable {
    var state = ClipState.off
    /// As they were when the tab was clicked, so that nothing moves under the pointer. Empty while hidden.
    var rows: [Clip] = []
    var now = Date.distantPast
    var minutes = 60
    /// While skymac works, the list is not in the view tree.
    var isHidden = false
    var isCopied = false

    static func age(_ seconds: TimeInterval) -> String { seconds < 60 ? "now" : seconds < 3600 ? "\(Int(seconds / 60)) min" : "\(Int(seconds / 3600)) h" }

    static func spokenAge(_ seconds: TimeInterval) -> String {
        let (count, unit) = seconds < 3600 ? (Int(seconds / 60), "minute") : (Int(seconds / 3600), "hour")
        return count == 0 ? "copied just now" : "copied \(count) \(unit)\(count == 1 ? "" : "s") ago"
    }

    static func kept(_ minutes: Int) -> String { minutes < 60 ? "\(minutes) minutes" : minutes == 60 ? "1 hour" : "\(minutes / 60) hours" }

    /// The first line with words, on one line. Cut before it is laid out.
    static func line(_ text: String) -> String {
        let first = text.split(whereSeparator: \.isNewline).first { !$0.allSatisfy(\.isWhitespace) } ?? ""
        return String(first.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(200))
    }
}

struct ClipboardTab: View {
    static let offer = "skymac can keep your last 20 text copies, in memory only. Password managers are skipped. macOS may ask you to allow it."
    static let button = "Keep my clipboard"

    let look: ClipLook
    /// With "Show what skymac is doing" off, nothing is said about why.
    var isQuiet = false
    var keep: () -> Void = {}
    var pick: (Int) -> Void = { _ in }
    var clear: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if look.isHidden {
                words(isQuiet ? "Hidden for now." : "Hidden while skymac works.")
            } else {
                switch look.state {
                case .off: offered(Self.offer)
                case .stale: offered("Copy some text, then turn clipboard history on again.")
                case .blocked: words("macOS does not let skymac read the clipboard. System Settings > Privacy & Security > Paste from Other Apps.")
                case .on, .paused: list
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func words(_ text: String) -> some View {
        Text(verbatim: text).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
    }

    /// Only their own click reads the clipboard for the first time.
    @ViewBuilder private func offered(_ text: String) -> some View {
        words(text)
        RealClickButton(title: Self.button, action: keep).frame(width: 170, height: 28)
    }

    @ViewBuilder private var list: some View {
        if look.rows.isEmpty {
            words("Nothing yet. What you copy shows here.")
        } else {
            ScrollView {
                VStack(spacing: 0) { ForEach(look.rows) { row($0) } }
            }
            .frame(height: CGFloat(min(look.rows.count, 6)) * 24)
        }
        if look.state == .paused { words("Paused while a password field is active.") }
        if !look.rows.isEmpty {
            HStack(spacing: 8) {
                Text(verbatim: look.isCopied ? "Copied. Press ⌘V." : "In memory for \(ClipLook.kept(look.minutes)). Cleared when the Mac locks.")
                    .font(.system(size: 11)).foregroundStyle(SkyColor.quiet).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Clear", action: clear).buttonStyle(IslandButton(height: 22)).fixedSize()
            }
        }
    }

    private func row(_ clip: Clip) -> some View {
        let age = look.now.timeIntervalSince(clip.copied), line = ClipLook.line(clip.text)
        return Button { pick(clip.id) } label: {
            HStack(spacing: 8) {
                Text(verbatim: line).font(.system(size: 12)).lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
                Text(verbatim: ClipLook.age(age)).font(.system(size: 11)).monospacedDigit().foregroundStyle(SkyColor.quiet).fixedSize()
            }
            .frame(height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(line.prefix(80)))
        .accessibilityValue(ClipLook.spokenAge(age))
        .accessibilityHint("Copies it again")
    }
}
