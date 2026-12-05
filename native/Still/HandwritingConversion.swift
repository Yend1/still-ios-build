import CoreGraphics
import Foundation

enum RecognitionScope {
    case handwriting, visiblePage, area([CGPoint])
}

struct SelectionRecognitionRequest: Identifiable {
    let id = UUID()
    let pageID: UUID
    let source: NotePage
    let polygon: [CGPoint]
    var layerID: UUID? = nil
    var indices = IndexSet()
    var placementID: UUID? = nil

    var original: InkLayer? { source.layers.first { $0.id == layerID } }
    var supportsReplacement: Bool { !indices.isEmpty && original != nil }
    var recognitionPage: NotePage {
        guard supportsReplacement, let original else { return source }
        let selected = original.replacingSelection(indices, keepSelected: true)
        return NotePage(id: source.id, paper: .blank, layers: [selected], geometry: source.canvas)
    }

    func replacement(text: String) throws -> InkLayer {
        guard let original, original.visible, !original.locked, supportsReplacement else { throw HandwritingConversionError.changedInk }
        let area = polygon.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
        let boxes = original.editableStrokeBounds
        let bounds = indices.reduce(CGRect.null) { result, i in
            boxes.indices.contains(i) ? result.union(boxes[i]) : result
        }.intersection(area).intersection(source.canvas.rect)
        guard !bounds.isNull, !bounds.isEmpty else { throw HandwritingConversionError.changedInk }
        var layer = try original.erasing(polygon)
        let block = PageTextBlock(text: text, fitting: bounds)
        layer.textBlocks = (layer.textBlocks ?? []) + [block]
        return layer
    }
}

struct HandwritingDraft {
    var pageID: UUID
    var inkRevision: Int
    var text: String
    var selection: SelectionRecognitionRequest? = nil
}

enum HandwritingDestination { case append, newPage }

enum HandwritingConversionError: LocalizedError {
    case missingPage, changedInk, emptyText
    var errorDescription: String? {
        switch self {
        case .missingPage: return "The original page is no longer in this notebook. Your reviewed text is still available to copy."
        case .changedInk: return "The handwriting changed after recognition. Copy your reviewed text or recognize the page again."
        case .emptyText: return "Add some text before keeping this conversion."
        }
    }
}

extension Notebook {
    @discardableResult
    mutating func convertHandwriting(_ draft: HandwritingDraft, destination: HandwritingDestination) throws -> UUID {
        guard let position = pages.firstIndex(where: { $0.id == draft.pageID }) else { throw HandwritingConversionError.missingPage }
        guard pages[position].inkRevision == draft.inkRevision else { throw HandwritingConversionError.changedInk }
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw HandwritingConversionError.emptyText }
        switch destination {
        case .append:
            pages[position].text += (pages[position].text.isEmpty ? "" : "\n\n") + text
            return pages[position].id
        case .newPage:
            var fresh = NotePage(paper: pages[position].paper)
            fresh.textLayout = pages[position].textLayout
            fresh.geometry = pages[position].geometry
            fresh.sizing = pages[position].sizing
            fresh.text = text
            pages.insert(fresh, at: position + 1)
            return fresh.id
        }
    }
}
