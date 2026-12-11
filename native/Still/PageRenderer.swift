import UIKit
import PencilKit
import Vision
import PDFKit

enum PageRenderer {
    private final class CachedInk: NSObject {
        let data: Data
        let inkTypes: [String]?
        let image: UIImage
        init(data: Data, inkTypes: [String]?, image: UIImage) { self.data = data; self.inkTypes = inkTypes; self.image = image }
    }
    private static let inkCache: NSCache<NSString, CachedInk> = {
        let cache = NSCache<NSString, CachedInk>()
        cache.totalCostLimit = 48 * 1024 * 1024; cache.countLimit = 8
        return cache
    }()
    static func pencilImage(_ layer: InkLayer, rect: CGRect, scale: CGFloat = 2) -> UIImage {
        let scale = InkRasterResolution.scale(for: rect.size, requested: scale)
        let key = "\(layer.id)-\(layer.data.hashValue)-\(rect)-\(scale)" as NSString
        if let entry = inkCache.object(forKey: key), entry.data == layer.data, entry.inkTypes == layer.inkTypes { return entry.image }
        // Notebook paper keeps its color in every appearance. Render the same
        // PencilKit ink on a background worker as on the live paper canvas.
        var image = UIImage()
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            image = layer.drawing.image(from: rect, scale: scale)
        }
        let imageCost = image.cgImage.map { $0.bytesPerRow * $0.height }
            ?? Int(ceil(rect.width * scale) * ceil(rect.height * scale) * 4)
        inkCache.setObject(CachedInk(data: layer.data, inkTypes: layer.inkTypes, image: image), forKey: key,
                           cost: imageCost + layer.data.count)
        return image
    }
    static func drawLayer(_ layer: InkLayer, in context: CGContext, rect: CGRect, groupHighlightInk: Bool = true) {
        guard layer.visible, layer.opacity > 0 else { return }
        if let fineliners = layer.fineliners {
            do {
                try layer.validateInk()
                try ReferenceFineliner.draw(fineliners, in: context, page: rect, opacity: CGFloat(layer.opacity))
            } catch {
                ("Fineliner data unavailable" as NSString).draw(at: CGPoint(x: 30, y: 50), withAttributes: [.foregroundColor: UIColor.red])
            }
        } else if let highlights = layer.highlights {
            do {
                try layer.validateInk()
                try ReferenceHighlighter.draw(highlights.map(\.renderStroke), in: context, page: rect,
                    opacity: CGFloat(layer.opacity),groupInk: groupHighlightInk)
            } catch {
                ("Highlight data unavailable" as NSString).draw(at: CGPoint(x: 30, y: 50), withAttributes: [.foregroundColor: UIColor.red])
            }
        } else {
            guard !layer.drawing.strokes.isEmpty else { return }
            guard let region = InkRasterResolution.region(page: rect, clip: context.boundingBoxOfClipPath,
                                                        transform: context.ctm) else { return }
            context.saveGState(); defer { context.restoreGState() }
            // Integral raster bounds may extend past a fractional page edge.
            // Preserve the page boundary and the caller's original clip/state.
            if region.rect != rect && !rect.contains(context.boundingBoxOfClipPath) { context.clip(to: rect) }
            pencilImage(layer, rect: region.rect, scale: region.scale)
                .draw(in: region.rect, blendMode: .normal, alpha: layer.opacity)
        }
    }
    private static let backgroundCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 48 * 1024 * 1024
        cache.countLimit = 8
        return cache
    }()
    static let size = PageGeometry.legacy.size
    static let rect = CGRect(origin: .zero, size: size)

    static func image(page sourcePage: NotePage, assets: URL, warm: Bool = true, ink: Bool = true, handwritingOnly: Bool = false, drawBackground: Bool = true, scale: CGFloat = 2) -> UIImage {
        let page = sourcePage.displayedPaper
        let size = page.canvas.size
        let scale = InkRasterResolution.scale(for: size, requested: scale)
        let referenceKey = (page.referenceArtwork.map { "\($0.paper.file):\($0.paper.index):\($0.ink.file):\($0.ink.index):\($0.showsPaper):\($0.showsInk)" } ?? "") + ":template=\(page.originalTemplateVisible != false):sizing=\(page.sizing?.rawValue ?? "legacy")"
        let cacheKey = "\(assets.path)-\(page.id)-\(size.width)x\(size.height)-\(page.paper.rawValue)-\(page.stickyColor ?? "")-\(page.text)-\(page.textLayout?.rawValue ?? "")-\(page.background ?? "")-\(page.pdf?.file ?? "")-\(page.pdf?.index ?? -1)-\(referenceKey)-\(warm)-\(drawBackground)-\(handwritingOnly)-\(scale)" as NSString
        if !ink, let cached = backgroundCache.object(forKey: cacheKey) { return cached }
        let format = UIGraphicsImageRendererFormat(); format.scale = scale
        let rendered = UIGraphicsImageRenderer(size: size, format: format).image { context in
            draw(page: page, assets: assets, in: context.cgContext, warm: warm, ink: ink, handwritingOnly: handwritingOnly, drawBackground: drawBackground)
        }
        if !ink { backgroundCache.setObject(rendered, forKey: cacheKey, cost: Int(ceil(size.width * scale) * ceil(size.height * scale) * 4)) }
        return rendered
    }

    static func draw(page sourcePage: NotePage, assets: URL, in c: CGContext, warm: Bool, ink: Bool = true, handwritingOnly: Bool = false, drawBackground: Bool = true) {
        let page = sourcePage.displayedPaper
        let size = page.canvas.size, rect = page.canvas.rect
        c.saveGState(); defer { c.restoreGState() }
        c.clip(to: rect)
        var drewOriginalReference = false
        var drewTranslatedOriginals = false
        if drawBackground {
            // PDF pages conventionally have white paper unless their artwork
            // paints another colour. Do not tint a preserved reference/template.
            let hasOriginalPaper = page.referenceArtwork.map(\.showsPaper) ?? (page.pdf != nil && page.originalTemplateVisible != false)
            let warmPaper = warm && (handwritingOnly || !hasOriginalPaper)
            let stock = !handwritingOnly ? page.stickyColor.map { UIColor(hex: $0) } : nil
            c.setFillColor((stock ?? (warmPaper ? UIColor(hex: "#F9F6EE") : .white)).cgColor); c.fill(rect)
            if ink, !handwritingOnly, page.usesOriginalDarkenBackdrop, let paper = page.pdf {
                // Preserve the original PDF page's transparent paper/ink group.
                // Filling white inside this group changes antialiased template
                // crossings even when every stroke command is unchanged.
                c.beginTransparencyLayer(auxiliaryInfo: nil)
                drewTranslatedOriginals = NotebookPDF.draw(paper,assets: assets,in: c,rect: page.sourceCanvas.rect,fillPaper: false)
                if drewTranslatedOriginals {
                    for layer in page.layers where layer.belowText == true {
                        drawLayer(layer,in: c,rect: rect,groupHighlightInk: false)
                    }
                }
                c.endTransparencyLayer()
            }
            // When all original artwork is visible, use its preserved native PDF
            // directly. Separating and recompositing it can change edge coverage
            // even though both source parts are intact. Keep those parts for
            // paperless placement, handwriting recognition and visibility edits.
            if !handwritingOnly, let artwork = page.referenceArtwork,
               artwork.showsPaper, artwork.showsInk, let original = page.pdf {
                drewOriginalReference = NotebookPDF.draw(original, assets: assets, in: c, rect: page.sourceCanvas.rect)
            }
            if drewOriginalReference || drewTranslatedOriginals {
                // New text and editable layers are still drawn above this below.
            } else if !handwritingOnly, let artwork = page.referenceArtwork, artwork.showsPaper {
                if !NotebookPDF.draw(artwork.paper, assets: assets, in: c, rect: page.sourceCanvas.rect) {
                    ("Original template unavailable" as NSString).draw(at: CGPoint(x: 64, y: 90), withAttributes: [.foregroundColor: UIColor.red])
                }
            } else if !handwritingOnly, page.referenceArtwork == nil, page.originalTemplateVisible != false, let pdf = page.pdf {
                if !NotebookPDF.draw(pdf, assets: assets, in: c, rect: page.sourceCanvas.rect) {
                    ("Original document unavailable" as NSString).draw(at: CGPoint(x: 64, y: 90), withAttributes: [.font: UIFont.systemFont(ofSize: 20), .foregroundColor: UIColor.darkGray])
                }
            } else if !handwritingOnly, let name = page.background, let image = page.visibleBackground(named: name, assets: assets) {
                let size = page.sourceCanvas.size
                let scale = min(size.width / image.size.width, size.height / image.size.height)
                let imageSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                image.draw(in: CGRect(x: (size.width-imageSize.width)/2, y: (size.height-imageSize.height)/2, width: imageSize.width, height: imageSize.height))
            } else if !handwritingOnly, page.originalTemplateVisible != false {
                if page.textLayout != .preview || !PreviewPaper.draw(page.paper, context: c) { drawTemplate(page.paper, context: c, canvasSize: size, devicePaper: page.sizing == .device) }
            }
        }
        // This reference belongs beneath new editable ink, including when a
        // placed note hides its paper or handwriting recognition omits templates.
        if !drewOriginalReference, let artwork = page.referenceArtwork, artwork.showsInk {
            if !NotebookPDF.draw(artwork.ink, assets: assets, in: c, rect: page.sourceCanvas.rect, fillPaper: false) {
                ("Original ink unavailable" as NSString).draw(at: CGPoint(x: 64, y: 120), withAttributes: [.foregroundColor: UIColor.red])
            }
        }
        if ink {
            for note in page.quickNotes ?? [] where note.fits(in: size) && (note.content.quickNotes?.isEmpty ?? true) {
                drawPlacedNote(note, assets: assets, in: c, warm: warm, handwritingOnly: handwritingOnly)
            }
            let remaining = drewTranslatedOriginals ? page.layers.filter { $0.belowText != true } : page.layers
            drawLayers(remaining,page: page,in: c,includeText: !handwritingOnly)
            if !handwritingOnly {
                page.drawTextBlocks(in: c)
                for item in page.attachments ?? [] { item.draw(in: c, rect: item.frame(on: page.canvas.size)) }
            }

        } else if !handwritingOnly { drawText(page,in: c) }
    }

    /// The layer list keeps its native names and order. Some tablet PDF
    /// exports interleave opaque vector paints from different original layers.
    static func rankedOriginalPaints(_ below: [InkLayer]) -> [(Int, UUID, ReferenceFineliner.Stroke)]? {
        let ranked = below.flatMap { layer in
            (layer.fineliners ?? []).compactMap { stroke -> (Int, UUID, ReferenceFineliner.Stroke)? in
                stroke.originalPaintOrder.map { ($0, layer.id, stroke) }
            }
        }
        guard !ranked.isEmpty,
              below.allSatisfy({ layer in
                  layer.opacity == 1 || (layer.fineliners ?? []).allSatisfy { $0.originalPaintOrder == nil }
              }),
              Set(ranked.map { $0.0 }).count == ranked.count else { return nil }
        return ranked
    }

    static func inkOrder(_ layers: [InkLayer]) -> [InkLayer] {
        let below = layers.filter { $0.belowText == true }
        let above = layers.filter { $0.belowText != true }
        guard let ranked = rankedOriginalPaints(below) else { return below + above }
        let byID = Dictionary(below.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [InkLayer] = []
        for (_, layerID, stroke) in ranked.sorted(by: { $0.0 < $1.0 }) {
            if let last = result.indices.last, result[last].id == layerID {
                result[last].fineliners?.append(stroke)
            } else if var run = byID[layerID] {
                run.fineliners = [stroke]
                result.append(run)
            }
        }
        for var layer in below {
            if let strokes = layer.fineliners {
                layer.fineliners = strokes.filter { $0.originalPaintOrder == nil }
                if layer.fineliners?.isEmpty == true { continue }
            }
            result.append(layer)
        }
        return result + above
    }

    /// Shared by exports and both native vector canvases. Moving original ink
    /// out of a PDF must not move it above text that was already on the page.
    static func drawLayers(_ layers: [InkLayer], page: NotePage, in context: CGContext, includeText: Bool = true) {
        let ordered = inkOrder(layers)
        for layer in ordered where layer.visible && layer.belowText == true {
            drawLayer(layer,in: context,rect: page.canvas.rect)
        }
        if includeText { drawText(page,in: context) }
        for layer in ordered where layer.visible && layer.belowText != true {
            drawLayer(layer,in: context,rect: page.canvas.rect)
        }
    }

    static func drawText(_ page: NotePage, in context: CGContext) {
        if !page.text.isEmpty {
            UIGraphicsPushContext(context); defer { UIGraphicsPopContext() }
            if page.textLayout == .preview {
                let font = UIFont(name: "BradleyHandITCTT-Bold", size: 27) ?? UIFont(name: "Georgia", size: 27) ?? UIFont.systemFont(ofSize: 27)
                for (index, line) in page.text.components(separatedBy: "\n").enumerated() {
                    (line as NSString).draw(at: CGPoint(x: 88, y: 126 + CGFloat(index) * 43 - font.ascender), withAttributes: [.font: font, .foregroundColor: UIColor(hex: "#3C4538")])
                }
            } else {
                let style = NSMutableParagraphStyle(); style.lineSpacing = 13
                (page.text as NSString).draw(in: page.textRect, withAttributes: [.font: UIFont(name: "Georgia", size: 24) ?? UIFont.systemFont(ofSize: 24), .foregroundColor: UIColor(hex: "#34382F"), .paragraphStyle: style])
            }
        }
    }

    /// Plain native paper covers the same rectangle as the writing canvas.
    /// Template lines are guides, never a second, smaller page boundary.
    private static func drawDevicePattern(_ paper: Paper, context c: CGContext, size: CGSize) -> Bool {
        let ruled: [Paper: CGFloat] = [.ruled: 40, .ruledNarrow: 32, .ruledWide: 56, .ruledMargin: 40]
        let grids: [Paper: CGFloat] = [.grid: 28, .gridFine: 20, .gridWide: 40]
        let dots: [Paper: CGFloat] = [.dots: 28, .dotsFine: 20, .dotsWide: 40]
        guard paper == .blank || ruled[paper] != nil || grids[paper] != nil || dots[paper] != nil else { return false }
        c.saveGState(); defer { c.restoreGState() }
        c.clip(to: CGRect(origin: .zero, size: size))
        c.setStrokeColor(UIColor(hex: "#DAD9CE").cgColor); c.setLineWidth(0.7)
        func line(_ x: CGFloat, _ y: CGFloat, _ endX: CGFloat, _ endY: CGFloat) {
            c.move(to: CGPoint(x: x, y: y)); c.addLine(to: CGPoint(x: endX, y: endY)); c.strokePath()
        }
        if let spacing = ruled[paper] {
            for y in stride(from: CGFloat(64), through: size.height, by: spacing) { line(0, y, size.width, y) }
            if paper == .ruledMargin { line(size.width * 0.16, 0, size.width * 0.16, size.height) }
        } else if let spacing = grids[paper] {
            for x in stride(from: CGFloat(0), through: size.width, by: spacing) { line(x, 0, x, size.height) }
            for y in stride(from: CGFloat(0), through: size.height, by: spacing) { line(0, y, size.width, y) }
        } else if let spacing = dots[paper] {
            c.setFillColor(UIColor(hex: "#C6C8BA").cgColor)
            for x in stride(from: spacing / 2, through: size.width, by: spacing) {
                for y in stride(from: spacing / 2, through: size.height, by: spacing) {
                    c.fillEllipse(in: CGRect(x: x - 0.85, y: y - 0.85, width: 1.7, height: 1.7))
                }
            }
        }
        return true
    }

    static func drawTemplate(_ paper: Paper, context c: CGContext, canvasSize: CGSize = PageGeometry.legacy.size, devicePaper: Bool = false) {
        if devicePaper, drawDevicePattern(paper, context: c, size: canvasSize) { return }
        if canvasSize != size {
            // Simple writing patterns extend at their original spacing. Designed
            // layouts fit uniformly, retaining undistorted labels and squares.
            if [.blank, .ruled, .dots, .grid].contains(paper) {
                c.setStrokeColor(UIColor(hex: "#DAD9CE").cgColor); c.setLineWidth(0.7)
                func line(_ x: CGFloat, _ y: CGFloat, _ endX: CGFloat, _ endY: CGFloat) {
                    c.move(to: CGPoint(x: x, y: y)); c.addLine(to: CGPoint(x: endX, y: endY)); c.strokePath()
                }
                if paper == .ruled {
                    for y in stride(from: CGFloat(142), through: canvasSize.height - 94, by: 40) { line(64, y, canvasSize.width - 64, y) }
                } else if paper == .grid {
                    for x in stride(from: CGFloat(64), through: canvasSize.width - 64, by: 28) { line(x, 86, x, canvasSize.height - 70) }
                    for y in stride(from: CGFloat(86), through: canvasSize.height - 70, by: 28) { line(64, y, canvasSize.width - 60, y) }
                } else if paper == .dots {
                    c.setFillColor(UIColor(hex: "#C6C8BA").cgColor)
                    for x in stride(from: CGFloat(64), through: canvasSize.width - 64, by: 28) {
                        for y in stride(from: CGFloat(86), through: canvasSize.height - 74, by: 28) { c.fillEllipse(in: CGRect(x: x, y: y, width: 1.7, height: 1.7)) }
                    }
                }
                return
            }
            let scale = min(canvasSize.width / size.width, canvasSize.height / size.height)
            c.saveGState()
            c.translateBy(x: (canvasSize.width - size.width * scale) / 2, y: (canvasSize.height - size.height * scale) / 2)
            c.scaleBy(x: scale, y: scale)
            drawTemplate(paper, context: c)
            c.restoreGState()
            return
        }
        c.setStrokeColor(UIColor(hex: "#DAD9CE").cgColor); c.setLineWidth(0.7)
        func line(_ x: CGFloat, _ y: CGFloat, _ endX: CGFloat, _ endY: CGFloat) {
            c.move(to: CGPoint(x: x, y: y)); c.addLine(to: CGPoint(x: endX, y: endY)); c.strokePath()
        }
        func label(_ text: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat = 12) {
            (text as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [.font: UIFont.monospacedSystemFont(ofSize: size, weight: .regular), .foregroundColor: UIColor(hex: "#9A9C8D")])
        }
        switch paper {
        case .blank: break
        case .ruled, .cornell:
            for y in stride(from: CGFloat(142), through: 930, by: 40) { line(64, y, 704, y) }
            if paper == .cornell { line(220, 70, 220, 820); line(64, 820, 704, 820); label("CUES", 70, 70); label("NOTES", 240, 70); label("SUMMARY", 70, 840) }
        case .dots:
            c.setFillColor(UIColor(hex: "#C6C8BA").cgColor)
            for x in stride(from: CGFloat(64), through: 704, by: 28) {
                for y in stride(from: CGFloat(86), through: 950, by: 28) { c.fillEllipse(in: CGRect(x: x, y: y, width: 1.7, height: 1.7)) }
            }
        case .grid:
            for x in stride(from: CGFloat(64), through: 704, by: 28) { line(x, 86, x, 954) }
            for y in stride(from: CGFloat(86), through: 954, by: 28) { line(64, y, 708, y) }
        case .weekly:
            label("WEEKLY PLANNER", 64, 50, size: 18)
            for (i, day) in ["MONDAY", "TUESDAY", "WEDNESDAY", "THURSDAY", "FRIDAY", "SATURDAY", "SUNDAY"].enumerated() {
                let y = CGFloat(110 + i * 120); label(day, 64, y); line(64, y + 100, 704, y + 100)
            }
        case .daily:
            label("TODAY", 64, 52, size: 20); label("DATE __________________", 460, 56)
            for (i, text) in ["PRIORITY", "SCHEDULE", "NOTES"].enumerated() {
                let y = CGFloat(130 + i * 270); label(text, 64, y)
                for offset in stride(from: CGFloat(55), through: 235, by: 40) { line(64, y + offset, 704, y + offset) }
            }
        case .music:
            for group in 0..<9 { for row in 0..<5 { let y = CGFloat(100 + group * 95 + row * 11); line(64, y, 704, y) } }
        default:
            _ = PreviewPaper.draw(paper, context: c)
        }
    }

    static func validateAssets(page: NotePage, assets: URL) throws {
        try page.validateQuickNotes()
        for content in page.archivePages {
            for layer in content.layers { try layer.validateInk() }
            for pdf in content.pdfReferences where NotebookPDF.page(pdf, assets: assets) == nil { throw ExportError.missingSource }
            for name in content.rasterAssets where UIImage(contentsOfFile: assets.appendingPathComponent(name).path) == nil { throw ExportError.missingSource }
        }
    }

    private final class ExportOutlineNode {
        let title: String
        let pageNumber: Int
        var children: [ExportOutlineNode] = []
        init(title: String, pageNumber: Int) { self.title = title; self.pageNumber = pageNumber }
        var dictionary: [String: Any] {
            // Public Core Graphics outline format uses 1-based page numbers.
            var result: [String: Any] = ["Title": title, "Destination": pageNumber]
            // Omit Children on leaves: an empty array is not a child node.
            if !children.isEmpty { result["Children"] = children.map { $0.dictionary } }
            return result
        }
    }
    private static func pdfOutline(book: Notebook, positions: [UUID: Int]) -> CFDictionary? {
        let root = ExportOutlineNode(title: "", pageNumber: 1)
        var parents = [root]
        for entry in book.outline ?? [] {
            guard let index = positions[entry.pageID] else { continue }
            let depth = min(max(0, entry.depth), parents.count - 1)
            let node = ExportOutlineNode(title: entry.title, pageNumber: index + 1)
            parents[depth].children.append(node)
            if parents.count > depth + 1 { parents.removeSubrange((depth + 1)..<parents.count) }
            parents.append(node)
        }
        guard !root.children.isEmpty else { return nil }
        return ["Children": root.children.map { $0.dictionary }] as CFDictionary
    }
    private static func pdfBounds(page: NotePage, assets: URL) -> CGRect {
        // Keep the source document's physical page extent. Normalizing it to our
        // editing canvas and serializing that fractional PDF transform introduces
        // avoidable coordinate rounding in otherwise unchanged original artwork.
        guard let reference = page.pdf ?? page.referenceArtwork?.paper,
              let cg = NotebookPDF.page(reference, assets: assets)?.pageRef else { return page.canvas.rect }
        let crop = cg.getBoxRect(.cropBox).intersection(cg.getBoxRect(.mediaBox))
        let rotated = abs(Int(cg.rotationAngle)) % 180 == 90
        let size = rotated ? CGSize(width: crop.height, height: crop.width) : crop.size
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
              abs(size.width / size.height - page.sourceCanvas.aspectRatio) < 0.00001 else { return page.canvas.rect }
        return CGRect(x: 0, y: 0, width: size.width, height: size.height * (page.canvas.height / page.sourceCanvas.height))
    }

    static func pdf(book: Notebook, assets: URL, warm: Bool) throws -> URL {
        guard !book.pages.isEmpty else { throw ExportError.failedDocument }
        for page in book.pages { try validateAssets(page: page, assets: assets) }
        var positions: [UUID: Int] = [:]
        for (index, page) in book.pages.enumerated() where positions[page.id] == nil { positions[page.id] = index }
        let outline = pdfOutline(book: book, positions: positions)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Still-\(UUID().uuidString).pdf")
        var completed = false
        defer { if !completed { try? FileManager.default.removeItem(at: url) } }
        // Write content and navigation in one context. The tested PDFKit rewrite
        // produced unresolved /#232 destination names and omitted the outline.
        try UIGraphicsPDFRenderer(bounds: rect).writePDF(to: url) { context in
            for (index, page) in book.pages.enumerated() {
                let bounds = pdfBounds(page: page, assets: assets)
                let sx = bounds.width / page.canvas.size.width, sy = bounds.height / page.canvas.size.height
                // Supply the box explicitly as well as the UIKit bounds. On the
                // tested SDK, a letter-sized page otherwise inherits the renderer
                // default (768x1024), while non-letter page sizes work correctly.
                var mediaBox = bounds
                let mediaData = Data(bytes: &mediaBox, count: MemoryLayout<CGRect>.size)
                context.beginPage(withBounds: bounds, pageInfo: [kCGPDFContextMediaBox as String: mediaData])
                context.addDestination(withName: "page-\(index)", at: CGPoint(x: 0, y: bounds.height))
                context.cgContext.saveGState()
                context.cgContext.scaleBy(x: sx, y: sy)
                if page.geometry?.shredBackdrop != nil {
                    image(page: page, assets: assets, warm: warm).draw(in: page.canvas.rect)
                } else {
                    draw(page: page, assets: assets, in: context.cgContext, warm: warm)
                }
                context.cgContext.restoreGState()
                for link in page.displayedPaper.links ?? [] {
                    guard link.x.isFinite, link.y.isFinite, link.width.isFinite, link.height.isFinite,
                          link.width > 0, link.height > 0 else { continue }
                    // UIKit's PDF navigation APIs take bottom-left PDF space.
                    let bounds = CGRect(x: link.x * sx, y: (page.canvas.height - link.y - link.height) * sy,
                                        width: link.width * sx, height: link.height * sy)
                    if let id = link.targetPageID, let target = positions[id] {
                        context.setDestinationWithName("page-\(target)", for: bounds)
                    } else if let address = link.url, let target = URL(string: address),
                              ["http", "https"].contains(target.scheme ?? "") {
                        context.setURL(target, for: bounds)
                    }
                }
            }
            if let outline { CGPDFContextSetOutline(context.cgContext, outline) }
        }
        guard let document = CGPDFDocument(url as CFURL), document.numberOfPages == book.pages.count else { throw ExportError.failedDocument }
        completed = true
        return url
    }

    private enum ExportError: LocalizedError {
        case missingSource, failedDocument
        var errorDescription: String? {
            switch self {
            case .missingSource: return "A document or image needed by this notebook is unavailable. Restore its complete backup before exporting."
            case .failedDocument: return "The PDF could not be completed. Your notebook is still saved."
            }
        }
    }
}

/// Both the page bitmap and Vision can take longer than a Pencil frame.
/// Run them serially off the editor actor, using an immutable page snapshot.
actor HandwritingRecognition {
    func image(page: NotePage, assets: URL, scope: RecognitionScope = .handwriting) throws -> CGImage {
        try Task.checkCancellation()
        return try autoreleasepool {
            let ink: UIImage
            switch scope {
            case .handwriting:
                ink = PageRenderer.image(page: page, assets: assets, warm: false, handwritingOnly: true)
            case .visiblePage:
                ink = PageRenderer.image(page: page, assets: assets, warm: false)
            case .area(let polygon):
                guard InkRegion.valid([polygon]) else { throw CocoaError(.fileReadCorruptFile) }
                let path = InkRegion.path(polygon)
                let bounds = path.boundingBoxOfPath.insetBy(dx: -4, dy: -4).intersection(page.canvas.rect).integral
                guard !bounds.isNull, !bounds.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
                let format = UIGraphicsImageRendererFormat()
                format.opaque = true
                format.scale = InkRasterResolution.scale(for: bounds.size, requested: 2)
                ink = UIGraphicsImageRenderer(size: bounds.size, format: format).image { renderer in
                    let c = renderer.cgContext
                    c.setFillColor(UIColor.white.cgColor)
                    c.fill(CGRect(origin: .zero, size: bounds.size))
                    c.translateBy(x: -bounds.minX, y: -bounds.minY)
                    c.addPath(path)
                    c.clip(using: .evenOdd)
                    PageRenderer.draw(page: page, assets: assets, in: c, warm: false)
                }
            }
            guard let image = ink.cgImage else { throw CocoaError(.fileReadUnknown) }
            return image
        }
    }

    func text(page: NotePage, assets: URL, scope: RecognitionScope = .handwriting) async throws -> String {
        try Task.checkCancellation()
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        return try await withTaskCancellationHandler {
            let cg = try image(page: page, assets: assets, scope: scope)
            try Task.checkCancellation()
            try VNImageRequestHandler(cgImage: cg, options: [:]).perform([request])
            try Task.checkCancellation()
            return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        } onCancel: { request.cancel() }
    }
}
