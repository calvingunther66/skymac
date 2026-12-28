import AppKit
import SwiftUI
import Testing

@testable import SkymacApp
@testable import SkymacControl

private let environment = ProcessInfo.processInfo.environment

/// These show the island or draw it, so they only run with SKYMAC_LIVE_TEST=1. They send no clicks and no keys.
@MainActor
@Suite(.serialized, .enabled(if: environment["SKYMAC_LIVE_TEST"] == "1"))
struct IslandLiveTests {
    /// SKYMAC_ISLAND_PICTURES names a folder for one picture of each mood, in light and dark. Nothing is
    /// recorded from the screen. A material has nothing behind it here, so it comes out plain.
    @Test(.enabled(if: environment["SKYMAC_ISLAND_PICTURES"] != nil))
    func drawsEachMood() throws {
        let folder = URL(filePath: try #require(environment["SKYMAC_ISLAND_PICTURES"]))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var examples = Island.Mood.allCases.filter { $0 != .needsYou }.map { ("\($0)", Island.example($0)) }
        var paused = Island.example(.watching)
        paused.take(.recording(false), at: 0)
        examples.append(("watching-paused", paused))
        paused.take(.clicked, at: 0)
        examples.append(("watching-paused-open", paused))
        for mood in [Island.Mood.thinking, .acting, .watching, .done, .failed] {
            var island = Island.example(mood)
            island.take(.clicked, at: 0)
            examples.append(("\(mood)-open", island))
        }
        var long = Island.asked(String(repeating: "Find the mail about the tent and tell me what it costs. ", count: 6))
        long.take(.step(id: "one", .init(kind: .press, name: "Move the selected messages to another mailbox", app: "Microsoft Outlook"), isOver: false), at: 0)
        long.take(.clicked, at: 0)
        examples.append(("long-open", long))
        var here = Island()
        here.take(.began(id: "one", text: "Open Notes", place: QuickWork.place), at: 0)
        here.take(.ended(id: "one", .done(isSilent: true, says: "Opened Notes."), speech: nil), at: 0)
        examples.append(("done-here", here))
        here.take(.clicked, at: 0)
        examples.append(("done-here-open", here))
        var wide = Island()
        wide.take(.began(id: "one", text: "Open a new tab", place: QuickWork.place), at: 0)
        wide.take(.ended(id: "one", .done(isSilent: true, says: "Told Google Chrome to open a new tab."), speech: nil), at: 0)
        examples.append(("done-here-long", wide))
        for (name, apps) in [("access", ["Shortcuts"]), ("access-two", ["Shortcuts", "System Settings"]), ("access-long", ["Microsoft PowerPoint 2024", "Shortcuts"])] {
            var access = Island()
            access.take(.access(.init(apps: apps, until: Island.start + 30 * 60)), at: 0)
            examples.append((name, access))
        }
        for (name, island) in examples {
            for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let picture = try #require(Self.picture(of: island, NSAppearance(named: appearance)!))
                try picture.write(to: folder.appending(path: "\(name)-\(look).png"))
            }
        }
    }

    /// The panel with Claude's question. It is never shown either, and nothing listens.
    @Test(.enabled(if: environment["SKYMAC_ISLAND_PICTURES"] != nil))
    func drawsTheQuestion() throws {
        let folder = URL(filePath: try #require(environment["SKYMAC_ISLAND_PICTURES"]))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, phase) in [("asking", VoiceModel.Phase.asking), ("listening", .listening), ("typing", .typing)] {
            for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                let model = VoiceModel(question: "There are two people called Ana, Berg and Costa. Which one do you mean?")
                model.phase = phase
                let view = NSHostingView(rootView: VoiceView(model: model).voiceSurface().padding(24).fixedSize())
                try #require(Self.picture(of: view, NSAppearance(named: appearance)!)).write(to: folder.appending(path: "question-\(name)-\(look).png"))
            }
        }
    }

    private static func picture(of island: Island, _ appearance: NSAppearance) -> Data? { picture(of: IslandHost(rootView: IslandView(island: island)), appearance) }

    private static func picture(of host: NSView, _ appearance: NSAppearance) -> Data? {
        host.appearance = appearance
        var size = host.fittingSize
        size.height = (size.height / 4).rounded(.up) * 4
        // It draws at the screen's scale only inside a window. This one is never shown.
        let window = IslandWindow()
        window.appearance = appearance
        window.contentView = host
        window.setFrame(NSRect(origin: .zero, size: size), display: true)
        settle(0.05)
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap.representation(using: .png, properties: [:])
    }

    /// Shows it below the menu bar for a few seconds, then 20 times more.
    @Test func takesLittleMemoryAndGivesItBack() async throws {
        let cold = Self.footprint()
        NSApplication.shared.setActivationPolicy(.accessory)
        let front = NSWorkspace.shared.frontmostApplication
        let panel = IslandPanel(voice: { nil }, turnedHere: {}, stop: { _ in }, finish: {})
        #expect(panel.isAtRest)

        /// One request, shown as a pill, opened by its own code and not by the pointer, and gone again.
        func round(_ seconds: Double) async throws -> (pill: Double, open: Double) {
            panel.send(.began(id: "one", text: "Reply to Ana and say I’ll be there at seven", place: "Claude"))
            weak let window = panel.window
            try #require(window?.isVisible == true, "Something full screen is in front, so it was not shown.")
            try await Self.wait(seconds)
            let pill = Self.footprint()
            panel.send(.clicked)
            #expect(window?.frame.width == IslandView.openWidth)
            panel.send(.step(id: "one", .init(kind: .press, name: "Send", app: "Mail"), isOver: false))
            try await Self.wait(seconds)
            let open = Self.footprint()
            panel.send(.on(false))
            #expect(panel.isAtRest)
            panel.send(.ended(id: "one", .done(isSilent: true), speech: nil))
            panel.send(.on(true))
            try await Self.wait(2.3)
            #expect(panel.isAtRest && panel.island.mood == nil)
            #expect(window == nil, "The window stays in memory.")
            return (pill, open)
        }

        let first = try await round(0.5)
        let warm = Self.footprint()
        let shown = try await round(3)
        let gone = Self.footprint()
        var rounds: [Double] = []
        for _ in 0..<20 {
            _ = try await round(0.15)
            rounds.append(Self.footprint())
        }
        func text(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(2))) }
        print("""
            Island, phys_footprint in MB: cold \(text(cold)), first time \(text(first.pill)) and open \(text(first.open)), gone \(text(warm)). \
            Then shown for 3 s \(text(shown.pill)) (\(text(shown.pill - warm)) more), open for 3 s \(text(shown.open)) (\(text(shown.open - warm)) more), gone \(text(gone)). \
            After each of 20 more: \(rounds.map(text).joined(separator: " "))
            """)
        #expect(max(shown.pill, shown.open) - warm <= 5)
        // Each figure can be a MB too high for a moment. What is never freed would also raise the lowest.
        let (early, late) = (rounds.prefix(10).min()!, rounds.suffix(10).min()!)
        #expect(late - early < 1)
        #expect(NSWorkspace.shared.frontmostApplication == front)
    }

    /// Both what the run loop does, such as drawing, and tasks get their turn.
    private static func wait(_ seconds: Double) async throws {
        let end = Date.now + seconds
        while .now < end {
            settle(0.03)
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private static func settle(_ seconds: Double) { RunLoop.main.run(until: .now + seconds) }

    /// What Activity Monitor calls Memory, in MB.
    private static func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }
}
