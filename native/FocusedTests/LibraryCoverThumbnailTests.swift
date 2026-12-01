import XCTest
import UIKit
@testable import Still

final class LibraryCoverThumbnailTests: XCTestCase {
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
