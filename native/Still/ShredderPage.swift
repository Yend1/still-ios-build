import UIKit
import PencilKit

struct ShredBackdrop: Codable, Equatable {
    var file: String
    var height: Double
    func isValid(retainedHeight: Double) -> Bool {
        file.hasSuffix(".png") &&
            !file.contains("/") && !file.contains("\\") && !file.contains("..") &&
            height.isFinite && height >= retainedHeight && height <= 4096
    }
}

extension NotePage {
    func visibleBackground(named name: String, assets: URL) -> UIImage? {
        guard let image = UIImage(contentsOfFile: assets.appendingPathComponent(name).path) else { return nil }
        guard let geometry, let base = geometry.shredBackdrop, name == base.file,
              base.isValid(retainedHeight: geometry.height), let pixels = image.cgImage else { return image }
        let count = max(1, min(pixels.height, Int((Double(pixels.height) * geometry.height / base.height).rounded())))
        guard let top = pixels.cropping(to: CGRect(x: 0, y: 0, width: pixels.width, height: count)) else { return nil }
        return UIImage(cgImage: top)
    }
}

enum ShredderPage {
    /// Crop the current live page, so writing added after withdrawing a sheet survives the next cut.
    static func remnant(_ page: NotePage, newHeight: Double, assets: URL, warm: Bool, created: inout [URL]) throws -> NotePage {
        let oldHeight = page.canvas.height
        let height = min(oldHeight, max(1, newHeight))
        var result = page
        let hasText = !page.text.isEmpty
        let flattenUnderText = hasText || page.referenceArtwork != nil || page.pdf != nil
        let isFoundation: (InkLayer) -> Bool = { flattenUnderText && $0.belowText == true }
        let cleanBacking = page.quickNotes?.isEmpty != false && !hasText && page.pdf == nil &&
            page.referenceArtwork == nil && !page.layers.contains(where: isFoundation)
        func writeBackdrop(_ image: UIImage) throws -> String {
            guard let data = image.pngData() else { throw ShredError.sourceUnavailable }
            let file = "shred-paper-" + UUID().uuidString + ".png"
            let url = assets.appendingPathComponent(file)
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            created.append(url)
            return file
        }
        var foundation = page
        foundation.layers = page.layers.filter(isFoundation)
        let backdrop: ShredBackdrop
        if cleanBacking, let existing = page.geometry?.shredBackdrop, existing.file == page.background {
            backdrop = existing
        } else {
            for name in page.assetNames {
                guard URL(fileURLWithPath: name).lastPathComponent == name, !name.contains("\\"),
                      FileManager.default.fileExists(atPath: assets.appendingPathComponent(name).path) else { throw ShredError.sourceUnavailable }
            }
            var original = foundation
            original.imageBackground = nil
            let image = PageRenderer.image(page: original, assets: assets, warm: warm, scale: 2)
            backdrop = ShredBackdrop(file: try writeBackdrop(image), height: oldHeight)
        }
        if let photo = page.imageBackground {
            guard UIImage(contentsOfFile: assets.appendingPathComponent(photo).path) != nil else { throw ShredError.sourceUnavailable }
            // The remaining photo keeps its original scale and alignment. It can
            // still be removed to reveal the same cropped paper and original marks.
            let size = CGSize(width: page.canvas.width, height: height)
            let format = UIGraphicsImageRendererFormat()
            format.scale = InkRasterResolution.scale(for: size, requested: 2)
            let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
                PageRenderer.draw(page: foundation, assets: assets, in: context.cgContext, warm: warm)
            }
            result.imageBackground = try writeBackdrop(image)
        }
        result.geometry = PageGeometry(width: page.canvas.width, height: height, shredBackdrop: backdrop)
        result.writingHeight = nil
        result.background = backdrop.file
        result.paper = .blank
        result.pdf = nil
        result.referenceArtwork = nil
        result.originalTemplateVisible = nil
        result.quickNotes = nil
        result.text = ""
        result.textLayout = nil
        result.recognizedText = ""
        result.sourceText = nil
        result.inkRevision += 1
        result.links = page.links?.compactMap { link in
            guard link.y < height else { return nil }
            var kept = link
            kept.height = max(0, min(link.height, height - link.y))
            return kept.height > 0 ? kept : nil
        }
        result.pageLinks = page.pageLinks?.compactMap { link in
            let y = link.y * oldHeight
            guard y <= height else { return nil }
            var kept = link; kept.y = y / height; return kept
        }
        let polygon = [CGPoint(x: -99_999, y: height), CGPoint(x: 99_999, y: height),
                       CGPoint(x: 99_999, y: 99_999), CGPoint(x: -99_999, y: 99_999)]
        result.layers = try page.layers.filter { !isFoundation($0) }.map { layer in
            var kept = layer
            if let strokes = layer.fineliners {
                kept.fineliners = try InkRegion.erased(strokes.filter { $0.bounds.minY < height }, polygon: polygon, mergeAdjacent: true)
            } else if let strokes = layer.highlights {
                kept.highlights = try InkRegion.erased(strokes.filter { $0.bounds.minY < height }, polygon: polygon, mergeAdjacent: true)
            } else if !layer.data.isEmpty {
                let drawing = try layer.decodedDrawing()
                let surviving = drawing.strokes.filter { $0.renderBounds.minY < height }
                if surviving.count != drawing.strokes.count || surviving.contains(where: { $0.renderBounds.maxY > height }) {
                    kept.setDrawing(InkRegion.erased(PKDrawing(strokes: surviving), polygon: polygon))
                }
            }
            return kept
        }
        if result.layers.isEmpty { result.layers = [InkLayer()] }
        return result
    }
}
