import SwiftUI

struct PageLinkRequest: Equatable {
    let sourcePageID: UUID
    let destination: NotebookDestination
}

private struct NotebookVisit: Equatable {
    let notebookID: UUID
    let pageID: UUID?
    let reading: Bool
}

/// One editor at a time, with the exact departure page saved for each link.
@MainActor struct LinkedNotebookView: View {
    @ObservedObject var store: NotebookStore
    @Environment(\.dismiss) private var dismiss
    @State private var current: NotebookVisit
    @State private var history: [NotebookVisit] = []
    @State private var navigationSequence = 0
    @State private var missingPage = false

    init(store: NotebookStore, bookID: UUID, pageID: UUID?, reading: Bool = false) {
        self.store = store
        _current = State(initialValue: NotebookVisit(notebookID: bookID, pageID: pageID, reading: reading))
    }

    private var backAction: (() -> Void)? {
        guard !history.isEmpty else { return nil }
        return { self.goBack() }
    }

    private var editor: EditorView {
        return EditorView(store: store, bookID: current.notebookID, initialPageID: current.pageID,
                          startInReadingMode: current.reading, navigationSequence: navigationSequence,
                          followLink: { request, reading in self.follow(request, reading: reading) },
                          returnFromLink: backAction)
    }

    var body: some View {
        editor.id(current.notebookID)
            .alert(isPresented: $missingPage) {
                Alert(title: Text("Linked page unavailable"),
                      message: Text("The page may have been deleted or its notebook moved to Trash."),
                      dismissButton: .default(Text("OK")))
            }
    }

    private func exists(_ target: NotebookDestination) -> Bool {
        guard let book = store.notebook(target.id), book.deletedAt == nil else { return false }
        return book.pages.contains { $0.id == target.pageID }
    }

    private func follow(_ request: PageLinkRequest, reading: Bool) {
        let target = request.destination
        guard exists(target) else { missingPage = true; return }
        guard target.id != current.notebookID || target.pageID != request.sourcePageID else { return }
        history.append(NotebookVisit(notebookID: current.notebookID, pageID: request.sourcePageID, reading: reading))
        store.flushNavigationEdits()
        current = NotebookVisit(notebookID: target.id, pageID: target.pageID, reading: reading)
        navigationSequence += 1
    }

    private func goBack() {
        store.flushNavigationEdits()
        while let previous = history.popLast() {
            if let id = previous.pageID, exists(NotebookDestination(id: previous.notebookID, pageID: id)) {
                current = previous
                navigationSequence += 1
                return
            }
        }
        dismiss()
    }
}
