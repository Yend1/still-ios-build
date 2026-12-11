import Foundation
import CoreGraphics
import PencilKit

enum NotebookKind: String, Codable { case quickNote }

/// An independent, native-ink copy. Geometry is stored separately from strokes;
/// resizing the card never resamples or flattens its original drawing data.
struct PlacedQuickNote: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var sourceNotebookID: UUID
    var sourcePageID: UUID
    var content: NotePage
    var x: Double = 96
    var y: Double = 128
    var scale: Double = 0.5
    var showsPaper = true
    var crop: CGRect? = nil
    // Older placements have no visibility override and display all their ink.
    var writingHidden: Bool? = nil
    var showsWriting: Bool {
        get { writingHidden != true }
        set { writingHidden = newValue ? nil : true }
    }

    var visibleContent: NotePage {
        guard !showsWriting else { return content }
        var paper = content
        paper.layers = []
        paper.text = ""
        paper.referenceArtwork?.showsInk = false
        return paper
    }

    var sourceRect: CGRect { crop ?? content.canvas.rect }
    var frame: CGRect { CGRect(x: x, y: y, width: sourceRect.width * scale, height: sourceRect.height * scale) }
    var geometryIsValid: Bool {
        [x, y, scale].allSatisfy(\.isFinite) && scale > 0 && scale <= 1
            && x >= 0 && y >= 0 && (content.geometry?.isValid ?? true)
            && cropIsValid
    }
    func fits(in size: CGSize) -> Bool {
        geometryIsValid && frame.maxX <= size.width + 0.001 && frame.maxY <= size.height + 0.001
    }
    func scaleRange(in size: CGSize) -> ClosedRange<Double> {
        let upper = max(0.001, min(1, Double(size.width) / sourceRect.width, Double(size.height) / sourceRect.height))
        return min(0.15, upper / 4)...upper
    }
    mutating func setGeometry(x: Double, y: Double, scale: Double, in size: CGSize = PageGeometry.legacy.size) {
        guard [x, y, scale].allSatisfy(\.isFinite), size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0 else { return }
        let range = scaleRange(in: size)
        self.scale = min(range.upperBound, max(range.lowerBound, scale))
        self.x = min(max(0, x), Double(size.width) - sourceRect.width * self.scale)
        self.y = min(max(0, y), Double(size.height) - sourceRect.height * self.scale)
    }
}

enum QuickNoteError: LocalizedError {
    case missingSource, missingDestination, unsupportedContent, invalidPlacement
    var errorDescription: String? {
        switch self {
        case .missingSource: return "This quick note is no longer available."
        case .missingDestination: return "Choose an existing page in a notebook."
        case .unsupportedContent: return "A quick note containing other placed notes cannot be placed again. The original has not changed."
        case .invalidPlacement: return "This page or placed note contains invalid data. Your library has not changed."
        }
    }
}

extension NotePage {
    /// One level of placed notes is supported. Imports reject deeper nesting.
    var archivePages: [NotePage] { [self] + (quickNotes ?? []).map(\.content) }
    var assetNames: [String] {
        archivePages.flatMap { page in
            let paper = page.rasterAssets + [page.geometry?.shredBackdrop?.file].compactMap { $0 }
            return paper + page.pdfReferences.map(\.file) + (page.attachments ?? []).map(\.asset)
        }
    }
    var quickNoteSearchText: String { (quickNotes ?? []).map { [$0.title, $0.content.text, $0.content.positionedText, $0.content.recognizedText, $0.content.sourceText ?? ""].joined(separator: " ") }.joined(separator: " ") }

    mutating func renewQuickNoteIdentities() {
        quickNotes = quickNotes?.map { original in
            var note = original
            note.id = UUID(); note.content.id = UUID()
            note.content.renewPageLinkIDs()
            note.content.layers = note.content.layers.map { old in var layer = old; layer.id = UUID(); return layer }
            return note
        }
    }

    func validateQuickNotes() throws {
        let notes = quickNotes ?? []
        guard geometry?.isValid ?? true, writingHeight == nil || writingHeight == canvas.height, notes.count <= 100, Set(notes.map(\.id)).count == notes.count else { throw QuickNoteError.invalidPlacement }
        for note in notes {
            guard note.fits(in: canvas.size), note.content.quickNotes?.isEmpty ?? true,
                  !note.content.layers.isEmpty else { throw QuickNoteError.invalidPlacement }
        }
    }
}

extension Library {
    @discardableResult
    mutating func placeQuickNote(sourceID: UUID, sourcePageID: UUID, bookID: UUID, pageID: UUID, center: CGPoint? = nil) throws -> UUID {
        guard let source = notebooks.first(where: { $0.id == sourceID && $0.kind == .quickNote && $0.deletedAt == nil }),
              var content = source.pages.first(where: { $0.id == sourcePageID }) else { throw QuickNoteError.missingSource }
        guard content.quickNotes?.isEmpty ?? true else { throw QuickNoteError.unsupportedContent }
        guard let book = notebooks.firstIndex(where: { $0.id == bookID && $0.kind != .quickNote && $0.deletedAt == nil }),
              let page = notebooks[book].pages.firstIndex(where: { $0.id == pageID }),
              (notebooks[book].pages[page].quickNotes?.count ?? 0) < 100 else { throw QuickNoteError.missingDestination }
        try content.validateQuickNotes()
        try notebooks[book].pages[page].validateQuickNotes()
        content.id = UUID(); content.renewPageLinkIDs()
        content.layers = content.layers.map { old in var layer = old; layer.id = UUID(); return layer }
        let size = notebooks[book].pages[page].canvas.size
        var note = PlacedQuickNote(title: source.title, sourceNotebookID: sourceID, sourcePageID: sourcePageID, content: content)
        note.setGeometry(x: 0, y: 0, scale: 0.5, in: size)
        let position = center ?? CGPoint(x: size.width / 2, y: size.height / 2)
        guard position.x.isFinite, position.y.isFinite, position.x >= 0, position.y >= 0,
              position.x <= size.width, position.y <= size.height else { throw QuickNoteError.invalidPlacement }
        note.setGeometry(x: position.x - note.frame.width / 2, y: position.y - note.frame.height / 2,
                         scale: note.scale, in: size)
        notebooks[book].pages[page].quickNotes = (notebooks[book].pages[page].quickNotes ?? []) + [note]
        notebooks[book].pages[page].inkRevision += 1
        notebooks[book].pages[page].recognizedText = ""
        notebooks[book].modifiedAt = Date()
        return note.id
    }
}

extension NotebookStore {
    @discardableResult func createQuickNote(color requestedColor: String? = nil) -> UUID {
        addFolder("Quick Notes")
        let count = library.notebooks.filter { $0.kind == .quickNote }.count + 1
        let color = requestedColor ?? nextStickyColor
        let id = create(title: "Quick note \(count)", paper: .blank, color: color, folder: "Quick Notes")
        edit(id) { $0.kind = .quickNote; $0.pages[0].stickyColor = color }
        return id
    }

    @discardableResult func placeQuickNote(sourceID: UUID, sourcePageID: UUID, bookID: UUID, pageID: UUID, center: CGPoint? = nil) throws -> UUID {
        let id = try library.placeQuickNote(sourceID: sourceID, sourcePageID: sourcePageID, bookID: bookID, pageID: pageID, center: center)
        if let notes = pageContent(bookID: bookID, pageID: pageID)?.quickNotes,
           let index = notes.firstIndex(where: { $0.id == id }) {
            placementHistory.record(PlacementChange(key: PlacementPageKey(bookID: bookID, pageID: pageID),
                label: "Place note", group: nil, operation: .presence(note: notes[index], index: index, inserted: true)))
        }
        scheduleSave(); scheduleRecognition(bookID: bookID, pageID: pageID)
        return id
    }

    func pageContent(bookID: UUID, pageID: UUID, placementID: UUID? = nil) -> NotePage? {
        guard let page = notebook(bookID)?.pages.first(where: { $0.id == pageID }) else { return nil }
        if let placementID { return page.quickNotes?.first(where: { $0.id == placementID })?.content }
        return page
    }

    func editContent(bookID: UUID, pageID: UUID, placementID: UUID? = nil, _ change: (inout NotePage) -> Void) {
        let previous = placementID.flatMap { id in pageContent(bookID: bookID, pageID: pageID)?.quickNotes?.first { $0.id == id } }
        editPage(bookID, pageID) { page in
            if let placementID {
                guard let index = page.quickNotes?.firstIndex(where: { $0.id == placementID }) else { return }
                change(&page.quickNotes![index].content)
                page.inkRevision += 1; page.recognizedText = ""
            } else { change(&page) }
        }
        if let previous, previous.crop != nil {
            expandPlacementForEdits(bookID: bookID, pageID: pageID, previous: previous)
        }
    }

    func updatePlacement(bookID: UUID, pageID: UUID, noteID: UUID, coalescingID: UUID? = nil, _ change: (inout PlacedQuickNote) -> Void) {
        guard notebook(bookID)?.deletedAt == nil,
              let page = pageContent(bookID: bookID, pageID: pageID),
              let index = page.quickNotes?.firstIndex(where: { $0.id == noteID }),
              let previous = page.quickNotes?[index] else { return }
        var updated = previous
        change(&updated)
        guard updated.fits(in: page.canvas.size), updated.id == previous.id,
              updated.content == previous.content, updated.sourceNotebookID == previous.sourceNotebookID,
              updated.sourcePageID == previous.sourcePageID else { return }
        let before = PlacementLayout(previous), after = PlacementLayout(updated)
        guard before != after else { return }
        editPage(bookID, pageID) { page in
            page.quickNotes![index] = updated
            page.inkRevision += 1; page.recognizedText = ""
        }
        let label: String
        if before.crop != after.crop { label = "Fit note" }
        else if before.scale != after.scale { label = "Resize note" }
        else if before.x != after.x || before.y != after.y { label = "Move note" }
        else if before.showsPaper != after.showsPaper { label = "Note paper" }
        else if before.showsWriting != after.showsWriting { label = "Note writing" }
        else { label = "Rename note" }
        placementHistory.record(PlacementChange(key: PlacementPageKey(bookID: bookID, pageID: pageID), label: label,
            group: coalescingID, operation: .layout(noteID: noteID, contentID: previous.content.id, before: before, after: after)))
        scheduleRecognition(bookID: bookID, pageID: pageID)
    }
}
