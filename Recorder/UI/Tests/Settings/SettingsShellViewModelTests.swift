import XCTest
@testable import Recorder

@MainActor
final class SettingsShellViewModelTests: XCTestCase {
    func testInitializerHonorsInitialTabAndScrollTarget() {
        let viewModel = SettingsShellViewModel(
            initialTab: .power,
            initialScrollTargetID: "settings.powerOCRCard"
        )

        XCTAssertEqual(viewModel.selectedTab, .power)
        XCTAssertEqual(viewModel.pendingScrollTargetID, "settings.powerOCRCard")
    }

    func testSearchResultsMatchKeywordsAndTitles() {
        let ocrResults = SettingsCatalog.rows(matching: "ocr")
        let shortcutResults = SettingsCatalog.rows(matching: "shortcut")

        XCTAssertTrue(ocrResults.contains(where: { $0.id == "settings.powerOCRCard" }))
        XCTAssertTrue(shortcutResults.contains(where: { $0.id == "general.shortcut.timeline" }))
        XCTAssertTrue(SettingsCatalog.rows(matching: "").isEmpty)
    }

    func testGoingToARowOpensItsTab() {
        let viewModel = SettingsShellViewModel()
        viewModel.go(to: "storage.retention")

        XCTAssertEqual(viewModel.selectedTab, .storage)
        XCTAssertEqual(viewModel.pendingScrollTargetID, "storage.retention")
    }
}
