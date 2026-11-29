import CoreGraphics
import Foundation

/// Rendering primitive for the highlighter style measured in the tablet export.
/// Imported highlighter conversion is qualified on PC; native acceptance is pending.
/// Draw directly over the page: an isolated offscreen ink image loses Darken's
/// interaction with the paper and lower layers. Coordinates are already in the
/// page's coordinate system or an explicitly retained uniform source transform;
/// this primitive never fits, smooths or clamps ink.
enum ReferenceHighlighter {
    struct RGB: Codable, Equatable {
        let red: UInt8
        let green: UInt8
        let blue: UInt8
    }

    struct Stroke {
        let points: [CGPoint]
        /// Recorded width / 4, multiplied only by the page's uniform scale.
        let width: CGFloat
        let color: RGB
        var transform: CGAffineTransform = .identity
        var eraseMasks: [[CGPoint]]? = nil
    }

    enum RenderError: Error { case invalidPage, invalidStroke, excessivePoints }

    static func draw(_ strokes: [Stroke], in context: CGContext, page: CGRect, opacity: CGFloat = 1,
                     groupInk: Bool = true) throws {
        guard page.origin.x.isFinite, page.origin.y.isFinite,
              page.width.isFinite, page.height.isFinite,
              page.width > 0, page.height > 0,
              page.width <= 16384, page.height <= 16384,
              opacity.isFinite, (0...1).contains(opacity) else { throw RenderError.invalidPage }
        // Validate the whole draw before changing any pixels. Never quietly omit
        // a malformed stroke or leave a partially rendered import behind.
        var totalPoints = 0
        for stroke in strokes {
            let transform = stroke.transform
            guard InkRegion.valid(stroke.eraseMasks), stroke.points.count >= 2, stroke.width.isFinite,
                  stroke.width > 0, stroke.width <= 4096,
                  [transform.a,transform.b,transform.c,transform.d,transform.tx,transform.ty].allSatisfy(\.isFinite),
                  transform.b == 0, transform.c == 0, transform.a == transform.d, transform.a > 0,
                  (stroke.width*transform.a).isFinite, stroke.width*transform.a <= 4096,
                  stroke.points.allSatisfy({ point in
                      let projected = point.applying(transform)
                      return point.x.isFinite && point.y.isFinite && abs(point.x) <= 100000 && abs(point.y) <= 100000
                          && projected.x.isFinite && projected.y.isFinite && abs(projected.x) <= 100000 && abs(projected.y) <= 100000
                  })
            else { throw RenderError.invalidStroke }
            guard stroke.points.count <= 1_000_000 - totalPoints else { throw RenderError.excessivePoints }
            totalPoints += stroke.points.count
        }
        context.saveGState(); defer { context.restoreGState() }
        context.clip(to: page)
        context.setBlendMode(.darken)
        context.setAlpha(opacity)
        context.setShadow(offset: .zero, blur: 0, color: nil)
        context.setLineCap(.butt)
        context.setLineJoin(.bevel)
        context.setLineDash(phase: 0, lengths: [])
        // Collect the layer's overlapping coverage before blending it with the
        // actual paper. Painting each antialiased edge straight onto opaque
        // paper accumulates coverage at repeated passes. The outer Darken
        // composite also preserves template lines beneath the highlight group.
        // A preserved paper/ink group already supplies the transparent
        // backdrop. Nesting another opaque-ink group changes its edge coverage.
        let needsInkGroup = groupInk || opacity < 1
        if needsInkGroup { context.beginTransparencyLayer(auxiliaryInfo: nil) }
        defer { if needsInkGroup { context.endTransparencyLayer() } }
        if needsInkGroup { context.setBlendMode(.darken); context.setAlpha(1) }
        for stroke in strokes {
            context.saveGState()
            InkRegion.clip(context, page: page, masks: stroke.eraseMasks)
            context.concatenate(stroke.transform)
            context.setStrokeColor(red: CGFloat(stroke.color.red) / 255,
                                   green: CGFloat(stroke.color.green) / 255,
                                   blue: CGFloat(stroke.color.blue) / 255, alpha: 1)
            context.setLineWidth(stroke.width)
            context.beginPath()
            context.addLines(between: stroke.points)
            context.strokePath()
            context.restoreGState()
        }
    }
}
