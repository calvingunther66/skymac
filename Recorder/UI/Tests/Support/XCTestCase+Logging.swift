import XCTest
import AppKit
import Combine
import RecorderShared
import RecorderCore
@testable import Recorder

extension XCTestCase {
    func printTestSeparator() {
        print("\n" + String(repeating: "=", count: 80))
        print("UI TEST OUTPUT")
        print(String(repeating: "=", count: 80) + "\n")
    }
}
