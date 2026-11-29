import SwiftUI

extension InkTool {
    var supportsInkDensity: Bool {
        switch self {
        case .pen, .pencil, .marker, .fountain, .watercolor, .crayon, .shader: return true
        default: return false
        }
    }
    static func validDensitySetting(_ value: Double) -> Double {
        value.isFinite ? min(1, max(0.1, value)) : 1
    }
}

enum ToolDensityPreset: String, CaseIterable, Identifiable {
    case light, medium, solid
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var value: Double {
        switch self {
        case .light: return 0.25
        case .medium: return 0.6
        case .solid: return 1
        }
    }
}

/// Manual density for future ink; existing drawings keep their data.
struct ToolDensityControl: View {
    @ObservedObject var session: WritingSession
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Density")
                Spacer()
                Text(session.densityDescription).monospacedDigit()
                    .accessibilityIdentifier("ink-density-value")
            }
            HStack(spacing: 8) {
                ForEach(ToolDensityPreset.allCases) { preset in
                    let selected = abs(session.density - preset.value) < 0.001
                    Button(preset.title) { session.density = preset.value }
                        .frame(maxWidth: .infinity).buttonStyle(.bordered)
                        .tint(selected ? Palette.accent : Palette.muted)
                        .accessibilityIdentifier("ink-density-\(preset.rawValue)")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            Slider(value: $session.density, in: 0.1...1, step: 0.05)
                .accessibilityLabel("Ink density")
                .accessibilityValue(session.densityDescription)
                .accessibilityIdentifier("ink-density-slider")
            Text("Adjust how light or dark new ink appears.").font(.caption).foregroundStyle(.secondary)
        }.disabled(session.isWriting || session.isTurning)
    }
}
