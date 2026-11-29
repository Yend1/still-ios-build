import SwiftUI
import UIKit

extension NotePage {
    /// Transient drag feedback uses the same clamping as the committed placement.
    /// Keep the note in its original stack position and leave its ink untouched.
    func movingPlacementForPreview(_ id: UUID, by translation: CGSize) -> NotePage {
        var preview = self
        guard let index = preview.quickNotes?.firstIndex(where: { $0.id == id }),
              var note = preview.quickNotes?[index] else { return preview }
        note.setGeometry(x: note.x + translation.width, y: note.y + translation.height,
                         scale: note.scale, in: canvas.size)
        preview.quickNotes?[index] = note
        return preview
    }
}

struct PlacementPagePreview: UIViewRepresentable {
    let page: NotePage
    let assets: URL
    let warm: Bool

    func makeUIView(context: Context) -> PlacementPreviewCanvas { PlacementPreviewCanvas(frame: .zero) }
    func updateUIView(_ view: PlacementPreviewCanvas, context: Context) {
        view.configure(page: page, assets: assets, warm: warm)
    }
}

/// Render into one page backdrop. An isolated note bitmap changes Darken blends
/// and drawing the selected note last changes its position in the note stack.
/// Native drawing also avoids making another full-size bitmap on every drag tick.
final class PlacementPreviewCanvas: UIView {
    private var page = NotePage()
    private var assets = FileManager.default.temporaryDirectory
    private var warm = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true; contentMode = .redraw; isUserInteractionEnabled = false
        accessibilityElementsHidden = true
    }
    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    func configure(page: NotePage, assets: URL, warm: Bool) {
        self.page = page; self.assets = assets; self.warm = warm
        setNeedsDisplay()
    }
    override func draw(_ rect: CGRect) {
        guard bounds.width > 0, bounds.height > 0, let context = UIGraphicsGetCurrentContext() else { return }
        context.saveGState(); defer { context.restoreGState() }
        context.scaleBy(x: bounds.width / page.canvas.width, y: bounds.height / page.canvas.height)
        PageRenderer.draw(page: page, assets: assets, in: context, warm: warm)
    }
}
