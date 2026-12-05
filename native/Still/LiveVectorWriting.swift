import UIKit

/// Retain the artwork below the writing tip between display frames. The
/// canonical renderer still owns the committed page, exports, and undo.
final class VectorWritingBackdrop {
    private var image: UIImage?
    private var upperLayers: [InkLayer] = []
    private var upperCoverage: [CGRect] = []
    private var upperImage: UIImage?
    private var hasUpperText = false
    var containsWholePage: Bool { image != nil && upperLayers.isEmpty && !hasUpperText }

    func invalidate() { image = nil; upperLayers = []; upperCoverage = []; upperImage = nil }

    @discardableResult
    func prepare(page: NotePage, selected: UUID, assets: URL, warm: Bool, scale: CGFloat) -> Bool {
        guard image == nil, let layer = page.layers.first(where: { $0.id == selected }) else { return false }
        var lower = page
        let ordered = page.layers.filter { $0.belowText == true } + page.layers.filter { $0.belowText != true }
        guard let index = ordered.firstIndex(where: { $0.id == selected }) else { return false }
        upperLayers = ordered.dropFirst(index + 1).filter { $0.visible && $0.opacity > 0 }
        hasUpperText = layer.belowText == true && !page.text.isEmpty
        lower.layers = Array(ordered.prefix(index + 1))
        // Imported paints can be interleaved across layer IDs. A fresh mark
        // in a below-text layer follows all ranked original marks.
        if layer.belowText == true && !page.usesOriginalDarkenBackdrop,
           PageRenderer.rankedOriginalPaints(ordered.filter { $0.belowText == true }) != nil {
            upperLayers = upperLayers.compactMap { upper in
                guard upper.belowText == true, let strokes = upper.fineliners else { return upper }
                var original = upper
                original.fineliners = strokes.filter { $0.originalPaintOrder != nil }
                if original.fineliners?.isEmpty == false { lower.layers.append(original) }
                var remainder = upper
                remainder.fineliners = strokes.filter { $0.originalPaintOrder == nil }
                return remainder.fineliners?.isEmpty == true ? nil : remainder
            }
        }
        if hasUpperText { lower.text = "" }
        image = PageRenderer.image(page: lower.withoutTextBlocks, assets: assets, warm: warm, scale: scale)
        if !upperLayers.isEmpty || hasUpperText {
            let needsBackdrop = upperLayers.contains { $0.isHighlighter || $0.fineliners?.contains { $0.darkenOpacity != nil } == true }
            if needsBackdrop {
                upperCoverage = upperLayers.map { $0.inkBounds.insetBy(dx: -2, dy: -2) }
            } else {
                let format = UIGraphicsImageRendererFormat()
                format.scale = InkRasterResolution.scale(for: page.canvas.size, requested: scale)
                upperImage = UIGraphicsImageRenderer(size: page.canvas.size, format: format).image { renderer in
                    PageRenderer.drawLayers(self.upperLayers, page: page, in: renderer.cgContext, includeText: self.hasUpperText)
                }
            }
        }
        return true
    }

    func draw(page: NotePage, in context: CGContext, draft: () -> Void) {
        image?.draw(in: page.canvas.rect)
        draft()
        if let upperImage {
            upperImage.draw(in: page.canvas.rect)
        } else if !upperLayers.isEmpty || hasUpperText {
            let clip = context.boundingBoxOfClipPath
            let covering = zip(upperLayers, upperCoverage).compactMap { layer, bounds in
                bounds.intersects(clip) ? layer : nil
            }
            PageRenderer.drawLayers(covering, page: page, in: context, includeText: hasUpperText)
        }
    }
}

/// A single growing centerline (or swept shader nib). Drawing only the dirty
/// sample bounds lets UIKit keep all previously painted pixels on the page.
final class LiveVectorStroke {
    private let tool: InkTool
    private let width: CGFloat
    private let color: UIColor
    private let start: CGPoint
    private var last: CGPoint
    private let path = CGMutablePath()
    private var moved = false
    private var dirty: CGRect
    let shader: ShaderInk?

    init(tool: InkTool, start: CGPoint, width: CGFloat, color: UIColor, shader: ShaderInk? = nil) {
        self.tool = tool; self.start = start; self.last = start; self.width = width
        self.color = color; self.shader = shader
        path.move(to: start)
        dirty = CGRect(origin: start, size: .zero)
    }

    func append(_ point: CGPoint) {
        guard point != last else { return }
        dirty = dirty.union(CGRect(origin: last, size: .zero)).union(CGRect(origin: point, size: .zero))
        path.addLine(to: point)
        shader?.append(point)
        last = point
        moved = true
    }

    var repaintBounds: CGRect {
        let extent = path.boundingBoxOfPath.union(CGRect(origin: start, size: .zero))
        let outset = width + 3
        return extent.insetBy(dx: -outset, dy: -outset).integral
    }

    func takeDirtyBounds() -> CGRect {
        defer { dirty = .null }
        guard !dirty.isNull else { return .null }
        // Accommodate the rotated corners of a bevel-ended highlight and the
        // antialias fringe at the seam with the previous sample.
        let outset = width + 3
        return dirty.insetBy(dx: -outset, dy: -outset).integral
    }

    func draw(in context: CGContext, opacity: CGFloat) {
        if let shader { shader.drawPreview(in: context, layerOpacity: opacity); return }
        context.saveGState(); defer { context.restoreGState() }
        let highlight = tool == .highlighter
        if highlight { context.setBlendMode(.darken) }
        context.setAlpha(opacity)
        context.setStrokeColor(color.cgColor); context.setFillColor(color.cgColor)
        context.setLineWidth(width)
        if moved {
            context.setLineCap(highlight ? .butt : .round); context.setLineJoin(highlight ? .bevel : .round)
            context.beginPath(); context.addPath(path); context.strokePath()
        } else {
            let tip = CGRect(x: start.x - width / 2, y: start.y - width / 2, width: width, height: width)
            if highlight { context.fill(tip) } else { context.fillEllipse(in: tip) }
        }
    }

    static func highlightPoints(_ samples: [CGPoint], width: CGFloat) -> [CGPoint] {
        guard samples.count == 1, let point = samples.first else { return samples }
        // The file format uses a butt-ended centerline. A nib-width segment
        // encodes the square contact mark without changing older highlights.
        return [CGPoint(x: point.x - width / 2, y: point.y), CGPoint(x: point.x + width / 2, y: point.y)]
    }
}
