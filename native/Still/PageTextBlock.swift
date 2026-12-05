import UIKit

struct PageTextBlock: Identifiable, Codable, Equatable {
    var id = UUID()
    var text: String
    var center: CGPoint
    var size: CGSize
    var fontSize: CGFloat
    var scale: CGFloat = 1
    var angle: CGFloat = 0

    init(text: String, fitting rect: CGRect) {
        self.text = text
        center = CGPoint(x: rect.midX, y: rect.midY)
        size = CGSize(width: max(2, rect.width), height: max(2, rect.height))
        fontSize = 1
        var low: CGFloat = 1, high = min(256, size.height)
        for _ in 0..<12 {
            let trial = (low + high) / 2
            let measured = measure(at: trial)
            if measured.height <= size.height && measured.width <= size.width { low = trial } else { high = trial }
        }
        fontSize = low
    }

    var valid: Bool {
        [center.x, center.y, size.width, size.height, fontSize, scale, angle].allSatisfy(\.isFinite)
            && size.width > 0 && size.height > 0 && fontSize > 0 && scale > 0 && !text.isEmpty
    }
    var transform: CGAffineTransform {
        CGAffineTransform(translationX: center.x, y: center.y).rotated(by: angle).scaledBy(x: scale, y: scale)
    }
    var localRect: CGRect { CGRect(x: -size.width/2, y: -size.height/2, width: size.width, height: size.height) }
    var frame: CGRect { localRect.applying(transform) }

    private func attributes(at points: CGFloat) -> [NSAttributedString.Key: Any] {
        [.font: UIFont(name: "Georgia", size: points) ?? UIFont.systemFont(ofSize: points),
         .foregroundColor: UIColor(hex: "#34382F")]
    }
    private func measure(at points: CGFloat) -> CGSize {
        (text as NSString).boundingRect(with: CGSize(width: size.width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attributes(at: points), context: nil).size
    }
    mutating func edit(_ value: String) {
        let corner = CGPoint(x: localRect.minX, y: localRect.minY).applying(transform)
        text = value
        size.height = max(fontSize * 1.25, ceil(measure(at: fontSize).height))
        let next = CGPoint(x: localRect.minX, y: localRect.minY).applying(transform)
        center.x += corner.x - next.x
        center.y += corner.y - next.y
    }
    func draw(in context: CGContext) {
        guard valid else { return }
        context.saveGState()
        context.concatenate(transform)
        UIGraphicsPushContext(context)
        (text as NSString).draw(with: localRect, options: [.usesLineFragmentOrigin, .usesFontLeading],
                                attributes: attributes(at: fontSize), context: nil)
        UIGraphicsPopContext()
        context.restoreGState()
    }
}

extension NotePage {
    var withoutTextBlocks: NotePage {
        guard layers.contains(where: { $0.textBlocks != nil }) else { return self }
        var copy = self
        for i in copy.layers.indices { copy.layers[i].textBlocks = nil }
        return copy
    }

    var positionedText: String {
        layers.filter(\.visible).flatMap { $0.textBlocks ?? [] }.map(\.text).joined(separator: "\n")
    }
    func drawTextBlocks(in context: CGContext) {
        for layer in layers where layer.visible && layer.opacity > 0 {
            guard let blocks = layer.textBlocks else { continue }
            context.saveGState()
            context.setAlpha(layer.opacity)
            for block in blocks { block.draw(in: context) }
            context.restoreGState()
        }
    }
}
