import XCTest
import CoreGraphics
import RecorderShared
@testable import RecorderCapture

final class BoundedInputLookupTests: XCTestCase {
    private func context(_ bundleID: String) -> InputContext {
        var context = InputContext.empty
        context.bundleID = bundleID
        return context
    }

    func testAnswersWithTheLookupWhenItReturnsInTime() async {
        let lookups = BoundedInputLookup(deadline: 2)
        let expected = context("com.example.app")
        let result = await lookups.run { _ in expected } onTimeout: { .empty }
        XCTAssertEqual(result.bundleID, "com.example.app")
        XCTAssertEqual(lookups.timeouts, 0)
    }

    /// The failure of 2026-10-24: one lookup never returned, and nothing after it was recorded.
    func testALookupThatNeverReturnsDoesNotHoldUpTheNextOne() async {
        let lookups = BoundedInputLookup(deadline: 0.2)
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let expected = context("com.example.next")

        let stuck = await lookups.run { _ in release.wait(); return .empty } onTimeout: { .empty }
        XCTAssertFalse(stuck.axAvailable, "an unanswered lookup must not count as verified")

        let start = Date()
        let next = await lookups.run { _ in expected } onTimeout: { .empty }
        XCTAssertEqual(next.bundleID, "com.example.next")
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.15)
        XCTAssertEqual(lookups.timeouts, 1)
    }

    func testStopsStartingLookupsWhenTooManyAreStuckAndRecovers() async throws {
        let lookups = BoundedInputLookup(deadline: 0.1, maxAbandoned: 2)
        let release = DispatchSemaphore(value: 0)
        let expected = context("com.example.app")
        for _ in 0..<2 {
            _ = await lookups.run { _ in release.wait(); return .empty } onTimeout: { .empty }
        }
        let refused = await lookups.run { _ in expected } onTimeout: { .empty }
        XCTAssertNil(refused.bundleID)

        release.signal()
        release.signal()
        try await Task.sleep(for: .milliseconds(200), clock: .continuous)
        let recovered = await lookups.run { _ in expected } onTimeout: { .empty }
        XCTAssertEqual(recovered.bundleID, "com.example.app")
    }
}
