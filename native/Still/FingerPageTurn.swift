import UIKit
import CoreImage.CIFilterBuiltins
import UIKit.UIGestureRecognizerSubclass

/// Direct finger input for an ordinary horizontal page turn or a downward cover tear.
final class FingerPageTurn: UIGestureRecognizer {
    enum Interaction { case pageTurn, stickyTear }
    var accepts: (CGPoint) -> Bool = { _ in true }
    var requiresInwardEdgeDrag = true
    var interaction = Interaction.pageTurn
    var tracksMovingSheet: Bool { interaction == .stickyTear }
    private(set) var start = CGPoint.zero
    private(set) var current = CGPoint.zero
    var travel: CGFloat { displacement(at: current) }
    private(set) var velocity: CGFloat = 0
    private(set) var peakDownwardTravel: CGFloat = 0
    private var previousTime: TimeInterval = 0
    private var tracked: UITouch?
    private var windowStart: CGPoint?

    private func displacement(at point: CGPoint) -> CGFloat {
        interaction == .stickyTear ? point.y - start.y : point.x - start.x
    }

    private func location(_ touch: UITouch) -> CGPoint {
        guard let windowStart, let window = view?.window else { return touch.location(in: view) }
        let point = touch.location(in: window)
        return CGPoint(x: start.x + point.x - windowStart.x, y: start.y + point.y - windowStart.y)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard tracked == nil, touches.count == 1, let touch = touches.first, touch.type == .direct,
              accepts(touch.location(in: view)) else { state = state == .possible ? .failed : .cancelled; return }
        tracked = touch
        start = touch.location(in: view)
        if tracksMovingSheet, let window = view?.window { windowStart = touch.location(in: window) }
        current = start
        previousTime = touch.timestamp
    }
    static func initialState(from start: CGPoint, to point: CGPoint, width: CGFloat,
                             requiresInwardEdgeDrag: Bool, interaction: Interaction = .pageTurn) -> UIGestureRecognizer.State {
        let dx = point.x - start.x, dy = point.y - start.y
        if interaction == .stickyTear {
            let reach = max(abs(dx), abs(dy))
            guard reach >= 4 else { return .possible }
            if dy >= 4 && dy > abs(dx) * 1.10 { return .began }
            if dy <= -4 || abs(dx) > max(6, abs(dy) * 1.20) || reach >= 14 { return .failed }
            return .possible
        }
        guard max(abs(dx), abs(dy)) >= 2 else { return .possible }
        guard abs(dx) > abs(dy) else { return .failed }
        if requiresInwardEdgeDrag, PageTurnPolicy.isAtEdge(start.x, width: width) {
            // Let a small outward wobble reverse. The touched edge owns this turn.
            let inward = start.x < width / 2 ? dx : -dx
            if inward <= 0 { return .possible }
        }
        return .began
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = tracked, touches.contains(touch) else { return }
        let point = location(touch)
        if state == .possible {
            let intent = Self.initialState(from: start, to: point, width: view?.bounds.width ?? 0,
                                           requiresInwardEdgeDrag: requiresInwardEdgeDrag, interaction: interaction)
            if intent == .possible { return }
            if intent == .failed { state = .failed; return }
        }
        let elapsed = touch.timestamp - previousTime
        if elapsed > 0 { velocity = (displacement(at: point) - travel) / CGFloat(elapsed) }
        current = point
        if tracksMovingSheet { peakDownwardTravel = max(peakDownwardTravel, travel) }
        previousTime = touch.timestamp
        state = state == .possible ? .began : .changed
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if let touch = tracked, touches.contains(touch) {
            current = location(touch)
            if touch.timestamp - previousTime > 0.12 { velocity = 0 }
        }
        state = state == .possible ? .failed : .ended
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = state == .possible ? .failed : .cancelled
    }
    override func reset() { super.reset(); tracked = nil; windowStart = nil; current = start; velocity = 0; peakDownwardTravel = 0 }
}

/// Both sides of the moving sheet use the outgoing page. The space beyond
/// its free edge shows the actual destination underneath.
final class PaperFoldView: UIView {
    private static let renderer = CIContext(options: [.cacheIntermediates: false])
    private let curl = CIFilter.pageCurlWithShadowTransition()
    private let face: UIImage
    private let grip: CGPoint
    private let sheet = UIImageView()
    private var settleLink: CADisplayLink?
    private var settleStart: CFTimeInterval = 0
    private var settleFrom: CGFloat = 0
    private var settleTo: CGFloat = 0
    private var finished: (() -> Void)?
    let sign: CGFloat
    private(set) var progress: CGFloat = 0

    init?(surface: UIView, sign: CGFloat, color: UIColor, contact: CGPoint, next: UIView? = nil) {
        let size = surface.bounds.size
        guard size.width > 0, size.height > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = min(surface.traitCollection.displayScale, 1440 / max(size.width, size.height))
        format.opaque = true
        face = UIGraphicsImageRenderer(size: size, format: format).image { context in
            color.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            if !surface.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: false) {
                surface.layer.render(in: context.cgContext)
            }
        }
        guard let pixels = face.cgImage else { return nil }
        self.sign = sign
        grip = contact
        super.init(frame: surface.bounds)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        clipsToBounds = true
        if let next { next.frame = bounds; addSubview(next) }
        sheet.frame = bounds
        sheet.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        sheet.contentMode = .scaleToFill
        addSubview(sheet)
        let front = CIImage(cgImage: pixels)
        let paper = color.resolvedColor(with: surface.traitCollection)
        let reverseWash = CIImage(color: CIColor(color: paper.withAlphaComponent(0.78))).cropped(to: front.extent)
        curl.inputImage = front
        curl.backsideImage = reverseWash.composited(over: front)
        // Keep the destination live below the sheet, including the EPUB web view.
        curl.targetImage = CIImage(color: .clear).cropped(to: front.extent)
        curl.extent = front.extent
        curl.shadowExtent = front.extent
        curl.shadowAmount = 0.55
        follow(contact)
    }
    required init?(coder: NSCoder) { fatalError("Programmatic fold") }

    func follow(_ finger: CGPoint) {
        let inward = max(0, sign * (finger.x - grip.x))
        // Upper and lower corners lift diagonally even on a level pull. Steering
        // vertically adds the direction of the pull in Core Image's y-up space.
        let corner = min(1, max(0, grip.y / bounds.height)) - 0.5
        let steering = atan2(grip.y - finger.y, max(inward, bounds.width * 0.08))
        let tilt = min(.pi / 3, max(-.pi / 3, corner * 0.9 + steering))
        curl.angle = Float(sign < 0 ? .pi - tilt : tilt)
        update(inward / bounds.width)
    }

    func update(_ fraction: CGFloat) {
        progress = min(1, max(0, fraction))
        sheet.isHidden = progress >= 1
        if progress == 0 { sheet.image = face; return }
        guard progress < 1 else { return }
        // The edge first lifts in a tight roll, then bows as the sheet opens.
        let radius = curl.extent.width * (0.025 + 0.06 * sin(.pi * progress))
        curl.radius = Float(radius)
        curl.shadowSize = Float(radius * 0.88)
        curl.time = Float(progress)
        if let frame = curl.outputImage,
           let pixels = Self.renderer.createCGImage(frame, from: curl.extent) {
            sheet.image = UIImage(cgImage: pixels, scale: face.scale, orientation: .up)
        }
    }

    func shouldComplete(_ gesture: FingerPageTurn) -> Bool {
        let inwardVelocity = sign * gesture.velocity
        if inwardVelocity < -400 { return false }
        return progress > 0.33 || (progress > 0.055 && inwardVelocity > 400)
    }

    func settle(_ complete: Bool, completion: @escaping () -> Void) {
        settleLink?.invalidate()
        settleFrom = progress; settleTo = complete ? 1 : 0
        guard !UIAccessibility.isReduceMotionEnabled, settleFrom != settleTo, window != nil else {
            update(settleTo); completion(); return
        }
        finished = completion
        settleStart = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(advance))
        settleLink = link
        link.add(to: .main, forMode: .common)
    }

    @objc private func advance() {
        let time = min(1, CGFloat((CACurrentMediaTime() - settleStart) / 0.17))
        let remaining = 1 - time
        update(settleTo + (settleFrom - settleTo) * remaining * remaining)
        if time >= 1 {
            settleLink?.invalidate(); settleLink = nil
            let completion = finished; finished = nil; completion?()
        }
    }
}
