import SwiftUI
import UIKit

struct PageTextItem: Identifiable {
    let layerID: UUID
    let locked: Bool
    let opacity: CGFloat
    var block: PageTextBlock
    var id: UUID { block.id }
}

struct PageTextSurface: UIViewRepresentable {
    var items: [PageTextItem]
    var editable: Bool
    var selectedID: UUID?
    let select: (UUID?) -> Void
    let claim: (UUID) -> Bool
    let save: (PageTextItem, PageTextBlock) -> Bool
    let edit: (PageTextItem) -> Void

    func makeUIView(context: Context) -> PageTextCanvas { PageTextCanvas() }
    func updateUIView(_ view: PageTextCanvas, context: Context) { view.configure(self) }
    static func dismantleUIView(_ view: PageTextCanvas, coordinator: ()) { view.detach() }
}

// Observe direct touches on the hosting view. The overlay itself never becomes the Pencil's hit target.
final class PageTextCanvas: UIView, UIGestureRecognizerDelegate {
    private var input: PageTextSurface?
    private var selected: UUID?
    private enum Mode { case move, rotate, scale }
    private var drag: (item: PageTextItem, start: CGPoint, mode: Mode)?
    private var contact: (item: PageTextItem, start: CGPoint, mode: Mode)?
    private var preview: PageTextBlock?
    private weak var host: UIView?
    private let tap = UITapGestureRecognizer()
    private let doubleTap = UITapGestureRecognizer()
    private let pan = UIPanGestureRecognizer()

    init() {
        super.init(frame: .zero)
        isOpaque = false
        isUserInteractionEnabled = false
        backgroundColor = .clear
        doubleTap.numberOfTapsRequired = 2
        tap.require(toFail: doubleTap)
        pan.maximumNumberOfTouches = 1
        for gesture in [tap, doubleTap, pan] as [UIGestureRecognizer] {
            gesture.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            gesture.delegate = self
            gesture.cancelsTouchesInView = false
        }
        tap.addTarget(self, action: #selector(selectText(_:)))
        doubleTap.addTarget(self, action: #selector(editText(_:)))
        pan.addTarget(self, action: #selector(moveText(_:)))
    }
    required init?(coder: NSCoder) { fatalError("Programmatic text canvas") }

    private final class AccessibleText: UIAccessibilityElement {
        var activate: (() -> Bool)?
        override func accessibilityActivate() -> Bool { activate?() ?? false }
    }
    private var accessible: [UUID: AccessibleText] = [:]

    func configure(_ value: PageTextSurface) {
        input = value
        selected = value.selectedID
        var next: [UUID: AccessibleText] = [:]
        accessibilityElements = value.items.map { item in
            let element = accessible[item.id] ?? AccessibleText(accessibilityContainer: self)
            element.accessibilityTraits = value.editable && !item.locked ? .button : .staticText
            element.accessibilityLabel = item.block.text
            element.accessibilityIdentifier = "converted-word-" + item.id.uuidString
            element.accessibilityFrameInContainerSpace = item.block.frame
            element.activate = { [weak self] in
                guard let input = self?.input, input.editable, !item.locked, input.claim(item.layerID) else { return false }
                input.edit(item)
                return true
            }
            next[item.id] = element
            return element
        }
        if value.editable, let focus = value.items.first(where: { $0.id == selected && !$0.locked }) {
            let controls = handles(focus.block).enumerated().map { index, point in
                let element = UIAccessibilityElement(accessibilityContainer: self)
                element.accessibilityIdentifier = index == 0 ? "text-rotation-handle" : "text-scale-handle-\(index)"
                element.accessibilityLabel = index == 0 ? "Rotation handle" : "Scale handle"
                element.accessibilityFrameInContainerSpace = CGRect(x: point.x - 6 * unit, y: point.y - 6 * unit,
                                                                   width: 12 * unit, height: 12 * unit)
                return element
            }
            accessibilityElements?.append(contentsOf: controls)
        }
        accessible = next
        if !value.editable || !value.items.contains(where: { $0.id == selected && !$0.locked }) {
            selected = nil; drag = nil; preview = nil
        }
        setNeedsDisplay()
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        detach()
        guard window != nil else { return }
        var owner: UIResponder? = self
        while let value = owner {
            if let controller = value as? UIViewController { host = controller.view; break }
            owner = value.next
        }
        guard let host else { return }
        for gesture in [tap, doubleTap, pan] as [UIGestureRecognizer] { host.addGestureRecognizer(gesture) }
    }
    func detach() {
        for gesture in [tap, doubleTap, pan] as [UIGestureRecognizer] { gesture.view?.removeGestureRecognizer(gesture) }
        host = nil
        contact = nil
        preview = nil
        drag = nil
    }
    private var unit: CGFloat { 1 / max(0.01, convert(CGRect(x: 0, y: 0, width: 1, height: 1), to: window).width) }
    private func handles(_ b: PageTextBlock) -> [CGPoint] {
        let r = b.localRect
        return [CGPoint(x: 0, y: r.minY - 22 * unit / b.scale),
                CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)].map { $0.applying(b.transform) }
    }
    private func hit(_ point: CGPoint) -> (PageTextItem, Mode)? {
        guard bounds.contains(point), let input, input.editable else { return nil }
        if let focus = input.items.first(where: { $0.id == selected && !$0.locked }) {
            let nearest = handles(focus.block).enumerated().map { ($0.offset, hypot(point.x-$0.element.x, point.y-$0.element.y)) }
                .min { $0.1 < $1.1 }
            if let (i, d) = nearest, d < 11 * unit { return (focus, i == 0 ? .rotate : .scale) }
        }
        for item in input.items.reversed() where !item.locked && item.block.valid {
            let b = item.block
            if b.localRect.insetBy(dx: -3 * unit / b.scale, dy: -3 * unit / b.scale)
                .contains(point.applying(b.transform.inverted())) { return (item, .move) }
        }
        return nil
    }
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard input?.editable == true, touch.type == .direct, bounds.contains(touch.location(in: self)) else { return false }
        var v = touch.view
        while let candidate = v, candidate !== host {
            if candidate is UIControl { return false }
            v = candidate.superview
        }
        let point = touch.location(in: self)
        let target = hit(point)
        if gesture === pan {
            contact = target.map { ($0.0, point, $0.1) }
            return contact != nil
        }
        return target != nil || (gesture === tap && selected != nil)
    }
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        gesture === pan && (other is FingerPageTurn || other is UIPanGestureRecognizer) && other !== pan
    }
    @objc private func selectText(_ gesture: UITapGestureRecognizer) {
        if let (item, _) = hit(gesture.location(in: self)), input?.claim(item.layerID) == true { selected = item.id }
        else { selected = nil }
        input?.select(selected)
        setNeedsDisplay()
    }
    @objc private func editText(_ gesture: UITapGestureRecognizer) {
        if let (item, _) = hit(gesture.location(in: self)), input?.claim(item.layerID) == true {
            selected = item.id; input?.select(selected); setNeedsDisplay(); input?.edit(item)
        }
    }
    @objc private func moveText(_ gesture: UIPanGestureRecognizer) {
        let p = gesture.location(in: self)
        if gesture.state == .began {
            guard let contact, input?.claim(contact.item.layerID) == true else { return }
            selected = contact.item.id
            input?.select(selected)
            drag = contact
            self.contact = nil
        }
        guard let drag else { return }
        var b = drag.item.block
        let center = b.center
        switch drag.mode {
        case .move:
            b.center.x = min(bounds.maxX, max(0, center.x + p.x - drag.start.x))
            b.center.y = min(bounds.maxY, max(0, center.y + p.y - drag.start.y))
        case .rotate:
            b.angle += atan2(p.y-center.y, p.x-center.x) - atan2(drag.start.y-center.y, drag.start.x-center.x)
        case .scale:
            let radius = max(1, hypot(drag.start.x-center.x, drag.start.y-center.y))
            b.scale = min(16, max(0.1, b.scale * hypot(p.x-center.x, p.y-center.y) / radius))
        }
        preview = b
        if gesture.state == .ended || gesture.state == .cancelled || gesture.state == .failed {
            if gesture.state == .ended, input?.save(drag.item, b) == true,
               let i = input?.items.firstIndex(where: { $0.id == b.id }) { input?.items[i].block = b }
            self.drag = nil; preview = nil
        }
        setNeedsDisplay()
    }
    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), let input else { return }
        for item in input.items {
            context.saveGState(); context.setAlpha(item.opacity)
            (preview?.id == item.id ? preview! : item.block).draw(in: context)
            context.restoreGState()
        }
        guard let item = input.items.first(where: { $0.id == selected }) else { return }
        let b = preview ?? item.block
        let points = handles(b)
        context.setLineWidth(unit * 1.25)
        context.setStrokeColor(UIColor.darkGray.cgColor)
        context.setFillColor(UIColor.white.cgColor)
        context.move(to: points[1])
        for p in points.dropFirst(2) { context.addLine(to: p) }
        context.closePath()
        context.move(to: CGPoint(x: (points[1].x + points[2].x)/2, y: (points[1].y + points[2].y)/2))
        context.addLine(to: points[0])
        context.strokePath()
        for (i, p) in points.enumerated() {
            let r = CGRect(x: p.x-4*unit, y: p.y-4*unit, width: 8*unit, height: 8*unit)
            if i == 0 { context.addEllipse(in: r) } else { context.addRect(r) }
            context.drawPath(using: .fillStroke)
        }
    }
}
