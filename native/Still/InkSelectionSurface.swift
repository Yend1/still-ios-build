import PencilKit
import SwiftUI

struct InkSelectionSurface: UIViewRepresentable {
    var page: NotePage
    var pageID: UUID { page.id }
    let hostID: UUID
    var layer: InkLayer
    let assets: URL
    let warmPaper: Bool
    let pixelsPerPoint: CGFloat
    let currentPage: () -> NotePage?
    let commitLayer: (InkLayer, InkLayer) -> Bool
    @ObservedObject var session: WritingSession
    var documentPageID: UUID? = nil
    var placementID: UUID? = nil
    let onError: (String) -> Void

    func resolved() -> Self? {
        guard let latest = currentPage(), latest.id == pageID,
              let owner = latest.layers.first(where: { $0.id == layer.id }) else { return nil }
        var result = self
        result.page = latest
        result.layer = owner
        return result
    }

    func makeUIView(context: Context) -> InkSelectionCanvas { InkSelectionCanvas() }
    func updateUIView(_ view: InkSelectionCanvas, context: Context) {
        view.configure(self)
    }
    static func dismantleUIView(_ view: InkSelectionCanvas, coordinator: ()) { view.endInput() }
}

@MainActor struct InkSelectionArtwork {
    let backdrop: UIImage
    let moving: UIImage
    let movingBounds: CGRect
    let pageBounds: CGRect
    let blendMode: CGBlendMode

    init?(page: NotePage, layer: InkLayer, indices: IndexSet, assets: URL,
          warmPaper: Bool, pixelsPerPoint: CGFloat) {
        guard !indices.isEmpty, let layerIndex = page.layers.firstIndex(where: { $0.id == layer.id }) else {
            return nil
        }
        let selected = layer.replacingSelection(indices, keepSelected: true)
        let pageBounds = page.canvas.rect
        let region = selected.inkBounds.insetBy(dx: -3, dy: -3).intersection(pageBounds)
        guard !region.isNull, !region.isEmpty else { return nil }

        var stationary = page
        stationary.layers[layerIndex] = layer.replacingSelection(indices, keepSelected: false)
        backdrop = PageRenderer.image(page: stationary.withoutTextBlocks, assets: assets, warm: warmPaper, scale: pixelsPerPoint)
        let format = UIGraphicsImageRendererFormat()
        format.scale = InkRasterResolution.scale(for: pageBounds.size, requested: pixelsPerPoint)
        format.opaque = false
        moving = UIGraphicsImageRenderer(size: region.size, format: format).image { renderer in
            let context = renderer.cgContext
            context.translateBy(x: -region.minX, y: -region.minY)
            PageRenderer.drawLayer(selected, in: context, rect: pageBounds)
        }
        self.pageBounds = pageBounds
        movingBounds = region
        blendMode = layer.isHighlighter ? .multiply : .normal
    }

    func draw(in context: CGContext, transform: CGAffineTransform) {
        backdrop.draw(in: pageBounds)
        context.saveGState()
        context.clip(to: pageBounds)
        context.concatenate(transform)
        moving.draw(in: movingBounds, blendMode: blendMode, alpha: 1)
        context.restoreGState()
    }
}

@MainActor final class InkSelectionCanvas: UIView {
    private static let clipboardType = "com.personal.still.ink-selection"
    private var input: InkSelectionSurface?
    private(set) var indices = IndexSet()
    private var pasteAnchor: CGPoint?
    private var pencil: UITouch?
    private var points: [CGPoint] = []
    private var outlinePath = CGMutablePath()
    private let outlineHalo = CAShapeLayer()
    private let outlineInk = CAShapeLayer()
    private var selection = CGRect.null
    private var preview = CGAffineTransform.identity
    private var widthScale: CGFloat = 1
    private var artwork: InkSelectionArtwork?
    private var committedPage: NotePage?
    private(set) var committedImage: UIImage?
    private var start = CGPoint.zero
    private lazy var history = CanvasHistoryTaps(in: self)
    private let options = UIStackView()
    private let cutButton = UIButton(type: .system)
    private let copyButton = UIButton(type: .system)
    private let mirrorButton = UIButton(type: .system)
    private let convertButton = UIButton(type: .system)
    private var recognitionPolygon: [CGPoint] = []
    private let pasteButton = UIButton(type: .system)

    private enum Gesture {
        case draw, move, rotate, resize(anchor: CGPoint, handle: CGPoint)
    }
    private var gesture = Gesture.draw

    init() {
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        isMultipleTouchEnabled = true
        contentMode = .redraw
        for stroke in [outlineHalo, outlineInk] {
            stroke.fillColor = nil
            stroke.lineCap = .round
            stroke.lineJoin = .round
            stroke.lineDashPattern = [8, 5]
            layer.addSublayer(stroke)
        }
        outlineHalo.strokeColor = UIColor.white.withAlphaComponent(0.9).cgColor
        outlineHalo.lineWidth = 5
        outlineInk.strokeColor = UIColor.systemBlue.cgColor
        outlineInk.lineWidth = 2.5
        accessibilityIdentifier = "ink-selection-canvas"
        options.axis = .horizontal
        options.distribution = .fillEqually
        options.backgroundColor = .secondarySystemBackground
        options.layer.cornerRadius = 12
        options.layer.borderWidth = 1
        options.layer.borderColor = UIColor.separator.cgColor
        configureButton(cutButton, symbol: "scissors", title: "Cut", action: #selector(cutInk))
        configureButton(copyButton, symbol: "doc.on.doc", title: "Copy", action: #selector(copyInk))
        configureButton(mirrorButton, symbol: "arrow.left.and.right", title: "Mirror", action: #selector(mirror))
        configureButton(convertButton, symbol: "text.viewfinder", title: "Convert selection to text", action: #selector(convertSelection))
        configureButton(pasteButton, symbol: "document.on.clipboard", title: "Paste", action: #selector(pasteInk))
        addSubview(options)
        options.isHidden = true
        history.perform = { [weak self] redo in
            guard let self, let input = self.input, self.claim() else { return }
            self.clearSelection()
            if redo { input.session.redo() } else { input.session.undo() }
        }
    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    private func configureButton(_ button: UIButton, symbol: String, title: String, action: Selector) {
        button.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 27)), for: .normal)
        button.accessibilityLabel = title
        button.addTarget(self, action: action, for: .touchUpInside)
        options.addArrangedSubview(button)
    }

    private var wasAreaErasing = false

    func configure(_ proposed: InkSelectionSurface) {
        guard let updated = proposed.resolved() else {
            endInput()
            clearSelection()
            input = nil
            committedPage = nil
            committedImage = nil
            isUserInteractionEnabled = false
            return
        }
        let areaErasing = updated.session.tool == .eraser && updated.session.areaErasing
        // Selection actions position their handles. A replaced layer invalidates them.
        if let previous = input, previous.hostID != updated.hostID || previous.pageID != updated.pageID
            || previous.layer != updated.layer || wasAreaErasing != areaErasing {
            endInput()
            clearSelection()
        }
        wasAreaErasing = areaErasing
        let paintedPage = updated.page.pageForDrawing
        if committedPage != paintedPage || input?.warmPaper != updated.warmPaper ||
            input?.pixelsPerPoint != updated.pixelsPerPoint || input?.assets != updated.assets {
            displayCommitted(paintedPage, input: updated)
        }
        input = updated
        isUserInteractionEnabled = updated.session.canReceiveInput(pageID: updated.pageID, hostID: updated.hostID)
            && !updated.session.readOnly && updated.layer.visible && !updated.layer.locked
        if !isUserInteractionEnabled {
            endInput()
            clearSelection()
        }
    }

    private func displayCommitted(_ page: NotePage, input: InkSelectionSurface) {
        committedPage = page
        committedImage = PageRenderer.image(page: page.withoutTextBlocks, assets: input.assets, warm: input.warmPaper, scale: input.pixelsPerPoint)
        setNeedsDisplay()
    }

    private func claim() -> Bool {
        guard let input, input.layer.visible, !input.layer.locked, !input.session.readOnly else { return false }
        return input.session.claim(pageID: input.pageID, hostID: input.hostID, layerID: input.layer.id)
    }

    private var corners: [CGPoint] {
        guard !selection.isNull else { return [] }
        return [CGPoint(x: selection.minX, y: selection.minY), CGPoint(x: selection.maxX, y: selection.minY),
                CGPoint(x: selection.maxX, y: selection.maxY), CGPoint(x: selection.minX, y: selection.maxY)]
    }
    private var rotationHandle: CGPoint { CGPoint(x: selection.midX, y: selection.minY - 34) }
    private var selectionCenter: CGPoint { CGPoint(x: selection.midX, y: selection.midY) }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        if preview != .identity, let artwork { artwork.draw(in: context, transform: preview) }
        else if let committedPage { committedImage?.draw(in: committedPage.canvas.rect) }
        let tint = UIColor.systemBlue
        context.setStrokeColor(tint.cgColor)
        context.setLineWidth(2.5)
        guard !selection.isNull else { return }
        if indices.isEmpty, !recognitionPolygon.isEmpty {
            context.addPath(InkRegion.path(recognitionPolygon))
            context.strokePath()
            return
        }
        context.saveGState()
        context.concatenate(preview)
        context.setFillColor(tint.withAlphaComponent(0.07).cgColor)
        context.fill(selection)
        context.stroke(selection)
        context.move(to: CGPoint(x: selection.midX, y: selection.minY))
        context.addLine(to: rotationHandle)
        context.strokePath()
        context.setFillColor(UIColor.systemBackground.cgColor)
        for corner in corners {
            let box = CGRect(x: corner.x - 7, y: corner.y - 7, width: 14, height: 14)
            context.fill(box)
            context.stroke(box)
        }
        let circle = CGRect(x: rotationHandle.x - 9, y: rotationHandle.y - 9, width: 18, height: 18)
        context.fillEllipse(in: circle)
        context.strokeEllipse(in: circle)
        context.restoreGState()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        outlineHalo.frame = bounds
        outlineInk.frame = bounds
        options.isHidden = pencil != nil || selection.isNull || !isUserInteractionEnabled
        guard !options.isHidden else { return }
        let width = min(bounds.width - 8, CGFloat(options.arrangedSubviews.filter { !$0.isHidden }.count) * 88)
        let height: CGFloat = 68
        let x = max(4, min(selection.midX - width/2, bounds.width - width - 4))
        let below = selection.maxY + 16
        let y = below + height <= bounds.height ? below : max(4, selection.minY - height - 46)
        options.frame = CGRect(x: x, y: y, width: width, height: height)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard pencil == nil, let touch = touches.first(where: { $0.type == .pencil }),
              begin(at: touch.paperLocation(in: self), touchType: touch.type) else { return }
        pencil = touch
    }

    @discardableResult
    func begin(at point: CGPoint, touchType: UITouch.TouchType) -> Bool {
        guard touchType == .pencil, isUserInteractionEnabled, let input, claim() else { return false }
        start = point
        gesture = .draw
        if !indices.isEmpty && !selection.isNull && !input.session.areaErasing {
            let nearest = corners.enumerated().min { distance($0.element, start) < distance($1.element, start) }
            if distance(start, rotationHandle) < 24 {
                gesture = .rotate
            } else if let nearest, distance(start, nearest.element) < 24 {
                gesture = .resize(anchor: corners[(nearest.offset + 2) % 4], handle: nearest.element)
            } else if selection.insetBy(dx: -8, dy: -8).contains(start) {
                gesture = .move
            }
        }
        if case .draw = gesture {
            clearSelection()
            points = [start]
            outlinePath = CGMutablePath()
            outlinePath.move(to: start)
            outlinePath.addLine(to: CGPoint(x: start.x + 0.01, y: start.y))
            displayOutline(outlinePath)
        }
        input.session.isWriting = true
        setNeedsLayout()
        setNeedsDisplay()
        return true
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let pencil, touches.contains(pencil) else { return }
        if case .draw = gesture {
            for sample in event?.coalescedTouches(for: pencil) ?? [pencil] {
                extendOutline(to: sample.paperLocation(in: self))
            }
            displayOutline(outlinePath)
        } else { update(at: pencil.paperLocation(in: self)) }
    }

    private func extendOutline(to point: CGPoint) {
        guard points.count < InkRegion.maxPoints - 1, let last = points.last,
              distance(last, point) >= 0.5 else { return }
        points.append(point)
        outlinePath.addLine(to: point)
    }

    private func displayOutline(_ path: CGPath?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let snapshot = path?.copy()
        outlineHalo.path = snapshot
        outlineInk.path = snapshot
        CATransaction.commit()
    }

    func update(at point: CGPoint) {
        switch gesture {
        case .draw:
            extendOutline(to: point)
            displayOutline(outlinePath)
            return
        case .move:
            preview = CGAffineTransform(translationX: point.x - start.x, y: point.y - start.y)
        case .rotate:
            let angle = atan2(point.y - selectionCenter.y, point.x - selectionCenter.x) - atan2(start.y - selectionCenter.y, start.x - selectionCenter.x)
            preview = around(selectionCenter, CGAffineTransform(rotationAngle: angle))
        case .resize(let anchor, let handle):
            let dx = handle.x - anchor.x, dy = handle.y - anchor.y
            let ratio = 1 + ((point.x - start.x)*dx + (point.y - start.y)*dy) / max(1, dx*dx + dy*dy)
            widthScale = max(0.12, min(8, ratio))
            preview = around(anchor, CGAffineTransform(scaleX: widthScale, y: widthScale))
        }
        if preview != .identity, artwork == nil, let input {
            artwork = InkSelectionArtwork(page: input.page, layer: input.layer, indices: indices,
                                          assets: input.assets, warmPaper: input.warmPaper,
                                          pixelsPerPoint: input.pixelsPerPoint)
        }
        setNeedsDisplay()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let pencil, touches.contains(pencil) else { return }
        if case .draw = gesture {
            for sample in event?.coalescedTouches(for: pencil) ?? [] {
                extendOutline(to: sample.paperLocation(in: self))
            }
        }
        finish(at: pencil.paperLocation(in: self))
    }

    func finish(at last: CGPoint) {
        guard let input else { return }
        update(at: last)
        defer { endInput() }
        if case .draw = gesture {
            if points.last != last { points.append(last) }
            let area = InkRegion.path(points)
            guard points.count >= 3, area.boundingBoxOfPath.width >= 4, area.boundingBoxOfPath.height >= 4 else {
                if !input.session.areaErasing && UIPasteboard.general.contains(pasteboardTypes: [Self.clipboardType]) {
                    pasteAnchor = last
                    selection = CGRect(x: last.x, y: last.y, width: 1, height: 1)
                    pasteButton.isHidden = false
                    convertButton.isHidden = true
                    cutButton.isHidden = true; copyButton.isHidden = true; mirrorButton.isHidden = true
                }
                return
            }
            // Prefer the current layer. If the user has not pinned a layer,
            // hit-test the others so old and newly drawn ink can both be picked.
            var target = input.layer
            var hits = target.strokeIndices(in: area)
            if hits.isEmpty && input.session.canChooseInkAutomatically(on: input.pageID) {
                for layer in input.page.layers.reversed() where layer.visible && !layer.locked && layer.id != target.id {
                    let found = layer.strokeIndices(in: area)
                    if !found.isEmpty {
                        var updated = input
                        updated.layer = layer
                        self.input = updated
                        input.session.rememberLayer(layer.id, pageID: input.pageID)
                        target = layer
                        hits = found
                        break
                    }
                }
            }
            if input.session.areaErasing {
                do { apply(try target.erasing(points), name: "Erase area") }
                catch { input.onError("This erase area could not be saved.") }
            } else {
                indices = hits
                recognitionPolygon = points
                if hits.isEmpty {
                    selection = area.boundingBoxOfPath
                    for item in options.arrangedSubviews { item.isHidden = item !== convertButton }
                } else {
                    updateBounds(for: target)
                }
            }
        } else if preview != .identity {
            let changed = input.layer.transforming(indices, by: preview, widthScale: widthScale)
            if apply(changed, name: "Transform selection") { recognitionPolygon = recognitionPolygon.map { $0.applying(preview) } }
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let pencil, touches.contains(pencil) else { return }
        endInput()
    }

    func endInput() {
        if pencil != nil || !points.isEmpty || preview != .identity { input?.session.isWriting = false }
        pencil = nil
        points = []
        displayOutline(nil)
        outlinePath = CGMutablePath()
        preview = .identity
        artwork = nil
        widthScale = 1
        setNeedsLayout()
        setNeedsDisplay()
    }

    private func around(_ origin: CGPoint, _ transform: CGAffineTransform) -> CGAffineTransform {
        CGAffineTransform(translationX: -origin.x, y: -origin.y)
            .concatenating(transform).concatenating(CGAffineTransform(translationX: origin.x, y: origin.y))
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x-b.x, a.y-b.y) }

    private func clearSelection() {
        indices = []
        recognitionPolygon = []
        selection = .null
        pasteAnchor = nil
        setNeedsLayout()
        setNeedsDisplay()
    }

    private func updateBounds(for layer: InkLayer) {
        guard !indices.isEmpty else { clearSelection(); return }
        let strokes = layer.editableStrokeBounds
        let ink = indices.reduce(CGRect.null) { result, index in
            strokes.indices.contains(index) ? result.union(strokes[index]) : result
        }
        selection = ink.isNull ? .null : ink.insetBy(dx: -10, dy: -10)
        cutButton.isHidden = false; copyButton.isHidden = false; mirrorButton.isHidden = false
        pasteButton.isHidden = true
        convertButton.isHidden = false
        setNeedsLayout()
        setNeedsDisplay()
    }

    @discardableResult
    private func apply(_ replacement: InkLayer, name: String) -> Bool {
        guard let input, input.layer != replacement, claim() else { return false }
        guard input.session.commitInk(pageID: input.pageID, before: input.layer, after: replacement,
                                      save: input.commitLayer), let saved = input.resolved() else {
            configure(input)
            input.onError("The layer changed or could not save this edit. Select the ink again.")
            return false
        }
        self.input = saved
        displayCommitted(saved.page.pageForDrawing, input: saved)
        updateBounds(for: saved.layer)
        return true
    }

    @objc private func copyInk() { _ = copySelection() }
    private func copySelection() -> Bool {
        guard let input, !indices.isEmpty, claim() else { return false }
        let copy = input.layer.replacingSelection(indices, keepSelected: true)
        guard let data = try? JSONEncoder().encode(copy), data.count <= 8*1024*1024 else {
            input.onError("Select fewer strokes to copy.")
            return false
        }
        UIPasteboard.general.setItems([[Self.clipboardType: data]], options: [.localOnly: true])
        return true
    }

    @objc func cutInk() {
        guard let input, copySelection() else { return }
        if apply(input.layer.replacingSelection(indices, keepSelected: false), name: "Cut ink") {
            clearSelection()
        }
    }

    @objc private func mirror() {
        guard let input, !indices.isEmpty else { return }
        let reflected = around(selectionCenter, CGAffineTransform(scaleX: -1, y: 1))
        if apply(input.layer.transforming(indices, by: reflected), name: "Mirror ink") {
            recognitionPolygon = recognitionPolygon.map { $0.applying(reflected) }
        }
    }

    @objc func convertSelection() {
        guard let input, let latest = input.resolved(), latest.layer == input.layer, !selection.isNull,
              !input.session.areaErasing, claim() else { return }
        let polygon = recognitionPolygon.isEmpty ? corners : recognitionPolygon
        input.session.selectionRecognition = SelectionRecognitionRequest(pageID: input.documentPageID ?? input.pageID,
                                                                         source: latest.page, polygon: polygon, layerID: latest.layer.id,
                                                                         indices: indices, placementID: input.placementID)
    }

    @objc func pasteInk() {
        guard let input, let anchor = pasteAnchor, anchor.x.isFinite, anchor.y.isFinite, claim(),
              let data = UIPasteboard.general.data(forPasteboardType: Self.clipboardType), data.count <= 8*1024*1024,
              let source = try? JSONDecoder().decode(InkLayer.self, from: data),
              (try? source.validateInk()) != nil else { return }
        let sourceBounds = source.inkBounds
        guard !sourceBounds.isNull, !sourceBounds.isInfinite,
              input.page.canvas.rect.contains(anchor) else { return }
        let offset = CGAffineTransform(translationX: anchor.x - sourceBounds.minX, y: anchor.y - sourceBounds.minY)
        let shifted = source.transforming(IndexSet(integersIn: 0..<source.editableStrokeBounds.count), by: offset)
        guard let combined = input.layer.appendingSelection(shifted) else {
            input.onError("Paste into a layer that uses the same ink type.")
            return
        }
        let first = input.layer.editableStrokeBounds.count
        let end = combined.editableStrokeBounds.count
        guard end > first, apply(combined, name: "Paste ink") else { return }
        pasteAnchor = nil
        indices = IndexSet(integersIn: first..<end)
        updateBounds(for: combined)
    }
}
