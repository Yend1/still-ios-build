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
}

struct HandwritingDraft {
    var pageID: UUID
    var inkRevision: Int
    var text: String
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
