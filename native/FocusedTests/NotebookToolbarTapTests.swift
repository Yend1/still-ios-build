import XCTest
@testable import Still

final class NotebookToolbarTapTests: XCTestCase {
    func testPensAndEraserActivateThenToggleTheirOwnPalettes() {
        for tool in [NotebookToolbarTool.pens, .eraser] {
            let previous: NotebookToolbarTool = tool == .pens ? .eraser : .pens
            XCTAssertNil(tool.paletteAfterTap(active: previous, open: nil))
            XCTAssertNil(tool.paletteAfterTap(active: previous, open: previous))
            XCTAssertNil(tool.paletteAfterTap(active: nil, open: nil))
            XCTAssertEqual(tool.paletteAfterTap(active: tool, open: nil), tool)
            XCTAssertNil(tool.paletteAfterTap(active: tool, open: tool))
        }
    }

    func testReadOnlyShapeAndLassoDoNotCountAsTheRememberedPen() {
        for tool in InkTool.allCases {
            XCTAssertNil(NotebookToolbarTool.active(for: tool, readOnly: true))
        }
        for tool in [InkTool.ellipse, .line, .rectangle, .lasso] {
            XCTAssertNil(NotebookToolbarTool.active(for: tool, readOnly: false))
        }
        for pen in [InkTool.pen, .pencil, .marker, .monoline, .fountain, .watercolor, .crayon, .highlighter, .shader] {
            XCTAssertEqual(NotebookToolbarTool.active(for: pen, readOnly: false), .pens)
        }
        XCTAssertEqual(NotebookToolbarTool.active(for: .eraser, readOnly: false), .eraser)
    }
}
