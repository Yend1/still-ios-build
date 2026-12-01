import PencilKit
import XCTest
@testable import Still

@MainActor final class RecentClosedNotesTests: XCTestCase {
    private var root: URL!
    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    func testFirstFoldFilingAndReopeningUseTheOriginalNotesAfterRelaunch() throws {
        let store = NotebookStore(root: root, seed: false)
        let original = try store.resumeClosedCapture()
        XCTAssertEqual(try store.resumeClosedCapture(), original)
        XCTAssertEqual(store.library.notebooks.count, 1)
        XCTAssertNil(store.library.closedStickySlots?.bottom)
        XCTAssertTrue(store.recentClosedNotes.isEmpty)
        let pageID = try XCTUnwrap(store.notebook(original)?.pages.first?.id)
        store.editPage(original, pageID) {
            $0.text = "Pick up the keys"
            $0.geometry = PageGeometry(width: 768, height: 590)
        }
        let originalPages = try XCTUnwrap(store.notebook(original)?.pages)
        let nextColor = store.nextClosedStickyColor(in: .top)
        let next = try store.advanceClosedSticky(.top, expected: original)
        XCTAssertNotEqual(store.notebook(original)?.pages.first?.stickyColor, nextColor)
        XCTAssertEqual(store.notebook(next)?.pages.first?.stickyColor, nextColor)
        XCTAssertThrowsError(try store.advanceClosedSticky(.top, expected: original))
        XCTAssertEqual(store.recentClosedNotes.map(\.id), [original])
        let newPage = try XCTUnwrap(store.notebook(next)?.pages.first?.id)
        store.editPage(next, newPage) { $0.text = "Unflushed writing" }
        try store.openRecentClosedNote(original)
        let reopened = NotebookStore(root: root, seed: false)
        XCTAssertEqual(try reopened.resumeClosedCapture(), original)
        XCTAssertEqual(reopened.notebook(original)?.pages, originalPages)
        XCTAssertEqual(reopened.recentClosedNotes.map(\.id), [next])
        XCTAssertEqual(reopened.pageContent(bookID: next, pageID: newPage)?.text, "Unflushed writing")
        XCTAssertEqual(reopened.library.notebooks.count, 2)
    }

    func testOldLowerCardBecomesFirstRecentWithoutRewritingEitherPage() throws {
        let store = NotebookStore(root: root, seed: false)
        let top = store.createQuickNote(), bottom = store.createQuickNote(), newer = store.createQuickNote()
        for id in [top, bottom, newer] {
            store.edit(id) {
                $0.pages[0].text = id.uuidString
                $0.pages[0].geometry = PageGeometry(width: 768, height: id == top ? 530 : 610)
            }
        }
        let old = store.library.notebooks
        store.library.closedStickySlots = ClosedStickySlots(top: top, bottom: bottom)
        XCTAssertTrue(store.saveNow())
        let reopened = NotebookStore(root: root, seed: false)
        XCTAssertEqual(try reopened.resumeClosedCapture(), top)
        XCTAssertNil(reopened.library.closedStickySlots?.bottom)
        XCTAssertEqual(reopened.recentClosedNotes.map(\.id), [bottom, newer])
        XCTAssertEqual(reopened.library.notebooks, old)
        let reloaded = NotebookStore(root: root, seed: false)
        XCTAssertEqual(reloaded.recentClosedNotes.map(\.id), [bottom, newer])
        XCTAssertThrowsError(try reloaded.advanceClosedSticky(.bottom, expected: bottom))
        try reloaded.openRecentClosedNote(bottom)
        XCTAssertEqual(reloaded.library.closedStickySlots?.top, bottom)
        XCTAssertEqual(reloaded.recentClosedNotes.first?.id, top)
        XCTAssertEqual(reloaded.notebook(bottom)?.pages, old.first { $0.id == bottom }?.pages)
    }

    func testLegacyNotesAcquireStockOnActivationAndOnlyEmptyPaperIsBlanked() throws {
        let store = NotebookStore(root: root, seed: false)
        let empty = store.createQuickNote(), written = store.createQuickNote()
        for id in [empty, written] {
            store.edit(id) {
                $0.pages[0].paper = .grid
                $0.pages[0].stickyColor = nil
                $0.pages[0].geometry = PageGeometry(width: 680, height: 460)
            }
        }
        store.edit(written) { $0.pages[0].text = "Use the existing grid" }
        store.library.closedStickySlots = ClosedStickySlots(top: empty, bottom: written)
        let before = try XCTUnwrap(store.notebook(written)?.pages.first)
        _ = try store.resumeClosedCapture()
        XCTAssertEqual(store.notebook(empty)?.pages.first?.paper, .blank)
        XCTAssertNotNil(store.notebook(empty)?.pages.first?.stickyColor)
        XCTAssertEqual(store.notebook(written)?.pages.first, before)
        try store.openRecentClosedNote(written)
        var expected = before
        expected.stickyColor = store.notebook(written)?.color
        XCTAssertEqual(store.notebook(written)?.pages.first, expected)
    }

    func testShelfFiltersBlanksAndRevalidatesPrivacyAtSelection() throws {
        let store = NotebookStore(root: root, seed: false)
        let top = try store.resumeClosedCapture()
        let blank = store.createQuickNote(), locked = store.createQuickNote(), trashed = store.createQuickNote()
        store.edit(blank) { $0.pages[0].layers[0].setDrawing(PKDrawing()) }
        for id in [locked, trashed] { store.edit(id) { $0.pages[0].text = "Saved note" } }
        XCTAssertEqual(Set(store.recentClosedNotes.map(\.id)), Set([locked, trashed]))
        try NotebookPIN.set("4628", confirmation: "4628", current: "", for: locked)
        defer { try? NotebookPIN.remove(current: "4628", for: locked) }
        store.edit(trashed) { $0.deletedAt = Date() }
        XCTAssertTrue(store.recentClosedNotes.isEmpty)
        for id in [blank, locked, trashed] { XCTAssertThrowsError(try store.openRecentClosedNote(id)) }
        XCTAssertEqual(store.library.closedStickySlots?.top, top)
        XCTAssertEqual(store.library.notebooks.count, 4)
    }
}
