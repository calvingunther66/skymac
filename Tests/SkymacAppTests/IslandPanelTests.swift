import AppKit
import SwiftUI
import Testing

@testable import SkymacApp

/// No window is shown here.
@MainActor
@Suite struct IslandPanelTests {
    private let screen = CGRect(x: 0, y: 0, width: 1637, height: 1024)

    @Test func sitsBelowTheMenuBarInTheMiddle() {
        // The Dock is on the right.
        let visible = CGRect(x: 0, y: 0, width: 1580, height: 994)
        func frame(_ size: CGSize) -> CGRect { IslandPlace.frame(size, screen: screen, visible: visible) }
        #expect(frame(IslandView.pill) == CGRect(x: 718, y: 950, width: 200, height: 40))
        #expect(frame(IslandView.peek) == CGRect(x: 678, y: 950, width: 280, height: 40))
        #expect(frame(CGSize(width: 360, height: 100)) == CGRect(x: 638, y: 890, width: 360, height: 100))
        // A second screen, to the left and lower.
        #expect(IslandPlace.frame(IslandView.pill, screen: CGRect(x: -1000, y: -300, width: 1000, height: 800), visible: CGRect(x: -1000, y: -300, width: 1000, height: 770)) == CGRect(x: -600, y: 426, width: 200, height: 40))
    }

    @Test func staysClearOfAHiddenMenuBarAndANotch() {
        #expect(IslandPlace.frame(IslandView.pill, screen: screen, visible: screen).maxY == 990)
        #expect(IslandPlace.frame(IslandView.pill, screen: screen, visible: screen, safeTop: 38).maxY == 982)
        #expect(IslandPlace.frame(CGSize(width: 360, height: 100), screen: CGRect(x: 0, y: 0, width: 300, height: 400), visible: .zero).width == 292)
    }

    @Test func knowsFullScreenAndSplitView() {
        typealias Window = IslandPlace.Window
        func isFull(_ window: Window, safeTop: CGFloat = 0) -> Bool { IslandPlace.isFullScreen([window], screen: screen, safeTop: safeTop) }
        #expect(!IslandPlace.isFullScreen([], screen: screen))
        #expect(isFull(Window(frame: screen)))
        #expect(isFull(Window(frame: CGRect(x: 0, y: 0, width: 815, height: 1024))))
        // Below a notch.
        #expect(isFull(Window(frame: CGRect(x: 0, y: 38, width: 1637, height: 986)), safeTop: 38))
        #expect(!isFull(Window(frame: CGRect(x: 0, y: 30, width: 1637, height: 994))))
        #expect(!isFull(Window(frame: screen, isOurs: true)))
        #expect(!isFull(Window(frame: screen, layer: 24)) && !isFull(Window(frame: screen, layer: -1)))
        #expect(!isFull(Window(frame: screen, alpha: 0)))
        #expect(!isFull(Window(frame: screen.offsetBy(dx: 1637, dy: 0))))
    }

    @Test func neverTakesTheKeyboard() {
        let window = IslandWindow()
        #expect(!window.canBecomeKey && !window.canBecomeMain && !window.canHide && !window.isVisible)
        #expect(window.styleMask == [.borderless, .nonactivatingPanel] && window.level == .statusBar)
        #expect(window.sharingType == .none && !window.hidesOnDeactivate && !window.ignoresMouseEvents)
        #expect(window.collectionBehavior.contains(.fullScreenNone))
    }

    @Test func isExactlyAsBigAsThePill() {
        for mood in Island.Mood.allCases where mood != .needsYou {
            var island = Island.example(mood)
            let size = mood == .failed ? IslandView.failed : [.done, .stopped].contains(mood) ? IslandView.peek : IslandView.pill
            #expect(IslandHost(rootView: IslandView(island: island)).fittingSize == size, "\(mood)")
            island.take(.clicked, at: 0)
            let open = IslandHost(rootView: IslandView(island: island)).fittingSize
            #expect(open.width == 360 && (54...150).contains(open.height), "\(mood): \(open)")
        }
    }

    /// A long request takes three lines and no more.
    @Test func growsWithTheRequest() {
        func height(_ text: String) -> CGFloat {
            var island = Island.asked(text)
            island.take(.clicked, at: 0)
            return IslandHost(rootView: IslandView(island: island)).fittingSize.height
        }
        let (one, three) = (height("One"), height(String(repeating: "word ", count: 25)))
        #expect(three > one + 25)
        #expect(height(String(repeating: "word ", count: 80)) == three)
    }

    @Test func thePillHasRoomForItsWords() {
        func width(_ text: String, _ size: CGFloat, _ weight: NSFont.Weight = .regular) -> CGFloat {
            NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight)]).size().width
        }
        for failure in [Island.Failure.missing, .start, .noAnswer, .other] {
            var island = Island.asked()
            island.take(.ended(id: "one", .failed(failure), speech: nil), at: 0)
            #expect(24 + 30 + 16 + width(island.word, 13, .semibold) + width(island.line ?? "", 12) <= IslandView.failed.width, "\(failure)")
        }
        var paused = Island.example(.watching)
        paused.take(.recording(false), at: 0)
        for island in Island.Mood.allCases.filter({ $0 != .needsYou }).map(Island.example) + [paused] {
            // Edges, cursor and the gaps after it and the word.
            #expect(24 + 30 + 16 + width(island.word, 13, .semibold) + width(island.place ?? "", 11, .medium) <= 200, "\(island.word)")
        }
    }
}
