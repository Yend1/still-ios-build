import XCTest
@testable import Still

final class LayerPreviewTests: XCTestCase {
    func testHiddenInkPreviewIsIsolatedFromOtherInkAndPaper() {
        let hidden = InkLayer(name: "Leaves", visible: false, opacity: 0.2, data: Data([4, 2]))
        var page = NotePage.devicePaper(.dots)
        page.layers = [InkLayer(), hidden]
        page.text = "Outside the layer"
        page.imageBackground = "photo.png"
        let sample = page.previewOfLayer(hidden)
        XCTAssertEqual(sample.layers.map(\.id), [hidden.id])
        XCTAssertEqual(sample.layers.first?.data, hidden.data)
        XCTAssertEqual(sample.layers.first?.visible, true)
        XCTAssertEqual(sample.layers.first?.opacity, 1)
        XCTAssertEqual(sample.canvas, page.canvas)
        XCTAssertEqual(sample.paper, .blank)
        XCTAssertTrue(sample.text.isEmpty)
        XCTAssertNil(sample.imageBackground)
        XCTAssertFalse(page.layers[1].visible)
    }

    func testTemplatePreviewUsesOnlyTheUnderlyingPage() {
        var page = NotePage.devicePaper(.dots)
        page.text = "Page text"
        XCTAssertEqual(page.templateTitle, "Dots")
        XCTAssertEqual(page.templatePreview.paper, .dots)
        XCTAssertTrue(page.templatePreview.layers.isEmpty)
        XCTAssertTrue(page.templatePreview.text.isEmpty)
        page.pdf = PDFPageReference(file: "plan.pdf", index: 2)
        XCTAssertEqual(page.templateTitle, "PDF · page 3")
        XCTAssertEqual(page.templatePreview.pdf, page.pdf)
        page.imageBackground = "paper.png"
        XCTAssertEqual(page.templateTitle, "Image background")
        XCTAssertEqual(page.templatePreview.background, "paper.png")
        XCTAssertNil(page.templatePreview.pdf)
    }
}
