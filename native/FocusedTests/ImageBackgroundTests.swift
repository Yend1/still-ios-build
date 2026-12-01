import PDFKit
import XCTest
@testable import Still

@MainActor final class ImageBackgroundTests: XCTestCase {
    private var root: URL!
    private let rect = CGRect(x: 0, y: 0, width: 256, height: 320)

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func image(_ color: UIColor) throws -> URL {
        let url = root.appendingPathComponent(UUID().uuidString + ".png")
        let image = UIGraphicsImageRenderer(bounds: rect).image { renderer in
            color.setFill()
            renderer.fill(self.rect)
        }
        try XCTUnwrap(image.pngData()).write(to: url)
        return url
    }

    private func rendered(_ page: NotePage, _ store: NotebookStore) throws -> Data {
        // Exercise the paper cache also used by ordinary handwriting pages.
        try XCTUnwrap(PageRenderer.image(page: page, assets: store.assets, ink: false).pngData())
    }

    func testReplacingThenRemovingPhotoRevealsOriginalPDFAndAllPageDataAfterRelaunch() throws {
        let store = NotebookStore(root: root, seed: false)
        let url = root.appendingPathComponent("source.pdf")
        try UIGraphicsPDFRenderer(bounds: rect).writePDF(to: url) { context in
            context.beginPage()
            UIColor.green.setFill()
            context.cgContext.fill(self.rect)
        }
        let bookID = try store.importPDF(url)
        let id = try XCTUnwrap(store.notebook(bookID)?.pages.first?.id)
        store.editPage(bookID, id) {
            $0.links = [NotebookLink(label: "Contents", x: 15, y: 22, width: 40, height: 24, targetPageID: id)]
            $0.text = "My annotation"
            $0.bookmarked = true
            $0.layers[0].name = "Ink"
            $0.sourceText = "Original document text"
        }
        let original = try XCTUnwrap(store.notebook(bookID)?.pages.first)
        let originalPicture = try rendered(original, store)
        try store.setImageBackground(image(.blue), bookID: bookID, pageID: id)
        let blue = try XCTUnwrap(store.notebook(bookID)?.pages.first)
        XCTAssertEqual(blue.pdf, original.pdf)
        XCTAssertEqual(blue.links, original.links)
        XCTAssertEqual(blue.sourceText, original.sourceText)
        XCTAssertNotEqual(try rendered(blue, store), originalPicture)
        try store.setImageBackground(image(.red), bookID: bookID, pageID: id)
        let red = try XCTUnwrap(store.notebook(bookID)?.pages.first)
        XCTAssertNotEqual(try rendered(red, store), try rendered(blue, store))
        XCTAssertTrue(store.saveNow())
        let reopened = NotebookStore(root: root, seed: false)
        XCTAssertEqual(reopened.notebook(bookID)?.pages.first, red)
        reopened.removeImageBackground(bookID: bookID, pageID: id)
        let restored = try XCTUnwrap(reopened.notebook(bookID)?.pages.first)
        XCTAssertEqual(restored, original)
        XCTAssertEqual(try rendered(restored, reopened), originalPicture)
        XCTAssertFalse(try XCTUnwrap(reopened.notebook(bookID)).hasRemovableBackground(on: restored))
    }

    func testLegacyPhotosCanBeRemovedWithoutOfferingToDeleteAnImportOrThePhysicalRemnant() throws {
        let store = NotebookStore(root: root, seed: false)
        let native = NotePage(paper: .dots, background: UUID().uuidString + ".png")
        let book = Notebook(pages: [native])
        store.library.notebooks = [book]
        XCTAssertTrue(book.hasRemovableBackground(on: native))
        store.removeImageBackground(bookID: book.id, pageID: native.id)
        var expected = native
        expected.background = nil
        XCTAssertEqual(store.notebook(book.id)?.pages.first, expected)

        let epub = Notebook(pages: [native], sourceArchive: "source.epub")
        let preview = NotePage(background: "original.png", textLayout: .preview)
        XCTAssertFalse(epub.hasRemovableBackground(on: native))
        XCTAssertFalse(book.hasRemovableBackground(on: preview))
        let geometry = PageGeometry(width: 256, height: 150, shredBackdrop: .init(file: "shred.png", height: 320))
        let remnant = NotePage(background: "shred.png", geometry: geometry)
        XCTAssertFalse(book.hasRemovableBackground(on: remnant))
        var legacyOnRemnant = remnant
        legacyOnRemnant.background = "manually-selected.png"
        store.edit(book.id) { $0.pages = [legacyOnRemnant] }
        store.removeImageBackground(bookID: book.id, pageID: remnant.id)
        XCTAssertEqual(store.notebook(book.id)?.pages.first, remnant)
    }

    func testPartialCutWithPhotoPreservesSeparateCroppedPaperThroughBackupRestore() throws {
        let store = NotebookStore(root: root, seed: false)
        let native = NotePage(paper: .ruled, geometry: PageGeometry(width: 256, height: 320), sizing: .device)
        let book = Notebook(pages: [native])
        store.library.notebooks = [book]
        try store.setImageBackground(image(.blue), bookID: book.id, pageID: native.id)
        var files: [URL] = []
        let cut = try ShredderPage.remnant(try XCTUnwrap(store.notebook(book.id)?.pages.first),
                                           newHeight: 160, assets: store.assets, warm: false, created: &files)
        store.edit(book.id) { $0.pages = [cut] }
        let blue = try rendered(cut, store)
        let backup = try store.backup()
        defer { try? FileManager.default.removeItem(at: backup) }
        let copy = NotebookStore(root: root.appendingPathComponent("copy"), seed: false)
        try copy.restore(backup)
        let imported = try XCTUnwrap(copy.library.notebooks.first)
        let shown = try XCTUnwrap(imported.pages.first)
        XCTAssertNotEqual(shown.imageBackground, cut.imageBackground)
        XCTAssertNotEqual(shown.background, cut.background)
        XCTAssertEqual(shown.background, shown.geometry?.shredBackdrop?.file)
        XCTAssertEqual(try rendered(shown, copy), blue)
        copy.removeImageBackground(bookID: imported.id, pageID: shown.id)
        let restored = try XCTUnwrap(copy.notebook(imported.id)?.pages.first)
        XCTAssertNil(restored.imageBackground)
        XCTAssertEqual(restored.canvas.height, 160)
        XCTAssertNotEqual(try rendered(restored, copy), blue)
        XCTAssertFalse(imported.hasRemovableBackground(on: restored))
    }
}
