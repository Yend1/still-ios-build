import SwiftUI

enum PaperDisplaySettings {
    static let enabledKey = "still.paperDisplay.enabled"
    static let strengthKey = "still.paperDisplay.strength"
    static let defaultStrength = 0.65
    static let defaults: UserDefaults = {
        return .standard
    }()

    static func boundedStrength(_ value: Double) -> Double {
        value.isFinite ? min(1, max(0, value)) : defaultStrength
    }
}

/// A screen-only compositor overlay. Native canvases stay live underneath it;
/// drawing archives, PDF references and export rendering never use this effect.
struct PaperDisplayOverlay: View {
    @AppStorage(PaperDisplaySettings.enabledKey, store: PaperDisplaySettings.defaults) private var enabled = false
    @AppStorage(PaperDisplaySettings.strengthKey, store: PaperDisplaySettings.defaults) private var strength = PaperDisplaySettings.defaultStrength

    var body: some View {
        let amount = PaperDisplaySettings.boundedStrength(strength)
        Group {
            if enabled && amount > 0 {
                ZStack {
                    Color.white.opacity(0.055 * amount)
                    Color(red: 0.84, green: 0.845, blue: 0.82)
                        .opacity(amount).blendMode(.multiply)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct PaperDisplaySettingsSection: View {
    @AppStorage(PaperDisplaySettings.enabledKey, store: PaperDisplaySettings.defaults) private var enabled = false
    @AppStorage(PaperDisplaySettings.strengthKey, store: PaperDisplaySettings.defaults) private var strength = PaperDisplaySettings.defaultStrength

    var body: some View {
        Section("Display") {
            Toggle("E-ink appearance", isOn: $enabled).accessibilityIdentifier("paper-display-enabled")
            if enabled {
                HStack {
                    Text("Strength")
                    Spacer()
                    Text(PaperDisplaySettings.boundedStrength(strength).formatted(.percent.precision(.fractionLength(0))))
                        .foregroundStyle(.secondary).accessibilityIdentifier("paper-display-strength-value")
                }
                Slider(value: Binding(get: { PaperDisplaySettings.boundedStrength(strength) }, set: { strength = $0 }), in: 0...1, step: 0.05)
                    .accessibilityLabel("E-ink strength").accessibilityIdentifier("paper-display-strength")
            }
            Text("Softens page whites, blacks and colors on this screen. Your saved notes and exports keep their original appearance.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
