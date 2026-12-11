import XCTest
import UIKit
@testable import Still

final class LibraryCoverThumbnailTests: XCTestCase {
    func testFlexPauseFiltering() {
        var levels = Array(repeating: 120.0, count: 150)
        XCTAssertTrue(VoiceActivity.regions(levels).isEmpty)
        levels[17] = 3000
        XCTAssertTrue(VoiceActivity.regions(levels).isEmpty)
        for i in 30..<35 { levels[i] = 950 }
        for i in 100..<107 { levels[i] = 750 }
        XCTAssertEqual(VoiceActivity.regions(levels), [20..<45, 90..<117])
        for i in 65..<69 { levels[i] = 600 }
        XCTAssertEqual(VoiceActivity.regions(levels), [20..<117])
        XCTAssertEqual(VoiceActivity.regions(Array(repeating: 900, count: 80)), [])
    }

    func testTranscriptStaysOnPageAndRemainsEditable() {
        let item = TranscriptPlacement(sourcePageID: UUID(), text: "One more thing")
        let page = CGSize(width: 740, height: 960)
        var block = item.block(at: CGPoint(x: 0.94, y: 0.99), canvas: page)
        XCTAssertTrue(block.valid)
        XCTAssertLessThanOrEqual(block.frame.maxX, page.width + 0.1)
        XCTAssertLessThanOrEqual(block.frame.maxY, page.height + 0.1)
        block.edit("A corrected transcript.")
        XCTAssertEqual(block.text, "A corrected transcript.")
    }

    func testReelAndDial() {
        XCTAssertEqual(DeckMotion.delta(.pi - 0.1, -.pi + 0.1), 0.2, accuracy: 0.0001)
        XCTAssertEqual(DeckMotion.step(6.55, current: 6), 6)
        XCTAssertEqual(DeckMotion.step(6.61, current: 6), 7)
        XCTAssertEqual(DeckMotion.step(6.47, current: 7), 7)
        XCTAssertEqual(DeckMotion.step(11, current: 8), 10)
        XCTAssertEqual(DeckMotion.step(-3, current: 5), 0)
        XCTAssertEqual(DeckMotion.time(75.99), "01:15")
    }

    func testFileImportCollisionAndRename() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        try Data([1, 2, 3]).write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let first = try DeckFiles.add(tmp)
        defer { try? FileManager.default.removeItem(at: first) }
        let second = try DeckFiles.add(tmp)
        defer { try? FileManager.default.removeItem(at: second) }
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(try Data(contentsOf: second), Data([1, 2, 3]))
        XCTAssertThrowsError(try DeckFiles.destination(in: tmp.deletingLastPathComponent(), name: "../file", ext: "pdf"))
    }

    func testPersonalCoverRoundTripPreservesPageAndFallback() throws {
        var book = Notebook(title: "Journal", lastPage: 2, pages: [NotePage(), NotePage(), NotePage()], coverPage: .firstPage)
        let legacy = try JSONDecoder().decode(Notebook.self, from: JSONEncoder().encode(book))
        XCTAssertFalse(legacy.usesCustomCover)
        book.coverDesign = NotebookCoverDesign(enabled: true, inscription: "Field notes", paperLabel: true, photo: "abc.jpg")
        var restored = try JSONDecoder().decode(Notebook.self, from: JSONEncoder().encode(book))
        XCTAssertTrue(restored.usesCustomCover)
        XCTAssertEqual(restored.coverDesign?.displayTitle(restored.title), "Field notes")
        XCTAssertThrowsError(try restored.remapCover([:]))
        try restored.remapCover(["abc.jpg": "def.jpg"])
        XCTAssertEqual(restored.coverDesign?.photo, "def.jpg")
        restored.coverDesign?.enabled = false
        XCTAssertEqual(restored.coverPageIndex, 0)
        XCTAssertEqual(restored.lastPage, 2)
        XCTAssertEqual(restored.pages, book.pages)
        XCTAssertFalse(NotebookCoverDesign.validPhotoName("../secret.jpg"))
    }

    func testCoverPhotoIsIncludedAndRequiredByBackup() throws {
        let design = NotebookCoverDesign(enabled: true, photo: "abc.jpg")
        var library = Library()
        library.notebooks = [Notebook(coverDesign: design)]
        XCTAssertEqual(library.referencedAssetNames, Set(["abc.jpg"]))
        XCTAssertThrowsError(try NotebookStore.validatedBackupLibrary(PortableBackup(library: library, assets: [:])))
        let original = UIGraphicsImageRenderer(size: CGSize(width: 800, height: 1000)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 800, height: 1000))
        }
        let data = try CoverDraft.prepare(XCTUnwrap(original.pngData()))
        let backup = PortableBackup(library: library, assets: ["abc.jpg": data])
        XCTAssertEqual(try NotebookStore.validatedBackupLibrary(backup).notebooks.first?.coverDesign, design)
    }

    func testMenuAndNavigationReuseTheSameCoverWhileVisualEditsRerenderOffMain() async throws {
        let renderer = LibraryCoverThumbnailRenderer { _ in
            XCTAssertFalse(Thread.isMainThread)
            return UIImage()
        }
        let assets = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let id = UUID(), size = CGSize(width: 150, height: 200)
        var page = NotePage(paper: .blank)
        func request(_ current: NotePage, root: URL, width: CGFloat) throws -> LibraryCoverRequest {
            try XCTUnwrap(LibraryCoverRequest(bookID: id, page: current, assets: root,
                                              viewport: CGSize(width: width, height: size.height), displayScale: 2))
        }
        let initial = try request(page, root: assets, width: size.width)
        let before = await renderer.image(for: initial)
        let reopened = await renderer.image(for: initial)
        XCTAssertNotNil(before)
        XCTAssertTrue(before === reopened)
        page.text = "New page content"
        let changed = await renderer.image(for: try request(page, root: assets, width: size.width))
        let resized = await renderer.image(for: try request(page, root: assets, width: 70))
        let otherLibrary = await renderer.image(for: try request(page, root: assets.appendingPathComponent("other"), width: 70))
        XCTAssertFalse(before === changed)
        XCTAssertFalse(changed === resized)
        XCTAssertFalse(resized === otherLibrary)
        await renderer.clear()
        let refreshed = await renderer.image(for: initial)
        XCTAssertFalse(before === refreshed)
    }

    func testStickyColorsThemeAndAssetRootBelongToTheThumbnailRequest() {
        let page = NotePage(), root = FileManager.default.temporaryDirectory
        let yellow = LibraryCoverRequest(stickyPage: page, stock: "#FFEB8A", assets: root, warm: false)
        XCTAssertEqual(yellow.page.stickyColor, "#FFEB8A")
        XCTAssertNotEqual(yellow, LibraryCoverRequest(stickyPage: page, stock: "#FF8899", assets: root, warm: false))
        XCTAssertNotEqual(yellow, LibraryCoverRequest(stickyPage: page, stock: "#FFEB8A", assets: root, warm: true))
        XCTAssertNotEqual(yellow, LibraryCoverRequest(stickyPage: page, stock: "#FFEB8A", assets: root.appendingPathComponent("another"), warm: false))
    }

    func testFileSizeSortCountsAnAssetReferencedByTwoPagesOnlyOnce() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = "paper.png", bytes = Data(repeating: 0x42, count: 123)
        try bytes.write(to: root.appendingPathComponent(file))
        var page = NotePage()
        page.background = file
        var other = page
        other.id = UUID()
        let book = Notebook(title: "Shared paper", pages: [page, other])
        let sizes = await LibraryFileSizes.measure([book], assets: root)
        XCTAssertEqual(sizes[book.id], try JSONEncoder().encode(book).count + bytes.count)
    }
}
