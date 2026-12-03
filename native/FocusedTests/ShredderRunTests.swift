import XCTest
@testable import Still

@MainActor final class ShredderRunTests: XCTestCase {
    private func waitForSheet(_ page: UUID, in run: ShredderRun) async throws {
        let deadline = Date().addingTimeInterval(8)
        while run.active?.first.pageID != page && run.error == nil && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNil(run.error)
        XCTAssertEqual(run.active?.first.pageID, page)
    }

    func testNotebookFeedsAsAStackAndStopsBeforeNextMarkedItem() async throws {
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
        run.toggleMotor()
        XCTAssertFalse(run.motorOn)
        XCTAssertTrue(store.shredBinEntries.isEmpty, "Stopping the motor must not prepare the cut on the UI thread")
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
        try await waitForSheet(book.pages[1].id, in: run)
        XCTAssertTrue(run.feeding)
        XCTAssertEqual(run.active?.first.pageID, book.pages[1].id)
        run.advance(seconds: 6.3)
        try await waitForSheet(separate.pages[0].id, in: run)
        XCTAssertFalse(run.feeding)
        XCTAssertEqual(run.active?.first.pageID, separate.pages[0].id)
        XCTAssertEqual(run.binCount, 2)
        XCTAssertEqual(run.progress, 0)
        run.suspend()
        let loaded = NotebookStore(root: root, seed: false)
        XCTAssertEqual(loaded.shredBinEntries.count, 2)
        XCTAssertEqual(loaded.shredQueue.map(\.pageID), [separate.pages[0].id])
    }

    func testMotorKeepsMovingPastCheckpointAndStopPersistsTheExactLastCut() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = NotebookStore(root: url, seed: false)
        let page = NotePage(geometry: PageGeometry(width: 300, height: 400))
        let book = Notebook(pages: [page])
        store.library = Library(notebooks: [book])
        store.library.preferences.haptics = false
        try store.markForShredding(bookID: book.id, pageID: page.id)
        let run = ShredderRun()
        run.open(store); run.placeInSlot(); run.toggleMotor()
        run.advance(seconds: 1.1)
        // Two animation updates on the same main actor, before it yields to
        // the checkpoint's completion. Neither can wait for a materialized cut.
        run.advance(seconds: 0.8)
        let final = 1.9 / 6.2
        XCTAssertEqual(run.progress, final, accuracy: 0.00001)
        XCTAssertTrue(store.shredBinEntries.isEmpty)
        run.suspend()
        let reopened = NotebookStore(root: url, seed: false)
        XCTAssertEqual(try XCTUnwrap(reopened.shredBinEntries.first).consumedFraction, final, accuracy: 0.00001)
        XCTAssertEqual(try XCTUnwrap(reopened.notebook(book.id)?.pages.first).canvas.height, 400 * (1 - final), accuracy: 0.001)
    }

    func testPreparedCutCannotReplaceNewWritingOrLeaveItsGeneratedPaper() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = NotebookStore(root: url, seed: false)
        let book = Notebook(), id = book.pages[0].id
        store.library = Library(notebooks: [book])
        try store.markForShredding(bookID: book.id, pageID: id)
        let cut = try XCTUnwrap(store.nextShredderCut(bookID: book.id, pageID: id, to: 0.25))
        let prepared = try await ShredderCutWorker().prepare(cut)
        XCTAssertFalse(prepared.files.isEmpty)
        store.editPage(book.id, id) { $0.text = "Keep this later annotation" }
        XCTAssertThrowsError(try store.commitShredderCut(prepared, synchronously: false))
        XCTAssertEqual(store.notebook(book.id)?.pages.first?.text, "Keep this later annotation")
        XCTAssertTrue(store.shredBinEntries.isEmpty)
        XCTAssertTrue(prepared.files.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
    }

    func testRealFeedCheckpointIsWrittenBeforeStoppingTheMotor() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = NotebookStore(root: root, seed: false)
        let page = NotePage(geometry: PageGeometry(width: 256, height: 320))
        let book = Notebook(pages: [page])
        store.library = Library(notebooks: [book])
        store.library.preferences.haptics = false
        try store.markForShredding(bookID: book.id, pageID: page.id)
        let run = ShredderRun()
        run.open(store); run.placeInSlot(); run.toggleMotor()
        defer { run.suspend() }
        run.advance(seconds: 1.25)
        let deadline = Date().addingTimeInterval(4)
        while (store.shredBinEntries.isEmpty || store.saveStatus != "Saved on this device"),
              Date() < deadline && run.error == nil {
            try await Task.sleep(nanoseconds: 12_000_000)
        }
        XCTAssertTrue(run.feeding)
        let file = root.appendingPathComponent("library.json")
        let saved = try LocalLibraryState.decode(Data(contentsOf: file)).library
        let entry = try XCTUnwrap(saved.shredder?.records.first)
        XCTAssertEqual(entry.original, page)
        XCTAssertGreaterThanOrEqual(entry.fraction, 1.25 / 6.2)
        let remainder = try XCTUnwrap(saved.notebooks.first?.pages.first)
        XCTAssertEqual(remainder.canvas.height, page.canvas.height * (1 - entry.fraction), accuracy: 0.001)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.assets.appendingPathComponent(try XCTUnwrap(remainder.background)).path))
    }

    func testLayoutKeepsTheMouthAndStackAvailableInEitherOrientation() {
        for size in [CGSize(width: 390, height: 500), CGSize(width: 610, height: 260)] {
            let layout = ShredderLayout(size: size)
            let bounds = CGRect(origin: .zero, size: size)
            XCTAssertTrue(bounds.contains(layout.slot))
            XCTAssertTrue(bounds.contains(layout.stack))
            XCTAssertTrue(bounds.insetBy(dx: -1, dy: -1).contains(layout.machine))
            XCTAssertTrue(layout.linesUpWithSlot(.zero))
            XCTAssertFalse(layout.linesUpWithSlot(CGSize(width: layout.slotWidth * 0.60, height: 0)))
            XCTAssertFalse(layout.linesUpWithSlot(CGSize(width: 0, height: -24)))
            XCTAssertTrue(layout.reachesSlot(layout.slot))
            XCTAssertFalse(layout.reachesSlot(layout.stack))
        }
    }
}
