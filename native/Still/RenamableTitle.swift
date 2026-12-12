import SwiftUI

/// Only the title arbitrates taps. Covers and page thumbnails open immediately.
struct RenamableTitle: View {
    let name: String
    var pageNumber: Int? = nil
    var automatic = false
    let canRename: Bool
    let open: () -> Void
    let save: (String) -> Void
    @State private var draft = ""
    @State private var showing = false

    private var field: String { pageNumber == nil ? "Notebook name" : "Page name" }
    private var prompt: String { pageNumber == nil ? "Rename notebook" : "Rename page" }
    private var trimmed: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func rename() {
        guard canRename else { return }
        draft = automatic ? "" : name
        showing = true
    }

    var body: some View {
        Text(name)
            .frame(maxWidth: .infinity, minHeight: pageNumber == nil ? 30 : 44, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(TapGesture(count: 2).exclusively(before: TapGesture()).onEnded { result in
                switch result {
                case .first: if canRename { rename() } else { open() }
                case .second: open()
                }
            })
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier(pageNumber.map { "page-title-\($0)" } ?? "notebook-title-\(name)")
            .accessibilityAction { open() }
            .accessibilityActions {
                if canRename { Button(prompt) { rename() } }
            }
            .alert(prompt, isPresented: $showing) {
                TextField(field, text: $draft)
                Button("Save") {
                    guard canRename, !trimmed.isEmpty else { return }
                    if name != trimmed { save(trimmed) }
                }.disabled(trimmed.isEmpty)
                if pageNumber != nil && !automatic {
                    Button("Use page number") { if canRename { save("") } }
                }
                Button("Cancel", role: .cancel) {}
            }
    }
}

struct PageNameRow: View {
    let store: NotebookStore
    let bookID: UUID
    let page: NotePage
    let index: Int
    let canRename: Bool
    var current = false
    var bookmarkList = false
    let open: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            Button(action: open) {
                LibraryPageThumbnail(bookID: bookID, page: page, assets: store.assets)
                    .frame(width: 54, height: 72).border(.gray.opacity(0.2))
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("Open page \(index + 1)")
            VStack(alignment: .leading, spacing: 1) {
                RenamableTitle(name: page.displayName(at: index), pageNumber: index + 1,
                               automatic: page.customName == nil, canRename: canRename, open: open) { name in
                    store.editPage(bookID, page.id) { $0.rename(name) }
                    store.flushNavigationEdits()
                }
                .font(bookmarkList ? .system(size: 21, design: .serif) : .body)
                .lineLimit(2)
                if page.customName != nil {
                    Text("Page \(index + 1)").font(.caption).foregroundStyle(.secondary)
                }
                if bookmarkList && !page.text.isEmpty {
                    Text(page.text).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            if page.bookmarked && !bookmarkList { Image(systemName: "bookmark.fill") }
            if current { Image(systemName: "checkmark") }
        }
    }
}
