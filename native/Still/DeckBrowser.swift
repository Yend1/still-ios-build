import SwiftUI
import QuickLook

struct DeckBrowser: View {
    @ObservedObject var deck: VoiceDeck
    @Environment(\.dismiss) private var dismiss
    @State private var kind: NotebookImportKind?
    @State private var preview: URL?
    @State private var rename: DeckFile?
    @State private var deleting: DeckFile?
    @State private var name = ""
    @State private var busy = false
    @State private var search = ""
    private var matches: [DeckFile] {
        deck.files.filter { search.isEmpty || $0.url.lastPathComponent.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        NavigationStack {
            List {
                Button("Import files", systemImage: "square.and.arrow.down") { kind = .files }
                if busy { ProgressView("Importing…") }
                Section("Recordings") { rows(matches.filter(\.audio)) }
                Section {
                    rows(matches.filter { !$0.audio })
                } header: { Text("Other files") } footer: {
                    Text("Saved in Files › On My iPhone › Still › Files and Recordings. These files are separate from notebook backups.")
                }
            }
            .disabled(busy)
            .navigationTitle("Files and recordings").navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: "Search files")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(busy) } }
            .quickLookPreview($preview)
            .modifier(NotebookImportSheet(kind: $kind) { _, urls in copy(urls) })
            .alert("Rename file", isPresented: Binding(get: { rename != nil }, set: { if !$0 { rename = nil } }), presenting: rename) { item in
                TextField("Name", text: $name)
                Button("Save") { change(item, remove: false) }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Delete this file?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting) { item in
                Button("Delete \(item.url.lastPathComponent)", role: .destructive) { change(item, remove: true) }
            }
            .alert("Files and recordings", isPresented: Binding(get: { deck.error != nil }, set: { if !$0 { deck.error = nil } })) {
                Button("OK") {}
            } message: { Text(deck.error ?? "") }
        }.interactiveDismissDisabled(busy)
    }

    private func rows(_ files: [DeckFile]) -> some View {
        ForEach(files) { file in
            HStack {
                Button {
                    if file.audio { deck.select(file); dismiss() }
                    else if QLPreviewController.canPreview(file.url as NSURL) { preview = file.url }
                    else { deck.error = "No preview available. Use Share to open this file in another app." }
                } label: {
                    Label(file.url.lastPathComponent, systemImage: file.audio ? "waveform" : "doc")
                        .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
                Menu {
                    ShareLink(item: file.url)
                    Button("Rename", systemImage: "pencil") { name = file.name; rename = file }
                    Button("Delete", systemImage: "trash", role: .destructive) { deleting = file }
                } label: { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44) }
                .accessibilityLabel("Options for \(file.name)")
            }
        }
    }

    private func change(_ item: DeckFile, remove: Bool) {
        do {
            var next: URL?
            if remove { try FileManager.default.removeItem(at: item.url) }
            else {
                let target = try DeckFiles.destination(in: item.url.deletingLastPathComponent(), name: name, ext: item.url.pathExtension)
                guard target != item.url else { return }
                try FileManager.default.moveItem(at: item.url, to: target)
                next = target
            }
            if deck.selected == item.url { deck.select(nil) } else { next = nil }
            Task { await deck.reload(prefer: next) }
        } catch { deck.error = error.localizedDescription }
    }

    private func copy(_ urls: [URL]) {
        busy = true
        Task {
            var chosen: URL?
            var failures = [String]()
            for url in urls {
                do {
                    let result = try await Task.detached(priority: .userInitiated) { try DeckFiles.add(url) }.value
                    if chosen == nil, DeckFile(url: result, date: Date()).audio { chosen = result }
                } catch { failures.append(url.lastPathComponent + " — " + error.localizedDescription) }
            }
            await deck.reload(prefer: chosen)
            if !failures.isEmpty { deck.error = failures.joined(separator: "\n") }
            busy = false
        }
    }
}
