import XCTest
@testable import Still

@MainActor final class ShredderRunTests: XCTestCase {
    func testNotebookFeedsAsAStackAndStopsBeforeNextMarkedItem() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = NotebookStore(root: root, seed: false)
        let book = Notebook(title: "Sketch pad", pages: [.devicePaper(.blank), .devicePaper(.ruled)])
        let separate = Notebook(title: "Unrelated page")
        store.library = Library(notebooks: [book, separate])
        store.library.preferences.haptics = false
        try store.markForShredding(bookID: book.id, pageID: nil)
        try store.markForShredding(bookID: separate.id, pageID: separate.pages[0].id)
        let run = ShredderRun()
        run.open(store)
        if run.active?.first.bookID != book.id { run.nextStack() }
        XCTAssertEqual(run.active?.pages.count, 2)
        run.placeInSlot()
        run.advance(seconds: 3)
        XCTAssertEqual(run.percent, 0)
        run.toggleMotor()
        run.advance(seconds: 1.9)
        run.stop()
        let stopped = run.progress
        XCTAssertGreaterThan(stopped, 0.25)
        run.advance(seconds: 1)
        XCTAssertEqual(run.progress, stopped)
        run.pullOut()
        XCTAssertFalse(run.inserted)
        XCTAssertEqual(run.active?.first.pageID, book.pages[0].id)
        XCTAssertEqual(run.progress, stopped, accuracy: 0.001)
        run.placeInSlot()
        run.toggleMotor()
        run.advance(seconds: 6.3)
        XCTAssertTrue(run.feeding)
        XCTAssertEqual(run.active?.first.pageID, book.pages[1].id)
        run.advance(seconds: 6.3)
        XCTAssertFalse(run.feeding)
        XCTAssertEqual(run.active?.first.pageID, separate.pages[0].id)
        XCTAssertEqual(run.binCount, 2)
        XCTAssertEqual(run.progress, 0)
        run.suspend()
        let loaded = NotebookStore(root: root, seed: false)
        XCTAssertEqual(loaded.shredBinEntries.count, 2)
        XCTAssertEqual(loaded.shredQueue.map(\.pageID), [separate.pages[0].id])
    }

    func testLayoutKeepsTheMouthAndStackAvailableInEitherOrientation() {
        for size in [CGSize(width: 390, height: 500), CGSize(width: 610, height: 260)] {
            let layout = ShredderLayout(size: size)
            let bounds = CGRect(origin: .zero, size: size)
            XCTAssertTrue(bounds.contains(layout.slot))
            XCTAssertTrue(bounds.contains(layout.stack))
            XCTAssertTrue(bounds.insetBy(dx: -1, dy: -1).contains(layout.machine))
            XCTAssertTrue(layout.reachesSlot(layout.slot))
            XCTAssertFalse(layout.reachesSlot(layout.stack))
        }
    }
}
