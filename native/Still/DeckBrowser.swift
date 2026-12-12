import SwiftUI

struct DeckBrowser: View {
    @ObservedObject var deck: VoiceDeck
    @Environment(\.dismiss) private var dismiss
    @State private var rename: DeckFile?
    @State private var deleting: DeckFile?
    @State private var name = ""
    @State private var search = ""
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
                    } icon: { Image(systemName: file.audio ? "waveform" : "doc") }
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
                if target != item.url { try FileManager.default.moveItem(at: item.url, to: target) }
                next = target
            }
            VoiceNoteNaming.shared.forget(item.url)
            if deck.selected == item.url { deck.select(nil) } else { next = nil }
            Task { await deck.reload(prefer: next) }
        } catch { deck.error = error.localizedDescription }
    }
}
