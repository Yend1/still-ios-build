import SwiftUI
import UIKit

/// Display-only state belongs to one page host, including in a two-page spread.
/// Updating it must never replace the drawing, the host or its undo manager.
final class PageDisplayResolution: ObservableObject {
    @Published private(set) var zoomScale: CGFloat = 1

    func update(zoomScale: CGFloat) {
        guard zoomScale.isFinite, zoomScale > 0, abs(self.zoomScale - zoomScale) > 0.001 else { return }
        self.zoomScale = zoomScale
    }
}

enum InkRasterResolution {
    struct Region: Equatable {
        let rect: CGRect
        let scale: CGFloat
    }
    static let maximumPixels: CGFloat = 16_777_216
    static let maximumDimension: CGFloat = 8192

    /// Keep the previous 2x floor, then add detail for the displayed zoom. The
    /// ceiling groups nearby zoom values; the allocation bound also covers PDFs
    /// and imported canvases, rather than assuming a particular phone size.
    static func scale(for size: CGSize, requested: CGFloat) -> CGFloat {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return 1 }
        let limit = min(maximumDimension / size.width, maximumDimension / size.height,
                        sqrt(maximumPixels / (size.width * size.height)))
        let requested = requested.isFinite ? requested : 2
        let nearest = requested.rounded()
        // Rotating an exact 6x transform can produce 6.000000000000001.
        let tier = abs(requested - nearest) < 0.000000001 ? nearest : ceil(requested)
        var result = min(limit, max(2, tier))
        // Image renderers round each dimension up to whole pixels.
        if ceil(size.width * result) * ceil(size.height * result) > maximumPixels {
            result = min(result, (floor(size.width * result) - 1) / size.width,
                         (floor(size.height * result) - 1) / size.height)
        }
        return result
    }

    /// The largest stretch of the current transform, including rotations and
    /// shears. Translation has no effect on the required image resolution.
    static func scale(for size: CGSize, transform: CGAffineTransform) -> CGFloat {
        let x = hypot(transform.a + transform.d, transform.b - transform.c)
        let y = hypot(transform.a - transform.d, transform.b + transform.c)
        return scale(for: size, requested: (x + y) / 2)
    }

    /// A small visible excerpt need not inherit the allocation limit of its
    /// entire source canvas. Keep full-page rendering when cropping adds no
    /// detail, retaining its existing sampling and cache reuse.
    static func region(page: CGRect, clip: CGRect, transform: CGAffineTransform) -> Region? {
        guard [page.minX, page.minY, page.maxX, page.maxY, page.width, page.height].allSatisfy(\.isFinite),
              page.width > 0, page.height > 0 else { return nil }
        let visible = clip.intersection(page)
        guard !visible.isNull, !visible.isEmpty,
              [visible.minX, visible.minY, visible.width, visible.height].allSatisfy(\.isFinite) else { return nil }
        let fullScale = scale(for: page.size, transform: transform)
        // Keep the raster's origin on the source page's whole-point grid. A
        // small border supplies interpolation samples beyond the actual clip.
        let local = visible.offsetBy(dx: -page.minX, dy: -page.minY)
        let crop = local.insetBy(dx: -2, dy: -2)
            .intersection(CGRect(origin: .zero, size: page.size)).integral
            .offsetBy(dx: page.minX, dy: page.minY)
        let cropScale = scale(for: crop.size, transform: transform)
        return cropScale > fullScale + 0.000000001
            ? Region(rect: crop, scale: cropScale) : Region(rect: page, scale: fullScale)
    }
}

struct PlacedNotesSurface: UIViewRepresentable {
    let notes: [PlacedQuickNote]
    let canvas: PageGeometry
    let assets: URL
    let warm: Bool
    let pixelsPerPoint: CGFloat

    func makeUIView(context: Context) -> PlacedNotesCanvas { PlacedNotesCanvas(frame: .zero) }
    func updateUIView(_ view: PlacedNotesCanvas, context: Context) {
        view.configure(notes: notes, canvas: canvas, assets: assets, warm: warm, pixelsPerPoint: pixelsPerPoint)
    }
}

/// One transparent page-sized surface bounds placement backing storage even
/// when many notes overlap. Separate clear hit regions still open each editor.
final class PlacedNotesCanvas: UIView {
    private var notes: [PlacedQuickNote] = []
    private var canvas = PageGeometry.legacy
    private var assets = FileManager.default.temporaryDirectory
    private var warm = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false; backgroundColor = .clear; contentMode = .redraw
        isUserInteractionEnabled = false; accessibilityElementsHidden = true
    }
    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    func configure(notes: [PlacedQuickNote], canvas: PageGeometry, assets: URL, warm: Bool, pixelsPerPoint: CGFloat) {
        let resolution = InkRasterResolution.scale(for: canvas.size, requested: pixelsPerPoint)
        guard self.notes != notes || self.canvas != canvas || self.assets != assets
                || self.warm != warm || contentScaleFactor != resolution else { return }
        self.notes = notes; self.canvas = canvas; self.assets = assets; self.warm = warm
        contentScaleFactor = resolution
        setNeedsDisplay()
    }
    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        for note in notes where note.fits(in: canvas.size) && (note.content.quickNotes?.isEmpty ?? true) {
            PageRenderer.drawPlacedNote(note, assets: assets, in: context, warm: warm)
        }
    }
}
