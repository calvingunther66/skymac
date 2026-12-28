import XCTest
import AppKit
import Combine
import RecorderShared
import RecorderCore
@testable import Recorder

@MainActor
final class TimelineHideCompletionCoordinatorTests: XCTestCase {
    func testWaitersResumeWhenTimelineFinishesHiding() async {
        let coordinator = TimelineWindowController.HideCompletionCoordinator()

        async let firstWaiter = coordinator.wait()
        async let secondWaiter = coordinator.wait()
        await untilWaiting(2, on: coordinator)

        coordinator.resumeAll(hidden: true)

        let didHideFirst = await firstWaiter
        let didHideSecond = await secondWaiter
        XCTAssertTrue(didHideFirst)
        XCTAssertTrue(didHideSecond)
    }

    func testCancelledHideDoesNotLeakIntoFutureWaiters() async {
        let coordinator = TimelineWindowController.HideCompletionCoordinator()

        async let cancelledWaiter = coordinator.wait()
        await untilWaiting(1, on: coordinator)

        coordinator.resumeAll(hidden: false)
        let didHideAfterCancellation = await cancelledWaiter
        XCTAssertFalse(didHideAfterCancellation)

        async let hiddenWaiter = coordinator.wait()
        await untilWaiting(1, on: coordinator)

        coordinator.resumeAll(hidden: true)
        let didHideAfterRetry = await hiddenWaiter
        XCTAssertTrue(didHideAfterRetry)
    }

    /// One `Task.yield()` does not always let them begin. A waiter that comes after `resumeAll` waits for ever, and so did the whole run.
    private func untilWaiting(_ count: Int, on coordinator: TimelineWindowController.HideCompletionCoordinator) async {
        for _ in 0..<5_000 where coordinator.waiting < count {
            try? await Task.sleep(for: .milliseconds(1), clock: .continuous)
        }
        XCTAssertEqual(coordinator.waiting, count)
    }
}
