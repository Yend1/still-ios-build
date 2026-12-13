import UniformTypeIdentifiers
import SwiftUI

struct DeckMixer: View {
    @ObservedObject var deck: VoiceDeck
    @State private var rename = false
    @State private var removing = false
    @State private var name = ""
    @State private var importing = false
    @State private var arrange = false
    @State private var fromLibrary = false
    @State private var point = 0.0
    private let lit = Color(red: 0.85, green: 0.94, blue: 0.91)

    var body: some View {
        VStack(spacing: 3) {
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(spacing: 1) {
                        ForEach(deck.mix.tracks.indices, id: \.self) { index in
                            row(index).id(index)
                        }
                    }
                }
                .onAppear { scroll.scrollTo(deck.trackIndex, anchor: .center) }
                .onChange(of: deck.trackIndex) { _, i in scroll.scrollTo(i, anchor: .center) }
            }
            HStack(spacing: 4) {
                control("Mute", deck.track.muted) { deck.editTrack { $0.muted.toggle(); if $0.muted { $0.solo = false } } }
                control("Solo", deck.track.solo) { deck.editTrack { $0.solo.toggle(); if $0.solo { $0.muted = false } } }
                Button {
                    if deck.mode == .playing { deck.play() }
                    arrange = true
                } label: { Image(systemName: "square.grid.3x3.fill").frame(width: 40, height: 42).contentShape(Rectangle()) }
                    .accessibilityLabel("Arrange")
                Menu {
                    Button("Rename track", systemImage: "pencil") { name = deck.track.name; rename = true }
                    if deck.trackIndex > 0 {
                        Button("Delete track", systemImage: "trash", role: .destructive) { removing = true }
                    }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 44, height: 42).contentShape(Rectangle())
                }.accessibilityLabel("Track options")
                Menu {
                    Button("Record a take", systemImage: "mic") { deck.arm() }
                    Button("Import audio here", systemImage: "music.note.list") {
                        pauseForImport()
                        importing = true
                    }
                    Button("From Recordings", systemImage: "waveform") {
                        pauseForImport()
                        fromLibrary = true
                    }
                } label: {
                    Text(deck.mix.tracks.count < DeckMix.limit ? "+ Track" : "12 max")
                        .frame(maxWidth: .infinity, minHeight: 42).foregroundStyle(.black)
                        .background(.orange, in: RoundedRectangle(cornerRadius: 7))
                }.accessibilityLabel("Add track").disabled(deck.mix.tracks.count >= DeckMix.limit)
            }
        }
        .disabled(!deck.canPlay)
        .buttonStyle(.plain).font(.system(size: 14, weight: .semibold, design: .monospaced))
        .lineLimit(1).minimumScaleFactor(0.7)
        .foregroundStyle(lit).padding(7).background(Color(white: 0.075), in: RoundedRectangle(cornerRadius: 12))
        .sheet(isPresented: $arrange) { BeatEditor(deck: deck) }
        .sheet(isPresented: $fromLibrary) {
            NavigationStack {
                List(deck.recordings) { item in
                    Button(item.name, systemImage: "waveform") {
                        fromLibrary = false
                        Task { await deck.addRecording(item.url, at: point) }
                    }
                }
                .navigationTitle("Add a recording").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { fromLibrary = false } } }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: DeckMusic.formats, allowsMultipleSelection: true) { result in
            do {
                let urls = try result.get()
                if !urls.isEmpty { Task { await deck.importParts(urls, at: point) } }
            } catch { deck.error = error.localizedDescription }
        }
        .alert("Rename track", isPresented: $rename) {
            TextField("Track name", text: $name)
            Button("Save") {
                let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { deck.editTrack { $0.name = String(value.prefix(48)) } }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete \(deck.track.name) from this recording?", isPresented: $removing, titleVisibility: .visible) {
            Button("Delete track", role: .destructive) { deck.removeTrack() }
        }
    }

    private func pauseForImport() {
        if deck.mode == .playing { deck.play() }
        point = deck.elapsed
    }

    private func control(_ title: String, _ active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).frame(maxWidth: .infinity, minHeight: 42)
                .foregroundStyle(active ? Color.black : lit)
                .background(active ? lit : Color(white: 0.18), in: RoundedRectangle(cornerRadius: 7))
        }.accessibilityValue(active ? "On" : "Off")
    }

    private func row(_ i: Int) -> some View {
        let t = deck.mix.tracks[i]
        let selected = deck.trackIndex == i
        let color = selected ? Color.orange : lit
        return Button { deck.trackIndex = i } label: {
            HStack(spacing: 7) {
                Text(String(format: "%02d", i + 1))
                Text(t.name).frame(maxWidth: .infinity, alignment: .leading)
                Text(t.muted ? "M" : t.solo ? "S" : deck.mix.gain(i) == 0 ? "–" : "")
                GeometryReader { geo in
                    Capsule().fill(color.opacity(0.18))
                    Capsule().fill(color).frame(width: geo.size.width * CGFloat(t.level) / 100)
                }.frame(maxWidth: 84, maxHeight: 6)
                Text(String(format: "%3d", t.level)).frame(width: 30)
            }
            .foregroundStyle(color).padding(.horizontal, 7).frame(height: 42)
            .background(selected ? Color.orange.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }.accessibilityLabel("Track \(i + 1), \(t.name)")
            .accessibilityValue("\(t.level)" + (t.muted ? ", muted" : t.solo ? ", solo" : ""))
            .accessibilityIdentifier("mix-track-\(i + 1)")
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
