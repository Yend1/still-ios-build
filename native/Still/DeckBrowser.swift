import SwiftUI

struct DeckBrowser: View {
    @ObservedObject var deck: VoiceDeck
    @Environment(\.dismiss) private var dismiss
    @State private var rename: DeckFile?
    @State private var deleting: DeckFile?
    @State private var name = ""
    @State private var search = ""
    private var matches: [DeckFile] {
        deck.recordings.filter { search.isEmpty || $0.url.lastPathComponent.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Recordings") { rows(matches) }
            }
            .navigationTitle("Recordings").navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: "Search recordings")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .alert("Rename file", isPresented: Binding(get: { rename != nil }, set: { if !$0 { rename = nil } }), presenting: rename) { item in
                TextField("Name", text: $name)
                Button("Save") { change(item, remove: false) }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Delete this file?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting) { item in
                Button("Delete \(item.url.lastPathComponent)", role: .destructive) { change(item, remove: true) }
            }
            .alert("Recordings", isPresented: Binding(get: { deck.error != nil }, set: { if !$0 { deck.error = nil } })) {
                Button("OK") {}
            } message: { Text(deck.error ?? "") }
        }
    }

    private func rows(_ files: [DeckFile]) -> some View {
        ForEach(files) { file in
            HStack {
                Button {
                    deck.select(file)
                    dismiss()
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
}
