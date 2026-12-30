import AppKit
import RecorderShared
import SkymacControl
import SkymacLook
import SwiftUI

/// Asks before a risky step. Only a click made with a mouse or trackpad says yes: not a
/// key, a voice, Accessibility or input that a program sent. No answer means no.
@MainActor
final class ApprovalCard {
    static let seconds = 45.0
    /// For a question with something to read.
    static let readingSeconds = 180.0
    private static var open: ApprovalCard?
    static var isOpen: Bool { open != nil }

    let panel: NSPanel
    private let seconds: Double
    private var answer: CheckedContinuation<Hands.Answer, Never>?
    private var timer: Task<Void, Never>?

    static func ask(_ question: Question) async -> Hands.Answer {
        // One question at a time. A second one while the first waits is refused.
        guard open == nil, ConsentCard.open == nil, !ConsentProof.isAsking else { return .no }
        let card = ApprovalCard(question)
        open = card
        defer { open = nil }
        return await card.run()
    }

    /// Stop also answers no, to either card.
    static func dismiss() {
        open?.finish(.no)
        ConsentCard.dismiss()
    }

    init(_ question: Question) {
        seconds = question.detail == nil ? Self.seconds : Self.readingSeconds
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        // Closing the dashboard hides the app. The question stays.
        panel.canHide = false
        panel.title = "skymac asks"
        // No brain sees the question, so none can write about it.
        panel.sharingType = .none
        let shown = Date.now
        let host = NSHostingView(
            rootView: CardView(question: question) { [weak self] answer in
                // A click meant for what was there before the card does not count.
                if answer != .no, shown.timeIntervalSinceNow > -0.6 { return }
                self?.finish(answer)
            }
            .skyCard(.asking).padding(24).fixedSize())
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
    }

    private func run() async -> Hands.Answer {
        let mouse = NSEvent.mouseLocation
        if let area = (NSScreen.seen.first { $0.frame.contains(mouse) } ?? .seenMain)?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: area.midX - panel.frame.width / 2, y: area.maxY - panel.frame.height - 24))
        }
        panel.orderFrontRegardless()
        return await withCheckedContinuation { continuation in
            answer = continuation
            timer = Task { [weak self, seconds] in
                try? await Task.sleep(for: .seconds(seconds))
                if !Task.isCancelled { self?.finish(.no) }
            }
        }
    }

    private func finish(_ said: Hands.Answer) {
        timer?.cancel()
        panel.orderOut(nil)
        answer?.resume(returning: said)
        answer = nil
    }
}

struct CardView: View {
    let question: Question
    let answer: (Hands.Answer) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                SkyCursor(state: .waiting, cell: 3).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    if let from = question.from { Text(verbatim: from).font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary.opacity(0.7)) }
                    Text("Let \(question.who) \(question.what)?").font(.system(size: 17, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(Self.place(question))
                        .font(.system(size: 13)).foregroundStyle(.primary.opacity(0.7))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if question.isOutOfSight { window }
            if let drawn = question.drawn {
                // From the screen, so it stands apart from skymac's own words.
                VStack(alignment: .leading, spacing: 4) {
                    Text("Read from the picture \(drawn.isAround ? "around that place" : "of it"). A letter can be wrong.")
                        .font(.system(size: 11)).foregroundStyle(.primary.opacity(0.7))
                    Text(verbatim: "“\(drawn.text)”").font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                .background(.primary.opacity(0.06), in: .rect(cornerRadius: 8))
            }
            if let detail = question.detail {
                ScrollView {
                    Text(verbatim: detail).font(.system(size: 13)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }
                .frame(height: 260)
                .background(.primary.opacity(0.06), in: .rect(cornerRadius: 8))
            }
            HStack(spacing: 8) {
                Spacer()
                RealButton(title: "Don’t Allow", prominent: false) { answer(.no) }.frame(width: question.offer == nil ? 120 : 110, height: 34)
                if let offer = question.offer {
                    RealButton(title: Self.forTask, prominent: false, help: offer) { answer(.forTask) }.frame(width: 170, height: 34)
                }
                RealButton(title: "Allow", prominent: true) { answer(.yes) }.frame(width: question.offer == nil ? 100 : 90, height: 34)
            }
            if let offer = question.offer {
                // The button says it to VoiceOver.
                Text(verbatim: "\(Self.forTask): \(offer).").font(.system(size: 11)).foregroundStyle(.primary.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true).accessibilityHidden(true)
            }
        }
        .padding(20)
        .frame(width: question.detail == nil ? 440 : 560, alignment: .leading)
    }

    static let forTask = "Allow for This Task"

    static func place(_ question: Question) -> String {
        "In \(question.app)\(question.isNeverShown ? ", out of sight" : question.isOutOfSight ? ", on the hidden display" : ""). skymac asks because \(question.why)."
    }

    /// Why, for an app that is never shown. A password field that may be there is something to know before a yes.
    static func noPicture(_ question: Question) -> String {
        let why: String? =
            switch question.isNeverShown ? question.noPicture : nil {
            case .neverOnScreen: "it has never been on a screen"
            case .mayShowPassword: "a password field may be showing"
            case .needsPermission: "skymac has no Screen Recording permission"
            case .noWindow, nil: nil
            }
        return "There is no picture of its window\(why.map { ", since \($0)" } ?? "")."
    }

    /// As large as it is, or small enough for the card.
    static func pictureSize(_ size: CGSize, isReading: Bool) -> CGSize {
        let scale = min(1, 400 / size.width, (isReading ? 160 : 240) / size.height)
        return CGSize(width: size.width * scale, height: size.height * scale)
    }

    /// They cannot see the window, so it is shown here.
    @ViewBuilder private var window: some View {
        if let picture = question.picture.flatMap({ NSImage(data: $0) }) {
            let size = Self.pictureSize(picture.size, isReading: question.detail != nil)
            VStack(alignment: .leading, spacing: 4) {
                Text("Its window as it is now, with secrets covered.").font(.system(size: 11)).foregroundStyle(.primary.opacity(0.7))
                Image(nsImage: picture).resizable().frame(width: size.width, height: size.height)
                    .accessibilityLabel(question.isNeverShown ? "Picture of the window that is out of sight" : "Picture of the window on the hidden display")
            }
        } else {
            Text(Self.noPicture(question))
                .font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A button that only a person's own click presses.
struct RealButton: NSViewRepresentable {
    let title: String
    let prominent: Bool
    var isEnabled = true
    /// What more it does, as a tooltip and for VoiceOver.
    var help: String?
    let action: () -> Void

    func makeNSView(context _: Context) -> RealButtonView {
        let view = RealButtonView(title, prominent, action)
        view.toolTip = help
        view.setAccessibilityHelp(help)
        return view
    }
    func updateNSView(_ view: RealButtonView, context _: Context) { (view.title, view.isEnabled) = (title, isEnabled) }
}

final class RealButtonView: NSView {
    var title: String { didSet { setAccessibilityLabel(title); needsDisplay = true } }
    /// Off, a click does nothing.
    var isEnabled = true { didSet { setAccessibilityEnabled(isEnabled); needsDisplay = true } }
    private let prominent: Bool
    private let action: () -> Void
    private var isDown = false { didSet { needsDisplay = true } }

    init(_ title: String, _ prominent: Bool, _ action: @escaping () -> Void) {
        (self.title, self.prominent, self.action) = (title, prominent, action)
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
    }

    @available(*, unavailable) required init?(coder _: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
    override func accessibilityPerformPress() -> Bool { false }
    override func mouseDown(with event: NSEvent) { isDown = isEnabled && RealClick.made(event) }
    override func mouseUp(with event: NSEvent) {
        let pressed = isDown && isEnabled && RealClick.made(event) && bounds.contains(convert(event.locationInWindow, from: nil))
        isDown = false
        if pressed { action() }
    }

    override func draw(_: NSRect) {
        let fill = !isEnabled ? NSColor.labelColor.withAlphaComponent(0.06) : prominent ? NSColor(Color.agentFill) : NSColor.labelColor.withAlphaComponent(0.12)
        (isDown ? fill.blended(withFraction: 0.2, of: .black) ?? fill : fill).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        let text = NSAttributedString(
            string: title,
            // As large as the notch's other buttons where it stands among them.
            attributes: [.font: NSFont.systemFont(ofSize: bounds.height < 30 ? 12 : 14, weight: .semibold), .foregroundColor: !isEnabled ? .secondaryLabelColor : prominent ? NSColor.white : .labelColor])
        let size = text.size()
        text.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
    }
}
