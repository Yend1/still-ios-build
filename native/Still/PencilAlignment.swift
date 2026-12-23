import SwiftUI
import PencilKit

/// Measure horizontal expansion on this display. Keep the center fixed and
/// never infer a hardware bias from marks that are already on a page.
struct PencilAlignment {
    let scale: CGFloat

    static func target(_ index: Int, in size: CGSize) -> CGPoint {
        CGPoint(x: index.isMultiple(of: 2) ? 12 : size.width - 12,
                y: size.height * [0.34, 0.5, 0.66][index / 2])
    }

    static func measure(_ taps: [CGPoint], in size: CGSize) -> Self? {
        guard taps.count == 6, size.width >= 300, size.height >= 280 else { return nil }
        var left = [CGFloat](), right = [CGFloat]()
        for (i, tap) in taps.enumerated() {
            let goal = target(i, in: size)
            let dx = tap.x - goal.x
            guard abs(dx) <= 12, abs(tap.y - goal.y) <= 14 else { return nil }
            if i.isMultiple(of: 2) { left.append(-dx) } else { right.append(dx) }
        }
        let a = left.sorted()[1], b = right.sorted()[1]
        guard abs(a - b) <= 3, left.filter({ abs($0 - a) <= 2 }).count >= 2,
              right.filter({ abs($0 - b) <= 2 }).count >= 2 else { return nil }
        let bias = (a + b) / 2
        let radius = size.width / 2 - 12
        let factor = abs(bias) < 0.75 ? 1 : radius / (radius + bias)
        guard (0.94...1.06).contains(factor) else { return nil }
        return Self(scale: factor)
    }

    func transform(center: CGFloat) -> CGAffineTransform {
        CGAffineTransform(a: scale, b: 0, c: 0, d: 1, tx: center * (1 - scale), ty: 0)
    }

    private static func key(_ size: CGSize) -> String {
        "pencil.horizontal.v1.\(Int(size.width.rounded())).\(Int(size.height.rounded()))"
    }
    @MainActor private static var values = [String: CGFloat]()
    @MainActor static func save(_ scale: CGFloat, for size: CGSize) {
        let id = key(size)
        values[id] = scale
        if scale == 1 { UserDefaults.standard.removeObject(forKey: id) }
        else { UserDefaults.standard.set(Double(scale), forKey: id) }
    }
    @MainActor static func current(_ size: CGSize) -> Self {
        let id = key(size)
        if let scale = values[id] { return Self(scale: scale) }
        let raw = CGFloat(UserDefaults.standard.double(forKey: id))
        let scale: CGFloat = (0.94...1.06).contains(raw) ? raw : 1
        values[id] = scale
        return Self(scale: scale)
    }
    @MainActor static func mapping(in view: UIView) -> CGAffineTransform {
        guard let window = view.window else { return .identity }
        let alignment = current(window.bounds.size)
        guard alignment.scale != 1 else { return .identity }
        // Convert the window center into this pane's zoomed and panned paper space.
        return alignment.transform(center: view.convert(CGPoint(x: window.bounds.midX, y: window.bounds.midY), from: window).x)
    }
}

extension UITouch {
    @MainActor func paperLocation(in view: UIView) -> CGPoint {
        let point = preciseLocation(in: view)
        return type == .pencil ? point.applying(PencilAlignment.mapping(in: view)) : point
    }
}

struct PencilAlignmentView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var taps: [CGPoint] = []
    @State private var retry = false
    @State private var message = ""

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let result = PencilAlignment.measure(taps, in: size)
            let complete = taps.count == 6
            ZStack {
                Palette.paper.ignoresSafeArea()
                if !complete {
                    let goal = PencilAlignment.target(taps.count, in: size)
                    ZStack {
                        Circle().stroke(Palette.ink, lineWidth: 1).frame(width: 19, height: 19)
                        Circle().fill(Color.orange).frame(width: 5, height: 5)
                    }.position(goal).accessibilityHidden(true)
                    TipCapture { point in
                        guard taps.count < 6 else { return }
                        let target = PencilAlignment.target(taps.count, in: size)
                        guard abs(point.x - target.x) <= 12, abs(point.y - target.y) <= 14 else {
                            retry = true
                            return
                        }
                        retry = false
                        taps.append(point)
                    }
                }
                VStack(spacing: 14) {
                    Text("Pencil alignment").font(.system(size: 25, weight: .medium, design: .serif))
                    if let result {
                        Text(result.scale == 1 ? "Your taps line up with the targets." :
                             "Still can adjust new strokes near both edges. The center stays fixed.")
                        if result.scale != 1 {
                            Text("For this screen size only. Fountain pen marks settle into place when you lift the tip.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Button(result.scale == 1 ? "Use default" : "Apply alignment") {
                            PencilAlignment.save(result.scale, for: size)
                            dismiss()
                        }.buttonStyle(.borderedProminent)
                    } else if complete {
                        Text("The two sides didn’t match consistently. Try again with your usual writing grip.")
                    } else {
                        Text(retry ? "Try the orange dot again." : "Tap the orange dot with your Apple Pencil.")
                        Text("\(taps.count + 1) of 6").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    if !message.isEmpty { Text(message).font(.footnote) }
                    HStack(spacing: 24) {
                        Button("Cancel") { dismiss() }
                        if taps.count > 0 {
                            Button("Start over") { taps = []; retry = false; message = "" }
                        } else if PencilAlignment.current(size).scale != 1 {
                            Button("Reset") {
                                PencilAlignment.save(1, for: size)
                                message = "Default alignment restored."
                            }
                        }
                    }
                }
                .foregroundStyle(Palette.ink).multilineTextAlignment(.center)
                .frame(maxWidth: 310).padding(.horizontal, 40)
            }
            .frame(width: size.width, height: size.height)
            .preferredColorScheme(.light)
            .onChange(of: size) { _, _ in taps = []; retry = false; message = "" }
        }
        .ignoresSafeArea()
        .statusBarHidden()
    }

    private struct TipCapture: UIViewRepresentable {
        let sample: (CGPoint) -> Void
        func makeUIView(context: Context) -> Surface {
            let surface = Surface()
            surface.isMultipleTouchEnabled = true
            return surface
        }
        func updateUIView(_ view: Surface, context: Context) { view.sample = sample }
        final class Surface: UIView {
            var sample: ((CGPoint) -> Void)?
            override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
                #if DEBUG && targetEnvironment(simulator)
                if FocusedNotebookFixture.runID != nil,
                   ProcessInfo.processInfo.arguments.contains("--focused-tip-targets"), let input = touches.first {
                    sample?(input.location(in: self))
                    return
                }
                #endif
                if let tip = touches.first(where: { $0.type == .pencil }) {
                    sample?(tip.preciseLocation(in: self))
                }
            }
        }
    }
}
