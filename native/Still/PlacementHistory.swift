import Foundation

struct PlacementPageKey: Hashable {
    let bookID: UUID
    let pageID: UUID
}

/// History for positioning only; newer strokes and text must not be rolled back.
struct PlacementLayout: Equatable {
    var title: String
    var x: Double
    var y: Double
    var scale: Double
    var showsPaper: Bool
    var showsWriting: Bool
    var crop: CGRect?
    init(_ note: PlacedQuickNote) {
        title = note.title; x = note.x; y = note.y; scale = note.scale; showsPaper = note.showsPaper; crop = note.crop
        showsWriting = note.showsWriting
    }
    func apply(to note: inout PlacedQuickNote) {
        note.title = title; note.x = x; note.y = y; note.scale = scale; note.showsPaper = showsPaper; note.crop = crop
        note.showsWriting = showsWriting
    }
}

struct PlacementChange {
    enum Operation {
        case layout(noteID: UUID, contentID: UUID, before: PlacementLayout, after: PlacementLayout)
        case presence(note: PlacedQuickNote, index: Int, inserted: Bool)
    }
    let key: PlacementPageKey
    let label: String
    let group: UUID?
    var operation: Operation

    /// Apply to a copy first. Failed validation never changes the library/history.
    func applied(to original: NotePage, undo: Bool) -> (NotePage, PlacementChange)? {
        var page = original, change = self, notes = page.quickNotes ?? []
        switch operation {
        case let .layout(noteID, contentID, before, after):
            guard let index = notes.firstIndex(where: { $0.id == noteID }),
                  notes[index].content.id == contentID,
                  PlacementLayout(notes[index]) == (undo ? after : before) else { return nil }
            (undo ? before : after).apply(to: &notes[index])
        case let .presence(note, index, inserted):
            if undo == inserted {
                guard let current = notes.firstIndex(where: { $0.id == note.id }),
                      notes[current].content.id == note.content.id,
                      PlacementLayout(notes[current]) == PlacementLayout(note) else { return nil }
                // Retain edits made since insertion/restoration for the next redo.
                change.operation = .presence(note: notes[current], index: current, inserted: inserted)
                notes.remove(at: current)
            } else {
                guard !notes.contains(where: { $0.id == note.id }) else { return nil }
                notes.insert(note, at: min(max(0, index), notes.count))
            }
        }
        page.quickNotes = notes
        guard (try? page.validateQuickNotes()) != nil else { return nil }
        page.inkRevision += 1; page.recognizedText = ""
        return (page, change)
    }
}

struct PlacementHistory {
    private var past: [PlacementChange] = []
    private var future: [PlacementChange] = []
    // Session-only, globally bounded. Layout steps retain metadata, not ink copies.
    private let limit = 100
    func next(for key: PlacementPageKey, undo: Bool) -> PlacementChange? {
        (undo ? past : future).last { $0.key == key }
    }
    mutating func record(_ change: PlacementChange) {
        future.removeAll { $0.key == change.key }
        if let group = change.group, let previous = past.last, previous.key == change.key,
           previous.group == group,
           case let .layout(id, contentID, before, after) = previous.operation,
           case let .layout(newID, newContentID, newBefore, newAfter) = change.operation,
           id == newID, contentID == newContentID, after == newBefore {
            past.removeLast()
            if before != newAfter {
                past.append(PlacementChange(key: change.key, label: change.label, group: group,
                    operation: .layout(noteID: id, contentID: contentID, before: before, after: newAfter)))
            }
        } else { past.append(change) }
        if past.count > limit { past.removeFirst(past.count - limit) }
    }
    mutating func complete(_ updated: PlacementChange, undo: Bool) {
        if undo {
            guard let index = past.lastIndex(where: { $0.key == updated.key }) else { return }
            past.remove(at: index); future.append(updated)
            if future.count > limit { future.removeFirst(future.count - limit) }
        } else {
            guard let index = future.lastIndex(where: { $0.key == updated.key }) else { return }
            future.remove(at: index); past.append(updated)
            if past.count > limit { past.removeFirst(past.count - limit) }
        }
    }
}

enum PlacementHistoryError: LocalizedError {
    case unavailable, changed
    var errorDescription: String? {
        switch self {
        case .unavailable: return "There is no placement change available on this page."
        case .changed: return "This page or note changed since that placement. Your current work was kept."
        }
    }
}

extension NotebookStore {
    func placementAction(bookID: UUID, pageID: UUID, undo: Bool) -> String? {
        guard notebook(bookID)?.deletedAt == nil,
              pageContent(bookID: bookID, pageID: pageID) != nil else { return nil }
        return placementHistory.next(for: PlacementPageKey(bookID: bookID, pageID: pageID), undo: undo)?.label
    }
    func applyPlacementHistory(bookID: UUID, pageID: UUID, undo: Bool) throws {
        let key = PlacementPageKey(bookID: bookID, pageID: pageID)
        guard let action = placementHistory.next(for: key, undo: undo) else { throw PlacementHistoryError.unavailable }
        guard let book = notebook(bookID), book.deletedAt == nil,
              let page = book.pages.first(where: { $0.id == pageID }),
              let (updatedPage, updatedAction) = action.applied(to: page, undo: undo) else { throw PlacementHistoryError.changed }
        editPage(bookID, pageID) { $0 = updatedPage }
        placementHistory.complete(updatedAction, undo: undo)
        scheduleRecognition(bookID: bookID, pageID: pageID)
    }
    func removePlacedNote(bookID: UUID, pageID: UUID, noteID: UUID) {
        guard notebook(bookID)?.deletedAt == nil,
              let page = pageContent(bookID: bookID, pageID: pageID),
              let index = page.quickNotes?.firstIndex(where: { $0.id == noteID }),
              let note = page.quickNotes?[index] else { return }
        editPage(bookID, pageID) { page in
            page.quickNotes?.remove(at: index)
            page.inkRevision += 1; page.recognizedText = ""
        }
        placementHistory.record(PlacementChange(key: PlacementPageKey(bookID: bookID, pageID: pageID),
            label: "Remove note", group: nil, operation: .presence(note: note, index: index, inserted: false)))
        scheduleRecognition(bookID: bookID, pageID: pageID)
    }
}
