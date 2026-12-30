import AppKit
import RecorderSearch
import RecorderShared
import SwiftUI
import XCTest
@testable import Recorder

/// SKYMAC_WINDOW_PICTURES names a folder for pictures of the settings pages with made-up data, in light and dark. No
/// window is shown and no history, setting or keychain of the person's is read.
@MainActor
final class SettingsPictureTests: XCTestCase {
    func testDrawsEverySettingsPage() throws {
        guard let path = ProcessInfo.processInfo.environment["SKYMAC_WINDOW_PICTURES"] else { throw XCTSkip("No folder for pictures") }
        let folder = URL(filePath: path)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        // The page's width in the small and the usual window.
        for (window, width) in [(760, 545.0), (1040, 825.0)] {
            for (name, page) in Self.pages {
                for (mode, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                    let data = try XCTUnwrap(Self.picture(of: page, width: width, NSAppearance(named: appearance)!), name)
                    try data.write(to: folder.appending(path: "settings-\(name)-\(window)-\(mode).png"))
                }
            }
        }
    }

    private static func scroll(_ title: String, @ViewBuilder _ content: () -> some View) -> AnyView {
        AnyView(SettingsScroll(title, content: content))
    }

    private static let apps = [ExcludedAppInfo(bundleID: "com.example.bank", name: "Example Bank", iconPath: nil)]

    private static var pages: [(String, AnyView)] {
        let recording = scroll("Recording") {
            RecordingPage(
                capturesOnWindowChange: .constant(true), capturesOnClick: .constant(false), interval: .constant(2), logsInput: .constant(false),
                keepsPointer: .constant(true), keepsPointerFrames: .constant(true), videoQuality: .constant(0.5), deduplication: .constant(0.9985),
                reminderMinutes: .constant(30), collectsLinks: .constant(true), hasInputMonitoring: false, videoQualityText: "50%",
                deduplicationText: "99.85%", deduplicationMeaning: "Most repeats are skipped.", estimate: "~8.0 to 13.0 GB per month",
                estimateDirection: .increase
            ) {
                Text("Browser setup")
            }
        }
        let privacy = scroll("Privacy") {
            PrivacyPage(
                excludedApps: apps, isPickingApp: .constant(false), blacksOutPrivate: .constant(true), usesPatterns: .constant(true),
                titlePatterns: .constant("salary"), addressPatterns: .constant("example.com/private"), scrubsSecrets: .constant(true),
                hidesPhrases: .constant(true), phraseInput: .constant(""), phrases: ["made-up phrase"]
            ) {
                Text("Private window setup")
            } appPicker: {
                EmptyView()
            }
        }
        let storage = scroll("Storage") {
            StoragePage(
                retentionDays: .constant(90), isRetentionPending: true, historyFolder: "/Users/example/skymac", needsRestart: true,
                canResetFolders: true, usesRewind: .constant(true), rewindCutoff: .constant(Date(timeIntervalSince1970: 1_700_000_000)),
                rewindCutoffWarning: "A made-up warning about the date.", rewindFolder: "/Users/example/rewind", hasRewindFolder: false)
        }
        let power = scroll("Power") {
            PowerPage(
                isPaused: .constant(false), onlyPluggedIn: .constant(true), waitsInLowPower: .constant(false), level: .constant(3),
                fullWhenPluggedIn: .constant(false), isOnPower: false, apps: apps, isPickingApp: .constant(false)
            ) {
                EmptyView()
            }
        }
        let tags = scroll("Tags") {
            TagsPage(
                tags: [TagLine(id: 1, name: "work", segments: 12), TagLine(id: 2, name: "home", segments: 1)], newName: .constant(""),
                newColor: .constant(.blue))
        }
        let unreadTags = scroll("Tags") {
            TagsPage(tags: nil, problem: "The tags could not be read: made up.", newName: .constant(""), newColor: .constant(.blue))
        }
        let ai = scroll("AI") {
            AIPage(
                keyInput: .constant(""), hasStoredKey: true, status: "Connection works with a made-up model.", models: ["example/model"],
                modelChoice: .constant("example/model"), customModel: .constant(""), contextFrames: .constant(25), temperature: .constant(0.2),
                describes: .constant(true), usualIndexingModel: "example/indexing", indexingChoice: .constant("example/indexing"),
                customIndexingModel: .constant(""))
        }
        let found = [AppleShortcut(id: "made-up-1", name: "Describe Screens"), AppleShortcut(id: "made-up-2", name: "Resize Picture")]
        func apple(_ picked: String, result: String? = nil, problem: Bool = false, describes: Bool = true) -> AnyView {
            scroll("AI") {
                AIPage(
                    keyInput: .constant(""), hasStoredKey: true, models: ["example/model"], modelChoice: .constant("example/model"),
                    customModel: .constant(""), contextFrames: .constant(25), temperature: .constant(0.2), describes: .constant(describes),
                    usualIndexingModel: "example/indexing", indexingChoice: .constant("example/indexing"),
                    customIndexingModel: .constant(""), describedBy: .constant(.apple), shortcuts: found, shortcutsRead: true,
                    shortcut: .constant(picked), shortcutName: picked.isEmpty ? "" : "Describe Screens", shortcutResult: result,
                    shortcutResultIsProblem: problem, activity: picked == "made-up-1" ? (problem ? "\(AppleDailyLimit.message)\nToday: 41 screens sent, 12 reused." : "Waits until you are away from the Mac.\nToday: 35 screens sent, 210 reused.") : nil)
            }
        }
        let advanced = scroll("Advanced") {
            AdvancedPage(
                showsVideoControls: .constant(false), showsFrameCard: .constant(false), searchesFrameIDs: .constant(false),
                buildInfo: [("Version", "1.0 (made up)"), ("Git Commit", "0000000")])
        }
        let shortcuts: [(SettingsView.ManagedShortcutKind, String, SettingsShortcutKey)] = [
            (.timeline, "Open timeline", SettingsShortcutKey(from: .defaultTimeline)), (.comment, "Quick comment", .empty),
        ]
        let general = scroll("General") {
            GeneralPage(
                shortcuts: shortcuts.map { ShortcutSlot(kind: $0.0, label: $0.1, shortcut: .constant($0.2), isRecording: .constant(false)) },
                theme: .constant(.auto), fontStyle: .constant(.sans), coloredBorders: .constant(false),
                orientation: .constant(.horizontal), sensitivity: .constant(0.5), sensitivityText: "50%", sensitivityMeaning: "Balanced.",
                scrubbing: .constant(0.1), scrubbingText: "100 ms", scrubbingMeaning: "Smooth.")
        }
        return [
            ("recording", recording), ("privacy", privacy), ("storage", storage), ("power", power), ("tags", tags), ("tags-failed", unreadTags),
            ("ai", ai), ("ai-apple", apple("made-up-1", result: "It works. It saw: a blue square beside the words Test picture.")),
            ("ai-apple-limit", apple("made-up-1", result: AppleDailyLimit.message, problem: true)),
            ("ai-apple-none", apple("", describes: false)),
            ("ai-apple-gone", apple("made-up-3", result: "The shortcut failed: made up.", problem: true)),
            ("advanced", advanced), ("general", general),
        ]
    }

    /// Tall, so that the whole page is in it.
    private static func picture(of page: AnyView, width: Double, _ appearance: NSAppearance) -> Data? {
        let size = NSSize(width: width, height: 1500)
        let host = NSHostingView(rootView: page.frame(width: size.width, height: size.height).background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: .now + 0.3)
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap.representation(using: .png, properties: [:])
    }
}
