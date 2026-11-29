import Foundation

/// An authored marker in normalized page coordinates. Imported document
/// hyperlinks have their own source-coordinate rectangles in NotebookLink.
struct NotebookPageLink: Identifiable, Codable, Equatable {
    var id = UUID()
    var targetNotebookID: UUID
    var targetPageID: UUID
    var x: Double
    var y: Double

    var hasValidPosition: Bool { (0...1).contains(x) && (0...1).contains(y) }
}

struct NotebookCopyIDs {
    let notebookID: UUID
    let pages: [UUID: UUID]
}

extension NotePage {
    mutating func renewPageLinkIDs() {
        guard var links = pageLinks else { return }
        for i in links.indices { links[i].id = UUID() }
        pageLinks = links
    }

    mutating func remapPageLinks(_ copies: [UUID: NotebookCopyIDs]) {
        if var links = pageLinks {
            for i in links.indices {
                guard let copy = copies[links[i].targetNotebookID] else { continue }
                links[i].targetNotebookID = copy.notebookID
                if let page = copy.pages[links[i].targetPageID] { links[i].targetPageID = page }
            }
            pageLinks = links
        }
        if var notes = quickNotes {
            for i in notes.indices { notes[i].content.remapPageLinks(copies) }
            quickNotes = notes
        }
    }
}

extension Notebook {
    mutating func remapPageLinks(_ copies: [UUID: NotebookCopyIDs]) {
        for index in pages.indices { pages[index].remapPageLinks(copies) }
    }

    /// Resolve links among all imported copies, including forward references.
    static func copiesForImport(_ originals: [Notebook]) -> [Notebook] {
        var copies = originals
        var identities: [UUID: NotebookCopyIDs] = [:]
        for i in originals.indices { identities[originals[i].id] = copies[i].renewIdentity() }
        for i in copies.indices { copies[i].remapPageLinks(identities) }
        return copies
    }
}

extension NotebookStore {
    func linkedPageNumber(_ link: NotebookPageLink) -> Int? {
        guard let target = notebook(link.targetNotebookID), target.deletedAt == nil,
              let index = target.pages.firstIndex(where: { $0.id == link.targetPageID }) else { return nil }
        return index + 1
    }

    @discardableResult
    func addPageLink(bookID: UUID, pageID: UUID, targetNotebookID: UUID, targetPageID: UUID,
                     x: Double, y: Double) -> UUID? {
        let link = NotebookPageLink(targetNotebookID: targetNotebookID, targetPageID: targetPageID, x: x, y: y)
        guard link.hasValidPosition, linkedPageNumber(link) != nil,
              let book = notebook(bookID), book.deletedAt == nil,
              book.pages.contains(where: { $0.id == pageID }) else { return nil }
        editPage(bookID, pageID) { $0.pageLinks = ($0.pageLinks ?? []) + [link] }
        return link.id
    }

    @discardableResult
    func movePageLink(bookID: UUID, pageID: UUID, linkID: UUID, x: Double, y: Double) -> Bool {
        guard (0...1).contains(x), (0...1).contains(y) else { return false }
        return editPageLink(bookID: bookID, pageID: pageID, linkID: linkID) { links, i in
            links[i].x = x
            links[i].y = y
        }
    }

    @discardableResult
    func removePageLink(bookID: UUID, pageID: UUID, linkID: UUID) -> Bool {
        editPageLink(bookID: bookID, pageID: pageID, linkID: linkID) { links, i in links.remove(at: i) }
    }

    private func editPageLink(bookID: UUID, pageID: UUID, linkID: UUID,
                              change: (inout [NotebookPageLink], Int) -> Void) -> Bool {
        guard let book = notebook(bookID), book.deletedAt == nil,
              var links = book.pages.first(where: { $0.id == pageID })?.pageLinks,
              let index = links.firstIndex(where: { $0.id == linkID }) else { return false }
        change(&links, index)
        editPage(bookID, pageID) { $0.pageLinks = links.isEmpty ? nil : links }
        return true
    }
}
