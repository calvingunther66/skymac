import AppKit
import FreefallClient
import FreefallCore
import SkymacCore

public struct RunningApp: Identifiable, Hashable, Sendable {
    public let id: pid_t
    public let name: String
}

public enum DryRunError: LocalizedError, Equatable {
    case needsAccessibility, appGone, offScreen
    case changed(String)
    case notFound(String)

    public var errorDescription: String? {
        switch self {
        case .needsAccessibility: "skymac needs Accessibility permission to read an app’s controls."
        case .appGone: "That app is no longer running."
        case .offScreen: "That control is not on a display."
        case .changed(let why): "That control has changed since it was listed (\(why)). List them again."
        case .notFound(let name): "There is no control called “\(name)”."
        }
    }
}

/// Lists an app's controls and works out a click on one, without making it.
///
/// It holds the only executor in skymac, in Freefall's dry-run mode. That mode is
/// built with a poster that records events and cannot send them.
@MainActor
public final class DryRun {
    private struct Listed {
        let app: RunningApp
        let node: AXNode
        let snapshot: ElementSnapshot
    }

    private let executor = Executor(mode: .dryRun)
    private var listed: [Int: Listed] = [:]

    public init() {
        // An app that hangs must not hang skymac.
        AXUIElementSetMessagingTimeout(AXNode.systemWide.element, 1)
    }

    /// Apps with a Dock icon, except skymac.
    public static func apps() -> [RunningApp] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0 != .current }
            .map { RunningApp(id: $0.processIdentifier, name: $0.localizedName ?? "Unnamed app") }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public func controls(of app: RunningApp) throws(DryRunError) -> [ScreenElement] {
        listed = [:]
        guard AXPermission.trusted else { throw .needsAccessibility }
        guard let process = NSRunningApplication(processIdentifier: app.id), !process.isTerminated
        else { throw .appGone }
        var found: [ScreenElement] = []
        // The reader leaves out what is not on the display it is given.
        for display in Displays.all() {
            let table = ElementReader.table(of: process, mapping: Self.pixels(of: display))
            for entry in table.entries where entry.actionable {
                let id = found.count + 1
                found.append(ScreenElement(id: id, info: entry.info, snapshot: entry.snapshot))
                listed[id] = Listed(app: app, node: entry.ref, snapshot: entry.snapshot)
            }
        }
        return found
    }

    /// Reads the control again first, so the plan is for where it is now.
    public func plan(_ element: ScreenElement) throws(DryRunError) -> PlannedClick {
        guard let item = listed[element.id] else { throw .changed("not in the latest list") }
        if let why = ElementCheck.changed(item.snapshot, ElementReader.snapshot(item.node)) {
            throw .changed(why)
        }
        return try plan(element, in: item.app.name)
    }

    func plan(_ element: ScreenElement, in app: String) throws(DryRunError) -> PlannedClick {
        let center = CGPoint(x: element.frame.midX, y: element.frame.midY)
        guard let display = Displays.containing(center) else { throw .offScreen }
        let mapping = Self.pixels(of: display)
        guard let pixel = mapping.toShot(center.x, center.y) else { throw .offScreen }
        let outcome = executor.execute(
            .click(x: pixel.x, y: pixel.y, button: .left, count: 1), mapping: mapping)
        guard outcome.ok, let point = outcome.cursor else { throw .offScreen }
        return PlannedClick(
            app: app, element: element, point: point, events: outcome.planned.map(\.describe))
    }

    /// How many events have left this process. It stays zero.
    public var sentEvents: Int { executor.postedCount }

    /// One pixel per backing pixel, so a click is planned to within half a point.
    private static func pixels(of display: DisplayGeometry) -> Mapping {
        Displays.mapping(
            for: display, maxEdge: Int(max(display.widthPt, display.heightPt) * display.scale))
    }
}

extension ScreenElement {
    fileprivate init(id: Int, info: AXElementInfo, snapshot: ElementSnapshot) {
        let names = [info.title, info.label, info.placeholder, info.help, info.ancestor, info.id]
        self.init(
            id: id, role: info.role, name: names.compactMap(\.self).first { !$0.isEmpty } ?? "",
            identifier: info.id,
            frame: CGRect(
                x: snapshot.frame[0], y: snapshot.frame[1], width: snapshot.frame[2],
                height: snapshot.frame[3]),
            isEnabled: snapshot.enabled)
    }
}
