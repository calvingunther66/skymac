import XCTest
import AppKit
@testable import Recorder

final class RecorderIconTests: XCTestCase {
    func testEveryTableEntryResolvesToDefinedGlyphArt() {
        XCTAssertEqual(RecorderIcons.missingGlyphs(), [], "Table entries reference glyphs with no art")
        for name in RecorderIcons.table.keys {
            XCTAssertNotNil(RecorderIcons.spec(forSystemName: name), name)
        }
    }

    func testEveryGlyphParsesIntoPathsInsideTheGrid() {
        for (glyph, _) in RecorderGlyphLibrary.art {
            for style in [RecorderIconStyle.plain, .ring, .disc] {
                guard let geometry = RecorderIconGeometry.resolve(.init(glyph: glyph, style: style)) else {
                    return XCTFail("\(glyph) did not resolve")
                }
                let bounds = geometry.strokes.boundingBoxOfPath.union(geometry.fills.boundingBoxOfPath)
                XCTAssertFalse(bounds.isNull, "\(glyph) drew nothing")
                XCTAssertGreaterThanOrEqual(bounds.minX, 0, glyph)
                XCTAssertGreaterThanOrEqual(bounds.minY, 0, glyph)
                XCTAssertLessThanOrEqual(bounds.maxX, 24, glyph)
                XCTAssertLessThanOrEqual(bounds.maxY, 24, glyph)
            }
        }
    }

    func testSymbolImagesRenderAsTemplates() {
        let mapped = NSImage.recorderSymbol("magnifyingglass", pointSize: 14)
        XCTAssertEqual(mapped?.isTemplate, true)
        // Unmapped names fall back to the SF Symbol rather than rendering nothing.
        XCTAssertNotNil(NSImage.recorderSymbol("globe.americas", pointSize: 14))
    }
}
