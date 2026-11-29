import PencilKit
import PDFKit
import SwiftUI

struct FixedBookPages: UIViewControllerRepresentable {
    let shelf: Bookshelf
    let book: ReadingBook
    let options: ReadingOptions
    let layout: ReadingPageLayout
    let command: ReadingCommand?
    let positionChanged: (ReadingPosition, Double) -> Void
    let toggleControls: () -> Void
    var readingGesture: () -> Void = {}

    func makeUIViewController(context: Context) -> FixedBookController { FixedBookController(self) }
    func updateUIViewController(_ controller: FixedBookController, context: Context) { controller.update(self) }
}

final class FixedBookController: UIViewController {
    private var input: FixedBookPages
    private let curl = UIPageViewController(transitionStyle: .pageCurl, navigationOrientation: .horizontal,
                                           options: [.spineLocation: UIPageViewController.SpineLocation.min.rawValue])
    private var readingPage: Int
    private var spread = false
    private lazy var groups = FixedBookController.spreadGroups(pageCount: input.book.pageCount, widePages: widePages())
    private var activeTurn = false
    private var handledCommand: UUID?
    private var fallbackSwipes: [UISwipeGestureRecognizer] = []
    private lazy var artworkPan = UIPanGestureRecognizer(target: self, action: #selector(pannedArtwork(_:)))
    private weak var panningPage: BookPageSurface?
    private var panOrigin = CGPoint.zero

    init(_ input: FixedBookPages) {
        self.input = input
        readingPage = min(input.book.pageCount - 1, max(0, input.book.position.section))
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic reader") }

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(curl)
        curl.isDoubleSided = false
        curl.delegate = self
        curl.view.frame = view.bounds
        curl.view.backgroundColor = input.options.theme.background
        curl.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(curl.view)
        curl.didMove(toParent: self)
        artworkPan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        artworkPan.maximumNumberOfTouches = 1
        artworkPan.delegate = self
        view.addGestureRecognizer(artworkPan)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        view.addGestureRecognizer(tap)
        tap.require(toFail: artworkPan)
        for direction in [UISwipeGestureRecognizer.Direction.left, .right] {
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(swiped(_:)))
            swipe.direction = direction
            swipe.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            swipe.delegate = self
            fallbackSwipes.append(swipe)
            view.addGestureRecognizer(swipe)
            swipe.require(toFail: artworkPan)
        }
        curl.dataSource = self
        for turn in curl.gestureRecognizers where turn is UIPanGestureRecognizer {
            turn.require(toFail: artworkPan)
        }
        show(readingPage, animated: false)
        view.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: "Next page", target: self, selector: #selector(accessibleNext)),
            UIAccessibilityCustomAction(name: "Previous page", target: self, selector: #selector(accessiblePrevious)),
            UIAccessibilityCustomAction(name: "Reading controls", target: self, selector: #selector(accessibleControls))
        ]
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePageLayout()
    }

    private func updatePageLayout() {
        guard !activeTurn, !view.bounds.isEmpty else { return }
        let showsSpread: Bool
        switch input.layout {
        case .automatic:
            showsSpread = input.book.twoPageSpread && view.bounds.width >= 440 && view.bounds.width >= view.bounds.height * 0.82
        case .single:
            showsSpread = false
        case .spread:
            showsSpread = true
        }
        guard showsSpread != spread else { return }
        spread = showsSpread
        show(readingPage, animated: false)
    }

    func update(_ parent: FixedBookPages) {
        input = parent
        if isViewLoaded { refreshReader() }
    }

    private func refreshReader() {
        guard !activeTurn else { return }
        updatePageLayout()
        if current?.theme != input.options.theme || current?.fit != input.options.pageFit {
            curl.view.backgroundColor = input.options.theme.background
            show(readingPage, animated: false, refresh: true)
        }
        current?.setTool(input.options.tool)
        configureGestures()
        guard let command = input.command, command.id != handledCommand else { return }
        handledCommand = command.id
        switch command.action {
        case .turn(let by): advance(by)
        case .jump(let position, _): show(position.section, animated: false)
        }
    }

    private var current: FixedBookSpread? { curl.viewControllers?.first as? FixedBookSpread }

    private func configureGestures() {
        guard !activeTurn else { return }
        let interactive = !UIAccessibility.isReduceMotionEnabled

        // Leave UIKit's delegates installed. Only direct, single-finger pans turn
        // pages. The reader handles edge and center taps itself.
        for gesture in curl.gestureRecognizers {
            gesture.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            if let pan = gesture as? UIPanGestureRecognizer {
                pan.maximumNumberOfTouches = 1
                pan.isEnabled = interactive
            } else {
                gesture.isEnabled = false
            }
        }
        fallbackSwipes.forEach { $0.isEnabled = !interactive }
    }

    private func spreadPages(containing page: Int) -> [Int] {
        (spread ? groups.first { $0.contains(page) } : nil) ?? [page]
    }

    private func makeSpread(pages: [Int]) -> FixedBookSpread {
        FixedBookSpread(shelf: input.shelf, book: input.book, pages: pages, options: input.options)
    }

    private func adjacentPage(to pages: [Int], by step: Int) -> Int? {
        let boundary = (step > 0 ? pages.last : pages.first) ?? readingPage
        let target = boundary + (step > 0 ? 1 : -1)
        return (0..<input.book.pageCount).contains(target) ? target : nil
    }

    private func finishTurn(at page: Int?) {
        activeTurn = false
        if let page { savePosition(page) }
        view.setNeedsLayout()
        // UIKit may still be finalizing the current transition in its callback.
        DispatchQueue.main.async { [weak self] in self?.refreshReader() }
    }

    private func widePages() -> Set<Int> {
        if let saved = input.book.landscapePages { return Set(saved) }
        guard input.book.format == .pdf else { return [] }
        return Self.landscapePDFPages(at: input.shelf.source(input.book))
    }

    static func landscapePDFPages(at source: URL) -> Set<Int> {
        guard let document = PDFDocument(url: source), !document.isLocked else { return [] }
        return Set((0..<document.pageCount).filter { index in
            guard let page = document.page(at: index)?.pageRef,
                  let size = NotebookPDF.canvasGeometry(page)?.rect.size else { return false }
            return size.width > size.height * 1.15
        })
    }

    static func spreadGroups(pageCount: Int, widePages: Set<Int>) -> [[Int]] {
        guard pageCount > 0 else { return [] }
        var groups = [[0]]
        var page = 1
        while page < pageCount {
            let pair = page + 1 < pageCount && !widePages.contains(page) && !widePages.contains(page + 1)
            groups.append(pair ? [page, page + 1] : [page])
            page += pair ? 2 : 1
        }
        return groups
    }

    private func show(_ target: Int, animated: Bool, refresh: Bool = false) {
        guard !activeTurn else { return }
        let valid = min(input.book.pageCount - 1, max(0, target))
        let pages = spreadPages(containing: valid)
        if !refresh, current?.pages == pages {
            if readingPage != valid { savePosition(valid) }
            return
        }
        let controller = makeSpread(pages: pages)
        let direction: UIPageViewController.NavigationDirection = (valid >= readingPage) != input.book.rightToLeft ? .forward : .reverse
        guard animated else {
            curl.setViewControllers([controller], direction: direction, animated: false, completion: nil)
            savePosition(valid)
            configureGestures()
            return
        }
        activeTurn = true
        curl.setViewControllers([controller], direction: direction, animated: true) { [weak self] finished in
            self?.finishTurn(at: finished ? valid : nil)
        }
    }

    private func savePosition(_ page: Int) {
        // A wide view can show the pages around this anchor. Only navigation
        // changes the saved page and the associated reading percentage.
        readingPage = page
        let fraction = Double(page + 1) / Double(input.book.pageCount)
        Task { @MainActor in
            guard self.readingPage == page else { return }
            self.input.positionChanged(ReadingPosition(section: page), fraction)
        }
    }

    private func advance(_ by: Int) {
        guard !activeTurn, by != 0, let target = adjacentPage(to: current?.pages ?? [readingPage], by: by) else { return }
        show(target, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        let fraction = tap.location(in: view).x / max(1, view.bounds.width)
        let edge = fraction < 0.25 ? -1 : fraction > 0.75 ? 1 : 0
        if edge == 0 { input.toggleControls() }
        else { advance(input.book.rightToLeft ? -edge : edge) }
    }

    @objc private func swiped(_ swipe: UISwipeGestureRecognizer) {
        let edge = swipe.direction == .left ? 1 : -1
        advance(input.book.rightToLeft ? -edge : edge)
    }

    @objc private func pannedArtwork(_ pan: UIPanGestureRecognizer) {
        let delta = pan.translation(in: view)
        if pan.state == .began {
            let point = pan.location(in: view)
            let start = CGPoint(x: point.x - delta.x, y: point.y - delta.y)
            panningPage = current?.surface(at: start, in: view)
            panOrigin = panningPage?.readingOffset ?? .zero
            input.readingGesture()
        }
        if [.began, .changed, .ended].contains(pan.state) {
            panningPage?.panReadingPage(from: panOrigin, translation: delta)
        }
        if [.ended, .cancelled, .failed].contains(pan.state) { panningPage = nil }
    }

    @objc private func accessibleNext() -> Bool { advance(1); return true }
    @objc private func accessiblePrevious() -> Bool { advance(-1); return true }
    @objc private func accessibleControls() -> Bool { input.toggleControls(); return true }
}

extension FixedBookController: UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard !activeTurn else { return false }
        guard gestureRecognizer === artworkPan else { return true }
        let delta = artworkPan.translation(in: view), point = artworkPan.location(in: view)
        let start = CGPoint(x: point.x - delta.x, y: point.y - delta.y)
        guard let page = current?.surface(at: start, in: view) else { return false }
        let direction = delta == .zero ? artworkPan.velocity(in: view) : delta
        return page.panAxes.shouldPan(translation: direction, startX: start.x, viewportWidth: view.bounds.width)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        gestureRecognizer === artworkPan && otherGestureRecognizer is UIPinchGestureRecognizer
    }
}

extension FixedBookController: UIPageViewControllerDataSource, UIPageViewControllerDelegate {
    func pageViewController(_ controller: UIPageViewController, viewControllerBefore viewController: UIViewController) -> UIViewController? {
        neighbor(of: viewController, by: input.book.rightToLeft ? 1 : -1)
    }

    func pageViewController(_ controller: UIPageViewController, viewControllerAfter viewController: UIViewController) -> UIViewController? {
        neighbor(of: viewController, by: input.book.rightToLeft ? -1 : 1)
    }

    private func neighbor(of controller: UIViewController, by step: Int) -> FixedBookSpread? {
        guard let page = controller as? FixedBookSpread,
              let target = adjacentPage(to: page.pages, by: step) else { return nil }
        return makeSpread(pages: spreadPages(containing: target))
    }

    func pageViewController(_ controller: UIPageViewController, willTransitionTo pendingViewControllers: [UIViewController]) {
        input.readingGesture()
        activeTurn = true
    }

    func pageViewController(_ controller: UIPageViewController, didFinishAnimating finished: Bool,
                            previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
        var target: Int?
        if completed, let pages = current?.pages, let first = pages.first, !pages.contains(readingPage) {
            target = first > readingPage ? first : pages.last
        }
        finishTurn(at: target)
    }
}

private final class FixedBookSpread: UIViewController {
    let pages: [Int]
    private let shelf: Bookshelf
    private let book: ReadingBook
    private let options: ReadingOptions
    private var surfaces: [BookPageSurface] = []
    var theme: ReadingTheme { options.theme }
    var fit: ReadingPageFit { options.pageFit }

    init(shelf: Bookshelf, book: ReadingBook, pages: [Int], options: ReadingOptions) {
        self.shelf = shelf
        self.book = book
        self.pages = pages
        self.options = options
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic spread") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = options.theme.background
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = 3
        stack.distribution = .fillEqually
        let ordered = book.rightToLeft ? Array(pages.reversed()) : pages
        for page in ordered {
            let surface = BookPageSurface(shelf: shelf, book: book, index: page, options: options)
            surfaces.append(surface)
            stack.addArrangedSubview(surface)
        }
        stack.frame = view.bounds
        stack.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(stack)
    }

    func setTool(_ tool: ReadingTool) {
        surfaces.forEach { $0.setTool(tool) }
    }

    func surface(at point: CGPoint, in viewport: UIView) -> BookPageSurface? {
        surfaces.first { $0.bounds.contains($0.convert(point, from: viewport)) }
    }
}

struct ReadingPanAxes: Decodable, Equatable {
    let horizontal: Bool
    let vertical: Bool

    func allowsHorizontalTurn(at x: CGFloat, width: CGFloat) -> Bool {
        // A clipped image can be explored from its center. Its outer quarters
        // stay available for turns, matching the reader's tap targets.
        !horizontal || x <= width * 0.25 || x >= width * 0.75
    }

    func shouldPan(translation: CGPoint, startX: CGFloat, viewportWidth: CGFloat) -> Bool {
        if abs(translation.x) > abs(translation.y) {
            return !allowsHorizontalTurn(at: startX, width: viewportWidth)
        }
        return vertical
    }
}

final class BookPageSurface: UIView, UIScrollViewDelegate, PKCanvasViewDelegate {
    private let shelf: Bookshelf
    private let book: ReadingBook
    private let index: Int
    private let scroll = UIScrollView()
    private let content = UIView()
    let canvas = PKCanvasView()
    private let artwork: BookArtwork
    private let pageFit: ReadingPageFit
    private var previousSize = CGSize.zero
    private var drawingInProgress = false
    private var savedDrawing = PKDrawing()

    init(shelf: Bookshelf, book: ReadingBook, index: Int, options: ReadingOptions) {
        self.shelf = shelf
        self.book = book
        self.index = index
        pageFit = options.pageFit
        artwork = BookArtwork(shelf: shelf, book: book, index: index)
        super.init(frame: .zero)
        backgroundColor = options.theme.background
        scroll.delegate = self
        scroll.delaysContentTouches = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.panGestureRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        // The parent owns one-finger navigation across all curl and PencilKit
        // hit targets. UIScrollView still handles two-finger zoom and pan.
        scroll.panGestureRecognizer.minimumNumberOfTouches = 2
        scroll.pinchGestureRecognizer?.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        addSubview(scroll)
        scroll.addSubview(content)
        content.frame.size = artwork.paperSize
        scroll.contentSize = artwork.paperSize
        artwork.frame = content.bounds
        content.addSubview(artwork)
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.drawingPolicy = .pencilOnly
        canvas.drawingGestureRecognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        canvas.isScrollEnabled = false
        canvas.pinchGestureRecognizer?.isEnabled = false
        canvas.delaysContentTouches = false
        canvas.canCancelContentTouches = false
        canvas.frame = content.bounds
        if let data = shelf.drawing(book.id, page: index), let drawing = try? PKDrawing(data: data) {
            canvas.drawing = drawing
            savedDrawing = drawing
        }
        canvas.delegate = self
        NotificationCenter.default.addObserver(self, selector: #selector(flushInterruptedStroke(_:)),
                                               name: UIApplication.willResignActiveNotification, object: nil)
        setTool(options.tool)
        content.addSubview(canvas)
        accessibilityLabel = "Page \(index + 1)"
    }

    required init?(coder: NSCoder) { fatalError("Programmatic page") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != previousSize, bounds.width > 0, bounds.height > 0 else { return }
        let oldRange = scroll.contentSize.height - previousSize.height
        let oldFraction = previousSize != .zero && oldRange > 1
            ? min(1, max(0, scroll.contentOffset.y / oldRange)) : 0
        previousSize = bounds.size
        scroll.frame = bounds
        let fit = min(bounds.width / artwork.paperSize.width, bounds.height / artwork.paperSize.height)
        scroll.maximumZoomScale = max(fit * 6, 1)
        scroll.minimumZoomScale = fit
        let initial = pageFit == .fill ? max(bounds.width / artwork.paperSize.width, bounds.height / artwork.paperSize.height) : fit
        scroll.maximumZoomScale = max(scroll.maximumZoomScale, initial * 3)
        scroll.setZoomScale(initial, animated: false)
        scroll.contentSize = content.frame.size
        scrollViewDidZoom(scroll)
        scroll.contentOffset = CGPoint(x: max(0, (scroll.contentSize.width - bounds.width) / 2) - scroll.contentInset.left,
                                       y: max(0, scroll.contentSize.height - bounds.height) * oldFraction - scroll.contentInset.top)
        updateScrollAccessibility()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { content }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        let x = max(0, (scroll.bounds.width - content.frame.width) / 2)
        let y = max(0, (scroll.bounds.height - content.frame.height) / 2)
        scroll.contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
        updateScrollAccessibility()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateScrollAccessibility()
    }

    var readingOffset: CGPoint { scroll.contentOffset }

    var panAxes: ReadingPanAxes {
        ReadingPanAxes(horizontal: scroll.contentSize.width > scroll.bounds.width + 1,
                       vertical: scroll.contentSize.height > scroll.bounds.height + 1)
    }

    func panReadingPage(from origin: CGPoint, translation: CGPoint) {
        let x = panAxes.horizontal ? min(max(0, scroll.contentSize.width - scroll.bounds.width),
                                         max(0, origin.x - translation.x)) : origin.x
        let y = panAxes.vertical ? min(max(0, scroll.contentSize.height - scroll.bounds.height),
                                       max(0, origin.y - translation.y)) : origin.y
        scroll.setContentOffset(CGPoint(x: x, y: y), animated: false)
        updateScrollAccessibility()
    }

    private func updateScrollAccessibility() {
        let range = scroll.contentSize.height - scroll.bounds.height
        if range > 1 {
            let fraction = min(1, max(0, scroll.contentOffset.y / range))
            artwork.accessibilityValue = "\(Int((100 * fraction).rounded()))% down page"
        } else {
            artwork.accessibilityValue = nil
        }
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        artwork.contentScaleFactor = min(3, max(1, scale * traitCollection.displayScale))
        artwork.setNeedsDisplay()
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        if window != nil && newWindow == nil { saveInkIfChanged() }
        super.willMove(toWindow: newWindow)
    }

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) { drawingInProgress = true }
    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        drawingInProgress = false
        saveInkIfChanged()
    }
    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        if !drawingInProgress { saveInkIfChanged() }
    }
    @objc private func flushInterruptedStroke(_ notification: Notification) { saveInkIfChanged() }

    private func saveInkIfChanged() {
        let drawing = canvas.drawing
        guard drawing != savedDrawing else { return }
        do {
            try shelf.saveDrawing(drawing.dataRepresentation(), bookID: book.id, page: index)
            savedDrawing = drawing
        }
        catch { shelf.error = error.localizedDescription }
    }

    func setTool(_ tool: ReadingTool) {
        canvas.isUserInteractionEnabled = tool != .off
        switch tool {
        case .highlight: canvas.tool = PKInkingTool(.marker, color: UIColor(red: 0.99, green: 0.82, blue: 0.25, alpha: 0.48), width: 21)
        case .underline, .pen: canvas.tool = PKInkingTool(.pen, color: UIColor(hex: "#AC5D50"), width: 3)
        case .erase: canvas.tool = PKEraserTool(.vector)
        case .off: break
        }
    }
}

private final class BookArtwork: UIView {
    private let comic: UIImage?
    private let pdf: PDFPageReference?
    private let folder: URL
    private let gray: Bool
    let paperSize: CGSize

    init(shelf: Bookshelf, book: ReadingBook, index: Int) {
        let url = shelf.source(book)
        folder = url.deletingLastPathComponent()
        let reference = PDFPageReference(file: url.lastPathComponent, index: index)
        if book.format == .pdf, let page = NotebookPDF.page(reference, assets: folder)?.pageRef,
           let geometry = NotebookPDF.canvasGeometry(page) {
            pdf = reference
            comic = nil
            paperSize = geometry.rect.size
        } else if book.format == .cbz, let image = UIImage(contentsOfFile: shelf.comicPage(book, index).path),
                  image.size.width > 0 && image.size.height > 0 {
            pdf = nil
            comic = image
            let scale = 1100 / max(image.size.width, image.size.height)
            paperSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        } else {
            pdf = nil
            comic = nil
            paperSize = CGSize(width: 768, height: 1024)
        }
        gray = !book.originalColor
        super.init(frame: .zero)
        backgroundColor = .white
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityIdentifier = "reading-artwork-\(index + 1)"
        accessibilityLabel = pdf == nil && comic == nil ? "Page \(index + 1) unavailable" : "Page \(index + 1)"
    }

    required init?(coder: NSCoder) { fatalError("Programmatic artwork") }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        if gray {
            context.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        if let pdf {
            NotebookPDF.draw(pdf, assets: folder, in: context, rect: bounds)
        } else if let comic {
            comic.draw(in: bounds)
        } else {
            let message = "This page could not be opened." as NSString
            message.draw(at: CGPoint(x: 20, y: 32), withAttributes: [.font: UIFont.systemFont(ofSize: 24)])
        }
        if gray {
            context.setBlendMode(.saturation)
            context.setFillColor(UIColor.gray.cgColor)
            context.fill(bounds)
            context.endTransparencyLayer()
        }
    }
}
