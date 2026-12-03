import PencilKit
import XCTest
@testable import Still

@MainActor final class NotebookNavigationPerformanceTests: XCTestCase {
    func testNavigationHandsOffPendingEditsAndPreservesNewestStateOnReopen() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = NotebookStore(root: root, seed: false)
        // About 33 MB of solid, valid page content across a thousand pages.
        let text = String(repeating: "A line of notes for this performance fixture. ", count: 715)
        let books = (0..<128).map { index in
            Notebook(title: "Notebook \(index)", pages: (0..<8).map { _ in NotePage(text: text) })
        }
        store.library = Library(notebooks: books, folders: [], folderNodes: [])
        let original = try store.resumeClosedCapture()
        let firstPage = try XCTUnwrap(store.notebook(original)?.pages.first?.id)
        store.editPage(original, firstPage) { $0.text = "Remember the green pen" }
        let fresh = try store.advanceClosedSticky(.top, expected: original)
        XCTAssertTrue(store.saveNow())
        func elapsed(_ action: () throws -> Void) rethrows -> Double {
            let start = ProcessInfo.processInfo.systemUptime
            try action()
            return (ProcessInfo.processInfo.systemUptime - start) * 1000
        }
        let fullSave = elapsed { XCTAssertTrue(store.saveNow()) }
        let mark = try elapsed { try store.markForShredding(bookID: books[0].id) }
        let recent = try elapsed { try store.openRecentClosedNote(original) }
        let returnToLibrary = elapsed {
            store.editPage(books[1].id, books[1].pages[0].id) { $0.text = "Last edit before returning" }
            store.flushNavigationEdits()
            store.flushNavigationEdits() // Two navigation callbacks must submit the pending operation only once.
        }
        let resume = try elapsed { XCTAssertEqual(try store.resumeClosedCapture(), original) }
        print(String(format: "STILL_NAVIGATION_MS fullSave=%.2f mark=%.2f recent=%.2f return=%.2f resume=%.2f",
                     fullSave, mark, recent, returnToLibrary, resume))
        XCTAssertTrue(store.isMarkedForShredding(bookID: books[0].id))
        let reopened = NotebookStore(root: root, seed: false, deferLoading: true)
        let readStart = ProcessInfo.processInfo.systemUptime
        await reopened.loadForLaunch()
        print(String(format: "STILL_LAUNCH_LIBRARY_MS %.2f (130 notebooks, 1026 pages)",
                     (ProcessInfo.processInfo.systemUptime - readStart) * 1000))
        XCTAssertFalse(reopened.isLoading)
        XCTAssertNil(reopened.error)
        XCTAssertEqual(reopened.library.notebooks.count, 130)
        XCTAssertEqual(reopened.library.closedStickySlots?.top, original)
        XCTAssertNotNil(reopened.notebook(fresh))
        XCTAssertEqual(reopened.notebook(original)?.pages.first?.text, "Remember the green pen")
        XCTAssertEqual(reopened.notebook(books[1].id)?.pages.first?.text, "Last edit before returning")
        XCTAssertTrue(reopened.isMarkedForShredding(bookID: books[0].id))
    }

    func testNavigationFlushDoesNotWaitForABusyWriterOrEnqueueMultipleWrites() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = DispatchQueue(label: "test.navigation.busy-writer")
        let writer = LibraryFileWriter(root: root, queue: queue)
        let session = LibraryFileWriter.Session()
        XCTAssertNil(try writer.load(for: session))
        let state = LocalLibraryState(library: Library(notebooks: [Notebook(title: "Latest drawing")]))
        let gate = DispatchSemaphore(value: 0)
        queue.async { _ = gate.wait(timeout: .now() + 5) }
        let saved = expectation(description: "Newest snapshot saved once")
        saved.assertForOverFulfill = true
        writer.schedule(state, for: session, delay: 0.5) { result in
            if case .failure(let error) = result { XCTFail(error.localizedDescription) }
            saved.fulfill()
        }
        writer.expeditePendingSave(for: session)
        writer.expeditePendingSave(for: session)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("library.json").path))
        gate.signal()
        await fulfillment(of: [saved], timeout: 5)
        XCTAssertEqual(try writer.load(for: session)?.0.library.notebooks.first?.title, "Latest drawing")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("library.previous.json").path))
    }
}
