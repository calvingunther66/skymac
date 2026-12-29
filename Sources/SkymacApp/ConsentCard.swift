import AppKit
import LocalAuthentication
import Observation
import RecorderShared
import SkymacControl
import SkymacCore
import SkymacLook
import SwiftUI

/// The card that asks to let a task be done. It says first what Claude wants to do, then each item with its own box,
/// ticked, so that one click allows them and any can be left out. As on the approval card only a click made with a mouse or
/// trackpad counts, on the boxes too, and no answer means no.
@MainActor @Observable
final class ConsentCard {
    static let seconds = 180.0
    /// A click this soon was meant for what was there before the card.
    static let guardSeconds = 0.6
    @ObservationIgnored private(set) static var open: ConsentCard?

    let request: Consent.Request
    private(set) var ticked: Set<Int> = []
    /// Whether all of the list has been in view. Allow is off until then: what was not seen is not granted.
    private(set) var sawAll = true
    @ObservationIgnored private(set) var panel: NSPanel!
    @ObservationIgnored var now: () -> Date = { .now }
    @ObservationIgnored private let shown = Date.now
    @ObservationIgnored private var answer: CheckedContinuation<Set<Int>, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?

    /// The places of the items that they ticked and allowed. Empty is no.
    static func ask(_ request: Consent.Request) async -> Set<Int> {
        // One card at a time, of either kind. A second one is refused unseen.
        guard open == nil, !ApprovalCard.isOpen, !ConsentProof.isAsking else { return [] }
        let card = ConsentCard(request)
        open = card
        card.show()
        return await card.answered()
    }

    /// Touch ID or the password, after the click.
    static func prove(_ request: Consent.Request) async -> Bool { await ConsentProof.ask(request, with: LAContext()) }

    /// Stop, a lock and the end of the request answer no, to the card and to Touch ID after it.
    static func dismiss() {
        open?.finish([])
        ConsentProof.dismiss()
    }

    /// Makes the card. Nothing is on the screen until `show`.
    init(_ request: Consent.Request) {
        self.request = request
        ticked = Set(request.items.indices)
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.title = "skymac asks"
        // No brain sees the question, so none can write about it.
        panel.sharingType = .none
        self.panel = panel
        let list = NSHostingView(rootView: ConsentView(card: self).list.frame(width: ConsentView.width - 40).fixedSize(horizontal: false, vertical: true))
        sawAll = list.fittingSize.height <= ConsentView.listHeight
        let host = NSHostingView(rootView: ConsentView(card: self).skyCard(.asking).padding(24).fixedSize())
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
    }

    private func show() {
        let mouse = NSEvent.mouseLocation
        if let area = (NSScreen.seen.first { $0.frame.contains(mouse) } ?? .seenMain)?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: area.midX - panel.frame.width / 2, y: area.maxY - panel.frame.height - 24))
        }
        panel.orderFrontRegardless()
    }

    /// Waits for them. A test calls this without showing the card.
    func answered(within seconds: Double = ConsentCard.seconds) async -> Set<Int> {
        await withCheckedContinuation { continuation in
            // From now on Stop reaches it.
            Self.open = self
            answer = continuation
            timer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                if !Task.isCancelled { self?.finish([]) }
            }
        }
    }

    private var isPastGuard: Bool { now().timeIntervalSince(shown) >= Self.guardSeconds }

    func toggle(_ index: Int) {
        guard isPastGuard, request.items.indices.contains(index) else { return }
        ticked.formSymmetricDifference([index])
    }

    func reachedEnd() { sawAll = true }

    /// Off while nothing is ticked, or not all of it has been in view.
    func allow() {
        guard isPastGuard, sawAll, !ticked.isEmpty else { return }
        finish(ticked)
    }

    func deny() { finish([]) }

    private func finish(_ yes: Set<Int>) {
        timer?.cancel()
        panel.orderOut(nil)
        answer?.resume(returning: yes)
        answer = nil
        if Self.open === self { Self.open = nil }
    }
}

/// Touch ID or the password, for what is strong. No answer means no.
@MainActor
final class ConsentProof {
    private static var open: ConsentProof?
    static var isAsking: Bool { open != nil }

    private let context: LAContext
    private var answer: CheckedContinuation<Bool, Never>?

    private init(_ context: LAContext) { self.context = context }

    /// A test brings its own context, which asks nobody.
    static func ask(_ request: Consent.Request, with context: LAContext, seconds: Double = ConsentCard.seconds) async -> Bool {
        guard open == nil else { return false }
        let proof = ConsentProof(context)
        open = proof
        let reason = "let \(request.isOutside ? "Claude Code, from outside skymac," : "Claude") do what you allowed"
        let timer = Task { [weak proof] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { proof?.finish(false) }
        }
        defer {
            timer.cancel()
            if open === proof { open = nil }
        }
        return await withCheckedContinuation { continuation in
            proof.answer = continuation
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { [weak proof] yes, _ in
                Task { @MainActor in proof?.finish(yes) }
            }
        }
    }

    static func dismiss() { open?.finish(false) }

    private func finish(_ yes: Bool) {
        answer?.resume(returning: yes)
        answer = nil
        // Takes macOS's question off the screen, if it is still there.
        context.invalidate()
        if Self.open === self { Self.open = nil }
    }
}

struct ConsentView: View {
    /// The list scrolls beyond this.
    static let listHeight = 380.0
    static let width = 520.0
    /// Whether the list is longer than the card. It does not change, so the card keeps its size.
    private let isLong: Bool

    let card: ConsentCard

    init(card: ConsentCard) { (self.card, isLong) = (card, !card.sawAll) }

    var list: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(card.request.items.enumerated()), id: \.element.id) { index, item in row(index, item) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        let request = card.request
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                SkyCursor(state: .waiting, cell: 3).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(Self.title(request)).font(.system(size: 17, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                    Text(Self.about(request)).font(.system(size: 13)).foregroundStyle(.primary.opacity(0.7))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            // The brain's words, so they stand apart from skymac's own.
            VStack(alignment: .leading, spacing: 4) {
                Text("What Claude wants to do, in its own words").font(.system(size: 11)).foregroundStyle(.primary.opacity(0.7))
                Text(verbatim: "“\(request.why)”").font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            .background(.primary.opacity(0.06), in: .rect(cornerRadius: 8))
            ScrollView { list }
                .scrollIndicators(.visible)
                .onScrollGeometryChange(for: Bool.self) {
                    $0.containerSize.height > 0 && $0.contentSize.height > 0 && $0.visibleRect.maxY >= $0.contentSize.height - 1
                } action: { _, isAtEnd in
                    if isAtEnd { card.reachedEnd() }
                }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: Self.listHeight)
            if isLong {
                Text("The list is longer than the card. Allow works once you have scrolled to its end.").font(.system(size: 13, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let covers = Self.covers(request) {
                Text(covers).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            }
            Text("skymac’s and Claude’s windows, macOS’s own prompts and password fields stay yours. Nothing can open them.")
                .font(.system(size: 11)).foregroundStyle(.primary.opacity(0.7)).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer()
                RealButton(title: "Don’t Allow", prominent: false) { card.deny() }.frame(width: 120, height: 34)
                RealButton(title: Self.allow(card.ticked.count, of: request.items.count), prominent: true, isEnabled: card.sawAll && !card.ticked.isEmpty) { card.allow() }
                    .frame(width: 120, height: 34)
            }
        }
        .padding(20)
        .frame(width: Self.width, alignment: .leading)
    }

    static func allow(_ count: Int, of all: Int) -> String { count == 0 || count == all ? "Allow" : "Allow \(count) of \(all)" }

    static func title(_ request: Consent.Request) -> String { "Let \(request.isOutside ? "Claude Code" : "Claude") do this task?" }

    /// Once for the card, where an app may be used as a whole.
    static func covers(_ request: Consent.Request) -> String? {
        guard request.items.contains(where: { $0.kind == .use }) else { return nil }
        let holdsSecrets = request.items.contains { $0.kind == .use && Gate.holdsSecrets($0.app?.bundleID ?? "") }
        return "It still asks before it spends money, types payment or sign-in details, or does anything else that is not listed. "
            + "Steps skymac cannot identify are covered too, such as unknown shortcuts and Are you sure buttons\(holdsSecrets ? ", but not in a password manager" : "")."
    }

    static func about(_ request: Consent.Request) -> String {
        var text = request.isOutside ? "Asked from outside skymac. " : ""
        text += "Until \(request.until.formatted(date: .omitted, time: .shortened)). Untick what it may not do."
        if request.isStrong { text += " Touch ID or your password follows." }
        return text
    }

    private func row(_ index: Int, _ item: Consent.Item) -> some View {
        HStack(alignment: .top, spacing: 10) {
            RealBox(label: item.words, isTicked: card.ticked.contains(index)) { card.toggle(index) }.frame(width: 22, height: 22)
            icon(item).frame(width: 22, height: 22).accessibilityHidden(true)
            // The box says the same.
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: item.title).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                if let also = item.also {
                    Text(verbatim: also).font(.system(size: 11)).foregroundStyle(.primary.opacity(0.7)).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 3).accessibilityHidden(true)
        }
    }

    /// The installed app's own.
    @ViewBuilder private func icon(_ item: Consent.Item) -> some View {
        if let app = item.app {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable()
        } else {
            Image(systemName: item.kind == .shell ? "terminal" : "arrow.up.forward.square").resizable().scaledToFit().padding(2)
        }
    }
}

private struct RealBox: NSViewRepresentable {
    let label: String
    let isTicked: Bool
    let action: () -> Void

    func makeNSView(context _: Context) -> RealBoxView { RealBoxView(label, action) }
    func updateNSView(_ view: RealBoxView, context _: Context) { view.isTicked = isTicked }
}

/// A check box that only a person's own click turns.
final class RealBoxView: NSView {
    private let action: () -> Void
    private var isDown = false { didSet { needsDisplay = true } }
    var isTicked = false { didSet { needsDisplay = true } }

    init(_ label: String, _ action: @escaping () -> Void) {
        self.action = action
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.checkBox)
        setAccessibilityLabel(label)
    }

    @available(*, unavailable) required init?(coder _: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }
    override func accessibilityPerformPress() -> Bool { false }
    override func accessibilityValue() -> Any? { NSNumber(value: isTicked) }
    override func setAccessibilityValue(_: Any?) {}
    override func mouseDown(with event: NSEvent) { isDown = RealClick.made(event) }
    override func mouseUp(with event: NSEvent) {
        let pressed = isDown && RealClick.made(event) && bounds.contains(convert(event.locationInWindow, from: nil))
        isDown = false
        if pressed { action() }
    }

    override func draw(_: NSRect) {
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 4, yRadius: 4)
        if isTicked {
            NSColor(Color.agentFill).setFill()
            box.fill()
            let mark = NSBezierPath()
            let up: CGFloat = isFlipped ? -1 : 1
            mark.move(to: NSPoint(x: bounds.midX - 5, y: bounds.midY))
            mark.line(to: NSPoint(x: bounds.midX - 1.5, y: bounds.midY - 3.5 * up))
            mark.line(to: NSPoint(x: bounds.midX + 5, y: bounds.midY + 4 * up))
            mark.lineWidth = 2
            NSColor.white.setStroke()
            mark.stroke()
        } else {
            NSColor.labelColor.withAlphaComponent(isDown ? 0.2 : 0.06).setFill()
            box.fill()
            NSColor.labelColor.withAlphaComponent(0.55).setStroke()
            box.stroke()
        }
    }
}
