import XCTest
@testable import RecorderProcessing

/// Only reads the list of displays. The test says which of them is skymac's hidden one.
final class OCRDisplayGeometryTests: XCTestCase {
    func testTheHiddenDisplayDoesNotCount() throws {
        XCTAssertNil(OCRDisplayGeometry.currentLargestActiveDisplayPixelCount(isHidden: { _ in true }))
        let largest = OCRDisplayGeometry.currentLargestActiveDisplayPixelCount(isHidden: { _ in false })
        try XCTSkipIf(largest == nil, "no active display (headless environment)")
        XCTAssertEqual(largest, OCRDisplayGeometry.currentLargestActiveDisplayPixelCount())
    }
}
