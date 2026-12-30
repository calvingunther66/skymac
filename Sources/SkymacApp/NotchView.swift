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
    /// The timer or the next event, in place of the percentage.
    var day: ClosedDay?

    var rest: CGSize { safeTop > 0 ? CGSize(width: cutout + 128, height: safeTop) : CGSize(width: NotchView.restWidth, height: band) }
    var lip: CGSize { safeTop > 0 ? CGSize(width: cutout, height: safeTop) : NotchView.lip }
    /// Of a row that says what skymac does. Below a real notch.
    var rowHeight: CGFloat { safeTop > 0 ? safeTop + 30 : band }
}

extension NotchLook {
    @MainActor init(screen: NSScreen, power: PowerFacts, day: ClosedDay? = nil) {
        let safeTop = screen.safeAreaInsets.top
        let cutout = safeTop > 0 ? screen.frame.width - (screen.auxiliaryTopLeftArea?.width ?? 0) - (screen.auxiliaryTopRightArea?.width ?? 0) : 0
        self.init(
            band: IslandPlace.band(screen: screen.frame, visible: screen.visibleFrame, safeTop: safeTop), safeTop: safeTop, cutout: cutout,
            showsBattery: NotchSettings.showsBattery, power: power, day: day)
    }
}

/// The notch's own surface: dark in both looks, hanging from the top edge.
struct NotchSurface: ViewModifier {
    var isLip = false
    /// Around what is live or open.
    var hasEdge = false
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.notchIsMoving) private var isMoving

    func body(content: Content) -> some View {
        let shape = isLip ? SkyNotchShape(cell: 2, steps: 1) : SkyNotchShape()
        content
            .foregroundStyle(SkyColor.ink, SkyColor.quiet)
            .background(SkyColor.night, in: shape)
            .overlay {
                if (hasEdge || contrast == .increased) && !isLip && !isMoving {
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
    /// An outline where the cell was, so that a forgotten pause can be seen.
    var isPaused = false
    /// Off with no time set: they may have paused nothing, so it is not called a pause.
    var isOff = false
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
            .accessibilityValue(spoken)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, click)
    }

    var spoken: String { [look.day?.spoken, look.power.spoken, isRecording ? "recording" : isPaused ? isOff ? "not recording" : "recording paused" : nil].compactMap(\.self).joined(separator: ", ") }

    @ViewBuilder private var content: some View {
        if isLip {
            Color.clear
        } else {
            HStack(spacing: 4) {
                SkyCursor(state: .idle, cell: 1)
                if isRecording { Rectangle().fill(SkyColor.cellBlue).frame(width: 4, height: 4) } else if isPaused { Rectangle().strokeBorder(SkyColor.quiet, lineWidth: 1).frame(width: 4, height: 4) }
                Spacer(minLength: 0)
                // Beside a real notch there are 64 points: the battery gives way to the timer and the next event.
                if look.showsBattery, look.safeTop == 0 || look.day == nil, let percent = look.power.percent {
                    BatteryCells(percent: percent, isCharging: look.power.isCharging)
                    if look.day == nil { Text(verbatim: "\(percent)%").font(.system(size: 11, weight: .medium)).monospacedDigit().foregroundStyle(SkyColor.quiet) }
                }
                if let day = look.day {
                    if day.isPaused || day.isRunning { Image(systemName: day.isPaused ? "pause.fill" : "timer").font(.system(size: day.isPaused ? 8 : 10)).foregroundStyle(SkyColor.quiet) }
                    Text(verbatim: day.text).font(.system(size: 11, weight: day.isTimeUp ? .semibold : .medium)).monospacedDigit()
                        .foregroundStyle(day.isTimeUp ? SkyColor.ink : SkyColor.quiet).fixedSize()
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, look.safeTop > 0 && look.day != nil ? 4 : 12)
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

/// The tabs of the open notch.
struct NotchTabs: View {
    let tab: Island.Tab
    var hasShelf = true
    var choose: (Island.Tab) -> Void = { _ in }

    var body: some View {
        HStack(spacing: 6) {
            button("Power", .power)
            button("Clipboard", .clipboard)
            if hasShelf { button("Files", .files) }
            button("Day", .day)
        }
    }

    private func button(_ title: String, _ value: Island.Tab) -> some View {
        Button { choose(value) } label: { Text(title).lineLimit(1).frame(maxWidth: .infinity) }
            .buttonStyle(IslandButton(isSelected: tab == value, inset: 6))
            .accessibilityAddTraits(tab == value ? .isSelected : [])
    }
}

/// The first tab: the recording and Talk, then the power.
struct PowerTab: View {
    let power: PowerFacts
    /// While skymac works there is room for one line.
    var isBrief = false
    var recording = RecordingFacts()
    var canTalk = true
    var more = PowerMore()
    /// The most lines below the headline.
    var room = 8
    var press: (RecordingFacts.Button) -> Void = { _ in }
    var talk: () -> Void = {}
    var playing: Playing?
    var control: (MusicCommand) -> Void = { _ in }

    /// `above`: the top of the notch and what lies over the tabs. The rest of 300 points, in lines of 19.
    static func room(above: CGFloat) -> Int {
        // The band and its space 38, the tabs and theirs 36, the bottom edge 12, the recording row 34 and the headline 16.
        max(Int((300 - above - 38 - 36 - 12 - 34 - 16) / 19), 0)
    }

    /// The last goes first when room is short: watts, then health, then the old screens.
    static func lines(_ power: PowerFacts, _ more: PowerMore, room: Int) -> [String] {
        let battery = power.percent == nil ? [] : [more.battery.healthLine, power.isOnAC ? more.battery.wattsLine : nil].compactMap(\.self)
        return Array((power.lines + [more.oldScreens].compactMap(\.self) + battery).prefix(room))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !isBrief {
                record
                if let playing { PlayingRow(playing: playing, control: control) }
            }
            Text(verbatim: power.headline).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            if !isBrief {
                // The music row takes the room of two lines.
                ForEach(Self.lines(power, more, room: max(room - (playing == nil ? 0 : PlayingRow.lines), 0)), id: \.self) { line in
                    Text(verbatim: line).font(.system(size: 12)).foregroundStyle(line == more.oldScreens ? AnyShapeStyle(SkyColor.quiet) : AnyShapeStyle(.primary)).lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Both buttons take only a real click: they change what is recorded, or open the microphone.
    private var record: some View {
        HStack(spacing: 8) {
            Text(verbatim: recording.words).font(.system(size: 12, weight: .medium)).monospacedDigit().lineLimit(2).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            if let button = recording.button {
                // Made anew when it turns into the other one.
                RealClickButton(title: button == .pause ? "Pause 30 min" : "Resume", label: button == .pause ? "Pause recording for 30 minutes" : "Resume recording") { press(button) }
                    .frame(width: button == .pause ? 104 : 72, height: 28).id(button)
            }
            if canTalk { RealClickButton(title: "Talk", label: "Talk to Claude", action: talk).frame(width: 56, height: 28) }
        }
        // Two lines of words fit, for the trouble.
        .frame(height: 30)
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
    /// The next copy is not kept.
    var isSkipping = false
    /// Their switch: a row shows its text only under the pointer.
    var hidesText = false

    /// In place of a hidden row's text.
    static func hidden(_ text: String) -> String { "Hidden text, \(text.count) character\(text.count == 1 ? "" : "s")" }

    /// Which row the pointer is on, from how far down the list's window it is and how far the list is scrolled.
    static func row(at pointer: CGFloat?, scrolled: CGFloat, count: Int) -> Int? {
        guard let pointer else { return nil }
        let row = Int(((pointer + scrolled) / ClipboardTab.rowHeight).rounded(.down))
        return (0..<count).contains(row) ? row : nil
    }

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
    static let skipping = "The next copy is not kept."
    static let paused = "Paused for a password field."
    static let rowHeight: CGFloat = 24, removeWidth: CGFloat = 24

    let look: ClipLook
    /// With "Show what skymac is doing" off, nothing is said about why.
    var isQuiet = false
    /// Extra access, work out of sight or a real notch takes room above.
    var isTight = false
    var keep: () -> Void = {}
    var pick: (Int) -> Void = { _ in }
    var remove: (Int) -> Void = { _ in }
    var skip: (Bool) -> Void = { _ in }
    var clear: () -> Void = {}

    /// Of the pointer on the list while the text is hidden, and how far the list is scrolled.
    @State private var pointer: CGFloat?
    @State private var scrolled: CGFloat = 0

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
            let shown = ClipLook.row(at: pointer, scrolled: scrolled, count: look.rows.count)
            ScrollView {
                VStack(spacing: 0) { ForEach(Array(look.rows.enumerated()), id: \.element.id) { row($0.element, isShown: $0.offset == shown) } }
            }
            .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.y + $0.contentInsets.top }) { scrolled = $1 }
            // Not over the ✕ column: pointing at the button that removes a secret must not show it.
            .background { if look.hidesText { PointerArea { pointer = $0 }.padding(.trailing, Self.removeWidth) } }
            // Gone without a word from the pointer, so what it was on is forgotten.
            .onDisappear { (pointer, scrolled) = (nil, 0) }
            // What moves up under a pointer that rests is not shown until it moves.
            .onChange(of: look.rows) { pointer = nil }
            // One row less where something above the tabs takes room, so that it all stays within 300 points.
            .frame(height: CGFloat(min(look.rows.count, isTight ? 5 : 6)) * Self.rowHeight)
        }
        Text(verbatim: footer).font(.system(size: 11)).foregroundStyle(SkyColor.quiet).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 8) {
            Button(look.isSkipping ? "Cancel" : "Skip next copy") { skip(!look.isSkipping) }.fixedSize()
            Spacer(minLength: 0)
            if !look.rows.isEmpty { Button("Clear", action: clear).fixedSize() }
        }
        .buttonStyle(IslandButton(height: 22))
    }

    /// One line for what there is to say, so that nothing more is stacked under the list. Two things fit on it.
    private var footer: String {
        let now = [look.state == .paused ? Self.paused : nil, look.isSkipping ? Self.skipping : nil, look.isCopied ? "Copied. Press ⌘V." : nil].compactMap(\.self).prefix(2)
        return now.isEmpty ? "In memory for \(ClipLook.kept(look.minutes)). Cleared when the Mac locks." : now.joined(separator: " ")
    }

    private func row(_ clip: Clip, isShown: Bool) -> some View {
        let age = look.now.timeIntervalSince(clip.copied), line = ClipLook.line(clip.text), hidden = ClipLook.hidden(clip.text)
        return HStack(spacing: 0) {
            Button { pick(clip.id) } label: {
                HStack(spacing: 8) {
                    Text(verbatim: look.hidesText && !isShown ? hidden : line).font(.system(size: 12)).lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
                    Text(verbatim: ClipLook.age(age)).font(.system(size: 11)).monospacedDigit().foregroundStyle(SkyColor.quiet).fixedSize()
                }
                .frame(height: Self.rowHeight)
                .contentShape(Rectangle())
            }
            // VoiceOver says the same also under the pointer, and reads hidden text only when asked.
            .accessibilityLabel(look.hidesText ? hidden : String(line.prefix(80)))
            .accessibilityValue(ClipLook.spokenAge(age))
            .accessibilityHint("Copies it again")
            .accessibilityActions {
                if look.hidesText { Button("Show") { AccessibilityNotification.Announcement(line).post() } }
                Button("Remove") { remove(clip.id) }
            }
            Button { remove(clip.id) } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).foregroundStyle(SkyColor.quiet)
                    .frame(width: Self.removeWidth, height: Self.rowHeight, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Remove")
        }
        .buttonStyle(.plain)
    }
}

/// Says how far down the pointer is on it, and nil once it has left. One tracking area, which also works in a panel
/// that is never key, and it takes no click.
struct PointerArea: NSViewRepresentable {
    let moved: (CGFloat?) -> Void

    final class Area: NSView {
        var moved: (CGFloat?) -> Void = { _ in }

        override init(frame: NSRect) {
            super.init(frame: frame)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self))
        }

        @available(*, unavailable) required init?(coder _: NSCoder) { fatalError() }

        override var isFlipped: Bool { true }
        override func hitTest(_: NSPoint) -> NSView? { nil }
        override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
        override func mouseMoved(with event: NSEvent) { moved(convert(event.locationInWindow, from: nil).y) }
        override func mouseExited(with _: NSEvent) { moved(nil) }
    }

    func makeNSView(context _: Context) -> Area { Area() }
    func updateNSView(_ area: Area, context _: Context) { area.moved = moved }
}
