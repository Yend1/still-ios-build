import SwiftUI

/// Settings for future writing; three named choices stay in the editor.
struct ToolWidthPresets: Codable, Equatable {
    var thin: Double
    var medium: Double
    var thick: Double
    init(tool: InkTool) {
        thin = tool.widthSetting(for: .thin)
        medium = tool.widthSetting(for: .medium)
        thick = tool.widthSetting(for: .thick)
    }
    subscript(_ preset: ToolSizePreset) -> Double {
        get { switch preset { case .thin: return thin; case .medium: return medium; case .thick: return thick } }
        set { switch preset { case .thin: thin = newValue; case .medium: medium = newValue; case .thick: thick = newValue } }
    }
    func isValid(for tool: InkTool) -> Bool {
        let values = [thin,medium,thick]
        guard values.allSatisfy({ $0.isFinite && (1...12).contains($0) }) else { return false }
        let widths = values.map { tool.nominalWidth(for: $0) }
        return widths[0] < widths[1] && widths[1] < widths[2]
    }
    func nearest(to value: Double,tool: InkTool) -> ToolSizePreset {
        ToolSizePreset.allCases.min {
            abs(tool.nominalWidth(for: self[$0])-tool.nominalWidth(for: value))
                < abs(tool.nominalWidth(for: self[$1])-tool.nominalWidth(for: value))
        } ?? .medium
    }
}

extension InkTool {
    static var calibratedTools: [InkTool] { [.pen,.pencil,.marker,.monoline,.fountain,.watercolor,.crayon,.highlighter,.shader,.eraser] }
    func widthPresets(from values: [String: ToolWidthPresets]?) -> ToolWidthPresets {
        if let value = values?[rawValue], value.isValid(for: self) { return value }
        return ToolWidthPresets(tool: self)
    }

    func initialWidthSetting(from values: [String: ToolWidthPresets]?) -> Double {
        self == .pen || usesFinelinerLayer ? widthPresets(from: values).medium : 2.5
    }
}

extension NotebookStore {
    func setWidthPreset(_ tool: InkTool,preset: ToolSizePreset,nominalWidth: Double) {
        guard InkTool.calibratedTools.contains(tool), nominalWidth.isFinite else { return }
        let previous = tool.widthPresets(from: library.preferences.toolWidthPresets)
        let width = library.preferences.toolWidths?[tool.rawValue] ?? tool.initialWidthSetting(from: library.preferences.toolWidthPresets)
        let selected = previous.nearest(to: width,tool: tool)
        var updated = previous
        let order = ToolSizePreset.allCases, index = order.firstIndex(of: preset)!
        let lower = index == 0 ? tool.nominalWidthRange.lowerBound : tool.nominalWidth(for: previous[order[index-1]])+0.25
        let upper = index == order.count-1 ? tool.nominalWidthRange.upperBound : tool.nominalWidth(for: previous[order[index+1]])-0.25
        guard lower <= upper else { return }
        updated[preset] = InkTool.validWidthSetting(min(upper,max(lower,nominalWidth))/tool.widthMultiplier)
        guard updated.isValid(for: tool), updated != previous else { return }
        var all = library.preferences.toolWidthPresets ?? [:]; all[tool.rawValue] = updated
        library.preferences.toolWidthPresets = all
        if selected == preset { rememberToolWidth(tool,value: updated[preset]) }
        scheduleSave()
    }
    func resetWidthPresets(_ tool: InkTool) {
        guard InkTool.calibratedTools.contains(tool), library.preferences.toolWidthPresets?[tool.rawValue] != nil else { return }
        let previous = tool.widthPresets(from: library.preferences.toolWidthPresets)
        let width = library.preferences.toolWidths?[tool.rawValue] ?? tool.initialWidthSetting(from: library.preferences.toolWidthPresets)
        let selected = previous.nearest(to: width,tool: tool)
        library.preferences.toolWidthPresets?.removeValue(forKey: tool.rawValue)
        rememberToolWidth(tool,value: tool.widthSetting(for: selected)); scheduleSave()
    }
}

struct PenThicknessSettings: View {
    @ObservedObject var store: NotebookStore
    var body: some View {
        VStack(spacing: 0) {
            PenThicknessHeader(title: "Pen thickness presets",identifier: "pen-presets-back")
        List {
            Section {
                Text("Tune Thin, Medium and Thick once for each pen. Your saved widths become the three choices while writing.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Section("Pens and eraser") {
                ForEach(InkTool.calibratedTools) { tool in
                    NavigationLink { PenThicknessCalibration(store: store,tool: tool) } label: {
                        Label { Text(tool.title) } icon: { tool.nibIcon(size: 24) }
                    }.accessibilityIdentifier("calibrate-\(tool.rawValue)")
                }
            }
        }
        }.toolbar(.hidden,for: .navigationBar)
            .onDisappear { store.flushNavigationEdits() }
    }
}

private struct PenThicknessCalibration: View {
    @ObservedObject var store: NotebookStore
    let tool: InkTool
    private var presets: ToolWidthPresets { tool.widthPresets(from: store.library.preferences.toolWidthPresets) }
    var body: some View {
        VStack(spacing: 0) {
            PenThicknessHeader(title: tool.title,identifier: "pen-calibration-back")
        Form {
            ForEach(ToolSizePreset.allCases) { preset in
                Section(preset.title) {
                    let width = tool.nominalWidth(for: presets[preset])
                    HStack {
                        Capsule().fill(Palette.ink).frame(height: min(28,max(1,width)))
                        Text(width.formatted(.number.precision(.fractionLength(0...2)))+" pt")
                            .monospacedDigit().frame(minWidth: 62,alignment: .trailing)
                            .accessibilityIdentifier("calibration-\(preset.rawValue)-value")
                    }.frame(minHeight: 34)
                    Slider(value: Binding(get: { tool.nominalWidth(for: presets[preset]) },set: {
                        store.setWidthPreset(tool,preset: preset,nominalWidth: $0)
                    }),in: tool.nominalWidthRange,step: 0.25)
                        .accessibilityLabel("\(preset.title) width")
                        .accessibilityIdentifier("calibration-\(preset.rawValue)-slider")
                }
            }
            Section {
                Button("Reset this pen to defaults") { store.resetWidthPresets(tool) }
                    .accessibilityIdentifier("reset-pen-thickness")
            }
        }.accessibilityIdentifier("pen-calibration-form")
        }.toolbar(.hidden,for: .navigationBar)
            .onDisappear { store.flushNavigationEdits() }
    }
}

private struct PenThicknessHeader: View {
    let title: String
    let identifier: String
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        HStack(spacing: 16) {
            Button("Back",systemImage: "chevron.left") { dismiss() }
                .accessibilityIdentifier(identifier)
            Text(title).font(.system(size: 23,design: .serif))
            Spacer(minLength: 0)
        }.padding(.horizontal,20).padding(.vertical,16).background(Palette.paper)
    }
}
