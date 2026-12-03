import Combine
import SwiftUI
import UIKit

/// Local paper illustration. The notebook store owns the actual page and its deletion state.
@MainActor final class ShredderBin: ObservableObject {
    struct Record {
        let seed: UInt64
        let progress: CGFloat
        let clearedThrough: CGFloat
        let thumbnail: UIImage?

        init(seed: UInt64, progress: CGFloat, clearedThrough: CGFloat = 0, thumbnail: UIImage? = nil) {
            self.seed = seed
            self.progress = progress
            self.clearedThrough = clearedThrough
            self.thumbnail = thumbnail
        }
    }

    fileprivate let changes = PassthroughSubject<Void, Never>()
    private let pile = SettledPaper()
    private var active: CutSheet?
    private var pending: [FallingStrip] = []
    private var consumed: [UInt64: CGFloat] = [:]
    private(set) var progress: CGFloat = 0
    private(set) var pieceCount = 0
    fileprivate var hasMotion: Bool { !pending.isEmpty }
    private static let world = CGRect(x: 0, y: 0, width: 900, height: 400)

    /// Starting a previously pulled sheet resumes at its uncut edge.
    func beginPage(_ image: UIImage, seed: UInt64, startingAt: CGFloat = 0) {
        let prior = max(consumed[seed] ?? 0, Self.fraction(startingAt))
        if active?.seed == seed {
            // A store checkpoint can arrive between live finger/motor updates.
            if prior > progress { active?.skip(through: prior); progress = prior }
            return
        }
        active = CutSheet(image: image, seed: seed)
        active?.skip(through: prior)
        progress = prior
    }

    @discardableResult func feed(_ fraction: CGFloat) -> CGFloat {
        append(through: fraction, animate: true, time: CACurrentMediaTime())
        changes.send()
        return progress
    }

    private func append(through value: CGFloat, animate: Bool, time: CFTimeInterval) {
        guard let sheet = active else { return }
        let next = Self.fraction(value)
        guard next > progress else { return }
        while let cut = sheet.take(through: next) {
            let piece = pile.place(cut, atlas: sheet.atlas)
            pieceCount += 1
            if animate {
                pending.append(FallingStrip(piece: piece, start: time + cut.delay))
            } else {
                pile.bake(piece)
            }
        }
        progress = next
        consumed[sheet.seed] = next
    }

    /// Finish remaining gravity motion without adding any uncut portion.
    func settle() {
        guard !pending.isEmpty else { return }
        pending.forEach { pile.bake($0.piece) }
        pending.removeAll(keepingCapacity: true)
        changes.send()
    }

    /// For explicit bin replacement/reset; never called by a motor stop.
    func reset() {
        clear()
        changes.send()
    }

    private func clear() {
        active = nil; consumed.removeAll(); pending.removeAll()
        pile.clear(); progress = 0; pieceCount = 0
    }

    /// The most recent sheets cover the lowermost packed scraps. Skip fully
    /// buried sources before requesting page thumbnails. Older records still
    /// suppress duplicate emissions when a saved remnant is inserted again.
    func restore(_ records: [Record], imageFor: (UInt64) -> UIImage? = { _ in nil }) {
        clear()
        var front = records.endIndex
        var depth: CGFloat = 0
        var sources = 0
        while front > records.startIndex, depth < 8, sources < 72 {
            front -= 1
            let amount = Self.fraction(records[front].progress) - Self.fraction(records[front].clearedThrough)
            if amount > 0 { depth += amount; sources += 1 }
        }
        for record in records[..<front] {
            consumed[record.seed] = max(consumed[record.seed] ?? 0, Self.fraction(record.progress))
        }
        for record in records[front...] where record.progress > 0 {
            guard let image = record.thumbnail ?? imageFor(record.seed) else { continue }
            beginPage(image, seed: record.seed, startingAt: record.clearedThrough)
            append(through: record.progress, animate: false, time: 0)
        }
        active = nil; progress = 0
        changes.send()
    }

    private static func fraction(_ value: CGFloat) -> CGFloat {
        value.isFinite ? min(1, max(0, value)) : 0
    }

    func paint(in context: CGContext, inside rect: CGRect, at time: CFTimeInterval) {
        // Keep original emission order when settling several concurrent falls.
        // Both the inline drawer and expanded drawer observe the same simulation.
        var finished = 0
        while finished < pending.count, pending[finished].ended(at: time) {
            pile.bake(pending[finished].piece); finished += 1
        }
        if finished > 0 { pending.removeFirst(finished) }
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / Self.world.width, y: rect.height / Self.world.height)
        pile.image()?.draw(in: Self.world)
        for falling in pending where time >= falling.start {
            falling.piece.paint(in: context, pose: falling.pose(at: time))
        }
        context.restoreGState()
    }
}

/// All art is sampled from the supplied runtime page. Each cutter column has
/// independently staggered cross-cuts; fractions refer to the bottom edge first.
private struct PaperRandom {
    var state: UInt64
    mutating func unit() -> CGFloat {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return CGFloat(Double((z ^ (z >> 31)) >> 11) / 9_007_199_254_740_992)
    }
}

private struct Cut {
    let end: CGFloat, uv: CGRect, center: CGFloat, length: CGFloat, width: CGFloat
    let tilt: CGFloat, bend: CGFloat, drift: CGFloat, phase: CGFloat, spin: CGFloat
    let duration: Double, delay: Double, shade: CGFloat, depth: CGFloat
}

@MainActor private final class CutSheet {
    let seed: UInt64
    let atlas: CGImage?
    private let cuts: [Cut]
    private var next = 0

    init(image: UIImage, seed: UInt64) {
        self.seed = seed
        let size = image.size
        let s = min(1, 840 / max(1, size.width, size.height))
        let atlasSize = CGSize(width: max(1, round(size.height * s)), height: max(1, round(size.width * s)))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1; format.opaque = true; format.preferredRange = .standard
        atlas = UIGraphicsImageRenderer(size: atlasSize, format: format).image { renderer in
            let ctx = renderer.cgContext
            UIColor.white.setFill(); ctx.fill(CGRect(origin: .zero, size: atlasSize))
            ctx.translateBy(x: atlasSize.width, y: 0); ctx.rotate(by: .pi / 2)
            image.draw(in: CGRect(x: 0, y: 0, width: atlasSize.height, height: atlasSize.width))
        }.cgImage

        var rng = PaperRandom(state: seed)
        var plan: [Cut] = []
        let columns = 15
        var edges: [CGFloat] = [0]
        for c in 1..<columns {
            edges.append((CGFloat(c) + (rng.unit() - 0.5) * 0.28) / CGFloat(columns))
        }
        edges.append(1)
        for i in 0..<columns {
            var from: CGFloat = 0
            let cw = edges[i + 1] - edges[i]
            while from < 1 {
                let proposed = from + (from == 0 ? 0.012 + rng.unit() * 0.055 : 0.05 + rng.unit() * 0.085)
                let to = proposed > 0.978 ? CGFloat(1) : proposed
                let uv = CGRect(x: from, y: edges[i], width: to - from, height: cw)
                let length = max(12, (to - from) * 1040 * (0.82 + rng.unit() * 0.36))
                plan.append(Cut(end: to, uv: uv, center: (edges[i] + cw / 2) * 900,
                                length: length, width: 7.5 + rng.unit() * 5.4,
                                tilt: (rng.unit() - 0.5) * 0.74, bend: (rng.unit() - 0.5) * 17,
                                drift: (rng.unit() - 0.5) * 112, phase: rng.unit() * 2 * .pi,
                                spin: (rng.unit() - 0.5) * 6.8, duration: 0.48 + Double(rng.unit()) * 0.32,
                                delay: Double(rng.unit()) * 0.03, shade: rng.unit() * 0.065,
                                depth: rng.unit()))
                from = to
            }
        }
        cuts = plan.sorted { lhs, rhs in lhs.end == rhs.end ? lhs.center < rhs.center : lhs.end < rhs.end }
    }

    func take(through edge: CGFloat) -> Cut? {
        guard next < cuts.count, cuts[next].end <= edge + 1e-9 else { return nil }
        defer { next += 1 }
        return cuts[next]
    }

    func skip(through edge: CGFloat) {
        while next < cuts.count, cuts[next].end <= edge + 1e-9 { next += 1 }
    }
}

private struct StripPose {
    var x: CGFloat, y: CGFloat, angle: CGFloat, curl: CGFloat, face: CGFloat
}

private struct FallingStrip {
    let piece: PaperStrip
    let start: CFTimeInterval

    func ended(at time: CFTimeInterval) -> Bool { time >= start + piece.cut.duration }

    func pose(at time: CFTimeInterval) -> StripPose {
        let c = piece.cut, rest = piece.rest
        let t = min(1, max(0, CGFloat((time - start) / c.duration)))
        guard t < 1 else { return rest }
        let impact: CGFloat = 0.8
        if t > impact {
            let p = (t - impact) / (1 - impact), bounce = sin(.pi * p) * (1 - p)
            return StripPose(x: rest.x + bounce * c.drift * 0.035, y: rest.y - bounce * 8,
                             angle: rest.angle + bounce * c.bend * 0.01, curl: rest.curl - bounce * 4,
                             face: rest.face + bounce * 0.29)
        }
        let p = t / impact, ease = p * p * (3 - 2 * p), flutter = sin(.pi * p)
        return StripPose(x: c.center + (rest.x - c.center) * ease + flutter * sin(c.phase + p * 4) * 13,
                         y: -28 + (rest.y + 28) * p * p,
                         angle: (.pi / 2) * (1 - ease) + rest.angle * ease + flutter * c.spin * 0.35,
                         curl: rest.curl + sin(c.phase + .pi * 2 * p) * flutter * 10,
                         face: rest.face + c.spin * (1 - ease))
    }
}

private struct PaperStrip {
    let cut: Cut
    let rest: StripPose
    let slices: [CGImage?]
    private static let segments = 4

    init(cut: Cut, rest: StripPose, atlas: CGImage?) {
        self.cut = cut; self.rest = rest
        slices = (0..<Self.segments).map { segment in
            guard let atlas else { return nil }
            let u = CGFloat(segment) / CGFloat(Self.segments)
            let rect = CGRect(x: (cut.uv.minX + cut.uv.width * u) * CGFloat(atlas.width),
                              y: cut.uv.minY * CGFloat(atlas.height),
                              width: cut.uv.width * CGFloat(atlas.width) / CGFloat(Self.segments),
                              height: cut.uv.height * CGFloat(atlas.height))
                .integral.intersection(CGRect(x: 0, y: 0, width: atlas.width, height: atlas.height))
            return rect.isEmpty ? nil : atlas.cropping(to: rect)
        }
    }

    static func arc(_ t: CGFloat, _ curl: CGFloat, _ phase: CGFloat) -> CGFloat {
        curl * sin(.pi * t) * (1 + 0.28 * sin(2 * .pi * t + phase))
    }

    func paint(in ctx: CGContext, pose: StripPose) {
        let n = Self.segments
        ctx.saveGState()
        ctx.translateBy(x: pose.x, y: pose.y); ctx.rotate(by: pose.angle)
        ctx.beginPath()
        for i in 0...n {
            let t = CGFloat(i) / CGFloat(n)
            let p = CGPoint(x: (t - 0.5) * cut.length + 1.1, y: Self.arc(t, pose.curl, cut.phase) + 1.8)
            if i == 0 { ctx.move(to: p) } else { ctx.addLine(to: p) }
        }
        ctx.setLineCap(.round); ctx.setLineWidth(cut.width * 0.72)
        ctx.setStrokeColor(gray: 0.12, alpha: 0.19); ctx.strokePath()
        for i in 0..<n {
            let u = CGFloat(i) / CGFloat(n), v = CGFloat(i + 1) / CGFloat(n)
            let y = Self.arc(u, pose.curl, cut.phase)
            let dx = cut.length / CGFloat(n), dy = Self.arc(v, pose.curl, cut.phase) - y
            let face = cos(pose.face + 0.85 * sin((u + v) / 2 * .pi + cut.phase))
            let thick = cut.width * (0.27 + 0.73 * abs(face))
            let part = CGRect(x: -0.2, y: -thick / 2, width: hypot(dx, dy) + 0.4, height: thick)
            ctx.saveGState()
            ctx.translateBy(x: (u - 0.5) * cut.length, y: y); ctx.rotate(by: atan2(dy, dx))
            if let crop = slices[i] {
                ctx.saveGState(); ctx.scaleBy(x: 1, y: -1); ctx.draw(crop, in: part); ctx.restoreGState()
            } else {
                ctx.setFillColor(gray: 0.96, alpha: 1); ctx.fill(part)
            }
            let shade = 0.025 + (1 - abs(face)) * 0.12 + (face < 0 ? 0.12 : 0) + cut.shade
            ctx.setFillColor(red: 0.31, green: 0.24, blue: 0.16, alpha: shade); ctx.fill(part)
            ctx.restoreGState()
        }
        ctx.restoreGState()
    }
}

@MainActor private final class SettledPaper {
    private let width = 900, height = 400
    private let divisions = 92
    private var field: [CGFloat] = []
    private var backing: CGContext?
    private var rendered: UIImage?
    init() { clear() }

    func clear() {
        backing = nil; rendered = nil
        field = (0..<divisions).map { i in
            let x = CGFloat(i) / CGFloat(divisions - 1) * 2 - 1
            return CGFloat(height) - 8 - x * x * 10
        }
    }

    func place(_ cut: Cut, atlas: CGImage?) -> PaperStrip {
        let half = cut.length / 2 + 3
        let x = min(CGFloat(width) - half, max(half, cut.center + cut.drift))
        let a = cos(cut.tilt), b = sin(cut.tilt), curl = cut.bend
        var contacts: [(Int, CGFloat)] = [], limits: [CGFloat] = []
        var floor: CGFloat = CGFloat(height) - 4
        for j in 0...10 {
            let t = CGFloat(j) / 10
            let u = (t - 0.5) * cut.length, v = PaperStrip.arc(t, curl, cut.phase)
            let px = x + a * u - b * v, dy = b * u + a * v
            let i = min(divisions - 1, max(0, Int((px / CGFloat(width) * CGFloat(divisions - 1)).rounded())))
            contacts.append((i,dy)); limits.append(field[i] - dy - cut.width * 0.25)
            floor = min(floor, CGFloat(height) - 5 - dy - cut.width * 0.38)
        }
        // Real strips bend past an isolated corner, leaving denser support
        // along the bottom instead of bridging two distant high points.
        let surface = min(floor, limits.sorted()[3])
        // A front view projects the gaps between strips at different depths onto the same pane.
        // Some strips catch on the surface while others fall into gaps closer to the glass.
        let penetration = cut.depth * cut.depth
        let y = max(14 + abs(b) * half, surface + (floor - surface) * penetration)
        for (i, dy) in contacts {
            let top = y + dy - cut.width * (0.24 + cut.depth * 0.11)
            field[i] = min(field[i],top)
            if i > 0 { field[i-1] = min(field[i-1], top + 3) }
            if i+1 < divisions { field[i+1] = min(field[i+1], top + 3) }
        }
        return PaperStrip(cut: cut, rest: StripPose(x: x, y: y, angle: cut.tilt, curl: curl,
                                                     face: sin(cut.phase) * 1.05), atlas: atlas)
    }

    func bake(_ piece: PaperStrip) {
        if backing == nil {
            backing = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            backing?.translateBy(x: 0, y: CGFloat(height)); backing?.scaleBy(x: 1, y: -1)
            backing?.interpolationQuality = .medium
        }
        rendered = nil
        if let backing { piece.paint(in: backing, pose: piece.rest) }
    }

    func image() -> UIImage? {
        if rendered == nil, let cg = backing?.makeImage() { rendered = UIImage(cgImage: cg) }
        return rendered
    }
}

/// Alignment uses the same clear-case machine image rect as the scene.
/// The access handle and front acrylic lip mask the moving scraps.
struct ShredderBinView: UIViewRepresentable {
    let bin: ShredderBin
    var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeUIView(context: Context) -> ShredderBinSurface { ShredderBinSurface() }
    func updateUIView(_ view: ShredderBinSurface, context: Context) {
        view.configure(bin, expanded: expanded, reduceMotion: reduceMotion)
    }
    static func dismantleUIView(_ view: ShredderBinSurface, coordinator: ()) { view.disconnect() }
}

@MainActor final class ShredderBinSurface: UIView {
    private weak var bin: ShredderBin?
    private var subscription: AnyCancellable?
    private var clock: CADisplayLink?
    private var enlarged = false, reduced = false

    override init(frame: CGRect) {
        super.init(frame: frame); isOpaque = false; backgroundColor = .clear
        isUserInteractionEnabled = false; isAccessibilityElement = false; accessibilityElementsHidden = true
        contentMode = .redraw
        NotificationCenter.default.addObserver(self, selector: #selector(backgrounding),
                                                name: UIApplication.willResignActiveNotification, object: nil)
    }
    required init?(coder: NSCoder) { return nil }

    fileprivate func configure(_ model: ShredderBin, expanded: Bool, reduceMotion: Bool) {
        if bin !== model {
            subscription?.cancel(); bin = model
            subscription = model.changes.sink { [weak self] _ in self?.refresh() }
        }
        enlarged = expanded; reduced = reduceMotion
        refresh()
    }

    override func didMoveToWindow() { super.didMoveToWindow(); refresh() }
    fileprivate func disconnect() {
        subscription?.cancel(); subscription = nil; stopClock(); bin = nil
        NotificationCenter.default.removeObserver(self)
    }
    @objc private func backgrounding() { bin?.settle(); stopClock() }
    private func stopClock() { clock?.invalidate(); clock = nil }
    private func refresh() {
        if reduced { bin?.settle() }
        setNeedsDisplay()
        guard window != nil, !reduced, bin?.hasMotion == true else { stopClock(); return }
        if clock == nil {
            let link = CADisplayLink(target: self, selector: #selector(tick))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            clock = link; link.add(to: .main, forMode: .common)
        }
    }
    @objc private func tick() {
        setNeedsDisplay()
        if bin?.hasMotion != true { stopClock() }
    }

    override func draw(_ dirty: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), let bin, !bounds.isEmpty else { return }
        let w = bounds.width, h = bounds.height
        let pos: (CGFloat, CGFloat) -> CGPoint = { CGPoint(x: $0 * w, y: $1 * h) }
        let glass = UIBezierPath()
        if enlarged {
            let container = bounds.insetBy(dx: w * 0.043, dy: h * 0.055)
            UIColor(red: 0.84, green: 0.82, blue: 0.77, alpha: 1).setFill(); ctx.fill(bounds)
            glass.append(UIBezierPath(roundedRect: container, cornerRadius: min(w,h) * 0.042))
        } else {
            glass.move(to: pos(0.139,0.597)); glass.addLine(to: pos(0.404,0.597))
            glass.addQuadCurve(to: pos(0.459,0.647), controlPoint: pos(0.422,0.642))
            glass.addLine(to: pos(0.563,0.647))
            glass.addQuadCurve(to: pos(0.613,0.597), controlPoint: pos(0.598,0.646))
            glass.addLine(to: pos(0.857,0.597)); glass.addLine(to: pos(0.858,0.856))
            glass.addQuadCurve(to: pos(0.138,0.854), controlPoint: pos(0.5,0.87));glass.close()
        }
        ctx.saveGState(); glass.addClip()
        let destination: CGRect
        if enlarged {
            destination = CGRect(x: 0.052*w, y: 0.08*h, width: 0.896*w, height: 0.855*h)
            let colors = [UIColor(white: 0.47, alpha: 1).cgColor,
                          UIColor(red: 0.69, green: 0.66, blue: 0.61, alpha: 1).cgColor,
                          UIColor(red: 0.595, green: 0.57, blue: 0.53, alpha: 1).cgColor]
            if let light = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray,
                                      locations: [0,0.68,1]) {
                ctx.drawLinearGradient(light, start: pos(0.12,0.06), end: pos(0.64,0.96),
                                       options: [.drawsBeforeStartLocation,.drawsAfterEndLocation])
            }
        } else {
            destination = CGRect(x: 0.139*w, y: 0.596*h, width: 0.719*w, height: 0.268*h)
        }
        bin.paint(in: ctx, inside: destination, at: CACurrentMediaTime())
        if enlarged {
            let reflection = UIBezierPath(); reflection.move(to: pos(0.07,0.10))
            reflection.addLine(to: pos(0.19,0.08)); reflection.addLine(to: pos(0.59,0.89))
            reflection.addLine(to: pos(0.49,0.93)); reflection.close()
            UIColor(white: 1, alpha: 0.039).setFill(); reflection.fill()
        }
        ctx.restoreGState()
        if enlarged {
            UIColor(white: 0.34, alpha: 0.7).setStroke(); glass.lineWidth = max(2,w * 0.011); glass.stroke()
            UIColor(white: 0.98, alpha: 0.78).setStroke(); glass.lineWidth = max(1,w * 0.004); glass.stroke()
        }
    }
}
