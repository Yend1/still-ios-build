import XCTest

@MainActor final class NotebookToolbarJourneyTests: XCTestCase {
    func testSwitchingToolsUsesRememberedChoiceAndSecondTapShowsPalette() {
        continueAfterFailure = false
        let app = launchNotebookApp()
        createNotebook("Toolbar " + String(UUID().uuidString.prefix(8)), in: app)
        let pens = app.buttons["editor-pens"], eraser = app.buttons["editor-eraser"]
        let paletteDone = app.buttons["pen-palette-done"], area = app.buttons["eraser-mode-area"]

        if !pens.isSelected { tapButton("editor-pens", in: app) }
        tapButton("editor-pens", in: app)
        tapButton("quick-pen-fountain", in: app)
        tapButton("pen-palette-done", in: app)
        tapButton("editor-eraser", in: app)
        XCTAssertTrue(eraser.isSelected)
        XCTAssertFalse(area.exists)
        tapButton("editor-eraser", in: app)
        tapButton("eraser-mode-area", in: app)
        XCTAssertEqual(eraser.value as? String, "Erase area")

        tapButton("editor-pens", in: app)
        XCTAssertTrue(pens.isSelected)
        XCTAssertFalse(paletteDone.exists)
        XCTAssertEqual(pens.value as? String, "Fountain pen")
        tapButton("editor-pens", in: app)
        XCTAssertTrue(paletteDone.waitForExistence(timeout: 5))
        for id in ["quick-pen-pen", "quick-pen-shader", "palette-size-medium", "Ink Black", "Ink Magenta"] {
            XCTAssertTrue(app.buttons[id].isHittable, id)
        }
        tapButton("pen-palette-done", in: app)
        tapButton("editor-eraser", in: app)
        XCTAssertFalse(area.exists)
        XCTAssertEqual(eraser.value as? String, "Erase area")
    }
}
