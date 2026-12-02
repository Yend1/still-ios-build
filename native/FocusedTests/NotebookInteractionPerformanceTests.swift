import XCTest
import UIKit
@testable import Still

final class NotebookInteractionPerformanceTests: XCTestCase {
    func testLibrarySearchKeepsPrivatePageTextOutOfResults() {
        let visible = Notebook(title: "Public", pages: [NotePage(text: "Pencil test vocabulary")])
        let locked = Notebook(title: "Locked", pages: [NotePage(text: "Pencil test vocabulary")])
        let byContent = NotebookSearch.scan(.init(query: "pencil vocabulary", books: [visible, locked], locked: [locked.id]))
        XCTAssertEqual(byContent.matchingIDs, [visible.id])
        XCTAssertEqual(byContent.pages.hits.map(\.bookID), [visible.id])
        let unavailable = NotebookSearch.scan(.init(query: "pencil vocabulary", books: [visible, locked], locked: nil))
        XCTAssertTrue(unavailable.matchingIDs.isEmpty)
        XCTAssertTrue(unavailable.pages.hits.isEmpty)
        let byTitle = NotebookSearch.scan(.init(query: "Locked", books: [visible, locked], locked: [locked.id]))
        XCTAssertEqual(byTitle.matchingIDs, [locked.id])
        XCTAssertTrue(byTitle.pages.hits.isEmpty)
    }

    func testFoldPreviewTracksVisibleContentAndViewportWithStableIdentity() {
        let base = NotePage(paper: .ruled)
        let size = CGSize(width: 384, height: 512)
        func request(_ page: NotePage, viewport: CGSize = CGSize(width: 384, height: 512)) -> NotebookTurnPreview {
            let sheet = page.pageForDrawing
            return NotebookTurnPreview(page: sheet, frame: sheet.canvas.initialDisplayFrame(in: viewport), viewport: viewport,
                                       displayScale: 2, assets: FileManager.default.temporaryDirectory, warmPaper: true)
        }
        var edited = base
        edited.recognizedText = "New search index"
        edited.inkRevision += 1
        XCTAssertEqual(request(base), request(edited))
        edited.text = "Visible on the paper"
        XCTAssertNotEqual(request(base), request(edited))
        XCTAssertNotEqual(request(base), request(base, viewport: CGSize(width: size.height, height: size.width)))
        XCTAssertEqual(request(edited).render().size, size)
    }
}
