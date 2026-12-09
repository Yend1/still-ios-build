import SwiftUI
import XCTest
import PencilKit
import PDFKit
import UIKit
@testable import Still

@MainActor
final class ImportedWritingExtentTests: XCTestCase {
    func testLandscapeOriginalAcceptsInputAcrossPortraitPaneAndSavesMarginInk() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = NotebookStore(root: root, seed: false)
        let id = store.create(title: "Imported sketch")
        let geometry = PageGeometry(width: 768, height: 540)
        var original = NotePage(paper: .blank, geometry: geometry)
        original.pageLinks = [NotebookPageLink(targetNotebookID: id, targetPageID: original.id, x: 0.5, y: 0.5)]
        store.edit(id) { $0.sourceArchive = "source.stillremarkable"; $0.pages = [original] }
        let session = WritingSession(), hostID = UUID()
        session.activePageID = original.id
        session.activeHostID = hostID
        session.tool = .fountain
        let editor = NotebookPageView(store: store, session: session, bookID: id, pageID: original.id, hostID: hostID)
        let host = CurlBook.PageHost(pageID: original.id, rootView: editor)
        let pane = CGRect(x: 0, y: 0, width: 450, height: 640)
        let window = UIWindow(frame: pane)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        host.view.frame = pane
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        host.hosting.view.layoutIfNeeded()
        let canvas = try XCTUnwrap(session.canvas)
        for point in [CGPoint(x: 10, y: 10), CGPoint(x: 440, y: 10),
                      CGPoint(x: 10, y: 630), CGPoint(x: 440, y: 630)] {
            let hit = try XCTUnwrap(host.view.hitTest(point, with: nil))
            XCTAssertTrue(hit === canvas || hit.isDescendant(of: canvas), "Pencil surface missed \(point): \(hit)")
        }
        XCTAssertNil(store.notebook(id)?.pages[0].writingHeight)
        XCTAssertTrue(session.claim(pageID: original.id, hostID: hostID, layerID: original.layers[0].id))
        var saved = try XCTUnwrap(store.notebook(id)?.pages.first)
        let point = canvas.convert(CGPoint(x: 225, y: 610), from: host.view)
        XCTAssertGreaterThan(point.y, original.canvas.height)
        XCTAssertTrue(saved.canvas.rect.contains(point))
        XCTAssertEqual(saved.sourceCanvas, geometry)
        XCTAssertEqual(try XCTUnwrap(saved.pageLinks?.first?.y) * saved.canvas.height, 270, accuracy: 0.001)
        let stroke = try XCTUnwrap(HeldPencilInk.stroke([point, CGPoint(x: point.x + 30, y: point.y)],
            ink: PKInk(.pen, color: .black), diameter: 5, force: 1, azimuth: 0, altitude: .pi / 2))
        let before = saved.layers[0]
        saved.layers[0].setDrawing(PKDrawing(strokes: [stroke]))
        XCTAssertTrue(store.commitSelection(bookID: id, pageID: original.id, placementID: nil,
                                            original: before, replacement: saved.layers[0]))
        XCTAssertTrue(store.saveNow())
        let reopened = NotebookStore(root: root, seed: false)
        let restored = try XCTUnwrap(reopened.notebook(id)?.pages.first)
        XCTAssertEqual(restored.canvas, saved.canvas)
        XCTAssertEqual(restored.sourceCanvas, geometry)
        XCTAssertTrue(restored.layers[0].drawing.bounds.contains(point))
        XCTAssertNil(restored.writingHeightToFill(CGSize(width: 640, height: 450)))
    }

    func testExportKeepsSourceAtItsOriginalCoordinatesAndAddsWritablePaper() throws {
        let assets = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: assets) }
        let source = PageGeometry(width: 768, height: 540)
        try UIGraphicsPDFRenderer(bounds: source.rect).writePDF(to: assets.appendingPathComponent("source.pdf")) { pdf in
            pdf.beginPage()
            pdf.cgContext.setFillColor(UIColor.red.cgColor)
            pdf.cgContext.fill(CGRect(x: 100, y: 90, width: 30, height: 30))
        }
        var page = NotePage(paper: .blank, pdf: PDFPageReference(file: "source.pdf", index: 0), geometry: source)
        page.extendWritingHeight(to: 1093)
        let ink = try XCTUnwrap(HeldPencilInk.stroke([CGPoint(x: 100, y: 1000), CGPoint(x: 134, y: 1000)],
            ink: PKInk(.pen, color: .blue), diameter: 12, force: 1, azimuth: 0, altitude: .pi / 2))
        page.layers[0].setDrawing(PKDrawing(strokes: [ink]))
        let png = PageRenderer.image(page: page, assets: assets, scale: 1)
        let cg = try XCTUnwrap(png.cgImage)
        // Normalize the renderer's Retina bitmap to one sample per paper point.
        let width = Int(png.size.width), height = Int(png.size.height)
        let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(cg, in: page.canvas.rect)
        let bytes = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
        func component(_ y: Int, _ channel: Int) -> Int { Int(bytes[(y * width + 115) * 4 + channel]) }
        XCTAssertGreaterThan(component(105, 0) - component(105, 2), 100)
        XCTAssertGreaterThan(component(1000, 2) - component(1000, 0), 100)
        XCTAssertEqual(png.size, page.canvas.size)
        var book = Notebook()
        book.pages = [page]
        let exported = try PageRenderer.pdf(book: book, assets: assets, warm: true)
        defer { try? FileManager.default.removeItem(at: exported) }
        let pdf = try XCTUnwrap(PDFDocument(url: exported))
        XCTAssertEqual(try XCTUnwrap(pdf.page(at: 0)).bounds(for: .mediaBox).size, page.canvas.size)
        book.sourceArchive = "source.stillremarkable"
        XCTAssertTrue(book.usesNotebookWritingViewport(page))
        XCTAssertFalse(book.usesNotebookWritingViewport(.devicePaper()))
        var pdfBook = Notebook()
        pdfBook.sourceArchive = "source.pdf"
        let backedSheet = NotePage(paper: .blank, pdf: page.pdf, geometry: source)
        XCTAssertFalse(pdfBook.usesNotebookWritingViewport(backedSheet))
        XCTAssertTrue(Notebook().usesNotebookWritingViewport(backedSheet))
        var stickyBook = Notebook()
        stickyBook.kind = .quickNote
        XCTAssertFalse(stickyBook.usesNotebookWritingViewport(page))
    }
    func testTurningWideDevicePageUprightPaintsStrokeThroughBothPortraitMargins() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = NotebookStore(root: root, seed: false)
        let id = store.create(title: "Mixed notebook")
        let originalGeometry = PageGeometry(width: 768, height: 648)
        var page = NotePage.devicePaper(.blank)
        page.geometry = originalGeometry
        let old = try XCTUnwrap(HeldPencilInk.stroke([CGPoint(x: 45, y: 100), CGPoint(x: 70, y: 100)],
            ink: PKInk(.pen, color: .black), diameter: 6))
        page.layers[0].setDrawing(PKDrawing(strokes: [old]))
        store.edit(id) { $0.sourceArchive = "old.stillremarkable"; $0.pages = [page] }
        let session = WritingSession()
        session.tool = .fountain
        let pager = CurlBook(store: store, session: session, bookID: id, index: .constant(0), animated: false)
        let outer = UIHostingController(rootView: pager.ignoresSafeArea())
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 640, height: 450))
        window.rootViewController = outer
        window.isHidden = false
        defer { window.isHidden = true }
        func resize(_ width: CGFloat, _ height: CGFloat) async throws {
            window.frame = CGRect(x: 0, y: 0, width: width, height: height)
            outer.view.frame = window.bounds
            outer.view.setNeedsLayout()
            outer.view.layoutIfNeeded()
            try await Task.sleep(nanoseconds: 200_000_000)
            outer.view.layoutIfNeeded()
        }
        try await resize(640, 450)
        try await resize(450, 640)
        let canvas = try XCTUnwrap(session.canvas)
        XCTAssertEqual(session.activePageID, page.id)
        let points = [CGPoint(x: 195, y: 8), CGPoint(x: 195, y: 632)].map { canvas.convert($0, from: outer.view) }
        for p in points {
            XCTAssertTrue(canvas.bounds.contains(p), "Portrait writing surface clipped at \(p) within \(canvas.bounds)")
        }
        let input = try XCTUnwrap(canvas.delegate)
        input.canvasViewDidBeginUsingTool?(canvas)
        let stroke = try XCTUnwrap(HeldPencilInk.stroke(points, ink: PKInk(.pen, color: .blue), diameter: 10))
        canvas.drawing = PKDrawing(strokes: canvas.drawing.strokes + [stroke])
        input.canvasViewDidEndUsingTool?(canvas)
        XCTAssertTrue(store.saveNow())
        let reopened = NotebookStore(root: root, seed: false)
        let saved = try XCTUnwrap(reopened.notebook(id)?.pages.first)
        XCTAssertEqual(saved.layers[0].drawing.strokes.count, 2)
        XCTAssertEqual(saved.layers[0].drawing.strokes.first?.path.first?.location, old.path.first?.location)
        XCTAssertEqual(saved.sourceCanvas, originalGeometry)
        let image = PageRenderer.image(page: saved, assets: reopened.assets, scale: 1)
        let cg = try XCTUnwrap(image.cgImage)
        let width = Int(image.size.width), height = Int(image.size.height)
        let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(cg, in: saved.canvas.rect)
        let pixels = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
        for t: CGFloat in [0.01, 0.25, 0.5, 0.75, 0.99] {
            let x = Int(points[0].x), y = Int(points[0].y + (points[1].y - points[0].y) * t)
            guard (0..<width).contains(x), (0..<height).contains(y) else {
                XCTFail("Vertical ink fell outside the saved page at \(x), \(y)"); continue
            }
            let i = (y * width + x) * 4
            XCTAssertGreaterThan(Int(pixels[i + 2]) - Int(pixels[i]), 70, "Missing ink at \(x), \(y)")
        }
    }
}
