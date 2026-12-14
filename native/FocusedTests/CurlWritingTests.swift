import XCTest
import SwiftUI
import PencilKit
import UIKit
@testable import Still

@MainActor
final class CurlWritingTests: XCTestCase {
    func testLayoutBeforeTurnUnlockStillAcceptsAndPersistsFirstStroke() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = NotebookStore(root: root, seed: false)
        let id = store.create(title: "Curl test")
        store.edit(id) { $0.pages = [.devicePaper()] }
        let session = WritingSession()
        session.tool = .fountain
        var index = 0
        let binding = Binding<Int>(get: { index }, set: { index = $0 })
        let pager = CurlBook(store: store, session: session, bookID: id, index: binding, animated: true)
        let coordinator = CurlBook.Coordinator(pager)
        let controller = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal)
        coordinator.controller = controller
        let pane = CGRect(x: 0, y: 0, width: 450, height: 640)
        let window = UIWindow(frame: pane)
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true; coordinator.cancelTurnPreviews() }
        let initial = try XCTUnwrap(coordinator.page(at: 0))
        controller.setViewControllers([initial], direction: .forward, animated: false)
        coordinator.activate(initial)
        controller.view.layoutIfNeeded()
        for n in 1...3 {
            let from = try XCTUnwrap(session.activePageID)
            coordinator.setTransitioning(true)
            session.isTurning = true
            let page = try XCTUnwrap(store.insertDevicePage(bookID: id, after: from))
            index = n
            coordinator.shownIndex = n
            let target = try XCTUnwrap(coordinator.page(at: n))
            controller.setViewControllers([target], direction: .forward, animated: false)
            coordinator.activate(target)
            controller.view.layoutIfNeeded()
            target.view.layoutIfNeeded()
            XCTAssertTrue(store.needsDeviceGeometry(bookID: id, pageID: page))
            XCTAssertFalse(session.canReceiveInput(pageID: page, hostID: target.hostID))
            coordinator.finishPageTurn(on: controller)
            // Do not trigger layout, navigate or wait for a second state change
            // to get paper geometry. The new sheet must already own input.
            XCTAssertFalse(session.isTurning)
            XCTAssertTrue(session.canReceiveInput(pageID: page, hostID: target.hostID))
            XCTAssertFalse(session.canReceiveInput(pageID: initial.pageID, hostID: initial.hostID))
            let geometry = try XCTUnwrap(store.notebook(id)?.pages[n].geometry)
            XCTAssertEqual(geometry, try XCTUnwrap(PageGeometry.viewport(target.scroll.bounds.size)))
            try await Task.sleep(nanoseconds: 150_000_000)
            let canvas = try XCTUnwrap(session.canvas)
            let point = CGPoint(x: target.view.bounds.midX, y: target.view.bounds.midY)
            let hit = try XCTUnwrap(target.view.hitTest(point, with: nil))
            XCTAssertTrue(hit === canvas || hit.isDescendant(of: canvas), "Unexpected input target \(hit)")
            XCTAssertTrue(canvas.isUserInteractionEnabled)
            let input = try XCTUnwrap(canvas.delegate)
            input.canvasViewDidBeginUsingTool?(canvas)
            let stroke = try XCTUnwrap(HeldPencilInk.stroke([CGPoint(x: n * 50, y: 130), CGPoint(x: n * 50 + 30, y: 140)],
                ink: PKInk(.pen, color: .blue), diameter: 6))
            canvas.drawing = PKDrawing(strokes: [stroke])
            input.canvasViewDidEndUsingTool?(canvas)
            XCTAssertEqual(store.notebook(id)?.pages[n].layers[0].drawing.strokes.count, 1)
            XCTAssertFalse(session.isWriting)
        }
        // An aborted curl keeps the existing host and ink, without appending.
        coordinator.setTransitioning(true)
        session.isTurning = true
        let last = try XCTUnwrap(session.activeHostID)
        coordinator.finishPageTurn(on: controller)
        XCTAssertEqual(session.activeHostID, last)
        XCTAssertFalse(session.isTurning)
        XCTAssertTrue(store.saveNow())
        let reopened = NotebookStore(root: root, seed: false)
        let pages = try XCTUnwrap(reopened.notebook(id)?.pages)
        XCTAssertEqual(pages.map { $0.layers[0].drawing.strokes.count }, [0, 1, 1, 1])
        for (n, page) in pages.enumerated().dropFirst() {
            let first = try XCTUnwrap(page.layers[0].drawing.strokes.first?.path.first)
            XCTAssertEqual(first.location.x, CGFloat(n * 50), accuracy: 1)
        }
    }
}
