import AppKit
import Recorder
import SwiftUI
import Testing

@testable import SkymacApp

@MainActor
@Suite struct SettingsSearchTests {
    @Test func everyRowIsFoundByItsLabel() {
        for row in SettingsCatalog.rows {
            let hit = SettingsSearch.Hit(page: WindowPage(row.tab), id: row.id, label: row.label)
            #expect(SettingsSearch.hits(matching: row.label).contains(hit), "\(row.label)")
            #expect(WindowPage.settings(matching: row.label).contains(hit.page), "\(row.label)")
        }
        for (hit, _) in SettingsSearch.control {
            #expect(SettingsSearch.hits(matching: hit.label).contains(hit), "\(hit.label)")
            #expect(WindowPage.settings(matching: hit.label).contains(hit.page), "\(hit.label)")
        }
        #expect(SettingsSearch.hits(matching: "").isEmpty)
    }
}

@MainActor
@Suite struct ControlPagePictureTests {
    private static let command = "/Applications/Skymac.app/Contents/MacOS/skymac-cli"

    /// Only with SKYMAC_WINDOW_PICTURES. The pages get an own store, so that nothing of the person's is read.
    @Test func drawsVoiceClaudeAndSafety() throws {
        guard let path = ProcessInfo.processInfo.environment["SKYMAC_WINDOW_PICTURES"] else { return }
        let folder = URL(filePath: path)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let suite = "skymac.tests.control-pages"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let pages: [(String, AnyView)] = [
            ("voice", AnyView(VoiceRows(
                shortcut: .constant(.optionShiftSpace), sendsOnPause: .constant(true), showsIsland: .constant(true), opensAtLogin: .constant(false)))),
            ("claude", AnyView(ClaudePage(program: "/usr/local/bin/claude", command: Self.command).defaultAppStorage(defaults))),
            ("claude-outside", AnyView(ClaudePage(program: "/usr/local/bin/claude", letsOutside: true, command: Self.command).defaultAppStorage(defaults))),
            ("claude-outside-stays", AnyView(ClaudePage(program: "/usr/local/bin/claude", letsOutside: true, staysOutside: true, command: Self.command).defaultAppStorage(defaults))),
            ("claude-outside-was-on", AnyView(ClaudePage(program: "/usr/local/bin/claude", outsideWasOn: true, command: Self.command).defaultAppStorage(defaults))),
            ("claude-no-asking", AnyView(ClaudePage(program: "/usr/local/bin/claude", command: Self.command, asksForMore: false).defaultAppStorage(defaults))),
            ("safety", AnyView(SafetyPage().defaultAppStorage(defaults))),
            ("safety-experimental", AnyView(SafetyPage(target: "safety.outOfSight").defaultAppStorage(defaults))),
        ]
        for (window, width) in [(760, 545.0), (1040, 825.0)] {
            for (name, page) in pages {
                for (mode, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                    let size = NSSize(width: width, height: 900)
                    let host = NSHostingView(
                        rootView: page.frame(width: size.width, height: size.height).background(Color(nsColor: .windowBackgroundColor)))
                    let shown = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
                    shown.isReleasedWhenClosed = false
                    shown.appearance = NSAppearance(named: appearance)
                    shown.contentView = host
                    host.layoutSubtreeIfNeeded()
                    RunLoop.main.run(until: .now + 0.3)
                    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    try #require(bitmap.representation(using: .png, properties: [:]))
                        .write(to: folder.appending(path: "settings-\(name)-\(window)-\(mode).png"))
                }
            }
        }
    }
}
