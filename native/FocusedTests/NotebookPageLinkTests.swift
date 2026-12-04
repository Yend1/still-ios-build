import XCTest
import UniformTypeIdentifiers
@testable import Still

@MainActor final class NotebookPageLinkTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testEditingAndResolvingAMarkerAcrossReorderTrashRestoreAndRelaunch() throws {
        let store = NotebookStore(root: root, seed: false)
        let source = store.create(title: "Source"), target = store.create(title: "Destination")
        let pageID = try XCTUnwrap(store.notebook(source)?.pages.first?.id)
        let destination = NotePage()
        store.edit(target) { $0.pages.append(destination) }
        store.editPage(source, pageID) {
            $0.text = "Keep this writing"
            $0.recognizedText = "Keep the handwriting index"
            $0.layers[0].name = "Original ink"
            $0.inkRevision = 4
        }
        let before = try XCTUnwrap(store.notebook(source)?.pages.first)
        let linkID = try XCTUnwrap(store.addPageLink(bookID: source, pageID: pageID,
            targetNotebookID: target, targetPageID: destination.id, x: 0.1, y: 0.9))
        let link = try XCTUnwrap(store.notebook(source)?.pages.first?.pageLinks?.first)
        XCTAssertEqual(store.linkedPageNumber(link), 2)
        store.edit(target) { $0.pages.swapAt(0, 1); $0.title = "Renamed" }
        XCTAssertEqual(store.linkedPageNumber(link), 1)
        store.edit(target) { $0.deletedAt = Date() }
        XCTAssertNil(store.linkedPageNumber(link))
        XCTAssertNil(store.addPageLink(bookID: source, pageID: pageID, targetNotebookID: target,
                                       targetPageID: destination.id, x: 0.5, y: 0.5))
        store.edit(target) { $0.deletedAt = nil }
        XCTAssertEqual(store.linkedPageNumber(link), 1)
        XCTAssertFalse(store.movePageLink(bookID: source, pageID: pageID, linkID: linkID, x: .nan, y: 0))
        XCTAssertTrue(store.movePageLink(bookID: source, pageID: pageID, linkID: linkID, x: 1, y: 0))
        XCTAssertTrue(store.saveNow())
        let reopened = NotebookStore(root: root, seed: false)
        var moved = link
        moved.x = 1
        moved.y = 0
        XCTAssertEqual(reopened.notebook(source)?.pages.first?.pageLinks, [moved])
        XCTAssertEqual(reopened.linkedPageNumber(moved), 1)
        reopened.edit(target) { _ = $0.removePage(at: 0) }
        XCTAssertNil(reopened.linkedPageNumber(moved))
        XCTAssertTrue(reopened.removePageLink(bookID: source, pageID: pageID, linkID: linkID))
        XCTAssertEqual(reopened.notebook(source)?.pages.first, before)
    }

    func testExportedNotebookBackupIsSelectableAndRestores() async throws {
        let source = NotebookStore(root: root.appendingPathComponent("source"), seed: false)
        _ = source.create(title: "Saved handwriting")
        let file = try source.backup()
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(UTType(filenameExtension: file.pathExtension), .notebookBackup)
        let destination = NotebookStore(root: root.appendingPathComponent("destination"), seed: false)
        let existing = destination.create(title: "Existing")
        let count = try await destination.restoreNotebookBackup(from: file)
        XCTAssertEqual(count, 1)
        XCTAssertNotNil(destination.notebook(existing))
        XCTAssertTrue(destination.library.notebooks.contains { $0.title == "Saved handwriting" })
    }

    func testBackupAndNotebookDuplicationRemapOnlyCopiedDestinations() throws {
        var first = Notebook(title: "First", pages: [NotePage(), NotePage()])
        var second = Notebook(title: "Second")
        let within = NotebookPageLink(targetNotebookID: first.id, targetPageID: first.pages[1].id, x: 0, y: 1)
        let across = NotebookPageLink(targetNotebookID: second.id, targetPageID: second.pages[0].id, x: 0.7, y: 0.3)
        first.pages[0].pageLinks = [within, across]
        second.pages[0].pageLinks = [within]
        let backup = PortableBackup(library: Library(notebooks: [first, second], folderNodes: []), assets: [:])
        let store = NotebookStore(root: root, seed: false)
        let ids = try store.installBackup(backup, titleSuffix: "")
        let a = try XCTUnwrap(store.notebook(ids[0])), b = try XCTUnwrap(store.notebook(ids[1]))
        let links = try XCTUnwrap(a.pages[0].pageLinks)
        XCTAssertEqual(links.map(\.targetNotebookID), [a.id, b.id])
        XCTAssertEqual(links.map(\.targetPageID), [a.pages[1].id, b.pages[0].id])
        XCTAssertEqual(b.pages[0].pageLinks?.first?.targetPageID, a.pages[1].id)
        XCTAssertEqual(b.pages[0].pageLinks?.first?.targetNotebookID, a.id)
        XCTAssertNotEqual(links[0].id, within.id)
        XCTAssertNotEqual(links[1].id, across.id)
        XCTAssertEqual(links[1].x, across.x)
        store.duplicate(a.id)
        let duplicate = try XCTUnwrap(store.library.notebooks.first { $0.id != a.id && $0.id != b.id })
        let clonedLinks = try XCTUnwrap(duplicate.pages[0].pageLinks)
        XCTAssertEqual(clonedLinks.map(\.targetNotebookID), [duplicate.id, b.id])
        XCTAssertEqual(clonedLinks.map(\.targetPageID), [duplicate.pages[1].id, b.pages[0].id])
        XCTAssertNotEqual(clonedLinks[0].id, links[0].id)
        XCTAssertEqual(store.notebook(a.id)?.pages[0].pageLinks, links)
    }

    func testLegacyPagesDecodeAndInvalidCoordinatesOrDuplicateMarkersAreRejected() throws {
        let legacy = Library(version: 18, notebooks: [Notebook()], folderNodes: [])
        let bytes = try JSONEncoder().encode(legacy)
        var decoded = try JSONDecoder().decode(Library.self, from: bytes)
        XCTAssertNil(decoded.notebooks[0].pages[0].pageLinks)
        try decoded.prepareFolders()
        let link = NotebookPageLink(targetNotebookID: UUID(), targetPageID: UUID(), x: 0, y: 1)
        decoded.notebooks[0].pages[0].pageLinks = [link]
        try decoded.prepareFolders() // A missing destination can return later.
        var ambiguous = decoded
        ambiguous.notebooks.append(decoded.notebooks[0])
        XCTAssertThrowsError(try ambiguous.prepareFolders())
        var oldFormat = decoded
        oldFormat.version = 18
        XCTAssertThrowsError(try oldFormat.prepareFolders())
        decoded.notebooks[0].pages[0].pageLinks = [link, link]
        XCTAssertThrowsError(try decoded.prepareFolders())
        var invalid = link
        invalid.x = 1.01
        decoded.notebooks[0].pages[0].pageLinks = [invalid]
        XCTAssertThrowsError(try decoded.prepareFolders())
    }

    func testKeepBothRetainsLocalMarkerAndConnectsIncomingLinksToTheIncomingCopy() throws {
        let existing = Notebook(title: "Notebook")
        var local = Library(notebooks: [existing], folderNodes: [])
        let marker = NotebookPageLink(targetNotebookID: existing.id, targetPageID: existing.pages[0].id,
                                      x: 0.4, y: 0.6)
        local.notebooks[0].pages[0].pageLinks = [marker]
        try local.prepareFolders()
        var incoming = local
        incoming.notebooks[0].pages[0].text = "Changed on another device"
        var new = Notebook(title: "New on other device")
        new.pages[0].pageLinks = [marker]
        incoming.notebooks.insert(new, at: 0) // The new notebook points forward to a conflict.
        func snapshot(_ library: Library) throws -> SyncSnapshot.Validated {
            let result = try SyncSnapshot.prepare(library: library, assets: [:], deviceID: UUID(), sequence: 1,
                                                  parentSnapshot: nil)
            return try SyncSnapshot.decode(result.manifestData, expectedID: result.id) { _ in nil }
        }
        let merged = try SyncKeepBoth.prepare(local: snapshot(local), remote: snapshot(incoming), deviceID: UUID())
        let restored = try SyncSnapshot.decode(merged.manifestData, expectedID: merged.id) { _ in nil }.manifest.library
        XCTAssertEqual(restored.notebooks.count, 3)
        let retained = try XCTUnwrap(restored.notebooks.first { $0.id == existing.id })
        let fresh = try XCTUnwrap(restored.notebooks.first { $0.id == new.id })
        let copy = try XCTUnwrap(restored.notebooks.first { $0.id != existing.id && $0.id != new.id })
        XCTAssertEqual(retained.pages[0].pageLinks, [marker])
        XCTAssertEqual(fresh.pages[0].pageLinks?.first?.targetNotebookID, copy.id)
        XCTAssertEqual(fresh.pages[0].pageLinks?.first?.targetPageID, copy.pages[0].id)
        XCTAssertEqual(copy.pages[0].pageLinks?.first?.targetNotebookID, copy.id)
        XCTAssertEqual(copy.pages[0].pageLinks?.first?.targetPageID, copy.pages[0].id)
    }
}
