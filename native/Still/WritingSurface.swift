import SwiftUI
import Combine
import PencilKit
import UIKit.UIGestureRecognizerSubclass

@MainActor final class PageInputOwner {
    var commitMeasuredPaper: (() -> Void)?
    weak var ink: PKCanvasView?
    weak var highlights: HighlighterCanvas?
    weak var fineliners: FinelinerCanvas?
    var inkLayerID: UUID?
    var highlightLayerID: UUID?
    var finelinerLayerID: UUID?
}

@MainActor final class WritingSession: ObservableObject {
    @Published var tool: InkTool = .pen {
        didSet {
            guard oldValue != tool else { return }
            pencilGesture = nil
            if oldValue == .highlighter && tool != .highlighter { highlightColor = color; color = inkColor }
            else if oldValue != .highlighter && tool == .highlighter { inkColor = color; color = highlightColor }
            applyRememberedWidth()
            applyRememberedDensity()
            rememberToolSelection()
        }
    }
    private var inkColor = "#292B27"
    private var highlightColor = "#BEEAFE"
    @Published var color = "#292B27" {
        didSet { if color != oldValue { rememberToolSelection() } }
    }
    @Published var areaErasing = false
    @Published private var currentWidth: Double = InkTool.pen.widthSetting(for: .medium)
    private var rememberedWidths: [String: Double] = [:]
    @Published private var calibratedWidths: [String: ToolWidthPresets] = [:]
    @Published private var currentDensity: Double = 1
    private var rememberedDensities: [String: Double] = [:]
    private weak var toolSettingsStore: NotebookStore?
    private var isCover = false
    private var tracksToolSelection = false
    @Published private(set) var coverWidthPreset: ToolSizePreset = .thick
    var width: Double {
        get { currentWidth }
        set {
            guard newValue.isFinite, tool != .lasso, !isWriting else { return }
            let value = InkTool.validWidthSetting(newValue)
            if isCover && tool.isWritingPen {
                chooseCoverWidth(tool.widthPresets(from: calibratedWidths).nearest(to: value, tool: tool))
                return
            }
            guard currentWidth != value else { return }
            currentWidth = value; rememberedWidths[tool.rawValue] = value
            if !isCover { toolSettingsStore?.rememberToolWidth(tool, value: value) }
        }
    }
    var nominalWidth: Double {
        get { tool.nominalWidth(for: width) }
        set { width = newValue / tool.widthMultiplier }
    }
    var widthDescription: String { nominalWidth.formatted(.number.precision(.fractionLength(0...2))) + " pt" }
    var density: Double {
        get { currentDensity }
        set {
            guard tool.supportsInkDensity, newValue.isFinite, !isWriting, !isTurning else { return }
            let value = InkTool.validDensitySetting(newValue)
            guard currentDensity != value else { return }
            currentDensity = value; rememberedDensities[tool.rawValue] = value
            toolSettingsStore?.rememberToolDensity(tool, value: value)
        }
    }
    var densityDescription: String { density.formatted(.percent.precision(.fractionLength(0))) }
    var inkingColor: UIColor { UIColor(hex: color).withAlphaComponent(tool.supportsInkDensity ? CGFloat(density) : 1) }
    func connectToolSettings(_ store: NotebookStore, cover: Bool = false) {
        isCover = cover
        if cover { coverWidthPreset = store.library.preferences.coverWidthPreset ?? .thick }
        toolSettingsStore = store; refreshWidthPresets(store.library.preferences.toolWidthPresets)
        refreshToolSettings(store.library.preferences.toolWidths)
        refreshDensitySettings(store.library.preferences.toolDensities)
    }
    init() {}

    convenience init(stickyPad store: NotebookStore, fallback: InkTool) {
        self.init()
        connectToolSettings(store, cover: true)
        restoreTool(fallback: fallback)
    }

    func restoreTool(fallback: InkTool) {
        tracksToolSelection = false
        let preferences = toolSettingsStore?.library.preferences
        let sticky = isCover ? preferences?.stickyTools : nil
        let saved = sticky?.writingInk.flatMap { $0.pen == nil ? nil : $0 } ?? preferences?.lastNotebookPen
        tool = saved?.pen ?? (fallback.isWritingPen ? fallback : .pen)
        if saved?.pen == tool, let color = saved?.usableColor { self.color = color }
        if let name = sticky?.auxiliaryTool, let auxiliary = InkTool(rawValue: name), !auxiliary.isWritingPen {
            tool = auxiliary
        }
        tracksToolSelection = true
    }

    private func rememberToolSelection() {
        guard tracksToolSelection else { return }
        if isCover { toolSettingsStore?.rememberStickyTool(tool, color: color) }
        else { toolSettingsStore?.rememberNotebookPen(tool, color: color) }
    }

    func chooseCoverWidth(_ preset: ToolSizePreset) {
        guard isCover, !isWriting, !isTurning else { return }
        if coverWidthPreset != preset { coverWidthPreset = preset }
        toolSettingsStore?.rememberCoverWidth(preset)
        applyRememberedWidth()
    }

    func refreshWidthPresets(_ values: [String: ToolWidthPresets]?) {
        calibratedWidths = values ?? [:]
        if isCover && !isWriting { applyRememberedWidth() }
    }
    func widthSetting(for preset: ToolSizePreset) -> Double {
        tool.widthPresets(from: calibratedWidths)[preset]
    }
    func selectWidthPreset(_ preset: ToolSizePreset) {
        if isCover && tool.isWritingPen { chooseCoverWidth(preset) }
        else { width = widthSetting(for: preset) }
    }
    var selectedWidthPreset: ToolSizePreset {
        if isCover && tool.isWritingPen { return coverWidthPreset }
        return tool.widthPresets(from: calibratedWidths).nearest(to: width,tool: tool)
    }
    func refreshToolSettings(_ values: [String: Double]?) {
        rememberedWidths = values ?? [:]
        if !isWriting { applyRememberedWidth() }
    }
    private func applyRememberedWidth() {
        let setting = isCover && tool.isWritingPen ? widthSetting(for: coverWidthPreset) :
            rememberedWidths[tool.rawValue] ?? tool.initialWidthSetting(from: calibratedWidths)
        let value = InkTool.validWidthSetting(setting)
        if currentWidth != value { currentWidth = value }
    }
    func refreshDensitySettings(_ values: [String: Double]?) {
        rememberedDensities = values ?? [:]
        if !isWriting && !isTurning { applyRememberedDensity() }
    }
    private func applyRememberedDensity() {
        let value = tool.supportsInkDensity ? InkTool.validDensitySetting(rememberedDensities[tool.rawValue] ?? 1) : 1
        if currentDensity != value { currentDensity = value }
    }
    @Published var layerID: UUID? {
        didSet { if let page = activePageID, let layerID, pageLayers[page] != layerID { pageLayers[page] = layerID } }
    }
    @Published private(set) var pageLayers: [UUID: UUID] = [:]
    @Published var focus = false
    @Published var readOnly = false
    @Published var requestedPageID: UUID?
    @Published private(set) var requestedNotebookDestination: PageLinkRequest?

    func followPageLink(from pageID: UUID, to destination: NotebookDestination) {
        requestedNotebookDestination = PageLinkRequest(sourcePageID: pageID, destination: destination)
    }

    func finishPageLinkRequest() { requestedNotebookDestination = nil }
    @Published var requestedQuickNoteID: UUID?
    @Published var selectedTextBlockID: UUID?
    @Published var selectionRecognition: SelectionRecognitionRequest?
    @Published var stickyShelf: StickyShelfState = .closed
    @Published var pageLinkPlacement: PageLinkPlacement?
    @Published var transcriptPlacement: TranscriptPlacement?
    @Published var pendingAttachment: PendingPageAttachment?
    var placingOnPage: Bool { pendingAttachment != nil || pageLinkPlacement != nil || transcriptPlacement != nil }
    @Published var isWriting = false { didSet {
        traceInputState("writing")
        if !isWriting { applyRememberedWidth(); if !isTurning { applyRememberedDensity() } }
    } }
    @Published var isTurning = false { didSet {
        traceInputState("turning")
        if !isTurning && !isWriting { applyRememberedDensity() }
    } }
    var inputAccessibilityValue: String {
        isWriting ? "Writing" : isTurning ? "Turning page" : ""
    }
    #if DEBUG && targetEnvironment(simulator)
    private var coverInputTrace: [String] = []
    fileprivate weak var coverTraceProbe: UIView?
    #endif
    fileprivate func recordCoverInput(_ event: String) {
        #if DEBUG && targetEnvironment(simulator)
        guard ProcessInfo.processInfo.arguments.contains("--focused-closed-sticky-tests") else { return }
        // Observing this diagnostic as SwiftUI state would rebuild a native
        // toolbar menu during an ordinary tap, even when the gesture refused it.
        coverInputTrace = Array((coverInputTrace + [event]).suffix(12))
        coverTraceProbe?.accessibilityValue = coverInputTrace.joined(separator: " / ")
        #endif
    }
    func recordInputEvent(_ event: String) {
    }
    private func traceInputState(_ cause: String) {
        recordInputEvent("\(cause) writing=\(isWriting) turning=\(isTurning)")
    }
    @Published var activePageID: UUID?
    @Published var activeHostID: UUID?
    var spreadHosts: [UUID: UUID] = [:]
    private var inputs: [UUID: PageInputOwner] = [:]
    func inputOwner(_ host: UUID) -> PageInputOwner {
        if let owner = inputs[host] { return owner }
        let owner = PageInputOwner(); inputs[host] = owner; return owner
    }
    weak var canvas: PKCanvasView? { didSet { observeCanvasHistory() } }
    weak var highlightCanvas: HighlighterCanvas? { didSet { observeCanvasHistory() } }
    weak var finelinerCanvas: FinelinerCanvas? { didSet { observeCanvasHistory() } }
    var activeLayerWritable = true { didSet { if activeLayerWritable != oldValue { notifyHistoryChange() } } }
    func isActive(pageID: UUID, hostID: UUID) -> Bool { activePageID == pageID && activeHostID == hostID }
    func canReceiveInput(pageID: UUID, hostID: UUID) -> Bool {
        let visible = isActive(pageID: pageID, hostID: hostID) || spreadHosts[hostID] == pageID
        return visible && !isTurning && (!isWriting || isActive(pageID: pageID, hostID: hostID))
    }
    func selectedLayer(in page: NotePage) -> InkLayer? {
        let remembered = activePageID == page.id ? layerID ?? pageLayers[page.id] : pageLayers[page.id]
        let current = page.layers.first { $0.id == remembered }
            ?? page.layers.last { $0.visible && !$0.locked && $0.accepts(tool) }
            ?? page.layers.last { $0.visible && !$0.locked }
            ?? page.layers.last
        guard tool == .eraser || tool == .lasso, let current, current.belowText != true,
              userSelectedLayers[page.id] != current.id,
              page.layers.contains(where: { $0.belowText == true }), current.isEmpty else { return current }
        let originals = page.layers.filter { $0.belowText == true && $0.visible && !$0.locked && !$0.isEmpty }
        return originals.count == 1 ? originals[0] : current
    }
    func rememberLayer(_ id: UUID, pageID: UUID) {
        if pageLayers[pageID] != id { pageLayers[pageID] = id }
        if activePageID == pageID && layerID != id { layerID = id }
    }
    @discardableResult func claim(pageID: UUID, hostID: UUID, layerID: UUID) -> Bool {
        guard canReceiveInput(pageID: pageID, hostID: hostID) else { return false }
        let owner = inputOwner(hostID)
        owner.commitMeasuredPaper?()
        if !isActive(pageID: pageID, hostID: hostID) {
            canvas?.resignFirstResponder(); canvas = nil; highlightCanvas = nil; finelinerCanvas = nil
        }
        if activePageID != pageID { activePageID = pageID }
        if activeHostID != hostID { activeHostID = hostID }
        rememberLayer(layerID, pageID: pageID)
        canvas = owner.inkLayerID == layerID ? owner.ink : nil
        highlightCanvas = owner.highlightLayerID == layerID ? owner.highlights : nil
        finelinerCanvas = owner.finelinerLayerID == layerID ? owner.fineliners : nil
        activeLayerWritable = true
        return true
    }
    // The editor can replace a canvas when switching between original vector ink
    // and PencilKit. Keep reversible edits with the page that owns the marks.
    private struct InkEdit {
        let before: InkLayer
        var after: InkLayer
        let gesture: UUID?
        let save: (InkLayer, InkLayer) -> Bool
    }
    private struct PageHistory {
        var undo: [InkEdit] = []
        var redo: [InkEdit] = []
    }
    private var inkHistory: [UUID: PageHistory] = [:]
    var pencilGesture: UUID?
    private var replayingHistory = false

    @discardableResult
    func commitInk(pageID: UUID, before: InkLayer, after: InkLayer, gesture: UUID? = nil,
                   save: @escaping (InkLayer, InkLayer) -> Bool) -> Bool {
        guard !replayingHistory, before != after, save(before, after) else { return false }
        var history = inkHistory[pageID] ?? PageHistory()
        let buttonsChanged = history.undo.isEmpty || !history.redo.isEmpty
        if let gesture, let last = history.undo.last, last.gesture == gesture, last.after == before {
            history.undo[history.undo.count - 1].after = after
        } else {
            history.undo.append(InkEdit(before: before, after: after, gesture: gesture, save: save))
            if history.undo.count > 32 { history.undo.removeFirst() }
        }
        history.redo.removeAll()
        inkHistory[pageID] = history
        if buttonsChanged && pageID == activePageID { notifyHistoryChange() }
        return true
    }

    private func replay(redo: Bool) -> Bool {
        guard let id = activePageID, var history = inkHistory[id] else { return false }
        guard let edit = redo ? history.redo.last : history.undo.last else { return true }
        if edit.save(redo ? edit.before : edit.after, redo ? edit.after : edit.before) {
            if redo { history.redo.removeLast(); history.undo.append(edit) }
            else { history.undo.removeLast(); history.redo.append(edit) }
            inkHistory[id] = history
            notifyHistoryChange()
        }
        return true
    }

    func canChooseInkAutomatically(on pageID: UUID) -> Bool { userSelectedLayers[pageID] == nil }

    private weak var canvasHistory: UndoManager?
    private var canvasHistoryPage: UUID?
    private var historyNotifications: [AnyCancellable] = []
    private var historyUpdatePending = false

    private func observeCanvasHistory() {
        let manager = finelinerCanvas?.undoManager ?? highlightCanvas?.undoManager ?? canvas?.undoManager
        guard manager !== canvasHistory || canvasHistoryPage != activePageID else { return }
        canvasHistory = manager
        canvasHistoryPage = activePageID
        historyNotifications.removeAll()
        if let manager {
            let changes: [Notification.Name] = [.NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange]
            historyNotifications = changes.map { name in
                NotificationCenter.default.publisher(for: name, object: manager).sink { [weak self] _ in
                    self?.notifyHistoryChange()
                }
            }
        }
        notifyHistoryChange()
    }

    // Canvas ownership can change inside updateUIView. Publish once on the next
    // main-loop pass so SwiftUI can safely refresh its controls.
    private func notifyHistoryChange() {
        guard !historyUpdatePending else { return }
        historyUpdatePending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.historyUpdatePending = false
            self.objectWillChange.send()
        }
    }

    var canUndo: Bool { canReplay(redo: false) }
    var canRedo: Bool { canReplay(redo: true) }
    private func canReplay(redo: Bool) -> Bool {
        guard activeLayerWritable, !readOnly, !isWriting, !isTurning, !replayingHistory else { return false }
        if let id = activePageID, let edits = inkHistory[id] {
            return redo ? !edits.redo.isEmpty : !edits.undo.isEmpty
        }
        guard canvasHistoryPage == activePageID, let manager = canvasHistory,
              !manager.isUndoing, !manager.isRedoing else { return false }
        return redo ? manager.groupingLevel == 0 && manager.canRedo : manager.groupingLevel <= 1 && manager.canUndo
    }

    func undo() { applyHistory(redo: false) }
    func redo() { applyHistory(redo: true) }
    private func applyHistory(redo: Bool) {
        guard canReplay(redo: redo) else { return }
        replayingHistory = true
        defer { replayingHistory = false }
        if replay(redo: redo) { return }
        if redo { canvasHistory?.redo() } else { canvasHistory?.undo() }
    }
    private var userSelectedLayers: [UUID: UUID] = [:]

    func rememberRecoveredLayer(_ id: UUID, pageID: UUID) {
        guard userSelectedLayers[pageID] == nil else { return }
        rememberLayer(id, pageID: pageID)
    }

    func select(_ layer: InkLayer) {
        if let activePageID { userSelectedLayers[activePageID] = layer.id }
        activate(layer)
    }

    private func activate(_ layer: InkLayer) {
        layerID = layer.id
        if tool != .eraser && tool != .lasso {
            if layer.isFineliner {
                if !tool.usesFinelinerLayer { tool = .monoline }
            } else if layer.isHighlighter { tool = .highlighter }
            else if tool == .highlighter || tool == .shader { tool = .pen }
        }
    }
    func activateLayer(in page: NotePage) {
        if let layer = selectedLayer(in: page) { activate(layer) }
    }
    func append(_ drawing: PKDrawing) {
        guard let canvas = canvas as? NotebookCanvas, activeLayerWritable, !readOnly, !isTurning, !drawing.strokes.isEmpty else { return }
        canvas.replaceDrawing(PKDrawing(strokes: canvas.drawing.strokes + drawing.strokes))
    }
}

/// The undo stack belongs to this page/layer canvas, rather than the window.
final class NotebookCanvas: PKCanvasView {
    private let history = UndoManager()
    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }
    // PencilKit can host its selection menu on a descendant of the scroll view.
    // Only detach menu presenters on the touched ink surface. The notebook's
    // own selection controls and editable text live outside this canvas.
    private struct SuspendedMenu {
        weak var owner: UIView?
        let interaction: UIInteraction
    }
    private var suspendedMenus: [SuspendedMenu] = []

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        if tool is PKInkingTool, let hit {
            var target: UIView? = hit
            while let view = target {
                for interaction in view.interactions where interaction is UIEditMenuInteraction || interaction is UIContextMenuInteraction {
                    suspendedMenus.append(SuspendedMenu(owner: view, interaction: interaction))
                    view.removeInteraction(interaction)
                }
                if view === self { break }
                target = view.superview
            }
        } else if !(tool is PKInkingTool), !suspendedMenus.isEmpty {
            for menu in suspendedMenus where menu.interaction.view == nil {
                menu.owner?.addInteraction(menu.interaction)
            }
            suspendedMenus.removeAll()
        }
        return hit
    }

    var programmaticChange: ((PKDrawing) -> Void)?
    private(set) var isReplacingDrawing = false
    override var undoManager: UndoManager? { history }
    func replaceDrawing(_ replacement: PKDrawing, action: String = "Shape") {
        let previous = drawing
        history.registerUndo(withTarget: self) { canvas in canvas.replaceDrawing(previous, action: action) }
        history.setActionName(action)
        isReplacingDrawing = true
        defer { isReplacingDrawing = false }
        drawing = replacement
        programmaticChange?(replacement)
    }
}

// Observe Pencil contact without delaying or recognizing PencilKit's stroke.
private final class EraserContact: UIGestureRecognizer {
    var display: ((CGPoint?) -> Void)?
    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        display?(touches.first?.preciseLocation(in: view))
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        display?(touches.first?.preciseLocation(in: view))
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }
    override func reset() { super.reset(); display?(nil) }
}

final class NotebookCanvasHost: UIView {
    let canvas = NotebookCanvas()
    let ballpoint = BallpointCanvas(frame: .zero)
    let heldShapes = NativeHeldShapeContact(target: nil, action: nil)
    private let contact = EraserContact(target: nil, action: nil)
    private let cursor = CAShapeLayer()
    var eraserRadius: CGFloat? {
        didSet { if eraserRadius == nil { cursor.isHidden = true } }
    }

    lazy var historyTaps = CanvasHistoryTaps(in: self)

    override init(frame: CGRect) {
        super.init(frame: frame)
        // PageHost owns the viewport. The PencilKit scroll view is a 1:1
        // paper layer, including after the window's safe area changes.
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.contentInset = .zero
        canvas.isScrollEnabled = false
        canvas.minimumZoomScale = 1
        canvas.maximumZoomScale = 1
        canvas.overrideUserInterfaceStyle = .light
        canvas.delaysContentTouches = false
        canvas.canCancelContentTouches = false
        canvas.frame = bounds
        canvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(canvas)
        ballpoint.frame = bounds
        ballpoint.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(ballpoint)
        heldShapes.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        heldShapes.cancelsTouchesInView = false
        heldShapes.delaysTouchesBegan = false
        heldShapes.delaysTouchesEnded = false
        canvas.addGestureRecognizer(heldShapes)
        layer.addSublayer(heldShapes.preview.layer)
        cursor.fillColor = nil
        cursor.strokeColor = UIColor.darkGray.cgColor
        cursor.lineWidth = 1.5
        cursor.shadowColor = UIColor.white.cgColor
        cursor.shadowOpacity = 1
        cursor.shadowOffset = .zero
        cursor.shadowRadius = 1.5
        cursor.isHidden = true
        layer.addSublayer(cursor)
        contact.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        contact.cancelsTouchesInView = false
        contact.delaysTouchesBegan = false
        contact.delaysTouchesEnded = false
        contact.display = { [weak self] point in
            guard let self, let point, let r = self.eraserRadius else { self?.cursor.isHidden = true; return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.cursor.path = CGPath(ellipseIn: CGRect(x: point.x - r, y: point.y - r, width: r * 2, height: r * 2), transform: nil)
            self.cursor.isHidden = false
            CATransaction.commit()
        }
        addGestureRecognizer(contact)

    }

    required init?(coder: NSCoder) { fatalError("Programmatic view") }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Do not let a previous sheet's size or scroll origin move native
        // ink relative to the ballpoint and the printed page.
        if canvas.frame != bounds { canvas.frame = bounds }
        if ballpoint.frame != bounds { ballpoint.frame = bounds }
        if canvas.contentOffset != .zero { canvas.contentOffset = .zero }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { heldShapes.cancelTracking() }
    }
}

struct InkCanvas: UIViewRepresentable {
    let pageID: UUID
    let hostID: UUID
    let layer: InkLayer
    @ObservedObject var session: WritingSession
    var canvasSize: CGSize = PageGeometry.legacy.size
    let currentLayer: () -> InkLayer?
    let onChange: (PKDrawing) -> InkLayer?
    let onEnd: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> NotebookCanvasHost {
        let host = NotebookCanvasHost(frame: .zero)
        let view = host.canvas
        view.accessibilityIdentifier = "pencilkit-canvas"
        view.isAccessibilityElement = true
        view.accessibilityLabel = "Writing canvas"
        view.accessibilityHint = "Two-finger tap to undo. Three-finger tap to redo."
        view.accessibilityTraits.insert(.allowsDirectInteraction)
        view.backgroundColor = .clear; view.isOpaque = false
        view.contentSize = canvasSize
        view.delegate = context.coordinator
        context.coordinator.loading = true
        let source = currentLayer()
        view.drawing = source?.drawing ?? PKDrawing()
        context.coordinator.lastModelInk = source
        context.coordinator.lastAssignedDrawing = view.drawing
        context.coordinator.loading = false
        let coordinator = context.coordinator
        coordinator.heldShapes = host.heldShapes
        host.heldShapes.canTakeOver = { [weak coordinator] in coordinator?.beginHeldShape() ?? false }
        host.heldShapes.didFinish = { [weak coordinator, weak view] stroke, baseline in
            if let view { coordinator?.finishHeldShape(stroke, on: view, baseline: baseline) }
        }
        if session.isActive(pageID: pageID, hostID: hostID) { session.canvas = view }
        return host
    }
    func updateUIView(_ host: NotebookCanvasHost, context: Context) {
        let view = host.canvas
        guard let layer = currentLayer(), layer.id == self.layer.id, !layer.isVectorInk else {
            host.heldShapes.cancelTracking()
            host.ballpoint.finish()
            host.isUserInteractionEnabled = false
            view.programmaticChange = nil
            return
        }
        let settings = Coordinator.ToolSettings(tool: session.tool, color: session.color, width: session.width, density: session.density)
        if context.coordinator.pageID != pageID || context.coordinator.layerID != layer.id ||
            context.coordinator.toolSettings != settings {
            host.heldShapes.cancelTracking()
        }
        context.coordinator.parent = self
        view.contentSize = canvasSize
        if !context.coordinator.writing && context.coordinator.toolSettings != settings {
            view.tool = session.tool.pencilTool(color: session.inkingColor, width: session.width)
            context.coordinator.toolSettings = settings
        }
        host.eraserRadius = session.tool == .eraser && !session.areaErasing ? CGFloat(session.nominalWidth / 2) : nil
        view.drawingPolicy = .pencilOnly
        view.isUserInteractionEnabled = session.canReceiveInput(pageID: pageID, hostID: hostID) && !session.readOnly && !session.tool.isShape && session.tool != .highlighter && session.tool != .shader && !layer.isVectorInk && !layer.locked && layer.visible
        host.isUserInteractionEnabled = view.isUserInteractionEnabled
        let ballpoint = host.ballpoint
        let useBallpoint = view.isUserInteractionEnabled && session.tool == .pen
        #if DEBUG && targetEnvironment(simulator)
        // XCTest synthesizes direct touches only. Exercise the native fountain
        // renderer in an isolated fixture, never in a regular notebook.
        if FocusedNotebookFixture.edgeInk {
            view.drawingPolicy = .anyInput
            view.tool = PKInkingTool(.fountainPen, color: .blue, width: 4)
        }
        #endif
        let wantsHeldShapes: Bool
        switch session.tool {
        case .pencil, .monoline, .marker, .fountain, .watercolor, .crayon:
            wantsHeldShapes = view.isUserInteractionEnabled
        default:
            wantsHeldShapes = false
        }
        if host.heldShapes.isEnabled != wantsHeldShapes {
            if !wantsHeldShapes { host.heldShapes.cancelTracking() }
            host.heldShapes.isEnabled = wantsHeldShapes
        }
        if !useBallpoint || context.coordinator.pageID != pageID || context.coordinator.layerID != layer.id { ballpoint.finish() }
        ballpoint.isHidden = !useBallpoint
        #if DEBUG && targetEnvironment(simulator)
        if FocusedNotebookFixture.edgeInk { ballpoint.isHidden = true }
        #endif
        ballpoint.width = session.nominalWidth
        ballpoint.color = session.inkingColor
        ballpoint.alpha = layer.opacity
        ballpoint.begin = { [weak session] in
            guard let session, session.tool == .pen, !session.readOnly,
                  let live = currentLayer(), live.id == layer.id, live.visible, !live.locked,
                  session.claim(pageID: pageID, hostID: hostID, layerID: layer.id) else { return false }
            session.pencilGesture = UUID()
            session.isWriting = true
            return true
        }
        ballpoint.commit = { [weak view, weak session, weak coordinator = context.coordinator] stroke in
            guard let session, let view, session.isActive(pageID: pageID, hostID: hostID), !session.readOnly,
                  let live = currentLayer(), live.id == layer.id, !live.isVectorInk, live.visible, !live.locked else { return }
            let base = coordinator?.displaysDrawing(from: live) == true ? view.drawing : live.drawing
            let replacement = PKDrawing(strokes: base.strokes + [stroke])
            coordinator?.lastAssignedDrawing = replacement
            view.replaceDrawing(replacement, action: "Ballpoint")
        }
        ballpoint.end = { [weak session] in
            if session?.isActive(pageID: pageID, hostID: hostID) == true { session?.isWriting = false }
        }
        view.alpha = layer.visible ? layer.opacity : 0
        host.heldShapes.preview.layer.opacity = Float(view.alpha)
        if context.coordinator.layerID != layer.id || context.coordinator.pageID != pageID {
            context.coordinator.loading = true
            view.drawing = layer.drawing
            context.coordinator.lastAssignedDrawing = view.drawing
            view.undoManager?.removeAllActions()
            context.coordinator.layerID = layer.id; context.coordinator.pageID = pageID
            context.coordinator.loading = false
        } else if !context.coordinator.writing && !context.coordinator.displaysDrawing(from: layer) {
            context.coordinator.loading = true
            view.drawing = layer.drawing
            context.coordinator.lastAssignedDrawing = view.drawing
            context.coordinator.loading = false
        }
        if !context.coordinator.writing {
            context.coordinator.lastModelInk = layer
        }
        let owner = session.inputOwner(hostID); owner.ink = view; owner.inkLayerID = layer.id
        host.historyTaps.perform = { [weak session, weak view] redo in
            guard let session, let view, view.isUserInteractionEnabled, !session.readOnly,
                  session.claim(pageID: pageID,hostID: hostID,layerID: layer.id) else { return }
            if redo { session.redo() } else { session.undo() }
        }
        view.programmaticChange = { [weak view, weak session, weak coordinator = context.coordinator] drawing in
            guard session?.isActive(pageID: pageID, hostID: hostID) == true, session?.readOnly == false,
                  session?.activeLayerWritable == true, let view, let coordinator else { return }
            coordinator.publishCanvasEdit(drawing, on: view, using: self)
            onEnd()
        }
        if session.isActive(pageID: pageID, hostID: hostID) {
            session.canvas = view
            session.highlightCanvas = nil
            session.finelinerCanvas = nil
            session.activeLayerWritable = !layer.locked && layer.visible
        }
    }
    static func dismantleUIView(_ host: NotebookCanvasHost, coordinator: Coordinator) {
        host.heldShapes.cancelTracking()
        host.ballpoint.finish()
        host.canvas.delegate = nil
        host.canvas.programmaticChange = nil
        let parent = coordinator.parent
        if coordinator.writing, parent.session.canvas === host.canvas,
           parent.session.isActive(pageID: parent.pageID, hostID: parent.hostID) {
            coordinator.publish(host.canvas.drawing, on: host.canvas)
            parent.onEnd()
            parent.session.isWriting = false
        }
        coordinator.writing = false
    }

    class Coordinator: NSObject, PKCanvasViewDelegate {
        struct ToolSettings: Equatable {
            let tool: InkTool
            let color: String
            let width: Double
            let density: Double
        }
        var toolSettings: ToolSettings?
        var parent: InkCanvas
        var lastModelInk: InkLayer?
        var layerID: UUID
        var pageID: UUID
        var loading = false
        var writing = false
        weak var heldShapes: NativeHeldShapeContact?
        private var hasHeldShape = false
        private var nativeGestureRetired = false
        private var pendingAlignment: (count: Int, transform: CGAffineTransform)?
        var lastAssignedDrawing: PKDrawing?
        private var acceptsHeldShape: Bool {
            guard writing, let live = parent.currentLayer(), live.id == layerID,
                  !live.isVectorInk, !live.locked, live.visible, !parent.session.readOnly,
                  parent.session.isActive(pageID: pageID, hostID: parent.hostID) else { return false }
            return true
        }
        func beginHeldShape() -> Bool {
            guard acceptsHeldShape else { return false }
            // Suppress the didEnd/didChange callbacks from cancelling PencilKit's freehand draft.
            hasHeldShape = true
            pendingAlignment = nil  // Held shapes already use corrected tip samples.
            return true
        }
        func finishHeldShape(_ stroke: PKStroke?, on canvas: NotebookCanvas, baseline: PKDrawing) {
            guard hasHeldShape else { return }
            let active = parent.session.isActive(pageID: pageID, hostID: parent.hostID)
            if acceptsHeldShape, let live = parent.currentLayer() {
                let base = displaysDrawing(from: live) ? baseline : live.drawing
                // Commit directly to the owning layer. The view's optional edit callback
                // may not be installed yet for the first stroke on a newly opened page.
                nativeGestureRetired = true
                let finished = stroke.map { PKDrawing(strokes: base.strokes + [$0]) } ?? base
                if canvas.drawing != finished { canvas.drawing = finished }
                if stroke != nil {
                    publish(finished, on: canvas)
                    parent.onEnd()
                } else { lastAssignedDrawing = base }
            }
            hasHeldShape = false
            nativeGestureRetired = true
            writing = false
            if active { parent.session.isWriting = false }
        }
        func displaysDrawing(from layer: InkLayer) -> Bool {
            guard let source = lastModelInk, source.id == layer.id else { return false }
            return source.data == layer.data && source.inkTypes == layer.inkTypes
        }
        func publishCanvasEdit(_ drawing: PKDrawing, on canvas: NotebookCanvas, using input: InkCanvas) {
            // Only a new native pen gesture may replace an accepted programmatic
            // stroke. A delayed PencilKit callback may still contain the old page.
            nativeGestureRetired = true
            pendingAlignment = nil
            publish(drawing, on: canvas, using: input)
        }
        private func publishNative(_ drawing: PKDrawing, on canvas: PKCanvasView) {
            // PencilKit owns its live preview. Correct only the newly appended
            // stroke once it dries, including when it arrives after didEnd.
            guard let pending = pendingAlignment,
                  drawing.strokes.count == pending.count + 1, let last = drawing.strokes.last else {
                publish(drawing, on: canvas)
                return
            }
            pendingAlignment = nil
            var strokes = drawing.strokes
            var corrected = last
            corrected.transform = last.transform.concatenating(pending.transform)
            strokes[pending.count] = corrected
            let aligned = PKDrawing(strokes: strokes)
            nativeGestureRetired = true
            loading = true
            canvas.drawing = aligned
            loading = false
            publish(aligned, on: canvas)
        }
        func publish(_ drawing: PKDrawing, on canvas: PKCanvasView, using input: InkCanvas? = nil) {
            // The model returns the exact archive it accepted. Re-archiving the live
            // canvas on the next view update stalls the next stroke on a dense layer.
            let input = input ?? parent
            lastAssignedDrawing = drawing
            if let accepted = input.onChange(drawing) {
                lastModelInk = accepted
                return
            }
            // Another Pencil stroke may arrive before a representable update.
            // Restore the accepted source now so it cannot pick up a rejected mark.
            let source = input.currentLayer()
            loading = true
            canvas.drawing = source?.drawing ?? PKDrawing()
            lastAssignedDrawing = canvas.drawing
            lastModelInk = source
            loading = false
        }
        init(_ parent: InkCanvas) {
            self.parent = parent; layerID = parent.layer.id; pageID = parent.pageID
            super.init()
            NotificationCenter.default.addObserver(self, selector: #selector(flushInterruptedStroke(_:)),
                                                   name: UIApplication.willResignActiveNotification, object: nil)
        }
        @objc private func flushInterruptedStroke(_ notification: Notification) {
            heldShapes?.cancelTracking()
            guard writing, parent.session.isActive(pageID: pageID, hostID: parent.hostID),
                  let canvas = parent.session.canvas else { return }
            let drawing = canvas.drawing
            if drawing != lastAssignedDrawing {
                publishNative(drawing, on: canvas)
            }
        }
        func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
            guard !hasHeldShape, let live = parent.currentLayer(), live.id == parent.layer.id, !live.isVectorInk,
                  !parent.session.readOnly, !live.locked, live.visible,
                  parent.session.claim(pageID: parent.pageID, hostID: parent.hostID, layerID: parent.layer.id) else {
                return
            }
            parent.session.pencilGesture = UUID()
            nativeGestureRetired = false
            let mapping = PencilAlignment.mapping(in: canvasView)
            pendingAlignment = canvasView.tool is PKInkingTool && !mapping.isIdentity
                ? (canvasView.drawing.strokes.count, mapping) : nil
            writing = true
            if parent.session.isActive(pageID: parent.pageID, hostID: parent.hostID) { parent.session.canvas = canvasView; parent.session.isWriting = true }
        }
        func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
            guard writing, !hasHeldShape else { return }
            writing = false
            guard parent.session.isActive(pageID: parent.pageID, hostID: parent.hostID) else { return }
            let finished = canvasView.drawing
            publishNative(finished, on: canvasView); parent.onEnd()
            if parent.session.isActive(pageID: parent.pageID, hostID: parent.hostID) { parent.session.isWriting = false }
        }
        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            // PencilKit presents the active stroke itself. Serializing and
            // validating the whole page between samples stalls that display.
            // A drawing finalized after didEnd still belongs to this gesture.
            guard !writing, !loading, (canvasView as? NotebookCanvas)?.isReplacingDrawing != true,
                  parent.session.pencilGesture != nil,
                  lastAssignedDrawing != canvasView.drawing, parent.session.isActive(pageID: parent.pageID, hostID: parent.hostID),
                  let live = parent.currentLayer(), live.id == parent.layer.id, !live.isVectorInk,
                  !parent.session.readOnly, !live.locked, live.visible else { return }
            if nativeGestureRetired {
                // A cancelled PencilKit gesture can deliver its final drawing after our
                // shape has been saved. Only a fresh PencilKit gesture can author ink.
                let accepted = displaysDrawing(from: live) ? (lastAssignedDrawing ?? live.drawing) : live.drawing
                loading = true
                canvasView.drawing = accepted
                lastAssignedDrawing = accepted
                lastModelInk = live
                loading = false
                return
            }
            publishNative(canvasView.drawing, on: canvasView)
        }
    }
}

struct NotebookBackdrop: View, Equatable {
    let page: NotePage
    let assets: URL
    let warm: Bool
    let scale: CGFloat
    let ink: Bool
    let drawBackground: Bool

    init(page: NotePage, assets: URL, warm: Bool, scale: CGFloat, ink: Bool, drawBackground: Bool = true) {
        // With ink off, the renderer paints only the paper, reference and typed text.
        // Ink and placed notes have their own surfaces and can change on every stroke.
        self.page = ink ? page : NotePage(id: page.id, stickyColor: page.stickyColor, paper: page.paper,
                                          layers: [], text: page.text, background: page.background,
                                          pdf: page.pdf, referenceArtwork: page.referenceArtwork,
                                          originalTemplateVisible: page.originalTemplateVisible, textLayout: page.textLayout,
                                          geometry: page.geometry, sizing: page.sizing, writingHeight: page.writingHeight)
        self.assets = assets
        self.warm = warm
        self.scale = InkRasterResolution.scale(for: page.canvas.size, requested: scale)
        self.ink = ink
        self.drawBackground = drawBackground
    }

    var body: some View {
        Image(uiImage: PageRenderer.image(page: page, assets: assets, warm: warm, ink: ink,
                                          drawBackground: drawBackground, scale: scale)).resizable()
    }
}

private struct InactivePencilLayer: View, Equatable {
    let layer: InkLayer
    let rect: CGRect
    let scale: CGFloat

    init(layer: InkLayer, rect: CGRect, scale: CGFloat) {
        self.layer = InkLayer(id: layer.id, data: layer.data, inkTypes: layer.inkTypes)
        self.rect = rect
        self.scale = InkRasterResolution.scale(for: rect.size, requested: scale)
    }

    var body: some View {
        Image(uiImage: PageRenderer.pencilImage(layer, rect: rect, scale: scale)).resizable()
    }
}

extension NotePage {
    /// These two fields describe the search index and are never painted.
    /// Keep the rest of the page intact so an artwork change still invalidates
    /// the cache, including ink, paper and positioning inside a placed note.
    var pageForDrawing: NotePage {
        var page = self
        page.recognizedText = ""
        page.inkRevision = 0
        if let notes = quickNotes {
            for (index, note) in notes.enumerated() where !note.content.recognizedText.isEmpty || note.content.inkRevision != 0 {
                page.quickNotes?[index].content.recognizedText = ""
                page.quickNotes?[index].content.inkRevision = 0
            }
        }
        return page
    }

    private func orderedForPencil() -> [InkLayer] {
        layers.filter { $0.belowText == true } + layers.filter { $0.belowText != true }
    }

    func underlay(for pencil: InkLayer) -> NotePage {
        var backdrop = pageForDrawing
        backdrop.layers = Array(orderedForPencil().prefix { $0.id != pencil.id })
        if pencil.belowText == true { backdrop.text = "" }
        return backdrop
    }

    func layersAbovePencil(_ pencil: InkLayer) -> [InkLayer] {
        Array(orderedForPencil().drop { $0.id != pencil.id }.dropFirst().filter(\.visible))
    }
}

struct NotebookPageView: View {
    @ObservedObject var store: NotebookStore
    @ObservedObject var session: WritingSession
    let bookID: UUID
    let pageID: UUID
    let hostID: UUID
    @ObservedObject var displayResolution = PageDisplayResolution()
    @Environment(\.openURL) private var openURL
    @Environment(\.displayScale) private var screenScale
    @State private var editingBlock: PageTextItem?
    @State private var editedWords = ""
    var placementID: UUID? = nil
    var measuredPaper: PageGeometry?
    var measuredWritingHeight: Double?
    var displayPage: NotePage? {
        guard var page = store.pageContent(bookID: bookID, pageID: pageID, placementID: placementID) else { return nil }
        if let measuredPaper, placementID == nil, page.geometry == nil,
           store.needsDeviceGeometry(bookID: bookID, pageID: pageID) {
            page.geometry = measuredPaper
            page.sizing = .device
        }
        if let measuredWritingHeight { page.extendWritingHeight(to: measuredWritingHeight) }
        return page.displayedPaper
    }
    private func blockSurface(_ page: NotePage) -> some View {
        let items = page.layers.filter { $0.visible && $0.opacity > 0 }.flatMap { layer in
            (layer.textBlocks ?? []).map { PageTextItem(layerID: layer.id, locked: layer.locked, opacity: layer.opacity, block: $0) }
        }
        return PageTextSurface(items: items, editable: !session.readOnly && !session.isTurning && !session.isWriting
            && !session.stickyShelf.isOpen && !session.placingOnPage,
            selectedID: session.selectedTextBlockID, select: { id in
                if session.selectedTextBlockID != id { session.selectedTextBlockID = id }
            }, claim: { layer in
                session.claim(pageID: page.id, hostID: hostID, layerID: layer)
            }, save: saveBlock, edit: { item in editedWords = item.block.text; editingBlock = item })
    }

    private func saveBlock(_ item: PageTextItem, _ block: PageTextBlock) -> Bool {
        guard !session.readOnly, block.valid, let owner = store.pageContent(bookID: bookID, pageID: pageID, placementID: placementID),
              let layer = owner.layers.first(where: { $0.id == item.layerID && $0.visible && !$0.locked }),
              let index = layer.textBlocks?.firstIndex(of: item.block) else {
            store.error = "This text or its layer changed. Select it again."
            return false
        }
        var next = layer
        next.textBlocks?[index] = block
        return session.commitInk(pageID: owner.id, before: layer, after: next) { [weak store, bookID, pageID, placementID] old, new in
            store?.commitSelection(bookID: bookID, pageID: pageID, placementID: placementID, original: old, replacement: new) ?? false
        }
    }
    private func placeTranscript(_ draft: TranscriptPlacement, on page: NotePage, layer: InkLayer, at point: CGPoint) {
        guard session.transcriptPlacement == draft, !session.readOnly,
              session.canReceiveInput(pageID: pageID, hostID: hostID),
              !layer.locked, layer.visible, layer.opacity > 0,
              session.claim(pageID: pageID, hostID: hostID, layerID: layer.id) else {
            store.error = "Choose a visible, unlocked layer to place text."
            return
        }
        let block = draft.block(at: point, canvas: page.canvas.size)
        var changed = layer
        changed.textBlocks = (layer.textBlocks ?? []) + [block]
        guard session.commitInk(pageID: pageID, before: layer, after: changed, save: { [weak store, bookID, pageID] old, new in
            store?.commitSelection(bookID: bookID, pageID: pageID, placementID: nil, original: old, replacement: new) ?? false
        }) else {
            store.error = "The page changed. Tap the page to try again."
            return
        }
        session.transcriptPlacement = nil
        session.selectedTextBlockID = block.id
    }

    private func upperInk(_ layer: InkLayer, page: NotePage) -> some View {
        Canvas { context, _ in
            context.withCGContext { cg in
                UIGraphicsPushContext(cg)
                defer { UIGraphicsPopContext() }
                PageRenderer.drawLayer(layer, in: cg, rect: page.canvas.rect)
            }
        }
        .blendMode(layer.isHighlighter ? .multiply : .normal)
        .allowsHitTesting(false)
    }
    @discardableResult private func saveInk(in store: NotebookStore, layerID: UUID, gesture: UUID? = nil,
                                           edit: (inout InkLayer) -> Void) -> InkLayer? {
        guard let page = store.pageContent(bookID: bookID, pageID: pageID, placementID: placementID),
              let before = page.layers.first(where: { $0.id == layerID }) else { return nil }
        var after = before
        edit(&after)
        let accepted = session.commitInk(pageID: page.id, before: before, after: after, gesture: gesture) {
            [weak store, bookID, pageID, placementID] old, new in
            store?.commitSelection(bookID: bookID, pageID: pageID, placementID: placementID,
                                   original: old, replacement: new) ?? false
        }
        return accepted || before == after ? after : nil
    }
    var body: some View {
        GeometryReader { geo in
            if let page = displayPage {
                let scale = page.canvas.fitScale(in: geo.size)
                let pixelsPerPoint = screenScale * displayResolution.zoomScale * scale
                let awaitingGeometry = page.geometry == nil && placementID == nil && store.needsDeviceGeometry(bookID: bookID, pageID: pageID)
                let selected = session.selectedLayer(in: page) ?? page.layers[0]
                let mixedPencil = page.requiresInkCompositing && !selected.isVectorInk && !session.readOnly
                let underlay = mixedPencil ? page.underlay(for: selected) : nil
                ZStack {
                    if let underlay {
                        NotebookBackdrop(page: underlay.withoutTextBlocks.withoutAttachments, assets: store.assets, warm: store.library.preferences.warmPaper,
                                         scale: pixelsPerPoint, ink: true).equatable().allowsHitTesting(false)
                    } else if page.referenceArtwork == nil, page.originalTemplateVisible != false, let pdf = page.pdf {
                        PDFDocumentSurface(reference: pdf, assets: store.assets, reading: session.readOnly)
                            .frame(width: page.sourceCanvas.width, height: page.sourceCanvas.height)
                            .frame(maxHeight: .infinity, alignment: .top)
                            .background(Color.white)
                            .allowsHitTesting(session.readOnly)
                        NotebookBackdrop(page: page, assets: store.assets, warm: store.library.preferences.warmPaper,
                                         scale: pixelsPerPoint, ink: false, drawBackground: false).equatable().allowsHitTesting(false)
                    } else {
                        NotebookBackdrop(page: page, assets: store.assets, warm: store.library.preferences.warmPaper,
                                         scale: pixelsPerPoint, ink: false).equatable().allowsHitTesting(false)
                    }
                    if !page.requiresInkCompositing, !(page.quickNotes?.isEmpty ?? true) {
                        PlacedNotesSurface(notes: page.quickNotes ?? [], canvas: page.canvas, assets: store.assets,
                                           warm: store.library.preferences.warmPaper, pixelsPerPoint: pixelsPerPoint)
                        .allowsHitTesting(false)
                    }
                    ForEach(page.layers) { layer in
                        if !layer.isVectorInk && layer.id == selected.id {
                            InkCanvas(pageID: page.id, hostID: hostID, layer: layer, session: session,
                                      canvasSize: page.canvas.size, currentLayer: { [weak store, layerID = layer.id] in
                                store?.pageContent(bookID: bookID, pageID: pageID, placementID: placementID)?.layers.first { $0.id == layerID }
                            }) { [weak store, bookID, pageID, placementID, layerID = layer.id] data in
                                guard let store else { return nil }
                                return saveInk(in: store, layerID: layerID, gesture: session.pencilGesture) { $0.setDrawing(data) }
                            } onEnd: { [weak store, bookID, pageID] in store?.scheduleRecognition(bookID: bookID, pageID: pageID) }
                        } else if !mixedPencil && !layer.isVectorInk && layer.visible {
                            InactivePencilLayer(layer: layer, rect: page.canvas.rect, scale: pixelsPerPoint)
                                .equatable().opacity(layer.opacity).allowsHitTesting(false)
                        }
                    }
                    if page.requiresInkCompositing && selected.isFineliner {
                        FinelinerSurface(page: page, selected: selected.id, hostID: hostID, assets: store.assets,
                                         warm: store.library.preferences.warmPaper,
                                         pixelsPerPoint: pixelsPerPoint, session: session) { strokes in
                            _ = saveInk(in: store, layerID: selected.id) { $0.fineliners = strokes }
                        } onEnd: { store.scheduleRecognition(bookID: bookID, pageID: pageID) } onError: { store.error = $0 }
                        .allowsHitTesting(!session.readOnly && !session.isTurning)
                    } else if mixedPencil {
                        let upper = page.layersAbovePencil(selected)
                        ForEach(upper.filter { $0.belowText == true }) { layer in
                            upperInk(layer, page: page)
                        }
                        if selected.belowText == true {
                            Canvas { context, _ in
                                context.withCGContext { cg in
                                    UIGraphicsPushContext(cg)
                                    defer { UIGraphicsPopContext() }
                                    PageRenderer.drawText(page, in: cg)
                                }
                            }.allowsHitTesting(false)
                        }
                        ForEach(upper.filter { $0.belowText != true }) { layer in
                            upperInk(layer, page: page)
                        }
                    } else if page.requiresInkCompositing {
                        HighlighterSurface(page: page, selected: selected.id, hostID: hostID, assets: store.assets,
                                           warm: store.library.preferences.warmPaper,
                                           pixelsPerPoint: pixelsPerPoint, session: session) { strokes in
                            _ = saveInk(in: store, layerID: selected.id) { $0.highlights = strokes }
                        } onEnd: { store.scheduleRecognition(bookID: bookID, pageID: pageID) } onError: { store.error = $0 }
                        .allowsHitTesting(selected.isHighlighter && !session.readOnly && !session.isTurning)
                    }
                    if session.tool.isShape {
                        ShapeSurface(identity: "\(page.id)-\(selected.id)", tool: session.tool, color: session.color, width: session.width, enabled: session.canReceiveInput(pageID: page.id, hostID: hostID) && !session.readOnly && !selected.locked && selected.visible) { drawing in
                            if session.isActive(pageID: page.id, hostID: hostID) { session.append(drawing) }
                        } writingChanged: { writing in
                            if writing { _ = session.claim(pageID: page.id, hostID: hostID, layerID: selected.id) }
                            if session.isActive(pageID: page.id, hostID: hostID) { session.isWriting = writing }
                        }
                        .opacity(selected.opacity)
                    }
                    if session.tool == .lasso || (session.tool == .eraser && session.areaErasing) {
                        InkSelectionSurface(page: page, hostID: hostID, layer: selected,
                                            assets: store.assets, warmPaper: store.library.preferences.warmPaper,
                                            pixelsPerPoint: pixelsPerPoint,
                                            currentPage: { [weak store] in
                                                store?.pageContent(bookID: bookID, pageID: pageID, placementID: placementID)
                                            }, commitLayer: { [weak store, bookID, pageID, placementID] original, replacement in
                                                store?.commitSelection(bookID: bookID, pageID: pageID, placementID: placementID,
                                                                      original: original, replacement: replacement) ?? false
                                            }, session: session, documentPageID: pageID, placementID: placementID) { store.error = $0 }
                        .allowsHitTesting(!session.readOnly && selected.visible && !selected.locked)
                    }
                    if page.layers.contains(where: { $0.textBlocks?.isEmpty == false }) {
                        blockSurface(page)
                    }
                    if session.stickyShelf.isOpen, placementID == nil, !session.readOnly,
                       let book = store.notebook(bookID), book.kind != .quickNote,
                       let index = book.pages.firstIndex(where: { $0.id == pageID }) {
                        StickyShelfDestination(canvas: page.canvas.size, selected: session.stickyShelf.selected,
                                               pageNumber: index + 1) { source, point in
                            guard session.stickyShelf.isOpen, !session.readOnly,
                                  session.canReceiveInput(pageID: pageID, hostID: hostID),
                                  !NotebookPIN.isLocked(source.notebookID) else { return }
                            do {
                                session.inputOwner(hostID).commitMeasuredPaper?()
                                try store.placeQuickNote(sourceID: source.notebookID, sourcePageID: source.pageID,
                                                         bookID: bookID, pageID: pageID, center: point)
                                session.claim(pageID: pageID, hostID: hostID, layerID: selected.id)
                                session.stickyShelf = .closed
                            } catch { store.error = error.localizedDescription }
                        }
                    }
                    if session.readOnly {
                        ForEach(page.links ?? []) { link in
                            Button {
                                if let target = link.targetPageID { session.requestedPageID = target }
                                else if let address = link.url, let url = URL(string: address), ["https", "http"].contains(url.scheme ?? "") { openURL(url) }
                            } label: { Color.clear.contentShape(Rectangle()) }
                            .frame(width: max(1, min(page.canvas.width, link.width)), height: max(1, min(page.canvas.height, link.height)))
                            .position(x: link.x + link.width / 2, y: link.y + link.height / 2)
                            .accessibilityLabel(link.label)
                        }
                    }
                    if placementID == nil {
                        if !session.stickyShelf.isOpen, !(page.pageLinks ?? []).isEmpty {
                            PageLinkMarkers(store: store, page: page, displayScale: scale * displayResolution.zoomScale) { link in
                                guard session.canReceiveInput(pageID: pageID, hostID: hostID), !session.isWriting else { return }
                                session.followPageLink(from: pageID, to: NotebookDestination(id: link.targetNotebookID, pageID: link.targetPageID))
                            }
                            .allowsHitTesting(!session.placingOnPage && !session.isTurning)
                        }
                        if let items = page.attachments, !items.isEmpty {
                            PageAttachmentsSurface(items: items, canvas: page.canvas.size, assets: store.assets, editable: !session.readOnly,
                                move: { id, center in
                                    guard !session.readOnly, session.canReceiveInput(pageID: pageID, hostID: hostID) else { return }
                                    store.editPage(bookID, pageID) { page in
                                        if let i = page.attachments?.firstIndex(where: { $0.id == id }) { page.attachments?[i].center = center }
                                    }
                                }, remove: { id in
                                    guard !session.readOnly else { return }
                                    store.editPage(bookID, pageID) { $0.attachments?.removeAll { $0.id == id } }
                                }, report: { store.error = $0 })
                                .allowsHitTesting(!session.placingOnPage && !session.isTurning && !session.stickyShelf.isOpen)
                        }
                        if let draft = session.pendingAttachment, draft.pageID == pageID, !session.readOnly {
                            PageLinkPlacementSurface(activeLeaf: session.isActive(pageID: pageID, hostID: hostID), pageID: pageID, attachment: true) { point in
                                guard session.pendingAttachment === draft, session.canReceiveInput(pageID: pageID, hostID: hostID) else { return }
                                do {
                                    try store.placeAttachment(draft, in: bookID, on: pageID, at: point, canvas: page.canvas.size)
                                    session.pendingAttachment = nil
                                } catch { store.error = error.localizedDescription }
                            }
                        }
                        if let draft = session.transcriptPlacement, !session.readOnly {
                            PageLinkPlacementSurface(activeLeaf: session.isActive(pageID: pageID, hostID: hostID), pageID: pageID, transcript: true) { point in
                                placeTranscript(draft, on: page, layer: selected, at: point)
                            }
                        }
                        if let placement = session.pageLinkPlacement, !session.readOnly {
                            PageLinkPlacementSurface(activeLeaf: session.isActive(pageID: pageID, hostID: hostID), pageID: pageID) { point in
                                guard session.pageLinkPlacement == placement, session.canReceiveInput(pageID: pageID, hostID: hostID) else { return }
                                guard placement.accepts(pageID: pageID),
                                      session.claim(pageID: pageID, hostID: hostID, layerID: selected.id) else { return }
                                if !placement.commit(to: store, bookID: bookID, pageID: pageID, at: point) {
                                    store.error = "The page or link is no longer available."
                                }
                                session.pageLinkPlacement = nil
                            }
                        }
                    }
                }
                .frame(width: page.canvas.size.width, height: page.canvas.size.height)
                .scaleEffect(scale)
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()
                .allowsHitTesting(!awaitingGeometry)
            }
        }
        .background(Palette.paper)
        .sheet(item: $editingBlock) { item in
            NavigationStack {
                TextEditor(text: $editedWords).padding().accessibilityLabel("Text on page")
                    .navigationTitle("Edit text").navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { editingBlock = nil } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") {
                                var next = item.block
                                next.edit(editedWords)
                                if next == item.block || saveBlock(item, next) { editingBlock = nil }
                            }.disabled(editedWords.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
            }
        }
        .onAppear { prepareWritingLayer() }
        .onChange(of: session.tool) { _, _ in
            if let page = store.pageContent(bookID: bookID, pageID: pageID, placementID: placementID),
               session.isActive(pageID: page.id, hostID: hostID) {
                if session.tool == .eraser || session.tool == .lasso, let layer = session.selectedLayer(in: page) {
                    session.rememberLayer(layer.id, pageID: page.id)
                }
            }
            prepareWritingLayer()
        }
        .onChange(of: session.layerID) { _, _ in prepareWritingLayer() }
        .onChange(of: session.readOnly) { _, _ in prepareWritingLayer() }
        .onChange(of: session.isTurning) { _, _ in prepareWritingLayer() }
        .onChange(of: session.activeHostID) { _, _ in prepareWritingLayer() }
    }

    private func prepareWritingLayer() {
        guard let page = store.pageContent(bookID: bookID, pageID: pageID, placementID: placementID),
              session.canReceiveInput(pageID: page.id, hostID: hostID), !session.readOnly, !session.isWriting,
              session.tool != .eraser, session.tool != .lasso,
              let selected = session.selectedLayer(in: page),
              selected.visible, !selected.locked,
              !selected.accepts(session.tool) else { return }
        do {
            var updated = page
            let id = try updated.writingLayer(for: session.tool, selected: selected.id)
            store.editContent(bookID: bookID, pageID: pageID, placementID: placementID) { $0 = updated }
            session.rememberLayer(id, pageID: page.id)
        } catch { store.error = error.localizedDescription }
    }
}

struct NotebookTurnPreview: Equatable {
    let page: NotePage
    let frame: CGRect
    let viewport: CGSize
    let displayScale: CGFloat
    let assets: URL
    let warmPaper: Bool

    func render() -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = min(displayScale, 1440 / max(viewport.width, viewport.height))
        return UIGraphicsImageRenderer(size: viewport, format: format).image { renderer in
            UIColor(hex: page.stickyColor ?? "#F9F6EE").setFill()
            renderer.fill(CGRect(origin: .zero, size: viewport))
            let context = renderer.cgContext
            context.translateBy(x: frame.minX, y: frame.minY)
            context.scaleBy(x: frame.width / page.canvas.size.width, y: frame.height / page.canvas.size.height)
            PageRenderer.draw(page: page, assets: assets, in: context, warm: warmPaper)
        }
    }
}

private actor NotebookTurnRenderer {
    static let shared = NotebookTurnRenderer()

    func render(_ preview: NotebookTurnPreview) -> UIImage? {
        guard !Task.isCancelled else { return nil }
        return autoreleasepool { preview.render() }
    }
}

struct CurlBook: UIViewControllerRepresentable {
    private final class CoverWindowMount: UIView {
        var windowChanged: ((UIWindow?) -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            windowChanged?(window)
        }
    }
    @ObservedObject var store: NotebookStore
    @ObservedObject var session: WritingSession
    let bookID: UUID
    @Binding var index: Int
    var animated: Bool
    var spread = false
    var spreadAnchor = 0
    var divisions: [CGRect] = []
    var addPartner: (() -> Void)? = nil
    var turnPage: ((Int) -> Void)? = nil
    var stickyPeel: ((StickyPeelEvent) -> Void)? = nil
    var stickyInputEnabled = true
    var stickyControlFrames: [CGRect] = []
    var stickyToolbarVisible = false

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIViewController(context: Context) -> UIPageViewController {
        let controller = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal, options: [.spineLocation: UIPageViewController.SpineLocation.min.rawValue])
        controller.isDoubleSided = false
        controller.delegate = context.coordinator
        controller.view.backgroundColor = UIColor(hex: "#F9F6EE")
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.finishPagePan(_:)))
        pan.delegate = context.coordinator
        pan.maximumNumberOfTouches = 1
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        pan.delaysTouchesBegan = false
        pan.delaysTouchesEnded = false
        controller.view.addGestureRecognizer(pan)
        context.coordinator.fallbackPan = pan
        let drag = FingerPageTurn(target: context.coordinator, action: #selector(Coordinator.dragPage(_:)))
        drag.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        drag.delaysTouchesBegan = false
        drag.delaysTouchesEnded = false
        drag.delegate = context.coordinator
        controller.view.addGestureRecognizer(drag)
        context.coordinator.dragTurn = drag
        context.coordinator.controller = controller
        if let page = context.coordinator.page(at: index) { controller.setViewControllers([page], direction: .forward, animated: false) }
        if stickyPeel != nil {
            let mount = CoverWindowMount(frame: .zero)
            mount.isUserInteractionEnabled = false
            mount.accessibilityElementsHidden = true
            #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("--focused-closed-sticky-tests") {
                mount.frame = CGRect(x: 0, y: 0, width: 1, height: 1)
                mount.isAccessibilityElement = true
                mount.accessibilityElementsHidden = false
                mount.accessibilityIdentifier = "focused-cover-input-trace"
                mount.accessibilityLabel = "Cover input trace"
                session.coverTraceProbe = mount
            }
            #endif
            mount.windowChanged = { [weak coordinator = context.coordinator, weak controller] window in
                guard let coordinator, let controller else { return }
                coordinator.mountCoverInput(on: controller, in: window)
            }
            controller.view.addSubview(mount)
        }
        #if DEBUG && targetEnvironment(simulator)
        FocusedCurlProbe.mount(controller, context.coordinator)
        #endif
        context.coordinator.configureInput(controller)
        return controller
    }
    func updateUIViewController(_ controller: UIPageViewController, context: Context) {
        context.coordinator.parent = self
        context.coordinator.scheduleUpdate(controller)
    }
    static func dismantleUIViewController(_ controller: UIPageViewController, coordinator: Coordinator) {
        coordinator.cancelTurnPreviews()
        if let drag = coordinator.dragTurn { drag.view?.removeGestureRecognizer(drag) }
    }
    /// A stable child container lets the same page canvases move between a
    /// curl and a spread without recreating their drawings or undo managers.
    class SpreadContainer: UIViewController {
        var hosts: [PageHost] = []
        var divisions: [CGRect] = []
        var addPage: (() -> Void)?
        let missing = UIButton(type: .system)
        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = UIColor(hex: "#DDD7CB")
            missing.setTitle("Add next page", for: .normal)
            missing.accessibilityIdentifier = "spread-add-page"
            missing.addTarget(self, action: #selector(addMissing), for: .touchUpInside)
            view.addSubview(missing)
        }
        @objc private func addMissing() { addPage?() }
        func install(_ pages: [PageHost]) {
            loadViewIfNeeded()
            for host in hosts where !pages.contains(where: { $0 === host }) {
                host.willMove(toParent: nil); host.view.removeFromSuperview(); host.removeFromParent()
            }
            let frames = SpreadFrames.pages(in: view.bounds, divisions: divisions)
            for (index, host) in pages.enumerated() where host.parent !== self {
                host.willMove(toParent: nil); host.view.removeFromSuperview(); host.removeFromParent()
                addChild(host)
                host.view.frame = frames[index]
                view.addSubview(host.view); host.didMove(toParent: self)
            }
            hosts = pages; missing.isHidden = pages.count == 2
            view.setNeedsLayout()
        }
        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            let frames = SpreadFrames.pages(in: view.bounds, divisions: divisions)
            for (i, host) in hosts.enumerated() { host.view.frame = frames[i]; host.refreshCanvasGeometry() }
            missing.frame = frames[1]
        }
        func detach() {
            install([])
            willMove(toParent: nil); view.removeFromSuperview(); removeFromParent()
        }
    }
    class PageHost: UIViewController, UIScrollViewDelegate {
        let pageID: UUID
        let hostID: UUID
        let hosting: UIHostingController<NotebookPageView>
        let scroll = UIScrollView()
        private var previousFit: CGFloat = 0
        private var previousWidthFit: Bool?
        private var previousViewport: CGSize = .zero
        var allowsLandscapeWidthFit = true {
            didSet {
                if oldValue != allowsLandscapeWidthFit, isViewLoaded { view.setNeedsLayout() }
            }
        }
        private(set) var canvasGeometry: PageGeometry
        private var resolutionUpdateScheduled = false
        init(pageID: UUID, rootView: NotebookPageView) {
            self.pageID = pageID
            hostID = rootView.hostID
            canvasGeometry = rootView.store.pageContent(bookID: rootView.bookID, pageID: pageID)?.canvas ?? .legacy
            hosting = UIHostingController(rootView: rootView)
            super.init(nibName: nil, bundle: nil)
        }
        @MainActor required dynamic init?(coder aDecoder: NSCoder) { fatalError("Programmatic view") }
        override func viewDidLoad() {
            super.viewDidLoad()
            let root = hosting.rootView
            let stock = root.store.pageContent(bookID: root.bookID, pageID: pageID)?.stickyColor
            view.backgroundColor = UIColor(hex: stock ?? "#F9F6EE")
            scroll.frame = view.bounds; scroll.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            scroll.delaysContentTouches = false
            scroll.delegate = self; scroll.bouncesZoom = true
            scroll.showsHorizontalScrollIndicator = false; scroll.showsVerticalScrollIndicator = false
            scroll.contentInsetAdjustmentBehavior = .never
            scroll.panGestureRecognizer.minimumNumberOfTouches = 1
            scroll.panGestureRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            scroll.pinchGestureRecognizer?.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            view.addSubview(scroll)
            addChild(hosting)
            hosting.safeAreaRegions = []
            hosting.view.frame = canvasGeometry.rect
            scroll.addSubview(hosting.view)
            hosting.didMove(toParent: self)
            scroll.contentSize = canvasGeometry.size
        }
        func refreshCanvasGeometry() {
            let root = hosting.rootView
            let geometry = root.displayPage?.canvas ?? .legacy
            guard geometry != canvasGeometry else { return }
            canvasGeometry = geometry
            guard isViewLoaded else { return }
            scroll.minimumZoomScale = min(1, scroll.minimumZoomScale)
            scroll.maximumZoomScale = max(1, scroll.maximumZoomScale)
            scroll.setZoomScale(1, animated: false)
            hosting.view.frame = geometry.rect
            scroll.contentSize = geometry.size
            previousFit = 0
            view.setNeedsLayout()
        }
        // Keep source coordinates fixed. Extra space is previewed during layout and
        // becomes part of the saved page on the first editing gesture.
        private func measureWritingExtent(in viewport: CGSize) -> Bool {
            var root = hosting.rootView
            guard root.placementID == nil, let book = root.store.notebook(root.bookID),
                  let page = book.pages.first(where: { $0.id == pageID }),
                  book.usesNotebookWritingViewport(page) else { return false }
            let height = root.session.readOnly ? nil : page.writingHeightToFill(viewport)
            if root.measuredWritingHeight != height {
                root.measuredWritingHeight = height
                hosting.rootView = root
                refreshCanvasGeometry()
                let owner = root.session.inputOwner(hostID)
                owner.commitMeasuredPaper = nil
                if let height {
                    owner.commitMeasuredPaper = { [weak owner, weak store = root.store, bookID = book.id, pageID] in
                        owner?.commitMeasuredPaper = nil
                        store?.editPage(bookID, pageID) { $0.extendWritingHeight(to: height) }
                    }
                }
            }
            return !root.session.readOnly
        }

        func resumePageInput() {
            let root = hosting.rootView
            guard isViewLoaded, root.placementID == nil,
                  root.session.canReceiveInput(pageID: pageID, hostID: hostID) else { return }
            view.setNeedsLayout()
            guard view.window != nil else { return }
            view.layoutIfNeeded()
            // Reuse the normal, validated first-stroke sizing path. Do not
            // commit a scroll extension on a previously sized or imported page.
            if root.store.needsDeviceGeometry(bookID: root.bookID, pageID: pageID) {
                measurePaper(in: scroll.bounds.size)
                root.session.inputOwner(hostID).commitMeasuredPaper?()
            }
        }

        private func measurePaper(in viewport: CGSize) {
            var root = hosting.rootView
            guard root.session.canReceiveInput(pageID: pageID, hostID: hostID),
                  root.store.needsDeviceGeometry(bookID: root.bookID, pageID: pageID),
                  let geometry = root.store.deviceGeometry(bookID: root.bookID, viewport: viewport),
                  geometry != root.measuredPaper else { return }
            let firstMeasurement = root.measuredPaper == nil
            root.measuredPaper = geometry
            hosting.rootView = root
            refreshCanvasGeometry()
            guard firstMeasurement else { return }
            let owner = root.session.inputOwner(hostID)
            owner.commitMeasuredPaper = { [weak self, weak owner] in
                owner?.commitMeasuredPaper = nil
                guard let self else { return }
                let current = self.hosting.rootView
                guard let measured = current.measuredPaper,
                      current.session.canReceiveInput(pageID: self.pageID, hostID: self.hostID) else { return }
                current.store.prepareDevicePage(bookID: current.bookID, pageID: self.pageID, geometry: measured)
            }
            // Publishing during UIKit/SwiftUI layout is unsafe. Input can commit the
            // latest measured pane first, before the stroke adds content to the model.
            DispatchQueue.main.async { [weak self, weak owner] in
                owner?.commitMeasuredPaper?()
                self?.hosting.rootView.measuredPaper = nil
                self?.refreshCanvasGeometry()
            }
        }
        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            guard scroll.bounds.width > 0, scroll.bounds.height > 0 else { return }
            let viewport = scroll.bounds.size
            let fillsWritingViewport = measureWritingExtent(in: viewport)
            if !fillsWritingViewport { measurePaper(in: viewport) }
            let widthFit = fillsWritingViewport || (allowsLandscapeWidthFit && viewport.width > viewport.height)
            let presentationChanged = previousWidthFit != widthFit || (!allowsLandscapeWidthFit && previousViewport != viewport)
            previousViewport = viewport
            let fit = fillsWritingViewport ? canvasGeometry.notebookEditingScale(in: viewport) : canvasGeometry.fitScale(in: viewport, fillWidth: widthFit)
            let fullPageScale = fillsWritingViewport ? fit : canvasGeometry.fitScale(in: viewport)
            if presentationChanged || abs(fit - previousFit) > 0.001
                || abs(fullPageScale - scroll.minimumZoomScale) > 0.001 {
                let relative = previousFit > 0 && !presentationChanged ? scroll.zoomScale / previousFit : 1
                scroll.minimumZoomScale = fullPageScale
                scroll.maximumZoomScale = fit * 4
                scroll.zoomScale = min(scroll.maximumZoomScale, max(fullPageScale, fit * relative))
                previousFit = fit
                previousWidthFit = widthFit
            }
            centerPage()
            if presentationChanged {
                scroll.setContentOffset(CGPoint(x: -scroll.contentInset.left, y: -scroll.contentInset.top), animated: false)
            }
            refreshDisplayResolution()
        }
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { hosting.view }
        func cachedDisplayFrame(for geometry: PageGeometry, in viewport: CGSize, fillWidth: Bool) -> CGRect? {
            guard isViewLoaded, previousFit > 0, allowsLandscapeWidthFit, canvasGeometry == geometry,
                  scroll.bounds.size == viewport, previousWidthFit == (fillWidth || viewport.width > viewport.height) else { return nil }
            return hosting.view.convert(hosting.view.bounds, to: view)
        }
        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            centerPage()
            if !isSettlingZoom { refreshDisplayResolution() }
        }
        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            refreshDisplayResolution()
        }
        private var isSettlingZoom: Bool {
            if scroll.isZooming { return true }
            if #available(iOS 17.4, *), scroll.isZoomAnimating { return true }
            return false
        }
        private func refreshDisplayResolution() {
            guard !resolutionUpdateScheduled, !isSettlingZoom else { return }
            resolutionUpdateScheduled = true
            // Publish after UIKit/SwiftUI layout. Pinches reuse the existing
            // backing image; redraw once at the settled resolution afterwards.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.resolutionUpdateScheduled = false
                guard !self.isSettlingZoom else { return }
                self.hosting.rootView.displayResolution.update(zoomScale: self.scroll.zoomScale)
            }
        }
        private func centerPage() {
            let size = scroll.contentSize
            scroll.contentInset = UIEdgeInsets(top: max(0, (scroll.bounds.height - size.height) / 2), left: max(0, (scroll.bounds.width - size.width) / 2), bottom: 0, right: 0)
        }
    }
    class Coordinator: NSObject, UIGestureRecognizerDelegate, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
        var parent: CurlBook
        var shownIndex: Int
        var transitioning = false
        weak var controller: UIPageViewController?
        weak var dragTurn: FingerPageTurn?
        private var fold: PaperFoldView?
        private var targetPage: UUID?
        private var sourcePage: UUID?
        private var appending = false
        private var stickyContact: (size: CGSize, availableBelow: CGFloat)?
        weak var fallbackPan: UIPanGestureRecognizer?
        private var hosts: [UUID: PageHost] = [:]
        private var turnPreviews: [Int: (request: NotebookTurnPreview, task: Task<Void, Never>, image: UIImage?)] = [:]
        private weak var exposedPage: UIImageView?
        private var exposedIndex: Int?
        private(set) var spreadController: SpreadContainer?
        init(_ parent: CurlBook) { self.parent = parent; shownIndex = parent.index }
        private var updateScheduled = false
        func scheduleUpdate(_ controller: UIPageViewController) {
            guard !updateScheduled else { return }
            updateScheduled = true
            // Activating a page publishes SwiftUI state. Perform UIKit changes
            // after the representable update, coalescing to the latest parent.
            DispatchQueue.main.async { [weak self, weak controller] in
                guard let self else { return }
                self.updateScheduled = false
                guard let controller else { return }
                self.update(controller)
            }
        }
        private func update(_ controller: UIPageViewController) {
            guard !transitioning else { return }
            if updateSpread(controller) { cancelTurnPreviews(); return }
            configureInput(controller)
            let pages = parent.store.notebook(parent.bookID)?.pages ?? []
            let index = parent.index
            guard pages.indices.contains(index) else { return }
            let currentHost = controller.viewControllers?.first as? PageHost
            let current = currentHost?.pageID
            if current == pages[index].id {
                if let currentHost, !parent.session.isActive(pageID: currentHost.pageID, hostID: currentHost.hostID) {
                    activate(currentHost)
                }
                currentHost?.refreshCanvasGeometry()
                if let currentHost, parent.stickyPeel == nil,
                   parent.store.needsDeviceGeometry(bookID: parent.bookID, pageID: currentHost.pageID) {
                    currentHost.resumePageInput()
                }
                warmTurnPreviews(around: index, pages: pages, controller: controller)
                return
            }
            guard let page = page(at: index) else { return }
            let oldIndex = current.flatMap { id in pages.firstIndex { $0.id == id } } ?? shownIndex
            parent.session.recordInputEvent("programmatic \(oldIndex)->\(index)")
            shownIndex = index; setTransitioning(true)
            let animate = parent.animated && !UIAccessibility.isReduceMotionEnabled
            controller.setViewControllers([page], direction: index >= oldIndex ? .forward : .reverse,
                                          animated: animate) { [weak self, weak controller] completed in
                guard let self else { return }
                self.parent.session.recordInputEvent("programmatic completion=\(completed)")
                if let visible = controller?.viewControllers?.first as? PageHost { self.activate(visible) }
                self.finishPageTurn(on: controller)
            }
        }
        private func turnPreview(for index: Int, pages: [NotePage], in controller: UIViewController) -> NotebookTurnPreview? {
            let viewport = controller.view.bounds.size
            guard viewport.width > 0, viewport.height > 0, index >= 0, index <= pages.count else { return nil }
            let isNew = index == pages.count
            if isNew && parent.session.readOnly { return nil }
            guard let last = pages.last else { return nil }
            // The not-yet-inserted sheet uses a stable identity within this notebook.
            var sheet = isNew ? NotePage(id: parent.bookID, paper: last.paper, layers: [], sizing: .device) : pages[index].pageForDrawing
            if isNew || parent.store.needsDeviceGeometry(bookID: parent.bookID, pageID: sheet.id) {
                sheet.geometry = parent.store.deviceGeometry(bookID: parent.bookID, viewport: viewport)
                sheet.sizing = .device
            }
            let fillsWritingViewport = !parent.session.readOnly && parent.store.notebook(parent.bookID)?.usesNotebookWritingViewport(sheet) == true
            if fillsWritingViewport, let height = sheet.writingHeightToFill(viewport) { sheet.extendWritingHeight(to: height) }
            let frame = hosts[sheet.id]?.cachedDisplayFrame(for: sheet.canvas, in: viewport, fillWidth: fillsWritingViewport)
                ?? sheet.canvas.initialDisplayFrame(in: viewport, fillWidth: fillsWritingViewport)
            return NotebookTurnPreview(page: sheet, frame: frame, viewport: viewport,
                                       displayScale: controller.view.traitCollection.displayScale, assets: parent.store.assets,
                                       warmPaper: parent.store.library.preferences.warmPaper)
        }

        private func warmTurnPreviews(around index: Int, pages: [NotePage], controller: UIViewController) {
            guard parent.stickyPeel == nil, parent.animated else { cancelTurnPreviews(); return }
            let adjacent = [index + 1, index - 1]
            for key in Array(turnPreviews.keys) where !adjacent.contains(key) {
                turnPreviews.removeValue(forKey: key)?.task.cancel()
            }
            for destination in adjacent {
                guard let preview = turnPreview(for: destination, pages: pages, in: controller) else {
                    turnPreviews.removeValue(forKey: destination)?.task.cancel()
                    continue
                }
                enqueueTurnPreview(preview, for: destination, priority: .utility)
            }
        }

        private func enqueueTurnPreview(_ request: NotebookTurnPreview, for index: Int, priority: TaskPriority) {
            guard turnPreviews[index]?.request != request else { return }
            turnPreviews[index]?.task.cancel()
            let task = Task(priority: priority) { [weak self] in
                guard let image = await NotebookTurnRenderer.shared.render(request), !Task.isCancelled,
                      let self, self.turnPreviews[index]?.request == request else { return }
                self.turnPreviews[index]?.image = image
                if self.exposedIndex == index { self.exposedPage?.image = image }
            }
            turnPreviews[index] = (request, task, nil)
        }

        func cancelTurnPreviews() {
            for entry in turnPreviews.values { entry.task.cancel() }
            turnPreviews.removeAll()
            exposedPage = nil
            exposedIndex = nil
        }

        @objc func dragPage(_ drag: FingerPageTurn) {
            guard let controller, let book = parent.store.notebook(parent.bookID) else { return }
            if let peel = parent.stickyPeel {
                dragSticky(drag, on: controller, apply: peel)
                return
            }
            let width = max(1, controller.view.bounds.width)
            switch drag.state {
            case .began:
                guard !transitioning, let host = controller.viewControllers?.first as? PageHost,
                      let index = book.pages.firstIndex(where: { $0.id == host.pageID }) else { return }
                let forward = drag.travel < 0
                guard forward ? drag.start.x > width / 2 : drag.start.x < width / 2 else { return }
                let nextIndex = index + (forward ? 1 : -1)
                let exists = book.pages.indices.contains(nextIndex)
                guard exists || (forward && !parent.session.readOnly) else { return }
                guard let request = turnPreview(for: nextIndex, pages: book.pages, in: controller) else { return }
                let preview = UIImageView()
                preview.backgroundColor = request.warmPaper ? UIColor(hex: "#F9F6EE") : .white
                enqueueTurnPreview(request, for: nextIndex, priority: .userInitiated)
                preview.image = turnPreviews[nextIndex]?.image
                let color = host.view.backgroundColor ?? UIColor(hex: "#F9F6EE")
                guard let folding = PaperFoldView(surface: controller.view, sign: forward ? -1 : 1, color: color, contact: drag.start, next: preview) else { return }
                sourcePage = host.pageID
                exposedPage = preview
                exposedIndex = nextIndex
                targetPage = exists ? book.pages[nextIndex].id : nil
                appending = !exists
                fold = folding
                controller.view.addSubview(folding)
                setTransitioning(true)
                folding.follow(drag.current)
            case .changed:
                fold?.follow(drag.current)
            case .ended, .cancelled:
                guard let fold else { return }
                fold.follow(drag.current)
                let commit = drag.state == .ended && fold.shouldComplete(drag)
                fold.settle(commit) { [weak self] in
                    guard let self, self.fold === fold else { return }
                    if commit, let source = self.sourcePage, self.parent.session.activePageID == source {
                        var target = self.targetPage
                        if self.appending, self.parent.store.notebook(self.parent.bookID)?.pages.last?.id == source {
                            target = self.parent.store.insertDevicePage(bookID: self.parent.bookID, after: source)
                        }
                        if let target, let position = self.parent.store.notebook(self.parent.bookID)?.pages.firstIndex(where: { $0.id == target }),
                           let host = self.page(at: position) {
                            self.parent.index = position; self.shownIndex = position
                            controller.setViewControllers([host], direction: fold.sign < 0 ? .forward : .reverse, animated: false)
                            self.activate(host)
                        }
                    }
                    fold.removeFromSuperview(); self.fold = nil
                    self.exposedPage = nil; self.exposedIndex = nil
                    self.finishPageTurn(on: controller)
                }
            default: break
            }
        }
        private func dragSticky(_ drag: FingerPageTurn, on controller: UIPageViewController,
                                apply: (StickyPeelEvent) -> Void) {
            let size = controller.view.bounds.size
            if drag.state == .began {
                guard !transitioning, !parent.session.isWriting, size.width > 0, size.height > 0 else { return }
                let localStart = controller.view.convert(drag.start, from: drag.view)
                let availableBelow: CGFloat
                if let window = controller.view.window {
                    let screenStart = window.convert(drag.start, from: drag.view)
                    availableBelow = max(0, window.bounds.maxY - window.safeAreaInsets.bottom - screenStart.y) / size.height
                } else {
                    availableBelow = max(0, size.height - localStart.y) / size.height
                }
                stickyContact = (size, availableBelow)
                setTransitioning(true)
                parent.session.recordCoverInput("begin \(Int(size.width))x\(Int(size.height))")
                apply(.begin(contactX: min(1, max(0, localStart.x / size.width))) { [weak self, weak controller] in
                    guard let self else { return }
                    self.stickyContact = nil
                    self.setTransitioning(false)
                    if let controller { self.scheduleUpdate(controller) }
                })
            }
            guard let initial = stickyContact else { return }
            let resized = StickyPeelPolicy.resized(from: initial.size, to: size)
            let progress = max(0, drag.travel / initial.size.height)
            if !resized && (drag.state == .began || drag.state == .changed) {
                apply(.follow(progress: progress))
                return
            }
            stickyContact = nil
            let commit = StickyPeelPolicy.shouldFile(progress: progress, velocity: drag.velocity / initial.size.height,
                                                     cancelled: resized || drag.state != .ended,
                                                     availableBelow: initial.availableBelow, peak: drag.peakDownwardTravel / initial.size.height)
            parent.session.recordCoverInput("lift \(Int(progress * 100))% \(commit ? "file" : "return")")
            apply(.release(progress: progress, commit: commit))
        }
        @objc func finishPagePan(_ recognizer: UIPanGestureRecognizer) {
            guard recognizer.state == .ended, let view = recognizer.view else { return }
            turnFromPan(recognizer.translation(in: view), width: view.bounds.width)
        }
        func turnFromPan(_ translation: CGPoint, width: CGFloat) {
            guard !parent.spread, !transitioning, !parent.session.isWriting else { return }
            guard let direction = PageTurnPolicy.panDirection(translation, width: width) else { return }
            parent.session.recordInputEvent("page pan completed direction=\(direction)")
            parent.turnPage?(direction)
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            #if DEBUG && targetEnvironment(simulator)
            if FocusedNotebookFixture.edgeInk { return false }
            #endif
            guard touch.type == .direct, let view = gestureRecognizer.view else { return false }
            let stopped = transitioning || parent.spread || parent.session.isWriting || parent.session.stickyShelf.isOpen || parent.session.placingOnPage
            if stopped {
                if parent.stickyPeel != nil { parent.session.recordCoverInput("blocked turn:\(transitioning) spread:\(parent.spread) ink:\(parent.session.isWriting) shelf:\(parent.session.stickyShelf.isOpen) link:\(parent.session.placingOnPage)") }
                return false
            }
            if parent.stickyPeel != nil {
                guard parent.stickyInputEnabled, let sheet = controller?.view, sheet.window != nil else {
                    parent.session.recordCoverInput("blocked editor:\(parent.stickyInputEnabled) window:\(controller?.view.window != nil)")
                    return false
                }
                let point = touch.location(in: sheet)
                let control = parent.stickyControlFrames.contains(where: { $0.contains(point) })
                // A system menu can cover the writing area beyond the toolbar
                // itself. A touch in that presentation belongs to its controls.
                let overlay = parent.stickyToolbarVisible && touch.view?.isDescendant(of: sheet) != true
                guard sheet.bounds.contains(point), !control, !overlay else {
                    parent.session.recordCoverInput("outside \(Int(point.x)),\(Int(point.y)) control:\(control) overlay:\(overlay)")
                    return false
                }
                // A PencilKit/SwiftUI input view can itself be represented by
                // a control. Taps and Pencil stay with their real recipients.
                // The known toolbar hit boxes above exclude actual commands.
                parent.session.recordCoverInput("contact \(Int(point.x)),\(Int(point.y)) window:\(view is UIWindow)")
                return true
            }
            var hit = touch.view
            while let candidate = hit {
                if candidate is UIControl || candidate is AttachmentTouchTarget { return false }
                hit = candidate.superview
            }
            return PageTurnPolicy.isAtEdge(touch.location(in: view).x, width: view.bounds.width)
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            parent.stickyPeel != nil && gestureRecognizer === dragTurn
        }
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer, pan === fallbackPan else { return true }
            let travel = pan.translation(in: pan.view)
            let movement = travel == .zero ? pan.velocity(in: pan.view) : travel
            return abs(movement.x) > abs(movement.y) * 1.25
        }
        func mountCoverInput(on controller: UIPageViewController, in window: UIWindow?) {
            guard parent.stickyPeel != nil, let drag = dragTurn else { return }
            let target: UIView = window ?? controller.view
            guard drag.view !== target else { return }
            drag.view?.removeGestureRecognizer(drag)
            drag.cancelsTouchesInView = false
            target.addGestureRecognizer(drag)
            parent.session.recordCoverInput(window == nil ? "detach" : "mounted")
        }
        func configureInput(_ controller: UIPageViewController) {
            guard !transitioning else { return }
            let canTurn = !parent.spread && !parent.session.isWriting && !parent.session.stickyShelf.isOpen && !parent.session.placingOnPage
            // Gesture-driven turns own their complete interaction; UIKit still
            // provides the programmatic toolbar turns.
            controller.dataSource = nil
            controller.gestureRecognizers.forEach { $0.isEnabled = false }
            // A sheet moves with the contact. Listening from the stable window
            // keeps SwiftUI's transform, scroll containers and the editable
            // canvas from removing the recognizer's original touch target.
            if parent.stickyPeel != nil { mountCoverInput(on: controller, in: controller.view.window) }
            dragTurn?.requiresInwardEdgeDrag = parent.stickyPeel == nil
            dragTurn?.interaction = parent.stickyPeel != nil ? .stickyTear : .pageTurn
            dragTurn?.isEnabled = canTurn && (parent.animated || parent.stickyPeel != nil)
            fallbackPan?.isEnabled = canTurn && !parent.animated && parent.stickyPeel == nil
        }
        @discardableResult func updateSpread(_ controller: UIPageViewController) -> Bool {
            guard !parent.session.isWriting, !transitioning else { return spreadController != nil }
            if parent.spread {
                let container: SpreadContainer
                if let existing = spreadController { container = existing }
                else {
                    // Release the curl's ownership before reparenting its page.
                    controller.setViewControllers([UIViewController()], direction: .forward, animated: false)
                    container = SpreadContainer(); spreadController = container
                    controller.addChild(container)
                    container.view.frame = controller.view.bounds
                    container.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                    controller.view.addSubview(container.view); container.didMove(toParent: controller)
                }
                let pages = [page(at: parent.spreadAnchor), page(at: parent.spreadAnchor + 1)].compactMap { $0 }
                parent.session.spreadHosts = Dictionary(uniqueKeysWithValues: pages.map { ($0.hostID, $0.pageID) })
                container.divisions = parent.divisions; container.addPage = parent.addPartner
                container.missing.isEnabled = !parent.session.readOnly
                container.install(pages)
                if let selected = page(at: parent.index), pages.contains(where: { $0 === selected }),
                   !parent.session.isActive(pageID: selected.pageID, hostID: selected.hostID) { activate(selected) }
                configureInput(controller); trimHosts(near: parent.spreadAnchor)
                return true
            }
            if let container = spreadController {
                container.detach(); spreadController = nil; parent.session.spreadHosts = [:]
                if let selected = page(at: parent.index) {
                    activate(selected)
                    controller.setViewControllers([selected], direction: .forward, animated: false)
                    shownIndex = parent.index
                }
            }
            return false
        }
        // A finger curl installs its real host without a UIKit animation. It can
        // finish layout while input is locked, so measurePaper has to skip it.
        // End the lock and size the visible sheet in the same main-thread turn.
        // A cancelled curl follows the same path for the original page.
        func finishPageTurn(on controller: UIPageViewController?) {
            transitioning = false
            let session = parent.session
            if session.isTurning { session.isTurning = false }
            guard let controller else { return }
            if !parent.spread, parent.stickyPeel == nil,
               let visible = controller.viewControllers?.first as? PageHost,
               session.isActive(pageID: visible.pageID, hostID: visible.hostID) {
                visible.resumePageInput()
            }
            configureInput(controller)
            trimHosts(near: shownIndex)
            scheduleUpdate(controller)
        }

        func setTransitioning(_ value: Bool) {
            parent.session.recordInputEvent("curl=\(value) shown=\(shownIndex) requested=\(parent.index)")
            transitioning = value
            let session = parent.session
            DispatchQueue.main.async { [weak self, weak session] in
                guard self?.transitioning == value else { return }
                session?.isTurning = value
            }
        }
        func page(at index: Int) -> PageHost? {
            guard let book = parent.store.notebook(parent.bookID), book.pages.indices.contains(index) else { return nil }
            let page = book.pages[index]
            if let existing = hosts[page.id] { return existing }
            let host = PageHost(pageID: page.id, rootView: NotebookPageView(store: parent.store, session: parent.session, bookID: parent.bookID, pageID: page.id, hostID: UUID()))
            host.allowsLandscapeWidthFit = parent.stickyPeel == nil
            // A horizontal edge swipe belongs to the page turn. A vertical swipe
            // can scroll as soon as the turn recognizer declines it.
            if let dragTurn { host.scroll.panGestureRecognizer.require(toFail: dragTurn) }
            if let fallbackPan { host.scroll.panGestureRecognizer.require(toFail: fallbackPan) }
            hosts[page.id] = host
            return host
        }
        func activate(_ host: PageHost) {
            parent.session.recordInputEvent("activate=\(parent.store.notebook(parent.bookID)?.pages.firstIndex(where: { $0.id == host.pageID }) ?? -1)")
            if parent.session.activeHostID != host.hostID {
                parent.session.canvas?.resignFirstResponder(); parent.session.canvas = nil
                parent.session.highlightCanvas?.cancelGesture(); parent.session.highlightCanvas = nil
                parent.session.finelinerCanvas?.cancelGesture(); parent.session.finelinerCanvas = nil
            }
            parent.session.activePageID = host.pageID
            parent.session.activeHostID = host.hostID
            if let page = parent.store.pageContent(bookID: parent.bookID, pageID: host.pageID) { parent.session.activateLayer(in: page) }
            host.view.setNeedsLayout()
        }
        func trimHosts(near index: Int) {
            let pages = parent.store.notebook(parent.bookID)?.pages ?? []
            let kept = Set(pages.enumerated().filter { abs($0.offset - index) <= 2 }.map { $0.element.id })
            hosts = hosts.filter { kept.contains($0.key) }
        }
        func pageViewController(_ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController) -> UIViewController? {
            guard !parent.session.isWriting, let host = viewController as? PageHost,
                  let index = parent.store.notebook(parent.bookID)?.pages.firstIndex(where: { $0.id == host.pageID }) else { return nil }
            return page(at: index - 1)
        }
        func pageViewController(_ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController) -> UIViewController? {
            guard !parent.session.isWriting, let host = viewController as? PageHost,
                  let index = parent.store.notebook(parent.bookID)?.pages.firstIndex(where: { $0.id == host.pageID }) else { return nil }
            return page(at: index + 1)
        }
        func pageViewController(_ pageViewController: UIPageViewController, willTransitionTo pendingViewControllers: [UIViewController]) {
            parent.session.recordInputEvent("interactive begin")
            setTransitioning(true)
        }
        func pageViewController(_ pageViewController: UIPageViewController, didFinishAnimating finished: Bool, previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
            parent.session.recordInputEvent("interactive end finished=\(finished) completed=\(completed)")
            if completed, let host = pageViewController.viewControllers?.first as? PageHost,
               let location = parent.store.notebook(parent.bookID)?.pages.firstIndex(where: { $0.id == host.pageID }) {
                shownIndex = location
                activate(host)
                parent.index = location
                if parent.store.library.preferences.haptics { UISelectionFeedbackGenerator().selectionChanged() }
            }
            finishPageTurn(on: pageViewController)
        }
    }
}

enum PageTurnPolicy {
    static func panDirection(_ translation: CGPoint, width: CGFloat) -> Int? {
        let distance = abs(translation.x)
        guard width > 0, distance >= min(72, max(36, width * 0.10)),
              distance > abs(translation.y) * 1.25 else { return nil }
        return translation.x < 0 ? 1 : -1
    }

    static func isAtEdge(_ x: CGFloat, width: CGFloat) -> Bool {
        x >= 0 && x <= width && (x < 28 || x > width - 28)
    }
}
