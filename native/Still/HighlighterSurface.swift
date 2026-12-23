import SwiftUI
import UIKit

/// All page layers are composited against the same paper backdrop. The view
/// also accepts pressure-free input when a highlight layer is selected.
struct HighlighterSurface: UIViewRepresentable {
    let page: NotePage
    let selected: UUID
    let hostID: UUID
    let assets: URL
    let warm: Bool
    var pixelsPerPoint: CGFloat = 2
    @ObservedObject var session: WritingSession
    let onChange: ([HighlighterStroke]) -> Void
    let onEnd: () -> Void
    let onError: (String) -> Void

    func makeUIView(context: Context) -> HighlighterCanvas { HighlighterCanvas() }
    func updateUIView(_ view: HighlighterCanvas, context: Context) {
        view.configure(page: page, selected: selected, hostID: hostID, assets: assets,
                       warm: warm, session: session,
                       onChange: onChange, onEnd: onEnd, onError: onError, pixelsPerPoint: pixelsPerPoint)
    }
    static func dismantleUIView(_ view: HighlighterCanvas, coordinator: ()) { view.cancelGesture() }
}

final class HighlighterCanvas: UIView {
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
    private var highlights: [HighlighterStroke] = []
    private var selectedIDs = Set<UUID>()
    private var before: [HighlighterStroke] = []
    private var draft: [CGPoint] = []
    private var touch: UITouch?
    private var start = CGPoint.zero
    private var last = CGPoint.zero
    private var moving = false
    private var tool = InkTool.highlighter
    private var color = ReferenceHighlighter.RGB(red: 190, green: 234, blue: 254)
    private var strokeWidth: CGFloat = 20
    private var eraserRadius: CGFloat = 12
    private weak var session: WritingSession?
    private var hostID = UUID()
    private var change: (([HighlighterStroke]) -> Void)?
    private var end: (() -> Void)?
    private var failure: ((String) -> Void)?

    init() {
        super.init(frame: .zero)
        backgroundColor = .clear; isOpaque = false; isMultipleTouchEnabled = true
        contentMode = .redraw
        accessibilityLabel = "Highlight layer. Draw, erase strokes, or lasso and move. Long press for selection actions."
        accessibilityIdentifier = "highlight-canvas"
        isAccessibilityElement = true
    }
    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    func configure(page model: NotePage, selected: UUID, hostID: UUID, assets: URL,
                   warm: Bool, session: WritingSession,
                   onChange: @escaping ([HighlighterStroke]) -> Void, onEnd: @escaping () -> Void,
                   onError: @escaping (String) -> Void = { _ in }, pixelsPerPoint: CGFloat = 2) {
        let page = model.pageForDrawing
        let key = "\(page.id)-\(hostID)-\(selected)"
        let layer = page.layers.first { $0.id == selected }
        let scale = InkRasterResolution.scale(for: page.canvas.size, requested: pixelsPerPoint)
        let changed = self.page != page || self.selected != selected || self.assets != assets || self.warm != warm || contentScaleFactor != scale
        let toolChanged = tool != session.tool
        layerOpacity = layer?.opacity ?? 1
        let active = session.isActive(pageID: page.id, hostID: hostID)
        let enabled = session.canReceiveInput(pageID: page.id, hostID: hostID) && layer?.isHighlighter == true && layer?.visible == true && layer?.locked == false
            && !session.readOnly && !session.isTurning && [.highlighter, .eraser, .lasso].contains(session.tool)
        if key != identity || tool != session.tool || !enabled { cancelGesture() }
        if key != identity {
            history.removeAllActions(); selectedIDs.removeAll(); identity = key
            highlights = layer?.highlights ?? []
        } else if touch == nil, highlights != (layer?.highlights ?? []) {
            // A replacement from restore or another editor must not inherit an
            // undo chain capable of overwriting that replacement.
            highlights = layer?.highlights ?? []; history.removeAllActions()
            selectedIDs.formIntersection(Set(highlights.map(\.id)))
        }
        self.page = page; self.selected = selected; self.session = session; self.hostID = hostID
        historyTaps.perform = { [weak self, weak session] redo in
            guard let self, let session, self.isUserInteractionEnabled, !session.readOnly else { return }
            self.cancelGesture()
            guard session.claim(pageID: page.id,hostID: hostID,layerID: selected) else { return }
            if redo { session.redo() } else { session.undo() }
        }
        let owner = session.inputOwner(hostID)
        owner.highlights = self; owner.highlightLayerID = layer?.isHighlighter == true ? selected : nil
        self.assets = assets; self.warm = warm
        self.change = onChange; self.end = onEnd
        self.failure = onError
        tool = session.tool
        if tool != .lasso { selectedIDs.removeAll() }
        let hex = UInt64(session.color.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0xBEEAFE
        color = .init(red: UInt8((hex >> 16) & 255), green: UInt8((hex >> 8) & 255), blue: UInt8(hex & 255))
        strokeWidth = CGFloat(InkTool.highlighter.nominalWidth(for: session.width))
        eraserRadius = CGFloat(InkTool.eraser.nominalWidth(for: session.width) / 2)
        contentScaleFactor = scale
        if changed { writingBackdrop.invalidate() }
        isUserInteractionEnabled = enabled
        isAccessibilityElement = layer?.isHighlighter == true
        accessibilityValue = "\(layer?.highlights?.count ?? 0) highlight strokes"
        if active {
            session.activeLayerWritable = layer?.visible == true && layer?.locked == false
            if layer?.isHighlighter == true { session.canvas = nil; session.finelinerCanvas = nil; session.highlightCanvas = self }
            else if session.highlightCanvas === self { session.highlightCanvas = nil }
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
            if layer.id == selected && layer.isHighlighter {
                layer.highlights = highlights
            }
            return layer
        }
        var current = page; current.layers = layers
        if touch == nil && tool == .highlighter {
            writingBackdrop.prepare(page: current, selected: selected, assets: assets, warm: warm, scale: contentScaleFactor)
        }
        if touch == nil && tool == .highlighter && writingBackdrop.containsWholePage {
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
        let selected = highlights.filter { selectedIDs.contains($0.id) }
        return selected.isEmpty ? nil : selected.reduce(CGRect.null) { $0.union($1.bounds) }
    }
    private func makeLiveStroke(at start: CGPoint) -> LiveVectorStroke {
        let ink = UIColor(red: CGFloat(color.red) / 255, green: CGFloat(color.green) / 255, blue: CGFloat(color.blue) / 255, alpha: 1)
        return LiveVectorStroke(tool: tool, start: start, width: strokeWidth, color: ink)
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
        touch = input; before = highlights; start = input.paperLocation(in: self); last = start
        draft = []; moving = tool == .lasso && selectionBounds?.insetBy(dx: -12,dy: -12).contains(start) == true
        session?.isWriting = true
        if tool == .highlighter || (tool == .lasso && !moving) { draft = [start] }
        if tool == .highlighter {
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
            if moved.allSatisfy(\.isValid) { highlights = moved }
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
        do { highlights = try InkRegion.erased(highlights, polygon: footprint, mergeAdjacent: true) }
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
        if tool == .highlighter, !draft.isEmpty {
            let new = HighlighterStroke(points: LiveVectorStroke.highlightPoints(draft, width: strokeWidth), width: strokeWidth, color: color)
            if new.isValid { highlights.append(new) }
        } else if tool == .lasso && !moving {
            selectedIDs = Set(highlights.filter { HighlighterSelection.enclosed($0, by: draft) }.map(\.id))
        }
        let replacement = highlights, previous = before
        touch = nil; draft = []; before = []; liveStroke = nil; session?.isWriting = false
        highlights = previous
        replace(with: replacement, action: tool == .eraser ? "Erase highlights" : (moving ? "Move highlights" : "Highlight"))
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
        if touch != nil { highlights = before; session?.isWriting = false }
        touch = nil; before = []; draft = []; liveStroke = nil; moving = false; setNeedsDisplay()
    }
    func replace(with replacement: [HighlighterStroke], action: String) {
        guard isUserInteractionEnabled, replacement != highlights,
              session?.canReceiveInput(pageID: page.id, hostID: hostID) == true,
              session?.readOnly == false else { return }
        let layer = InkLayer(highlights: replacement)
        do { try layer.validateInk() }
        catch { failure?("The highlight edit could not be saved. Your previous strokes are unchanged."); return }
        let previous = highlights
        history.registerUndo(withTarget: self) { $0.replace(with: previous, action: action) }
        history.setActionName(action)
        highlights = replacement; selectedIDs.formIntersection(Set(highlights.map(\.id)))
        if let index = page.layers.firstIndex(where: { $0.id == selected }) {
            page.layers[index].highlights = replacement
        }
        writingBackdrop.invalidate()
        accessibilityValue = "\(highlights.count) highlight strokes"
        change?(replacement); end?(); setNeedsDisplay()
    }
}
