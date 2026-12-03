import PencilKit
import PDFKit
import XCTest
@testable import Still

@MainActor final class ShredderStoreTests: XCTestCase {
    private var root: URL!
    override func setUp() async throws { root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func line(_ y: CGFloat, to end: CGFloat) -> PKStroke {
        let points = [CGPoint(x: 12, y: y), CGPoint(x: 65, y: end)].enumerated().map { index, point in
            PKStrokePoint(location: point, timeOffset: Double(index)/40, size: CGSize(width: 4, height: 4),
                          opacity: 1, force: 1, azimuth: 0, altitude: .pi/2)
        }
        return PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: Date()))
    }

    func testEmptyBinPreservesRemnantAndResumesAfterClearedCut() throws {
        let store = NotebookStore(root: root, seed: false)
        let book = Notebook(), pageID = book.pages[0].id
        store.library = Library(notebooks: [book])
        try store.markForShredding(bookID: book.id, pageID: pageID)
        try store.advanceShredding(bookID: book.id, pageID: pageID, to: 0.4)
        let remnant = store.notebook(book.id)?.pages.first
        try store.emptyShredderBin()
        let reopened = NotebookStore(root: root, seed: false)
        XCTAssertTrue(reopened.shredBinEntries.isEmpty)
        XCTAssertEqual(reopened.notebook(book.id)?.pages.first, remnant)
        XCTAssertEqual(reopened.shredQueue.first?.progress, 0.4)
        try reopened.advanceShredding(bookID: book.id, pageID: pageID, to: 0.7)
        let entry = try XCTUnwrap(reopened.shredBinEntries.first)
        XCTAssertEqual(entry.clearedThrough, 0.4)
        XCTAssertEqual(entry.consumedFraction, 0.7)
    }

    func testDivergentSyncKeepsRemoteMarksAndCopiesConflictingNotebookQueues() throws {
        let book = Notebook(title: "Two sheets", pages: [NotePage(), NotePage()])
        let other = Notebook(title: "Third sheet", pages: [NotePage()])
        var base = Library(notebooks: [book, other])
        try base.prepareFolders()
        var local = base, remote = base
        let left = ShredderLedger.Mark(bookID: book.id, pageID: book.pages[0].id, number: 1)
        let right = ShredderLedger.Mark(bookID: book.id, pageID: book.pages[1].id, number: 2)
        let independent = ShredderLedger.Mark(bookID: other.id, pageID: other.pages[0].id, number: 1)
        local.shredder = .init(marks: [left])
        remote.shredder = .init(marks: [independent])
        let joined = try XCTUnwrap(LibrarySyncMerge.merge(base: base, local: local, remote: remote).library)
        XCTAssertEqual(joined.shredder?.marks, [left, independent])
        remote.shredder = .init(marks: [right])
        XCTAssertNil(LibrarySyncMerge.merge(base: base, local: local, remote: remote).library)
        func snapshot(_ value: Library) throws -> SyncSnapshot.Validated {
            let prepared = try SyncSnapshot.prepare(library: value, assets: [:], deviceID: UUID(), sequence: 1, parentSnapshot: nil)
            return try SyncSnapshot.decode(prepared.manifestData, expectedID: prepared.id) { prepared.blobs[$0] }
        }
        let kept = try SyncKeepBoth.prepare(local: snapshot(local), remote: snapshot(remote), deviceID: UUID())
        let combined = try SyncSnapshot.decode(kept.manifestData, expectedID: kept.id) { kept.blobs[$0] }.manifest.library
        let copy = try XCTUnwrap(combined.notebooks.first { $0.id != book.id && $0.id != other.id })
        XCTAssertEqual(combined.shredder?.marks.first, left)
        XCTAssertEqual(combined.shredder?.marks.last?.bookID, copy.id)
        XCTAssertEqual(combined.shredder?.marks.last?.pageID, copy.pages[1].id)
    }

    func testPartialTrimsEditableInkAndSurvivesRelaunchAndBackupCopy() throws {
        let store = NotebookStore(root: root, seed: false)
        var page = NotePage(paper: .blank)
        page.geometry = PageGeometry(width: 400, height: 640)
        page.layers[0].setDrawing(PKDrawing(strokes: [line(40, to: 90), line(520, to: 600)]))
        let book = Notebook(title: "Geometry", pages: [page, .devicePaper()])
        store.library.notebooks = [book]
        try store.markForShredding(bookID: book.id, pageID: page.id)
        XCTAssertFalse(store.isMarkedForShredding(bookID: book.id))
        try store.advanceShredding(bookID: book.id, pageID: page.id, to: 0.5)
        let remnant = try XCTUnwrap(store.notebook(book.id)?.pages.first)
        XCTAssertEqual(remnant.id, page.id)
        XCTAssertEqual(remnant.canvas.size, CGSize(width: 400, height: 320))
        XCTAssertEqual(try remnant.layers[0].decodedDrawing().strokes.count, 1)
        XCTAssertEqual(store.shredOriginal(bookID: book.id, pageID: page.id), page)
        XCTAssertEqual(store.shredQueue.first?.seed, store.shredBinEntries.first?.seed)
        try store.advanceShredding(bookID: book.id, pageID: page.id, to: 0.25)
        XCTAssertEqual(store.shredBinEntries.first?.revision, 1)
        try store.unmarkForShredding(bookID: book.id, pageID: page.id)
        XCTAssertTrue(store.shredQueue.isEmpty)
        let reopened = NotebookStore(root: root, seed: false)
        XCTAssertEqual(reopened.shredBinEntries.first?.consumedFraction, 0.5)
        let duplicate = NotebookStore(root: root.appendingPathComponent("copy"), seed: false)
        try duplicate.restore(reopened.backup())
        let imported = try XCTUnwrap(duplicate.shredBinEntries.first)
        XCTAssertNotEqual(imported.bookID, book.id)
        XCTAssertNotEqual(imported.pageID, page.id)
        let copy = try XCTUnwrap(duplicate.notebook(imported.bookID)?.pages.first)
        XCTAssertEqual(copy.canvas.height, 320)
        XCTAssertNotNil(copy.visibleBackground(named: try XCTUnwrap(copy.background), assets: duplicate.assets))
        XCTAssertEqual(duplicate.shredOriginal(bookID: imported.bookID, pageID: imported.pageID)?.layers[0].drawing.strokes.count, 2)
    }

    func testImportedPaperIsCroppedAtOriginalScaleAndExportCannotRevealTheBottom() throws {
        let store = NotebookStore(root: root, seed: false)
        let name = "two-colors.pdf"
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 640)
        try UIGraphicsPDFRenderer(bounds: bounds).writePDF(to: store.assets.appendingPathComponent(name)) { target in
            target.beginPage()
            UIColor.red.setFill(); target.cgContext.fill(CGRect(x: 0, y: 0, width: 400, height: 320))
            UIColor.blue.setFill(); target.cgContext.fill(CGRect(x: 0, y: 320, width: 400, height: 320))
        }
        var page = NotePage(paper: .blank); page.pdf = .init(file: name, index: 0); page.geometry = .init(width: 400, height: 640)
        let book = Notebook(title: "Color blocks", pages: [page]); store.library.notebooks = [book]
        try store.markForShredding(bookID: book.id)
        try store.advanceShredding(bookID: book.id, pageID: page.id, to: 0.75)
        let rest = try XCTUnwrap(store.notebook(book.id)?.pages.first)
        XCTAssertEqual(rest.canvas.height, 160)
        XCTAssertNil(rest.pdf)
        let image = try XCTUnwrap(rest.visibleBackground(named: try XCTUnwrap(rest.background), assets: store.assets)?.cgImage)
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        XCTAssertGreaterThan(pixel[0], 235); XCTAssertLessThan(pixel[2], 20)
        let svg = try SVGExport.string(page: rest, assets: store.assets, warm: false)
        XCTAssertTrue(svg.contains("height=\"160.000\""))
        XCTAssertFalse(svg.contains(name))
        let exported = try PageRenderer.pdf(book: XCTUnwrap(store.notebook(book.id)), assets: store.assets, warm: false)
        let pdf = try XCTUnwrap(PDFDocument(url: exported)?.page(at: 0))
        XCTAssertEqual(pdf.bounds(for: .mediaBox).height / pdf.bounds(for: .mediaBox).width, 0.4, accuracy: 0.01)
    }

    func testWholeNotebookFeedsSheetBySheetThenRetainsOriginalsInTrash() throws {
        let store = NotebookStore(root: root, seed: false)
        let pages = [NotePage(text: "A"), NotePage(text: "B")]
        let book = Notebook(title: "Plan", pages: pages); store.library.notebooks = [book]
        try store.markForShredding(bookID: book.id)
        XCTAssertEqual(store.shredQueue.map(\.pageNumber), [1, 2])
        XCTAssertTrue(store.shredQueue.allSatisfy(\.markedAsNotebook))
        try store.advanceShredding(bookID: book.id, pageID: pages[0].id, to: 1)
        try store.advanceShredding(bookID: book.id, pageID: pages[0].id, to: 1)
        XCTAssertEqual(store.shredQueue.map(\.pageID), [pages[1].id])
        try store.advanceShredding(bookID: book.id, pageID: pages[1].id, to: 1)
        XCTAssertTrue(store.shredQueue.isEmpty)
        XCTAssertEqual(store.shredBinEntries.map(\.consumedFraction), [1, 1])
        XCTAssertNotNil(store.notebook(book.id)?.deletedAt)
        XCTAssertEqual(store.notebook(book.id)?.pages, pages)
        try store.restoreShreddedPage(bookID: book.id, pageID: pages[1].id)
        XCTAssertNil(store.notebook(book.id)?.deletedAt)
        XCTAssertTrue(store.shredBinEntries.isEmpty)
    }

    func testProtectionAddedAfterMarkingHidesQueueSourceAndBinAndRejectsFurtherCut() throws {
        let store = NotebookStore(root: root, seed: false)
        let book = Notebook(title: "Private notes")
        let page = try XCTUnwrap(book.pages.first)
        store.library.notebooks = [book]
        try store.markForShredding(bookID: book.id, pageID: page.id)
        try store.advanceShredding(bookID: book.id, pageID: page.id, to: 0.25)
        try NotebookPIN.set("1457", confirmation: "1457", current: "", for: book.id)
        defer { try? NotebookPIN.remove(current: "1457", for: book.id) }
        XCTAssertTrue(store.shredQueue.isEmpty)
        XCTAssertTrue(store.shredBinEntries.isEmpty)
        XCTAssertNil(store.shredOriginal(bookID: book.id, pageID: page.id))
        XCTAssertThrowsError(try store.advanceShredding(bookID: book.id, pageID: page.id, to: 1))
        XCTAssertEqual(store.notebook(book.id)?.pages.first?.canvas.height, page.canvas.height * 0.75)
    }

    func testMissingImportedAssetCannotConsumeOrMoveAnOriginalIntoTrash() throws {
        let store = NotebookStore(root: root, seed: false)
        let page = NotePage(background: "absent.png")
        let book = Notebook(title: "Missing image", pages: [page])
        store.library.notebooks = [book]
        try store.markForShredding(bookID: book.id)
        for requested in [0.35, 1.0] {
            XCTAssertThrowsError(try store.advanceShredding(bookID: book.id, pageID: page.id, to: requested))
        }
        XCTAssertEqual(store.shredQueue.first?.progress, 0)
        XCTAssertTrue(store.shredBinEntries.isEmpty)
        XCTAssertEqual(store.notebook(book.id)?.pages, [page])
        XCTAssertNil(store.notebook(book.id)?.deletedAt)
    }
}
