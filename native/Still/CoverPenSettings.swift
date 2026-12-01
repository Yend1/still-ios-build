import SwiftUI

struct NotebookPenSelection: Codable, Equatable {
    var toolName: String
    var color: String

    init(_ tool: InkTool, color: String) {
        toolName = tool.rawValue
        self.color = color
    }

    var pen: InkTool? {
        guard let tool = InkTool(rawValue: toolName), tool.isWritingPen else { return nil }
        return tool
    }

    var usableColor: String? {
        guard color.utf8.count == 7, color.first == "#",
              color.dropFirst().allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        return color
    }
}

extension InkTool {
    var isWritingPen: Bool { !isShape && self != .eraser && self != .lasso }
}

extension NotebookStore {
    func rememberNotebookPen(_ tool: InkTool, color: String) {
        guard tool.isWritingPen else { return }
        let selection = NotebookPenSelection(tool, color: color)
        guard selection.usableColor != nil, library.preferences.lastNotebookPen != selection else { return }
        library.preferences.lastNotebookPen = selection
        scheduleSave()
    }

    func rememberCoverWidth(_ preset: ToolSizePreset) {
        guard library.preferences.coverWidthPreset != preset else { return }
        library.preferences.coverWidthPreset = preset
        scheduleSave()
    }
}

struct CoverPenWidthControl: View {
    let preset: ToolSizePreset
    let select: (ToolSizePreset) -> Void
    @State private var showingChoices = false

    var body: some View {
        if showingChoices {
            HStack(spacing: 1) {
                ForEach(ToolSizePreset.allCases) { size in
                    Button {
                        select(size)
                        showingChoices = false
                    } label: {
                        widthLabel(size)
                            .foregroundStyle(size == preset ? Palette.paper : Palette.ink)
                            .background(size == preset ? Palette.ink : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(size.title)
                    .accessibilityAddTraits(size == preset ? .isSelected : [])
                    .accessibilityIdentifier("cover-width-" + size.rawValue)
                }
            }
        } else {
            Button {
                showingChoices = true
            } label: {
                widthLabel(preset)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Pen thickness")
            .accessibilityValue(preset.title)
            .accessibilityIdentifier("cover-pen-thickness")
        }
    }

    private func widthLabel(_ size: ToolSizePreset) -> some View {
        VStack(spacing: 3) {
            Capsule()
                .frame(width: 18, height: size == .thin ? 2 : size == .medium ? 4 : 6)
                .rotationEffect(.degrees(-32))
                .frame(height: 24)
            Text(size.title).font(.caption2).lineLimit(1)
        }
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())
    }
}
