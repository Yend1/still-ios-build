import UIKit

enum PreviewPaper {
    struct Geometry: Decodable {
        var lines: [[Double]]
        var circles: [[Double]]
        var labels: [Label]
    }
    struct Label: Decodable { var text: String; var x: Double; var y: Double; var size: Double }
    static let templates: [String: Geometry] = {
        guard let url = Bundle.main.url(forResource: "preview-paper", withExtension: "json"),
              let data = try? Data(contentsOf: url), let templates = try? JSONDecoder().decode([String: Geometry].self, from: data) else { return [:] }
        return templates
    }()
    @discardableResult static func draw(_ paper: Paper, context: CGContext) -> Bool {
        guard let geometry = templates[paper.rawValue] else { return false }
        context.saveGState(); defer { context.restoreGState() }
        context.setStrokeColor(UIColor(hex: "#D7D8CC").cgColor); context.setLineWidth(0.8)
        for points in geometry.lines where points.count == 4 {
            context.move(to: CGPoint(x: points[0], y: points[1])); context.addLine(to: CGPoint(x: points[2], y: points[3])); context.strokePath()
        }
        context.setFillColor(UIColor(hex: "#BFC4B3").cgColor)
        for circle in geometry.circles where circle.count == 3 {
            context.fillEllipse(in: CGRect(x: circle[0]-circle[2], y: circle[1]-circle[2], width: circle[2]*2, height: circle[2]*2))
        }
        for label in geometry.labels { drawLabel(label) }
        return true
    }
    private static func drawLabel(_ label: Label) {
        let font = UIFont.monospacedSystemFont(ofSize: label.size, weight: .regular)
        (label.text as NSString).draw(at: CGPoint(x: label.x, y: label.y-font.ascender), withAttributes: [.font: font, .foregroundColor: UIColor(hex: "#969A88"), .kern: 2])
    }
}
