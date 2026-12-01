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

    var body: some View {
        Menu {
            ForEach(ToolSizePreset.allCases) { size in
                Button {
                    select(size)
                } label: {
                    if size == preset { Label(size.title, systemImage: "checkmark") }
                    else { Text(size.title) }
                }
                .accessibilityIdentifier("cover-width-" + size.rawValue)
            }
        } label: {
            VStack(spacing: 3) {
                Capsule()
                    .frame(width: 18, height: preset == .thin ? 2 : preset == .medium ? 4 : 6)
                    .rotationEffect(.degrees(-32))
                    .frame(height: 24)
                Text(preset.title).font(.caption2)
            }
            .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel("Pen thickness")
        .accessibilityValue(preset.title)
        .accessibilityIdentifier("cover-pen-thickness")
    }
}
