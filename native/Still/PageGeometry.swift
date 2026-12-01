import Foundation
import CoreGraphics
import PencilKit

enum PageSizing: String, Codable { case device }

/// Saved paper coordinates. Display zoom never rewrites these or the ink.
struct PageGeometry: Codable, Equatable {
    var width: Double
    var height: Double
    var shredBackdrop: ShredBackdrop? = nil
    static let legacy = PageGeometry(width: 768, height: 1024)

    var isValid: Bool {
        width.isFinite && height.isFinite && (256...4096).contains(width)
            && ((shredBackdrop == nil ? 256.0 : 1.0)...4096).contains(height) && width * height <= 4_194_304
            && (shredBackdrop?.isValid(retainedHeight: height) ?? true)
    }
    var size: CGSize { CGSize(width: width, height: height) }
    var rect: CGRect { CGRect(origin: .zero, size: size) }
    var aspectRatio: CGFloat { size.width / size.height }

    static func viewport(_ size: CGSize) -> PageGeometry? {
        guard size.width.isFinite, size.height.isFinite, size.width >= 100, size.height >= 100 else { return nil }
        let geometry = PageGeometry(width: legacy.width, height: legacy.width * Double(size.height / size.width))
        return geometry.isValid ? geometry : nil
    }

    static func stickyCard(_ viewport: CGSize) -> PageGeometry? {
        if let usual = Self.viewport(viewport) { return usual }
        guard viewport.width.isFinite, viewport.height.isFinite, viewport.width >= 100, viewport.height >= 48 else { return nil }
        // Very short cover cards can require more than 768 paper units across
        // to retain the visible aspect ratio and the minimum supported height.
        let width = max(legacy.width, ceil(256 * viewport.width / viewport.height))
        let card = PageGeometry(width: width, height: width * viewport.height / viewport.width)
        return card.isValid ? card : nil
    }
    func fitScale(in viewport: CGSize, fillWidth: Bool = false) -> CGFloat {
        guard isValid, viewport.width.isFinite, viewport.height.isFinite else { return 0 }
        let widthScale = viewport.width / size.width
        return max(0, fillWidth ? widthScale : min(widthScale, viewport.height / size.height))
    }

    /// Matches a newly opened notebook page. Tall paper starts at its top edge in landscape.
    func initialDisplayFrame(in viewport: CGSize) -> CGRect {
        let zoom = fitScale(in: viewport, fillWidth: viewport.width > viewport.height)
        let width = size.width * zoom, height = size.height * zoom
        return CGRect(x: max(0, (viewport.width - width) / 2), y: max(0, (viewport.height - height) / 2),
                      width: width, height: height)
    }
}

extension NotePage {
    static func devicePaper(_ paper: Paper = .ruled) -> NotePage {
        NotePage(paper: paper, sizing: .device)
    }
    // Invalid imported geometry is rejected by validation. A display fallback
    // avoids allocating an unbounded bitmap if damaged local data is encountered.
    var canvas: PageGeometry { geometry?.isValid == true ? geometry! : .legacy }
    var textRect: CGRect { CGRect(x: 72, y: 90, width: canvas.size.width - 144, height: max(0, canvas.size.height - 164)) }
    var canAdoptViewport: Bool {
        geometry == nil && text.isEmpty && recognizedText.isEmpty && sourceText == nil
            && background == nil && imageBackground == nil && pdf == nil && referenceArtwork == nil && textLayout == nil
            && (links?.isEmpty ?? true) && (quickNotes?.isEmpty ?? true)
            && layers.allSatisfy { ($0.highlights?.isEmpty ?? true) && ($0.fineliners?.isEmpty ?? true) && ($0.data.isEmpty || (try? PKDrawing(data: $0.data).strokes.isEmpty) == true) }
    }
}

extension NotebookStore {
    func needsDeviceGeometry(bookID: UUID, pageID: UUID) -> Bool {
        guard let book = notebook(bookID), let page = book.pages.first(where: { $0.id == pageID }) else { return false }
        // Also finish sizing empty quick notes created before device paper existed.
        return (page.sizing == .device || book.kind == .quickNote) && page.canAdoptViewport
    }

    func deviceGeometry(bookID: UUID, viewport: CGSize) -> PageGeometry? {
        let slots = library.closedStickySlots
        let isClosedCard = slots?.top == bookID || slots?.bottom == bookID
        return isClosedCard ? PageGeometry.stickyCard(viewport) : PageGeometry.viewport(viewport)
    }

    /// Called for new paper after the native host knows its usable size.
    /// Once saved, geometry stays fixed, including across rotation and reopening.
    @discardableResult func prepareDevicePage(bookID: UUID, pageID: UUID, viewport: CGSize) -> Bool {
        guard let geometry = deviceGeometry(bookID: bookID, viewport: viewport) else { return false }
        return prepareDevicePage(bookID: bookID, pageID: pageID, geometry: geometry)
    }

    @discardableResult func prepareDevicePage(bookID: UUID, pageID: UUID, geometry: PageGeometry) -> Bool {
        guard geometry.isValid, needsDeviceGeometry(bookID: bookID, pageID: pageID) else { return false }
        editPage(bookID, pageID) { $0.geometry = geometry; $0.sizing = .device }
        return true
    }

    /// Insertion always creates native paper, including inside an imported book.
    /// Copy/duplicate actions retain the source page's coordinates separately.
    @discardableResult func insertDevicePage(bookID: UUID, after pageID: UUID) -> UUID? {
        guard let book = notebook(bookID), let index = book.pages.firstIndex(where: { $0.id == pageID }) else { return nil }
        let fresh = NotePage.devicePaper(book.pages[index].paper)
        edit(bookID) { $0.pages.insert(fresh, at: index + 1) }
        return fresh.id
    }
}
