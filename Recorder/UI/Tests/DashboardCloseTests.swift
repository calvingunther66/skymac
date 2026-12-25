import XCTest
@testable import Recorder

@MainActor
final class DashboardCloseTests: XCTestCase {
    func testDashboardCloseSideEffectsRunWhenAppIsNotTerminating() {
        XCTAssertTrue(
            DashboardWindowController.shouldPerformCloseSideEffects(
                isApplicationTerminating: false
            )
        )
    }

    func testDashboardCloseSideEffectsSkipWhenAppIsTerminating() {
        XCTAssertFalse(
            DashboardWindowController.shouldPerformCloseSideEffects(
                isApplicationTerminating: true
            )
        )
    }
}
