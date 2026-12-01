import SwiftUI

struct ShredMarkButton: View {
    @ObservedObject var store: NotebookStore
    let bookID: UUID
    var pageID: UUID? = nil

    var body: some View {
        let marked = store.isMarkedForShredding(bookID: bookID, pageID: pageID)
        let title: String = pageID == nil
            ? (marked ? "Unmark notebook for shredding" : "Mark notebook for shredding")
            : (marked ? "Unmark page for shredding" : "Mark page for shredding")
        Button(title, systemImage: marked ? "arrow.uturn.backward" : "scissors") {
            do {
                if marked { try store.unmarkForShredding(bookID: bookID, pageID: pageID) }
                else { try store.markForShredding(bookID: bookID, pageID: pageID) }
            } catch { store.error = error.localizedDescription }
        }
        .accessibilityIdentifier(pageID == nil ? "shred-mark-notebook" : "shred-mark-page")
    }
}
