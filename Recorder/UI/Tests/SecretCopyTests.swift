import AppKit
import XCTest
@testable import Recorder

/// A pasteboard of its own name. The person's clipboard is not touched.
final class SecretCopyTests: XCTestCase {
    func testASecretIsMarkedAsConcealed() {
        let board = NSPasteboard(name: NSPasteboard.Name("io.github.calvingunther66.skymac.tests.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.copySecret("alpha bravo charlie")
        XCTAssertEqual(board.string(forType: .string), "alpha bravo charlie")
        XCTAssertEqual(board.types?.contains(NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")), true)
    }
}
