import SwiftUI
import PencilKit

enum ToolSizePreset: String, CaseIterable, Identifiable {
    case thin, medium, thick
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

extension InkTool {
    @ViewBuilder func nibIcon(size: CGFloat) -> some View {
        if isShape || self == .eraser || self == .lasso {
            Image(systemName: symbol).font(.system(size: size * 0.82))
        } else {
            Image("Nib-" + rawValue)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
        }
    }

    private var nativeInkType: PKInkingTool.InkType? {
        switch self {
        case .pen: return .pen
        case .pencil: return .pencil
        case .marker: return .marker
        case .monoline: return .monoline
        case .fountain: return .fountainPen
        case .watercolor: return .watercolor
        case .crayon: return .crayon
        // Shapes and the custom Darken highlighter use their own geometry.
        default: return nil
        }
    }
    static func validWidthSetting(_ value: Double) -> Double {
        value.isFinite ? min(12, max(1, value)) : 2.5
    }
    var widthMultiplier: Double {
        switch self {
        case .marker: return 3
        case .fountain: return 1.5
        case .watercolor, .eraser: return 6
        case .crayon: return 2
        case .highlighter: return 7
        default: return 1
        }
    }
    func nominalWidth(for setting: Double) -> Double {
        let value = Self.validWidthSetting(setting) * widthMultiplier
        if let nativeInkType {
            // Use the configured tool as the authority. Its reported picker
            // range also excludes usable widths (e.g. a 5 pt fineliner and
            // 2 pt crayon), while pencil/marker can raise small requested sizes.
            return Double(PKInkingTool(nativeInkType, color: .black, width: CGFloat(value)).width)
        }
        return max(self == .highlighter ? 16 : self == .eraser ? 12 : 0, value)
    }
    var nominalWidthRange: ClosedRange<Double> { nominalWidth(for: 1)...nominalWidth(for: 12) }
    func widthSetting(for preset: ToolSizePreset) -> Double {
        let values: [Double]
        switch self {
        // Widths in Still's 768-point page coordinates.
        case .monoline: values = [1.87, 3.75, 5.62]
        case .pen: values = [1, 1.75, 3.25]
        case .shader: values = [1.87, 3.75, 7.5]
        case .highlighter: values = [16.0 / 7, 4, 7]
        case .eraser: values = [2, 4, 8]
        case .pencil, .marker: values = [1, 4, 8]
        default: values = [1, 2.5, 5]
        }
        return values[ToolSizePreset.allCases.firstIndex(of: preset)!]
    }
}

/// Explicit sizes are useful with either Pencil or pressure-free finger input.
/// The number is the tool's configured nib size, not a claim about live pressure.
struct ToolWidthControl: View {
    @ObservedObject var session: WritingSession
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(session.tool.title)
                Spacer()
                Text(session.widthDescription).monospacedDigit()
                    .accessibilityIdentifier("stroke-size-value")
            }
            HStack(spacing: 8) {
                ForEach(ToolSizePreset.allCases) { preset in
                    let value = session.widthSetting(for: preset)
                    let selected = session.selectedWidthPreset == preset
                    Button(preset.title) { session.width = value }
                        .frame(maxWidth: .infinity).buttonStyle(.bordered)
                        .tint(selected ? Palette.accent : Palette.muted)
                        .accessibilityIdentifier("stroke-size-\(preset.rawValue)")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            if session.tool.supportsInkDensity {
                Divider()
                ToolDensityControl(session: session)
            }
        }.disabled(session.isWriting || session.isTurning)
    }
}


/// Colors, widths and tools share one surface, so changing one never hides the others.
struct PenPalette: View {
    @ObservedObject var session: WritingSession
    let compact: Bool
    let close: () -> Void
    let openSettings: () -> Void

    private let swatches = ["Black", "Gray", "White", "Blue", "Red", "Green", "Yellow", "Cyan", "Magenta"]
    private var penColumns: [GridItem] { Array(repeating: GridItem(.flexible(), spacing: 4), count: compact ? 9 : 4) }
    private var selectedPen: InkTool {
        [.eraser, .lasso].contains(session.tool) ? .pen : session.tool
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(selectedPen.title).font(.headline).lineLimit(1)
                Spacer(minLength: 0)
                Button(action: openSettings) {
                    Image(systemName: "slider.horizontal.3").frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }.accessibilityLabel("Pen settings")
                Button(action: close) {
                    Text("Done").font(.caption).frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }.accessibilityIdentifier("pen-palette-done")
            }.buttonStyle(.plain).padding(.horizontal, 14)
            paletteChoices.padding(.horizontal, 12).padding(.bottom, 10)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var paletteChoices: some View {
        VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: penColumns, spacing: 6) {
                ForEach(InkTool.allCases.filter { !$0.isShape && $0 != .eraser && $0 != .lasso }) { pen in
                    choice(active: session.tool == pen && !session.areaErasing) {
                        session.areaErasing = false
                        session.tool = pen
                        session.readOnly = false
                    } label: {
                        pen.nibIcon(size: 25)
                    }
                    .accessibilityLabel(pen.title)
                    .accessibilityIdentifier("quick-pen-\(pen.rawValue)")
                }
            }
            Divider()
            HStack(spacing: 6) {
                ForEach(ToolSizePreset.allCases) { preset in
                    choice(active: session.selectedWidthPreset == preset) {
                        activatePen()
                        session.width = session.widthSetting(for: preset)
                    } label: {
                        VStack(spacing: 5) {
                            Capsule().frame(width: 23, height: preset == .thin ? 2 : preset == .medium ? 4 : 6)
                            Text(preset.title).font(.caption2)
                        }
                    }.accessibilityIdentifier("palette-size-\(preset.rawValue)")
                }
            }
            Divider()
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: compact ? 5 : 3), spacing: 2) {
                ForEach(Array(Palette.colors.enumerated()), id: \.offset) { entry in
                    choice(active: session.color == entry.element) {
                        activatePen()
                        session.color = entry.element
                    } label: {
                        HStack(spacing: 4) {
                            Circle().fill(Color(hex: entry.element)).frame(width: 15, height: 15)
                                .overlay { Circle().strokeBorder(Palette.muted.opacity(0.45)) }
                            Text(swatches[entry.offset]).font(.caption2)
                        }
                    }.accessibilityLabel("Ink \(swatches[entry.offset])")
                }
            }
        }
    }

    private func activatePen() {
        let pen = selectedPen
        session.areaErasing = false
        session.tool = pen
        session.readOnly = false
    }

    private func choice<Label: View>(active: Bool, action: @escaping () -> Void,
                                    @ViewBuilder label: () -> Label) -> some View {
        Button(action: action) {
            label().frame(maxWidth: .infinity, minHeight: 44)
                .background(active ? Palette.accent.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 9))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityAddTraits(active ? .isSelected : [])
    }
}
