import UIKit
import PencilKit

extension PlacedQuickNote {
    var cropIsValid: Bool {
        guard let crop else { return true }
        return [crop.origin.x, crop.origin.y, crop.size.width, crop.size.height].allSatisfy(\.isFinite)
            && crop.size.width >= 1 && crop.size.height >= 1 && crop.minX >= 0 && crop.minY >= 0
            && crop.maxX <= content.canvas.width && crop.maxY <= content.canvas.height
    }

    /// Keep source coordinates and the current ink position whenever it fits.
    mutating func setCrop(_ rect: CGRect?, in size: CGSize) {
        let old = sourceRect
        let previous = crop
        crop = rect
        guard cropIsValid else { crop = previous; return }
        setGeometry(x: x + (sourceRect.minX - old.minX) * scale,
                    y: y + (sourceRect.minY - old.minY) * scale, scale: scale, in: size)
    }
}

extension PageRenderer {
    static func drawPlacedNote(_ note: PlacedQuickNote, assets: URL, in context: CGContext,
                               warm: Bool, handwritingOnly: Bool = false) {
        guard note.showsWriting || (note.showsPaper && !handwritingOnly) else { return }
        context.saveGState(); defer { context.restoreGState() }
        context.clip(to: note.frame)
        context.translateBy(x: note.x, y: note.y)
        context.scaleBy(x: note.scale, y: note.scale)
        context.translateBy(x: -note.sourceRect.minX, y: -note.sourceRect.minY)
        draw(page: note.visibleContent, assets: assets, in: context, warm: warm,
             handwritingOnly: handwritingOnly, drawBackground: note.showsPaper && !handwritingOnly)
    }

    static func placedImage(_ note: PlacedQuickNote, assets: URL, warm: Bool = true) -> UIImage {
        let format = UIGraphicsImageRendererFormat(); format.scale = 2
        return UIGraphicsImageRenderer(size: note.sourceRect.size, format: format).image { renderer in
            renderer.cgContext.translateBy(x: -note.sourceRect.minX, y: -note.sourceRect.minY)
            guard note.showsPaper || note.showsWriting else { return }
            draw(page: note.visibleContent, assets: assets, in: renderer.cgContext, warm: warm, drawBackground: note.showsPaper)
        }
    }

    /// Only measures visible content. The result never replaces original vectors,
    /// drawing bytes, text, pressure or page coordinates with raster data.
    static func visibleContentBounds(page: NotePage, assets: URL) -> CGRect? {
        do { try validateAssets(page: page, assets: assets) } catch { return nil }
        guard let cg = image(page: page, assets: assets, warm: false, drawBackground: false).cgImage,
              let context = CGContext(data: nil, width: cg.width, height: cg.height,
                  bitsPerComponent: 8, bytesPerRow: cg.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let data = context.data else { return nil }
        context.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        var minX = cg.width, minY = cg.height, maxX = -1, maxY = -1
        for y in 0..<cg.height {
            for x in 0..<cg.width where bytes[(y * cg.width + x) * 4 + 3] != 0 {
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        let sx = page.canvas.width / Double(cg.width), sy = page.canvas.height / Double(cg.height)
        return CGRect(x: Double(minX) * sx, y: Double(minY) * sy,
                      width: Double(maxX - minX + 1) * sx, height: Double(maxY - minY + 1) * sy)
            .insetBy(dx: -12, dy: -12).intersection(page.canvas.rect)
    }
}

extension NotebookStore {
    @discardableResult func fitPlacementToWriting(bookID: UUID, pageID: UUID, noteID: UUID) -> Bool {
        guard let page = pageContent(bookID: bookID, pageID: pageID),
              let note = page.quickNotes?.first(where: { $0.id == noteID }),
              let rect = PageRenderer.visibleContentBounds(page: note.content, assets: assets) else { return false }
        updatePlacement(bookID: bookID, pageID: pageID, noteID: noteID) { $0.setCrop(rect, in: page.canvas.size) }
        return true
    }

    func useFullNotePage(bookID: UUID, pageID: UUID, noteID: UUID) {
        guard let page = pageContent(bookID: bookID, pageID: pageID) else { return }
        updatePlacement(bookID: bookID, pageID: pageID, noteID: noteID) { $0.setCrop(nil, in: page.canvas.size) }
    }

    /// Expand conservatively during edits so autosave/relaunch never hides new
    /// writing. A later explicit fit or editor dismissal tightens these bounds.
    func expandPlacementForEdits(bookID: UUID, pageID: UUID, previous: PlacedQuickNote) {
        guard let page = pageContent(bookID: bookID, pageID: pageID),
              let note = page.quickNotes?.first(where: { $0.id == previous.id }), note.crop != nil else { return }
        var required = note.sourceRect
        if note.content.layers != previous.content.layers {
            for layer in note.content.layers where layer.visible && layer.opacity > 0 {
                let bounds = (layer.textBlocks ?? []).reduce(layer.inkBounds) { $0.union($1.frame) }
                if !bounds.isNull && !bounds.isInfinite { required = required.union(bounds.insetBy(dx: -12, dy: -12)) }
            }
        }
        if note.content.text != previous.content.text && !note.content.text.isEmpty {
            // The exact rendered text fit runs when editing finishes. Using its
            // full drawing rectangle while typing avoids a bitmap per keystroke.
            required = required.union(note.content.textLayout == .preview ? note.content.canvas.rect : note.content.textRect)
        }
        if note.content.referenceArtwork != previous.content.referenceArtwork
            || note.content.originalTemplateVisible != previous.content.originalTemplateVisible
            || note.content.pdf != previous.content.pdf || note.content.rasterAssets != previous.content.rasterAssets {
            required = note.content.canvas.rect
        }
        required = required.intersection(note.content.canvas.rect)
        guard required != note.sourceRect else { return }
        updatePlacement(bookID: bookID, pageID: pageID, noteID: note.id) { $0.setCrop(required, in: page.canvas.size) }
    }
}
