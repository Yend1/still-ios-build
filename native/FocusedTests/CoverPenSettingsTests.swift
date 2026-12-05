import XCTest
@testable import Still

@MainActor final class CoverPenSettingsTests: XCTestCase {
    func testCoverUsesLastNotebookPenAndColorAfterEraserAndKeepsWidthsIndependent() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = NotebookStore(root: root, seed: false)
        var calibrated = ToolWidthPresets(tool: .monoline)
        calibrated.thin = 1.5
        calibrated.thick = 8
        store.library.preferences.toolWidthPresets = [InkTool.monoline.rawValue: calibrated]
        let notebook = WritingSession()
        notebook.connectToolSettings(store)
        notebook.restoreTool(fallback: .pen)
        notebook.tool = .monoline
        notebook.color = "#3D628B"
        notebook.width = calibrated.medium
        notebook.tool = .eraser

        let cover = WritingSession()
        cover.connectToolSettings(store, cover: true)
        cover.restoreTool(fallback: .pen)
        XCTAssertEqual(cover.tool, .monoline)
        XCTAssertEqual(cover.color, "#3D628B")
        XCTAssertEqual(cover.width, calibrated.thick)
        cover.selectWidthPreset(.thin)
        XCTAssertEqual(cover.width, calibrated.thin)
        cover.tool = .fountain
        cover.color = "#FFFFFF"
        XCTAssertEqual(cover.selectedWidthPreset, .thin)
        XCTAssertEqual(store.library.preferences.lastNotebookPen, NotebookPenSelection(.monoline, color: "#3D628B"))
        notebook.tool = .monoline
        XCTAssertEqual(notebook.width, calibrated.medium)
        XCTAssertTrue(store.saveNow())

        let loaded = NotebookStore(root: root, seed: false)
        let resumed = WritingSession()
        resumed.connectToolSettings(loaded, cover: true)
        resumed.restoreTool(fallback: .pen)
        XCTAssertEqual(resumed.color, "#FFFFFF")
        XCTAssertEqual(resumed.tool, .fountain)
        XCTAssertEqual(resumed.width, InkTool.fountain.widthSetting(for: .thin))
        resumed.refreshToolSettings([InkTool.monoline.rawValue: calibrated.medium])
        XCTAssertEqual(resumed.selectedWidthPreset, .thin)
    }

    func testFreshStickyEditorsKeepTheToolAndUseItsCalibratedThickWidth() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = NotebookStore(root: root, seed: false)
        store.rememberNotebookPen(.pen, color: "#292B27")
        var widths = ToolWidthPresets(tool: .fountain)
        widths.thick = 8
        store.library.preferences.toolWidthPresets = [InkTool.fountain.rawValue: widths]
        store.rememberToolWidth(.fountain, value: widths.thin)
        let first = WritingSession(stickyPad: store, fallback: .pencil)
        XCTAssertEqual(first.tool, .pen)
        XCTAssertEqual(first.width, InkTool.pen.widthSetting(for: .thick))
        first.tool = .fountain
        first.color = "#3D628B"
        let next = WritingSession(stickyPad: store, fallback: .pen)
        XCTAssertEqual(next.tool, .fountain)
        XCTAssertEqual(next.color, first.color)
        XCTAssertEqual(next.width, widths.thick)
        XCTAssertEqual(next.nominalWidth, InkTool.fountain.nominalWidth(for: widths.thick))
        next.tool = .eraser
        let reopened = WritingSession(stickyPad: store, fallback: .pen)
        XCTAssertEqual(reopened.tool, .eraser)
        XCTAssertEqual(store.library.preferences.stickyTools?.writingInk?.pen, .fountain)
        XCTAssertEqual(store.library.preferences.lastNotebookPen?.pen, .pen)
    }

    func testHighlighterKeepsItsHighlightColorWhenANonWritingToolIsUsed() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = NotebookStore(root: root, seed: false)
        let notebook = WritingSession()
        notebook.connectToolSettings(store)
        notebook.restoreTool(fallback: .pen)
        notebook.color = "#AC5D50"
        notebook.tool = .highlighter
        notebook.color = "#D4B65F"
        notebook.tool = .lasso
        let cover = WritingSession()
        cover.connectToolSettings(store, cover: true)
        cover.restoreTool(fallback: .pen)
        XCTAssertEqual(cover.tool, .highlighter)
        XCTAssertEqual(cover.color, "#D4B65F")
        XCTAssertEqual(cover.selectedWidthPreset, .thick)
    }

    func testExistingLibraryUsesFormerPenPreferenceAndValidatesColors() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = NotebookStore(root: root, seed: false)
        store.library.preferences.lastNotebookPen = NotebookPenSelection(.lasso, color: "#ABCDEF")
        let cover = WritingSession()
        cover.connectToolSettings(store, cover: true)
        cover.restoreTool(fallback: .fountain)
        XCTAssertEqual(cover.tool, .fountain)
        XCTAssertEqual(cover.coverWidthPreset, .thick)
        XCTAssertEqual(cover.color, "#292B27")
        XCTAssertNil(NotebookPenSelection(.pencil, color: "#12EEZG").usableColor)
    }
}
