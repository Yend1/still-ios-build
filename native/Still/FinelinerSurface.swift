import SwiftUI
import UIKit

/// All page layers are composited against the same paper backdrop. The view
/// also accepts pressure-free input when a fineliner layer is selected.
struct FinelinerSurface: UIViewRepresentable {
    let page: NotePage
    let selected: UUID
    let hostID: UUID
    let assets: URL
    let warm: Bool
    var pixelsPerPoint: CGFloat = 2
    @ObservedObject var session: WritingSession
    let onChange: ([ReferenceFineliner.Stroke]) -> Void
    let onEnd: () -> Void
    let onError: (String) -> Void

    func makeUIView(context: Context) -> FinelinerCanvas { FinelinerCanvas() }
    func updateUIView(_ view: FinelinerCanvas, context: Context) {
        view.configure(page: page, selected: selected, hostID: hostID, assets: assets,
                       warm: warm, session: session,
                       onChange: onChange, onEnd: onEnd, onError: onError, pixelsPerPoint: pixelsPerPoint)
    }
    static func dismantleUIView(_ view: FinelinerCanvas, coordinator: ()) { view.cancelGesture() }
}

final class FinelinerCanvas: UIView {
    private let history = UndoManager()
    private lazy var historyTaps = CanvasHistoryTaps(in: self)
    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }
    override var undoManager: UndoManager? { history }
    private var identity = ""
    private var page = NotePage()
    private var selected = UUID()
    private let writingBackdrop = VectorWritingBackdrop()
    private var liveStroke: LiveVectorStroke?
    private let shapeHold = PencilShapeHold()
    private var layerOpacity: CGFloat = 1
    private var assets = FileManager.default.temporaryDirectory
    private var warm = true
    private var fineliners: [ReferenceFineliner.Stroke] = []
    private var selectedIDs = Set<UUID>()
    private var before: [ReferenceFineliner.Stroke] = []
    private var draft: [CGPoint] = []
    private var touch: UITouch?
    private var start = CGPoint.zero
    private var last = CGPoint.zero
    private var moving = false
    private var tool = InkTool.monoline
    private var color = ReferenceFineliner.RGB(red: 0, green: 0, blue: 0)
    private var strokeWidth: CGFloat = 20
    private var shaderDensity = 1.0
    private var eraserRadius: CGFloat = 12
    private weak var session: WritingSession?
    private var hostID = UUID()
    private var change: (([ReferenceFineliner.Stroke]) -> Void)?
    private var end: (() -> Void)?
    private var failure: ((String) -> Void)?
    private static let clipboardType = "com.personal.still.fineliners.v1"

    init() {
        super.init(frame: .zero)
        backgroundColor = .clear; isOpaque = false; isMultipleTouchEnabled = true
        contentMode = .redraw
        accessibilityLabel = "Vector ink layer. Draw, erase strokes, or lasso and move. Long press for selection actions."
        accessibilityIdentifier = "fineliner-canvas"
        isAccessibilityElement = true
    }
    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    func configure(page model: NotePage, selected: UUID, hostID: UUID, assets: URL,
                   warm: Bool, session: WritingSession,
                   onChange: @escaping ([ReferenceFineliner.Stroke]) -> Void, onEnd: @escaping () -> Void,
                   onError: @escaping (String) -> Void = { _ in }, pixelsPerPoint: CGFloat = 2) {
        let page = model.pageForDrawing
        let key = "\(page.id)-\(hostID)-\(selected)"
        let layer = page.layers.first { $0.id == selected }
        let scale = InkRasterResolution.scale(for: page.canvas.size, requested: pixelsPerPoint)
        let changed = self.page != page || self.selected != selected || self.assets != assets || self.warm != warm || contentScaleFactor != scale
        let toolChanged = tool != session.tool
        layerOpacity = layer?.opacity ?? 1
        let active = session.isActive(pageID: page.id, hostID: hostID)
        let enabled = session.canReceiveInput(pageID: page.id, hostID: hostID) && layer?.isFineliner == true && layer?.visible == true && layer?.locked == false
            && !session.readOnly && !session.isTurning && (session.tool.usesFinelinerLayer || [.eraser, .lasso].contains(session.tool))
        if key != identity || tool != session.tool || !enabled { cancelGesture() }
        if key != identity {
            history.removeAllActions(); selectedIDs.removeAll(); identity = key
            fineliners = layer?.fineliners ?? []
        } else if touch == nil, fineliners != (layer?.fineliners ?? []) {
            // A replacement from restore or another editor must not inherit an
            // undo chain capable of overwriting that replacement.
            fineliners = layer?.fineliners ?? []; history.removeAllActions()
            selectedIDs.formIntersection(Set(fineliners.map(\.id)))
        }
        self.page = page; self.selected = selected; self.session = session; self.hostID = hostID
        historyTaps.perform = { [weak self, weak session] redo in
            guard let self, let session, self.isUserInteractionEnabled, !session.readOnly else { return }
            self.cancelGesture()
            guard session.claim(pageID: page.id,hostID: hostID,layerID: selected) else { return }
            if redo { session.redo() } else { session.undo() }
        }
        let owner = session.inputOwner(hostID)
        owner.fineliners = self; owner.finelinerLayerID = layer?.isFineliner == true ? selected : nil
        self.assets = assets; self.warm = warm
        self.change = onChange; self.end = onEnd
        self.failure = onError
        tool = session.tool
        if tool != .lasso { selectedIDs.removeAll() }
        let hex = UInt64(session.color.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0xBEEAFE
        color = .init(red: Double((hex >> 16) & 255)/255, green: Double((hex >> 8) & 255)/255, blue: Double(hex & 255)/255)
        strokeWidth = CGFloat(tool.nominalWidth(for: session.width))
        shaderDensity = session.density
        eraserRadius = CGFloat(InkTool.eraser.nominalWidth(for: session.width) / 2)
        contentScaleFactor = scale
        if changed { writingBackdrop.invalidate() }
        isUserInteractionEnabled = enabled
        isAccessibilityElement = layer?.isFineliner == true
        refreshStrokeCount()
        if active {
            session.activeLayerWritable = layer?.visible == true && layer?.locked == false
            if layer?.isFineliner == true { session.canvas = nil; session.highlightCanvas = nil; session.finelinerCanvas = self }
            else if session.finelinerCanvas === self { session.finelinerCanvas = nil }
        }
        if changed || toolChanged { setNeedsDisplay() }
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        if let liveStroke {
            writingBackdrop.prepare(page: page, selected: selected, assets: assets, warm: warm, scale: contentScaleFactor)
            writingBackdrop.draw(page: page, in: context) { liveStroke.draw(in: context, opacity: layerOpacity) }
            return
        }
        let layers = page.layers.map { original in
            var layer = original
            if layer.id == selected && layer.isFineliner {
                layer.fineliners = fineliners
            }
            return layer
        }
        var current = page; current.layers = layers
        if touch == nil && tool.usesFinelinerLayer {
            writingBackdrop.prepare(page: current, selected: selected, assets: assets, warm: warm, scale: contentScaleFactor)
        }
        if touch == nil && tool.usesFinelinerLayer && writingBackdrop.containsWholePage {
            writingBackdrop.draw(page: current, in: context) {}
        } else {
            PageRenderer.draw(page: current.withoutTextBlocks, assets: assets, in: context, warm: warm)
        }
        if tool == .eraser, touch != nil {
            InkRegion.drawEraserCursor(in: context, center: last, radius: eraserRadius)
        }
        if isUserInteractionEnabled && tool == .lasso {
            context.saveGState(); defer { context.restoreGState() }
            context.setStrokeColor(UIColor.systemBlue.cgColor); context.setLineWidth(1.5)
            context.setLineDash(phase: 0, lengths: [5,4])
            if !draft.isEmpty { context.addLines(between: draft); context.strokePath() }
            if let bounds = selectionBounds { context.stroke(bounds.insetBy(dx: -3, dy: -3)) }
        }
    }

    private var selectionBounds: CGRect? {
        let selected = fineliners.filter { selectedIDs.contains($0.id) }
        return selected.isEmpty ? nil : selected.reduce(CGRect.null) { $0.union($1.bounds) }
    }

    private func draftStroke() -> ReferenceFineliner.Stroke? {
        guard !draft.isEmpty, tool.usesFinelinerLayer else { return nil }
        if tool == .shader {
            return liveStroke?.shader?.stroke()
        }
        return ReferenceFineliner.Stroke(points: draft, width: strokeWidth, color: color)
    }

    private func refreshStrokeCount() {
        let containsShader = tool == .shader || fineliners.contains { $0.darkenOpacity != nil }
        accessibilityValue = "\(fineliners.count) \(containsShader ? "ink" : "fineliner") strokes"
    }
    private func makeLiveStroke(at start: CGPoint) -> LiveVectorStroke {
        let ink = UIColor(red: color.red, green: color.green, blue: color.blue, alpha: 1)
        let shader = tool == .shader ? ShaderInk(start: start, width: strokeWidth, color: color, density: shaderDensity) : nil
        return LiveVectorStroke(tool: tool, start: start, width: strokeWidth, color: ink, shader: shader)
    }

    private func previewShape(_ points: [CGPoint]) {
        guard let old = liveStroke, let first = points.first, points != draft else { return }
        let replacement = makeLiveStroke(at: first)
        for point in points.dropFirst() { replacement.append(point) }
        draft = points
        liveStroke = replacement
        setNeedsDisplay(old.repaintBounds.union(replacement.repaintBounds).intersection(bounds))
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard isUserInteractionEnabled else { return }
        guard touch == nil, let input = touches.first(where: { $0.type == .pencil }) else { return }
        guard session?.claim(pageID: page.id, hostID: hostID, layerID: selected) == true else { return }
        touch = input; before = fineliners; start = input.paperLocation(in: self); last = start
        draft = []; moving = tool == .lasso && selectionBounds?.insetBy(dx: -12,dy: -12).contains(start) == true
        session?.isWriting = true
        if tool.usesFinelinerLayer || (tool == .lasso && !moving) { draft = [start] }
        if tool.usesFinelinerLayer {
            liveStroke = makeLiveStroke(at: start)
            shapeHold.begin(at: start, in: self) { [weak self] points in
                self?.previewShape(points)
            }
        }
        if tool == .eraser { erase(from: start, to: start) }
        refreshGesture()
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let input = touch, touches.contains(input) else { return }
        if shapeHold.isSnapped {
            shapeHold.move(to: input.paperLocation(in: self))
            return
        }
        for sample in event?.coalescedTouches(for: input) ?? [input] {
            guard touch != nil else { break }
            let point = sample.paperLocation(in: self)
            if liveStroke != nil { shapeHold.move(to: point) }
            update(at: point)
        }
        refreshGesture()
    }
    private func refreshGesture() {
        if let liveStroke {
            let update = liveStroke.takeDirtyBounds().intersection(bounds)
            if !update.isEmpty && !update.isNull { setNeedsDisplay(update) }
        } else { setNeedsDisplay() }
    }
    private func update(at point: CGPoint, isFinal: Bool = false) {
        guard point.x.isFinite, point.y.isFinite else { return }
        if tool == .eraser { erase(from: last, to: point) }
        else if moving {
            let delta = CGSize(width: point.x-start.x, height: point.y-start.y)
            let moved = before.map { selectedIDs.contains($0.id) ? $0.moved(by: delta) : $0 }
            if moved.allSatisfy(\.isValid) { fineliners = moved }
        } else {
            let count = draft.count
            guard StrokeSampling.append(point, to: &draft, isFinal: isFinal) else {
                cancelGesture(); failure?("This stroke is too long to save safely. Lift the Pencil and draw it in smaller strokes."); return
            }
            if draft.count > count { liveStroke?.append(point) }
        }
        last = point
    }
    private func erase(from a: CGPoint, to b: CGPoint) {
        let footprint = InkRegion.eraserFootprint(from: a, to: b, radius: eraserRadius)
        do { fineliners = try InkRegion.erased(fineliners, polygon: footprint, mergeAdjacent: true) }
        catch {
            cancelGesture()
            failure?("This erase gesture exceeded the editing limit for this layer.")
        }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let input = touch, touches.contains(input) else { return }
        if liveStroke != nil && !shapeHold.isSnapped {
            for sample in event?.coalescedTouches(for: input) ?? [] where touch != nil {
                update(at: sample.paperLocation(in: self))
            }
        }
        let tip = input.paperLocation(in: self)
        if let shape = shapeHold.finish(at: tip) { previewShape(shape) }
        else { update(at: tip, isFinal: true) }
        finishContact()
    }
    private func finishContact() {
        guard touch != nil else { return }
        if tool.usesFinelinerLayer {
            if let new = draftStroke(), new.isValid { fineliners.append(new) }
            else if tool == .shader && draft.count > 1 { failure?("This Shader stroke could not be saved.") }
        } else if tool == .lasso && !moving {
            select(enclosedBy: draft)
        }
        let replacement = fineliners, previous = before
        touch = nil; draft = []; before = []; liveStroke = nil; session?.isWriting = false
        fineliners = previous
        replace(with: replacement, action: tool == .eraser ? "Erase stroke" : (moving ? "Move ink" : tool.title))
        setNeedsDisplay()
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch, touches.contains(touch) else { return }
        if let shape = shapeHold.finish() {
            previewShape(shape)
            finishContact()
        } else { cancelGesture() }
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { cancelGesture() }
    }

    func cancelGesture() {
        shapeHold.cancel()
        if touch != nil { fineliners = before; session?.isWriting = false }
        touch = nil; before = []; draft = []; liveStroke = nil; moving = false; setNeedsDisplay()
    }
    func replace(with replacement: [ReferenceFineliner.Stroke], action: String) {
        guard isUserInteractionEnabled, replacement != fineliners,
              session?.canReceiveInput(pageID: page.id, hostID: hostID) == true,
              session?.readOnly == false else { return }
        let layer = InkLayer(fineliners: replacement)
        do { try layer.validateInk() }
        catch { failure?("The ink edit could not be saved. Your previous strokes are unchanged."); return }
        let previous = fineliners
        history.registerUndo(withTarget: self) { $0.replace(with: previous, action: action) }
        history.setActionName(action)
        fineliners = replacement; selectedIDs.formIntersection(Set(fineliners.map(\.id)))
        if let index = page.layers.firstIndex(where: { $0.id == selected }) {
            page.layers[index].fineliners = replacement
        }
        writingBackdrop.invalidate()
        refreshStrokeCount()
        change?(replacement); end?(); setNeedsDisplay()
    }

    func select(enclosedBy polygon: [CGPoint]) {
        guard isUserInteractionEnabled else { return }
        let area = InkRegion.path(polygon)
        selectedIDs = Set(fineliners.filter { stroke in
            if let path = stroke.filledPath {
                return InkRegion.excluding(stroke.eraseMasks ?? [], from: path).intersects(area, using: .evenOdd)
            }
            return HighlighterSelection.enclosed(stroke, by: polygon)
        }.map(\.id))
        setNeedsDisplay()
    }
    @discardableResult func copySelection() -> Bool {
        guard isUserInteractionEnabled, let data = try? JSONEncoder().encode(fineliners.filter { selectedIDs.contains($0.id) }), data.count <= 8*1024*1024 else {
            failure?("This selection is too large to copy at once. Select fewer strokes."); return false
        }
        UIPasteboard.general.setItems([[Self.clipboardType: data]], options: [.localOnly: true])
        return true
    }
    func deleteSelection() {
        guard isUserInteractionEnabled else { return }
        replace(with: fineliners.filter { !selectedIDs.contains($0.id) }, action: "Delete fineliners")
    }
    func duplicateSelection() {
        guard isUserInteractionEnabled else { return }
        let copies = fineliners.filter { selectedIDs.contains($0.id) }.map { source -> ReferenceFineliner.Stroke in
            var copy = source.moved(by: CGSize(width: 20, height: 20))
            copy.id = UUID(); copy.originalPaintOrder = nil
            return copy
        }
        replace(with: fineliners + copies, action: "Duplicate fineliners"); selectedIDs = Set(copies.map(\.id))
    }
    func pasteSelection(at point: CGPoint) {
        guard isUserInteractionEnabled,
              let data = UIPasteboard.general.data(forPasteboardType: Self.clipboardType), data.count <= 8*1024*1024,
              let original = try? JSONDecoder().decode([ReferenceFineliner.Stroke].self, from: data), !original.isEmpty,
              (try? InkLayer(fineliners: original).validateInk()) != nil else { return }
        let bounds = original.reduce(CGRect.null) { $0.union($1.bounds) }
        let copies = original.map { source -> ReferenceFineliner.Stroke in
            var copy = source.moved(by: CGSize(width: point.x - bounds.minX, height: point.y - bounds.minY))
            copy.id = UUID(); copy.originalPaintOrder = nil
            return copy
        }
        replace(with: fineliners + copies, action: "Paste fineliners"); selectedIDs = Set(copies.map(\.id))
    }
    func resizeSelection(_ factor: CGFloat) {
        guard isUserInteractionEnabled, let bounds = selectionBounds else { return }
        let center = CGPoint(x: bounds.midX,y: bounds.midY)
        replace(with: fineliners.map { selectedIDs.contains($0.id) ? $0.scaled(by: factor, around: center) : $0 }, action: "Resize fineliners")
    }
}
