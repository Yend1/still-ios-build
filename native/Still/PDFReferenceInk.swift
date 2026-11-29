import CoreGraphics
import Foundation

/// Replays supported vector reference ink into its actual destination backdrop.
/// CGPDF drawing isolates the entire page, losing a Darken mark's interaction
/// with writing beneath a placed note. This is reference artwork, not inferred
/// native strokes. Parsing completes before drawing; unsupported PDFs stay intact.
final class PDFReferenceInk {
    private let commands: [(CGContext) -> Void]
    var estimatedCost: Int { commands.count * 128 }
    private init(_ commands: [(CGContext) -> Void]) { self.commands = commands }

    func draw(in context: CGContext) {
        context.saveGState()
        context.beginPath()
        context.setBlendMode(.normal); context.setAlpha(1)
        context.setFillColor(gray: 0, alpha: 1); context.setStrokeColor(gray: 0, alpha: 1)
        context.setLineWidth(1); context.setLineCap(.butt); context.setLineJoin(.miter)
        context.setMiterLimit(10); context.setLineDash(phase: 0, lengths: [])
        for command in commands { command(context) }
        context.beginPath()
        context.restoreGState()
    }

    static func parse(_ page: CGPDFPage) -> PDFReferenceInk? {
        guard let dictionary = page.dictionary else { return nil }
        var group: CGPDFObjectRef?
        // An explicitly grouped page can request isolation or knockout. Preserve
        // it through the PDF renderer until those semantics are supported here.
        guard !CGPDFDictionaryGetObject(dictionary, "Group", &group) else { return nil }
        let stream = CGPDFContentStreamCreateWithPage(page)
        guard let table = CGPDFOperatorTableCreate() else { return nil }
        let parser = Parser()
        register(table)
        let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(parser).toOpaque())
        guard CGPDFScannerScan(scanner), !parser.failed, parser.stack.isEmpty else { return nil }
        return PDFReferenceInk(parser.commands)
    }

    private struct State {
        var transform = CGAffineTransform.identity
        var fillSpace = CGColorSpaceCreateDeviceGray()
        var strokeSpace = CGColorSpaceCreateDeviceGray()
        var fillColor = CGColor(gray: 0, alpha: 1)
        var strokeColor = CGColor(gray: 0, alpha: 1)
        var fillAlpha: CGFloat = 1
        var strokeAlpha: CGFloat = 1
    }
    private final class Parser {
        private struct PathPosition {
            let point: CGPoint
            let transform: CGAffineTransform
            var followsClose = false
            func point(in target: CGAffineTransform) -> CGPoint {
                // Avoid a device-space round trip when the source CTM did not
                // change. It can alter curve subdivision at fractional scales.
                if transform == target && !followsClose { return point }
                return point.applying(transform).applying(target.inverted())
            }
        }
        var commands: [(CGContext) -> Void] = []
        var state = State()
        var stack: [State] = []
        var failed = false
        private var count = 0
        private var pathPoint: PathPosition?
        private var pathStart: PathPosition?

        func numbers(_ scanner: CGPDFScannerRef, _ count: Int) -> [CGFloat]? {
            var values: [CGFloat] = []
            for _ in 0..<count {
                var value: CGPDFReal = 0
                guard CGPDFScannerPopNumber(scanner, &value), value.isFinite else { failed = true; return nil }
                values.append(CGFloat(value))
            }
            return values.reversed()
        }
        func name(_ scanner: CGPDFScannerRef) -> String? {
            var value: UnsafePointer<CChar>?
            guard CGPDFScannerPopName(scanner, &value), let value else { failed = true; return nil }
            return String(cString: value)
        }
        func colorSpace(_ name: String, _ scanner: CGPDFScannerRef) -> CGColorSpace? {
            func device(_ name: String) -> CGColorSpace? {
                switch name {
                case "DeviceRGB": return CGColorSpaceCreateDeviceRGB()
                case "DeviceGray": return CGColorSpaceCreateDeviceGray()
                case "DeviceCMYK": return CGColorSpaceCreateDeviceCMYK()
                default: return nil
                }
            }
            if let result = device(name) { return result }
            guard let object = CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(scanner), "ColorSpace", name) else { return nil }
            var alias: UnsafePointer<CChar>?
            if CGPDFObjectGetValue(object, .name, &alias), let alias { return device(String(cString: alias)) }
            var array: CGPDFArrayRef?
            guard CGPDFObjectGetValue(object, .array, &array), let array, CGPDFArrayGetCount(array) == 2,
                  CGPDFArrayGetName(array, 0, &alias), let alias, String(cString: alias) == "ICCBased" else { return nil }
            var profile: CGPDFStreamRef?
            guard CGPDFArrayGetStream(array, 1, &profile), let profile else { return nil }
            var format = CGPDFDataFormat.raw
            guard let bytes = CGPDFStreamCopyData(profile, &format), format == .raw,
                  CFDataGetLength(bytes) <= 4_000_000 else { return nil }
            return CGColorSpace(iccData: bytes)
        }
        func color(_ scanner: CGPDFScannerRef, stroke: Bool) {
            let space = stroke ? state.strokeSpace : state.fillSpace
            guard let components = numbers(scanner, space.numberOfComponents),
                  let color = CGColor(colorSpace: space, components: components + [1]) else { failed = true; return }
            if stroke { state.strokeColor = color } else { state.fillColor = color }
            commands.append { c in if stroke { c.setStrokeColor(color) } else { c.setFillColor(color) } }
        }
        func paint(_ mode: CGPathDrawingMode) {
            let fill = state.fillAlpha, stroke = state.strokeAlpha
            let fillColor = state.fillColor, strokeColor = state.strokeColor
            commands.append { c in
                guard c.path != nil else { return }
                c.saveGState()
                switch mode {
                case .fill, .eoFill:
                    c.setAlpha(fill); c.drawPath(using: mode)
                case .stroke:
                    c.setAlpha(stroke); c.strokePath()
                case .fillStroke, .eoFillStroke:
                    // Combined PDF painting is one object, not two translucent
                    // marks composited over each other. Keep separate color alpha
                    // while issuing the combined Core Graphics path operation.
                    c.setAlpha(1)
                    c.setFillColor(fillColor.copy(alpha: fill)!)
                    c.setStrokeColor(strokeColor.copy(alpha: stroke)!)
                    c.drawPath(using: mode)
                @unknown default: break
                }
                c.restoreGState()
            }
            pathPoint = nil; pathStart = nil
        }
        func graphicsState(_ scanner: CGPDFScannerRef) {
            guard let name = name(scanner), let object = CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(scanner), "ExtGState", name) else { failed = true; return }
            var dictionary: CGPDFDictionaryRef?
            guard CGPDFObjectGetValue(object, .dictionary, &dictionary), let dictionary else { failed = true; return }
            CGPDFDictionaryApplyFunction(dictionary, { key, _, info in
                guard let info else { return }
                let parser = Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue()
                // SM affects shadings, which this renderer rejects. SA is the
                // source's stroke-adjust hint; pixel parity is checked separately.
                let allowed = ["Type", "BM", "ca", "CA", "AIS", "SMask", "SM", "SA"]
                if !allowed.contains(String(cString: key)) { parser.failed = true }
            }, Unmanaged.passUnretained(self).toOpaque())
            var value: CGPDFObjectRef?
            for (key, stroke) in [("CA", true), ("ca", false)] {
                if CGPDFDictionaryGetObject(dictionary, key, &value) {
                    var alpha: CGPDFReal = 0
                    guard CGPDFDictionaryGetNumber(dictionary, key, &alpha), alpha.isFinite, (0...1).contains(alpha) else { failed = true; return }
                    if stroke { state.strokeAlpha = CGFloat(alpha) } else { state.fillAlpha = CGFloat(alpha) }
                }
            }
            if CGPDFDictionaryGetObject(dictionary, "BM", &value) {
                var name: UnsafePointer<CChar>?
                guard CGPDFDictionaryGetName(dictionary, "BM", &name), let name else { failed = true; return }
                let modes: [String: CGBlendMode] = ["Normal": .normal, "Darken": .darken]
                guard let mode = modes[String(cString: name)] else { failed = true; return }
                commands.append { $0.setBlendMode(mode) }
            }
            if CGPDFDictionaryGetObject(dictionary, "SMask", &value) {
                var name: UnsafePointer<CChar>?
                guard CGPDFDictionaryGetName(dictionary, "SMask", &name), let name, String(cString: name) == "None" else { failed = true; return }
            }
            if CGPDFDictionaryGetObject(dictionary, "AIS", &value) {
                var flag: CGPDFBoolean = 0
                guard CGPDFDictionaryGetBoolean(dictionary, "AIS", &flag), flag == 0 else { failed = true; return }
            }
        }
        func read(_ op: String, _ s: CGPDFScannerRef) {
            count += 1
            guard !failed, count <= 500_000 else { failed = true; return }
            switch op {
            case "q":
                guard stack.count < 128 else { failed = true; return }
                stack.append(state); commands.append { $0.saveGState() }
            case "Q":
                guard let restored = stack.popLast() else { failed = true; return }
                state = restored; commands.append { $0.restoreGState() }
            case "cm":
                guard let n = numbers(s, 6) else { return }
                let transform = CGAffineTransform(a: n[0], b: n[1], c: n[2], d: n[3], tx: n[4], ty: n[5])
                guard abs(transform.a * transform.d - transform.b * transform.c) > 0 else { failed = true; return }
                state.transform = transform.concatenating(state.transform)
                commands.append { $0.concatenate(transform) }
            case "m", "l":
                guard let n = numbers(s, 2) else { return }
                let p = CGPoint(x: n[0], y: n[1])
                pathPoint = PathPosition(point: p, transform: state.transform)
                if op == "m" { pathStart = pathPoint }
                commands.append { c in if op == "m" { c.move(to: p) } else { c.addLine(to: p) } }
            case "c":
                guard let n = numbers(s, 6) else { return }
                pathPoint = PathPosition(point: CGPoint(x: n[4], y: n[5]), transform: state.transform)
                commands.append { $0.addCurve(to: CGPoint(x: n[4], y: n[5]), control1: CGPoint(x: n[0], y: n[1]), control2: CGPoint(x: n[2], y: n[3])) }
            case "v", "y":
                guard let n = numbers(s, 4) else { return }
                guard pathPoint != nil else { failed = true; return }
                let end = CGPoint(x: n[2], y: n[3]), p = CGPoint(x: n[0], y: n[1])
                pathPoint = PathPosition(point: end, transform: state.transform)
                commands.append { c in
                    // The shorthand's first control is the context's actual
                    // current point, including its transformed path precision.
                    // Reconstructing it through source/page coordinates can
                    // change cubic subdivision even for an open subpath.
                    c.addCurve(to: end, control1: op == "v" ? c.currentPointOfPath : p, control2: op == "v" ? p : end)
                }
            case "re":
                guard let n = numbers(s, 4) else { return }
                pathPoint = PathPosition(point: CGPoint(x: n[0], y: n[1]), transform: state.transform, followsClose: true)
                pathStart = pathPoint
                commands.append { $0.addRect(CGRect(x: n[0], y: n[1], width: n[2], height: n[3])) }
            case "h":
                pathPoint = pathStart; pathPoint?.followsClose = true
                commands.append { $0.closePath() }
            case "n": pathPoint = nil; pathStart = nil; commands.append { $0.beginPath() }
            case "s", "b", "b*":
                commands.append { $0.closePath() }; paint(op == "s" ? .stroke : op == "b" ? .fillStroke : .eoFillStroke)
            case "S": paint(.stroke)
            case "f", "F": paint(.fill)
            case "f*": paint(.eoFill)
            case "B": paint(.fillStroke)
            case "B*": paint(.eoFillStroke)
            case "w", "M", "i":
                guard let n = numbers(s, 1), n[0] >= 0 else { failed = true; return }
                // The PDF flatness value is a device-dependent accuracy hint.
                // CGPDF retains device-selected curve accuracy for these hints;
                // forwarding them to CGContext.setFlatness coarsens the paths.
                // Keep the destination's native accuracy, as CGPDF drawing does.
                if op == "i" { return }
                commands.append { c in
                    if op == "w" { c.setLineWidth(n[0]) }
                    else { c.setMiterLimit(n[0]) }
                }
            case "J", "j":
                guard let n = numbers(s, 1), [0,1,2].contains(n[0]) else { failed = true; return }
                let v = Int32(n[0])
                commands.append { c in if op == "J" { c.setLineCap(CGLineCap(rawValue: v)!) } else { c.setLineJoin(CGLineJoin(rawValue: v)!) } }
            case "d":
                guard let phase = numbers(s, 1) else { return }
                var array: CGPDFArrayRef?
                guard CGPDFScannerPopArray(s, &array), let array, CGPDFArrayGetCount(array) <= 256 else { failed = true; return }
                var values: [CGFloat] = []
                for i in 0..<CGPDFArrayGetCount(array) {
                    var n: CGPDFReal = 0
                    guard CGPDFArrayGetNumber(array, i, &n), n.isFinite, n >= 0 else { failed = true; return }
                    values.append(CGFloat(n))
                }
                guard values.isEmpty || values.contains(where: { $0 > 0 }) else { failed = true; return }
                commands.append { $0.setLineDash(phase: phase[0], lengths: values) }
            case "cs", "CS":
                guard let name = name(s), let space = colorSpace(name, s) else { failed = true; return }
                if op == "CS" { state.strokeSpace = space } else { state.fillSpace = space }
                // cs/CS also set the initial color in the new space.
                var initial = Array(repeating: CGFloat(0), count: space.numberOfComponents)
                if space.model == .cmyk { initial[3] = 1 }
                guard let black = CGColor(colorSpace: space, components: initial + [1]) else { failed = true; return }
                if op == "CS" { state.strokeColor = black } else { state.fillColor = black }
                commands.append { c in if op == "CS" { c.setStrokeColor(black) } else { c.setFillColor(black) } }
            case "g", "G", "rg", "RG", "k", "K":
                let stroke = op == op.uppercased()
                let space = op.lowercased() == "g" ? CGColorSpaceCreateDeviceGray() : op.lowercased() == "rg" ? CGColorSpaceCreateDeviceRGB() : CGColorSpaceCreateDeviceCMYK()
                if stroke { state.strokeSpace = space } else { state.fillSpace = space }
                color(s, stroke: stroke)
            case "sc", "scn", "SC", "SCN": color(s, stroke: op == op.uppercased())
            case "gs": graphicsState(s)
            default: failed = true
            }
        }
    }

    private static func register(_ table: CGPDFOperatorTableRef) {
        // Each C callback has a literal operator, so no captured Swift context
        // crosses the C ABI. Reject every other standard drawing operator.
        CGPDFOperatorTableSetCallback(table, "q") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("q", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "Q") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("Q", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("cm", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "m") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("m", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "l") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("l", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "c") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("c", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "v") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("v", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "y") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("y", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "re") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("re", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "h") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("h", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "n") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("n", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "s") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("s", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "b") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("b", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "b*") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("b*", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "S") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("S", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "f") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("f", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "F") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("F", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "f*") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("f*", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "B") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("B", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "B*") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("B*", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "w") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("w", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "M") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("M", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "i") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("i", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "J") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("J", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "j") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("j", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "d") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("d", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "cs") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("cs", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "CS") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("CS", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "g") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("g", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "G") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("G", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "rg") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("rg", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "RG") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("RG", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "k") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("k", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "K") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("K", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "sc") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("sc", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "scn") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("scn", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "SC") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("SC", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "SCN") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("SCN", scanner)
        }
        CGPDFOperatorTableSetCallback(table, "gs") { scanner, info in
            guard let info else { return }
            Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().read("gs", scanner)
        }
        for op in "W W* ri Do sh BI ID EI BT ET Tc Tw Tz TL Tf Tr Ts Td TD Tm T* Tj TJ \" ' d0 d1 MP DP BMC BDC EMC BX EX".split(separator: " ") {
            CGPDFOperatorTableSetCallback(table, String(op)) { _, info in
                guard let info else { return }
                Unmanaged<Parser>.fromOpaque(info).takeUnretainedValue().failed = true
            }
        }
    }
}
