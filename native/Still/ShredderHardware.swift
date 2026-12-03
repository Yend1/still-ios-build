import SwiftUI
import UIKit

/// All points refer to the photographed case, including the actual mouth and cutter shafts.
struct ShredderLayout {
    let machine: CGRect
    let slot: CGPoint
    let slotWidth: CGFloat
    let stack: CGPoint
    let stackWidth: CGFloat
    let availablePaperHeight: CGFloat

    init(size: CGSize) {
        let wide = size.width > size.height * 1.12
        let machineWidth = min(size.width * (wide ? 0.56 : 0.94), size.height * (wide ? 0.89 : 0.67) * 691 / 648)
        let height = machineWidth * 648 / 691
        let centerX = size.width * (wide ? 0.70 : 0.50)
        machine = CGRect(x: centerX - machineWidth / 2, y: max(0, size.height - height - 4),
                         width: machineWidth, height: height)
        slot = CGPoint(x: machine.minX + machine.width * 0.447, y: machine.minY + height * 0.166)
        slotWidth = machineWidth * 0.56
        stackWidth = min(size.width * (wide ? 0.24 : 0.32), size.height * (wide ? 0.33 : 0.18))
        stack = CGPoint(x: size.width * (wide ? 0.20 : 0.23),
                        y: wide ? size.height * 0.45 : max(stackWidth * 0.77 + 8, machine.minY * 0.45))
        availablePaperHeight = max(40, slot.y - 5)
    }

    func paperSize(_ image: UIImage?, docked: Bool) -> CGSize {
        let aspect = image.map { max(0.12, $0.size.width / max($0.size.height, 1)) } ?? 0.72
        let width = docked ? min(slotWidth * 0.92, availablePaperHeight * aspect) :
            min(stackWidth, stackWidth * 1.34 * aspect)
        return CGSize(width: width, height: width / aspect)
    }

    func linesUpWithSlot(_ displacement: CGSize) -> Bool {
        abs(displacement.width) < slotWidth * 0.35 && abs(displacement.height) < 15
    }

    func reachesSlot(_ point: CGPoint) -> Bool {
        abs(point.x - slot.x) < slotWidth * 0.60 && point.y > slot.y - 25 && point.y < slot.y + max(32, machine.height * 0.21)
    }
}

/// The metal ridges glint in opposite directions on the two rotating shafts.
struct CutterShafts: View {
    let width: CGFloat
    let height: CGFloat
    let spinning: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if spinning && !reduceMotion {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { tick in
                Canvas { context, size in
                    let phase = CGFloat(tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.44) / 0.44)
                    let caseImage = context.resolve(Image("ShredderClear"))
                    let caseBounds = CGRect(origin: .zero, size: size)
                    for row in 0..<2 {
                        // Remap narrow bands of the photographed teeth along the
                        // circumference. The shafts turn toward one another.
                        let top = (row == 0 ? 0.295 : 0.401) * size.height
                        let band = 0.083 * size.height
                        let sign: CGFloat = row == 0 ? 1 : -1
                        let steps = 10
                        for part in 0..<steps {
                            let t = (CGFloat(part) + 0.5) / CGFloat(steps)
                            let shift = sin(phase * 2 * .pi * sign + t * 2 * .pi) * sin(t * .pi) * band * 0.16
                            let region = CGRect(x: size.width * 0.155, y: top + CGFloat(part) * band / CGFloat(steps),
                                                width: size.width * 0.562, height: band / CGFloat(steps) + 0.30)
                            var slice = context
                            slice.clip(to: Path(region))
                            slice.translateBy(x: 0, y: shift)
                            slice.draw(caseImage, in: caseBounds)
                        }
                        let base = row == 0 ? 0.327 : 0.443
                        let cycle = row == 0 ? phase : 1 - phase
                        let y = size.height * (base + 0.029 * (cycle - 0.5))
                        let x = size.width * 0.153
                        let w = size.width * 0.577
                        let h = max(1, size.height * 0.026)
                        context.fill(Path(roundedRect: CGRect(x: x, y: y - h/2, width: w, height: h), cornerRadius: h/2),
                                     with: .linearGradient(Gradient(colors: [.clear,.white.opacity(0.31),.clear]),
                                                           startPoint: CGPoint(x: x, y: y-h/2), endPoint: CGPoint(x: x, y: y+h/2)))
                        let pitch = w / 23
                        for tooth in 0..<23 {
                            let center = x + (CGFloat(tooth) + 0.55) * pitch
                            let reflection = CGRect(x: center, y: y-h * 0.34, width: max(0.5, pitch * 0.24), height: h * 0.72)
                            context.fill(Path(ellipseIn: reflection), with: .color(.white.opacity(0.16)))
                        }
                    }
                }
            }
            .frame(width: width, height: height)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}
