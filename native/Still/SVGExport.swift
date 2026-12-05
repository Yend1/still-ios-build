import UIKit
import PencilKit
import CoreText

enum SVGExport {
    enum Failure: LocalizedError {
        case tooComplex, invalidGeometry, background, missingSource
        var errorDescription: String? {
            switch self {
            case .tooComplex: return "This page has too much ink for vector export. Export a PDF or PNG instead."
            case .invalidGeometry: return "Some ink could not be exported as vectors. Your notebook has not changed."
            case .background: return "The page background could not be exported."
            case .missingSource: return "The original document or background is unavailable. Restore it from a complete backup before exporting."
            }
        }
    }
    static func escape(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { ($0.value >= 32 && $0.value != 0xFFFE && $0.value != 0xFFFF) || [9, 10, 13].contains($0.value) }))
            .replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
    static func number(_ value: CGFloat) -> String {
        String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), Double(value))
    }
    private static func point(_ p: CGPoint) -> String { "\(number(p.x)) \(number(p.y))" }

    static func string(page: NotePage, assets: URL, warm: Bool, includePaper: Bool = true) throws -> String {
        try page.validateQuickNotes()
        for pdf in page.pdfReferences where NotebookPDF.page(pdf, assets: assets) == nil { throw Failure.missingSource }
        for name in page.rasterAssets where UIImage(contentsOfFile: assets.appendingPathComponent(name).path) == nil { throw Failure.missingSource }
        if page.geometry?.shredBackdrop != nil {
            // Never hand an external SVG viewer the path or masks of the severed part.
            guard let pixels = PageRenderer.image(page: page, assets: assets, warm: warm, drawBackground: includePaper).pngData() else { throw Failure.background }
            let w = number(page.canvas.size.width), h = number(page.canvas.size.height)
            return "<svg xmlns=\"http://www.w3.org/2000/svg\" xmlns:xlink=\"http://www.w3.org/1999/xlink\" width=\"\(w)\" height=\"\(h)\"><image width=\"\(w)\" height=\"\(h)\" xlink:href=\"data:image/png;base64,\(pixels.base64EncodedString())\"/></svg>"
        }
        var underlay = page; underlay.text = ""; underlay.layers = []; underlay.quickNotes = nil
        guard let background = PageRenderer.image(page: underlay, assets: assets, warm: warm, ink: false, drawBackground: includePaper).pngData() else { throw Failure.background }
        let width = number(page.canvas.size.width), height = number(page.canvas.size.height)
        let textWidth = number(page.textRect.width), textHeight = number(page.textRect.height)
        var pieces = ["<svg xmlns=\"http://www.w3.org/2000/svg\" xmlns:xlink=\"http://www.w3.org/1999/xlink\" width=\"\(width)\" height=\"\(height)\" viewBox=\"0 0 \(width) \(height)\">",
                      "<title>Still notebook page</title><desc>Editable ink outlines and typed text. Paper and imported documents are embedded images. Textured PencilKit brushes are approximated by smooth vector outlines.</desc>",
                      "<defs><clipPath id=\"page\"><rect width=\"\(width)\" height=\"\(height)\"/></clipPath><clipPath id=\"words\"><rect x=\"72\" y=\"90\" width=\"\(textWidth)\" height=\"\(textHeight)\"/></clipPath></defs><g clip-path=\"url(#page)\">",
                      "<image width=\"\(width)\" height=\"\(height)\" xlink:href=\"data:image/png;base64,\(background.base64EncodedString())\"/>"]
        for note in page.quickNotes ?? [] where note.showsPaper || note.showsWriting {
            let child = try string(page: note.visibleContent, assets: assets, warm: warm, includePaper: note.showsPaper)
            if let crop = note.crop {
                pieces.append("<svg aria-label=\"\(escape(note.title))\" x=\"\(number(note.x))\" y=\"\(number(note.y))\" width=\"\(number(note.frame.width))\" height=\"\(number(note.frame.height))\" viewBox=\"\(number(crop.minX)) \(number(crop.minY)) \(number(crop.width)) \(number(crop.height))\" overflow=\"hidden\">\(child)</svg>")
            } else {
            pieces.append("<g aria-label=\"\(escape(note.title))\" transform=\"translate(\(number(note.x)) \(number(note.y))) scale(\(number(note.scale)))\">\(child)</g>")
            }
        }
        var budget = 200_000
        var insertedText = false
        let ordered = PageRenderer.inkOrder(page.layers)
        for layer in ordered where layer.visible && layer.opacity > 0 {
            if layer.belowText != true && !insertedText { pieces.append(words(page)); insertedText = true }
            try layer.validateInk()
            if let strokes = layer.fineliners {
                pieces.append("<g aria-label=\"\(escape(layer.name))\" opacity=\"\(layer.opacity)\">")
                for stroke in strokes {
                    budget -= stroke.pointCount
                    guard budget >= 0 else { throw Failure.tooComplex }
                    pieces.append(try maskGroup(stroke.eraseMasks, page: page.canvas.rect))
                    defer { if stroke.eraseMasks?.isEmpty == false { pieces.append("</g>") } }
                    let color = "rgb(\(stroke.color.red*100)% \(stroke.color.green*100)% \(stroke.color.blue*100)%)"
                    if let contours = stroke.contours {
                        let compound = contours.map { ring in
                            ring.enumerated().map { "\($0.offset == 0 ? "M" : "L") \(Double($0.element.x)) \(Double($0.element.y))" }
                                .joined(separator: " ") + " Z"
                        }.joined(separator: " ")
                        let blend = stroke.darkenOpacity.map { " opacity=\"\(Double($0))\" style=\"mix-blend-mode:darken\"" } ?? ""
                        pieces.append("<path d=\"\(compound)\" fill=\"\(color)\" fill-rule=\"evenodd\"\(blend)/>")
                        continue
                    }
                    if stroke.points.count == 1, let center = stroke.points.first {
                        pieces.append("<circle cx=\"\(Double(center.x))\" cy=\"\(Double(center.y))\" r=\"\(Double(stroke.width/2))\" fill=\"\(color)\"/>")
                        continue
                    }
                    let path = stroke.points.enumerated().map { "\($0.offset == 0 ? "M" : "L") \(Double($0.element.x)) \(Double($0.element.y))" }.joined(separator: " ")
                    pieces.append("<path d=\"\(path)\" fill=\"none\" stroke=\"\(color)\" stroke-width=\"\(Double(stroke.width))\" stroke-linecap=\"round\" stroke-linejoin=\"round\"/>")
                }
                pieces.append("</g>")
                continue
            }
            if let highlights = layer.highlights {
                pieces.append("<g aria-label=\"\(escape(layer.name))\">")
                for stroke in highlights {
                    budget -= stroke.points.count
                    guard budget >= 0 else { throw Failure.tooComplex }
                    pieces.append(try maskGroup(stroke.eraseMasks, page: page.canvas.rect))
                    defer { if stroke.eraseMasks?.isEmpty == false { pieces.append("</g>") } }
                    let color = String(format: "#%02x%02x%02x", Int(stroke.color.red), Int(stroke.color.green), Int(stroke.color.blue))
                    let path = stroke.points.enumerated().map { "\($0.offset == 0 ? "M" : "L") \(point($0.element))" }.joined(separator: " ")
                    pieces.append("<path d=\"\(path)\" fill=\"none\" stroke=\"\(color)\" stroke-width=\"\(number(stroke.width))\" stroke-linecap=\"butt\" stroke-linejoin=\"bevel\" opacity=\"\(number(CGFloat(layer.opacity)))\" style=\"mix-blend-mode:darken\"/>")
                }
                pieces.append("</g>")
                continue
            }
            pieces.append("<g aria-label=\"\(escape(layer.name))\" opacity=\"\(number(CGFloat(min(1, max(0, layer.opacity)))))\">")
            for stroke in layer.drawing.strokes {
                guard stroke.path.count > 0 else { continue }
                let points = Array(stroke.path.interpolatedPoints(by: .distance(2)).prefix(budget + 1))
                budget -= points.count
                guard budget >= 0 else { throw Failure.tooComplex }
                guard !points.isEmpty else { continue }
                let transform = stroke.transform
                guard [transform.a, transform.b, transform.c, transform.d, transform.tx, transform.ty].allSatisfy(\.isFinite) else { throw Failure.invalidGeometry }
                let matrix = [transform.a, transform.b, transform.c, transform.d, transform.tx, transform.ty].map(number).joined(separator: " ")
                pieces.append("<g transform=\"matrix(\(matrix))\">")
                if let mask = stroke.mask {
                    let id = "mask-\(UUID().uuidString)"
                    pieces.append("<defs><clipPath id=\"\(id)\" clipPathUnits=\"userSpaceOnUse\"><path d=\"\(try path(mask.cgPath))\" clip-rule=\"\(mask.usesEvenOddFillRule ? "evenodd" : "nonzero")\"/></clipPath></defs><g clip-path=\"url(#\(id))\">")
                }
                var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
                stroke.ink.color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
                let color = String(format: "#%02x%02x%02x", Int(min(1,max(0,red))*255), Int(min(1,max(0,green))*255), Int(min(1,max(0,blue))*255))
                let opacity = points.reduce(CGFloat(0)) { $0 + min(1,max(0,$1.opacity)) } / CGFloat(points.count) * alpha
                pieces.append("<path d=\"\(try outline(points))\" fill=\"\(color)\" fill-opacity=\"\(number(opacity))\"/>")
                if stroke.mask != nil { pieces.append("</g>") }
                pieces.append("</g>")
            }
            pieces.append("</g>")
        }
        if !insertedText { pieces.append(words(page)) }
        for layer in page.layers where layer.visible && layer.opacity > 0 {
            for block in layer.textBlocks ?? [] {
                let t = block.transform
                let matrix = [t.a,t.b,t.c,t.d,t.tx,t.ty].map(number).joined(separator: " ")
                let text = typeset(block.text, box: block.localRect, size: block.fontSize)
                pieces.append("<g transform=\"matrix(\(matrix))\" opacity=\"\(number(layer.opacity))\">\(text)</g>")
            }
        }
        pieces.append("</g></svg>")
        // Each nested page needs distinct clipping identifiers.
        let suffix = page.id.uuidString
        return pieces.joined(separator: "\n")
            .replacingOccurrences(of: "id=\"page\"", with: "id=\"page-\(suffix)\"")
            .replacingOccurrences(of: "url(#page)", with: "url(#page-\(suffix))")
            .replacingOccurrences(of: "id=\"words\"", with: "id=\"words-\(suffix)\"")
            .replacingOccurrences(of: "url(#words)", with: "url(#words-\(suffix))")
    }

    static func write(page: NotePage, assets: URL, warm: Bool) throws -> URL {
        let svg = try string(page: page, assets: assets, warm: warm)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Still-page-\(UUID().uuidString).svg")
        try svg.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    // A single compound fill prevents translucent segments darkening at their joins.
    static func outline(_ points: [PKStrokePoint]) throws -> String {
        guard !points.isEmpty else { return "" }
        guard points.allSatisfy({ [$0.location.x, $0.location.y, $0.size.width, $0.size.height, $0.azimuth, $0.opacity].allSatisfy(\.isFinite) }) else { throw Failure.invalidGeometry }
        var left: [CGPoint] = [], right: [CGPoint] = []
        for (i, sample) in points.enumerated() {
            let previous = points[max(0, i - 1)].location, next = points[min(points.count - 1, i + 1)].location
            let angle = atan2(next.y - previous.y, next.x - previous.x) + .pi / 2
            let rx = max(0.05, sample.size.width / 2), ry = max(0.05, sample.size.height / 2)
            let relative = angle - sample.azimuth
            let radius = sqrt(pow(rx * cos(relative), 2) + pow(ry * sin(relative), 2))
            let local = CGPoint(x: rx * rx * cos(relative) / radius, y: ry * ry * sin(relative) / radius)
            let delta = CGPoint(x: local.x * cos(sample.azimuth) - local.y * sin(sample.azimuth), y: local.x * sin(sample.azimuth) + local.y * cos(sample.azimuth))
            left.append(CGPoint(x: sample.location.x + delta.x, y: sample.location.y + delta.y))
            right.append(CGPoint(x: sample.location.x - delta.x, y: sample.location.y - delta.y))
        }
        let contour = left + Array(right.reversed())
        var result = "M \(point(contour[0])) " + contour.dropFirst().map { "L \(point($0))" }.joined(separator: " ") + " Z"
        for sample in [points[0], points[points.count - 1]] {
            let rx = max(0.05, sample.size.width / 2), ry = max(0.05, sample.size.height / 2), angle = sample.azimuth
            let delta = CGPoint(x: cos(angle) * rx, y: sin(angle) * rx)
            let a = CGPoint(x: sample.location.x - delta.x, y: sample.location.y - delta.y), b = CGPoint(x: sample.location.x + delta.x, y: sample.location.y + delta.y)
            let arc = "\(number(rx)) \(number(ry)) \(number(angle * 180 / .pi)) 1 0"
            result += " M \(point(a)) A \(arc) \(point(b)) A \(arc) \(point(a)) Z"
        }
        return result
    }

    private static func maskGroup(_ masks: [[CGPoint]]?, page: CGRect) throws -> String {
        guard let masks, !masks.isEmpty else { return "" }
        let visible = InkRegion.excluding(masks, from: CGPath(rect: page, transform: nil))
        let id = "area-mask-\(UUID().uuidString)"
        return "<defs><clipPath id=\"\(id)\" clipPathUnits=\"userSpaceOnUse\"><path d=\"\(try path(visible))\" clip-rule=\"evenodd\"/></clipPath></defs><g clip-path=\"url(#\(id))\">"
    }

    static func path(_ cgPath: CGPath) throws -> String {
        var output: [String] = [], valid = true
        cgPath.applyWithBlock { pointer in
            let element = pointer.pointee
            let count: Int
            switch element.type {
            case .moveToPoint, .addLineToPoint: count = 1
            case .addQuadCurveToPoint: count = 2
            case .addCurveToPoint: count = 3
            case .closeSubpath: count = 0
            @unknown default: valid = false; return
            }
            let points = (0..<count).map { element.points[$0] }
            guard points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { valid = false; return }
            let command: String
            switch element.type {
            case .moveToPoint: command = "M"
            case .addLineToPoint: command = "L"
            case .addQuadCurveToPoint: command = "Q"
            case .addCurveToPoint: command = "C"
            default: command = "Z"
            }
            output.append(command + " " + points.map(point).joined(separator: " "))
        }
        guard valid else { throw Failure.invalidGeometry }
        return output.joined(separator: " ")
    }

    private static func words(_ page: NotePage) -> String {
        guard !page.text.isEmpty else { return "" }
        if page.textLayout == .preview {
            let font = UIFont(name: "BradleyHandITCTT-Bold", size: 27) ?? UIFont(name: "Georgia", size: 27) ?? UIFont.systemFont(ofSize: 27)
            let lines = page.text.components(separatedBy: "\n").enumerated().map { i, text in "<tspan x=\"88\" y=\"\(126 + i * 43)\">\(escape(text))</tspan>" }.joined()
            return "<text font-family=\"\(escape(font.familyName))\" font-size=\"27\" fill=\"#3c4538\" xml:space=\"preserve\">\(lines)</text>"
        }
        return "<g clip-path=\"url(#words)\">\(typeset(page.text, box: page.textRect, size: 24, spacing: 13))</g>"
    }

    private static func typeset(_ text: String, box: CGRect, size: CGFloat, spacing: CGFloat = 0) -> String {
        let font = UIFont(name: "Georgia", size: size) ?? UIFont.systemFont(ofSize: size)
        let style = NSMutableParagraphStyle(); style.lineSpacing = spacing
        let attributed = NSAttributedString(string: text, attributes: [.font: font, .paragraphStyle: style])
        let setter = CTFramesetterCreateWithAttributedString(attributed as CFAttributedString)
        let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), CGPath(rect: CGRect(origin: .zero, size: box.size), transform: nil), nil)
        let lines = CTFrameGetLines(frame) as! [CTLine]
        guard !lines.isEmpty else { return "" }
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
        let contents = lines.enumerated().map { i, line -> String in
            let range = CTLineGetStringRange(line)
            let lineText = (text as NSString).substring(with: NSRange(location: range.location, length: range.length))
            return "<tspan x=\"\(number(box.minX + origins[i].x))\" y=\"\(number(box.maxY - origins[i].y))\">\(escape(lineText))</tspan>"
        }.joined()
        return "<text font-family=\"\(escape(font.familyName))\" font-size=\"\(number(size))\" fill=\"#34382f\" xml:space=\"preserve\">\(contents)</text>"
    }
}
