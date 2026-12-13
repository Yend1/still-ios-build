import SwiftUI
import UniformTypeIdentifiers

private struct DeckDelivery: Identifiable {
    let url: URL
    let temporary: Bool
    var id: URL { url }
}

private struct DeckShare: UIViewControllerRepresentable {
    let delivery: DeckDelivery
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [delivery.url], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in
            if delivery.temporary { try? FileManager.default.removeItem(at: delivery.url) }
        }
        return controller
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct DeckBrowser: View {
    @ObservedObject var deck: VoiceDeck
    @Environment(\.dismiss) private var dismiss
    @State private var rename: DeckFile?
    @State private var deleting: DeckFile?
    @State private var name = ""
    @State private var search = ""
    @State private var busy = false
    @State private var restore = false
    @State private var music = false
    @State private var delivery: DeckDelivery?
    @AppStorage(VoiceNoteNaming.enabledKey) private var automaticTitles = true
    @AppStorage(DeckSounds.levelKey) private var effectsLevel = DeckSounds.defaultLevel
    @AppStorage(ReelFeel.enabledKey) private var reelHaptics = true
    @AppStorage(ReelFeel.captureKey) private var recordingHaptics = true
    private var matches: [DeckFile] {
        deck.recordings.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button("New recording", systemImage: "plus.circle") {
                        deck.select(nil)
                        dismiss()
                    }
                    Button("Import audio", systemImage: "music.note.list") { music = true }
                } footer: {
                    Text("Select one or more MP3, WAV, AIFF, CAF or M4A files to start a song. Record adds a take to the loaded song. New recording starts with a blank reel.")
                }
                Section("Recordings") { rows(matches) }
                if #available(iOS 26, *) {
                    Toggle("Automatically name voice notes", isOn: $automaticTitles)
                        .onChange(of: automaticTitles) { _, enabled in
                            if !enabled { VoiceNoteNaming.shared.disable() }
                        }
                }
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Mechanical sounds")
                            Spacer()
                            Text(effectsLevel == 0 ? "Off" : effectsLevel.formatted(.percent))
                                .monospacedDigit().foregroundStyle(.secondary)
                        }
                        Slider(value: $effectsLevel, in: 0...1, step: 0.05, onEditingChanged: { editing in
                            if !editing { deck.sound(.play) }
                        })
                        .accessibilityLabel("Mechanical sounds")
                        .onChange(of: effectsLevel) { _, level in deck.setEffectsLevel(level) }
                    }
                }
                Section {
                    Toggle("Reel haptics", isOn: $reelHaptics)
                    if reelHaptics {
                        Toggle("While recording", isOn: $recordingHaptics)
                    }
                } footer: {
                    if reelHaptics && recordingHaptics {
                        Text("The microphone may pick up vibration or system sounds. Turn off While recording for a quieter take.")
                    }
                }
                Section {
                    Button("Restore a mix", systemImage: "square.and.arrow.down") { restore = true }
                } footer: {
                    Text("Tap the recorder display to mix. Use Back up tracks in a recording’s menu to save an editable .stillmix file. Restoring creates a new recording.")
                }
            }
            .disabled(busy)
            .overlay { if busy { ProgressView("Preparing audio…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14)) } }
            .navigationTitle("Recordings").navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, prompt: "Search recordings")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(busy) } }
            .interactiveDismissDisabled(busy)
            .sheet(item: $delivery) { DeckShare(delivery: $0) }
            .fileImporter(isPresented: $music, allowedContentTypes: DeckMusic.formats, allowsMultipleSelection: true) { result in
                do {
                    let sources = try result.get()
                    guard !sources.isEmpty else { return }
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            let url = try await Task.detached(priority: .userInitiated) {
                                try DeckMusic.create(sources, in: DeckFiles.directory())
                            }.value
                            await deck.reload(prefer: url)
                            if deck.canPlay { deck.mixing = true }
                            dismiss()
                        } catch { deck.error = error.localizedDescription }
                    }
                } catch { deck.error = error.localizedDescription }
            }
            .fileImporter(isPresented: $restore, allowedContentTypes: [.stillMix]) { result in
                do {
                    let url = try result.get()
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            let created = try await Task.detached {
                                try DeckArchive.restore(url, into: DeckFiles.directory())
                            }.value
                            await deck.reload(prefer: created)
                            dismiss()
                        } catch { deck.error = error.localizedDescription }
                    }
                } catch { deck.error = error.localizedDescription }
            }
            .alert("Rename file", isPresented: Binding(get: { rename != nil }, set: { if !$0 { rename = nil } }), presenting: rename) { item in
                TextField("Name", text: $name)
                Button("Save") { change(item, remove: false) }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Delete this file?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting) { item in
                Button("Delete \(item.name)", role: .destructive) { change(item, remove: true) }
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
                    Label {
                        VStack(alignment: .leading) {
                            Text(file.name)
                            Text(file.date, format: .dateTime.month().day().hour().minute()).font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: { Image(systemName: deck.selected == file.url ? "checkmark.circle.fill" : "waveform") }
                        .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
                Menu {
                    Button("Share audio", systemImage: "square.and.arrow.up") { export(file, archive: false) }
                    Button("Back up tracks", systemImage: "externaldrive") { export(file, archive: true) }
                    Button("Rename", systemImage: "pencil") { name = file.name; rename = file }
                    Button("Delete", systemImage: "trash", role: .destructive) { deleting = file }
                } label: { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44) }
                .accessibilityLabel("Options for \(file.name)")
            }
        }
    }

    private func export(_ file: DeckFile, archive: Bool) {
        busy = true
        Task {
            defer { busy = false }
            do {
                let url = try await Task.detached {
                    if archive { return try DeckArchive.write(file.url, title: file.name) }
                    return try await DeckMix.snapshot(file.url)
                }.value
                delivery = DeckDelivery(url: url, temporary: url != file.url)
            } catch { deck.error = error.localizedDescription }
        }
    }

    private func change(_ item: DeckFile, remove: Bool) {
        do {
            var next: URL?
            if remove { try DeckMix.remove(item.url) }
            else {
                let target = try DeckFiles.destination(in: item.url.deletingLastPathComponent(), name: name, ext: item.url.pathExtension)
                if target != item.url { try DeckMix.move(item.url, to: target) }
                next = target
            }
            VoiceNoteNaming.shared.forget(item.url)
            if deck.selected == item.url { deck.select(nil) } else { next = nil }
            Task { await deck.reload(prefer: next) }
        } catch { deck.error = error.localizedDescription }
    }
}
