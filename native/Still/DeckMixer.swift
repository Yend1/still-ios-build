import SwiftUI

struct DeckMixer: View {
    @ObservedObject var deck: VoiceDeck
    @State private var rename = false
    @State private var removing = false
    @State private var name = ""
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
            }
            HStack(spacing: 4) {
                control("Mute", deck.track.muted) { deck.editTrack { $0.muted.toggle(); if $0.muted { $0.solo = false } } }
                control("Solo", deck.track.solo) { deck.editTrack { $0.solo.toggle(); if $0.solo { $0.muted = false } } }
                Menu {
                    Button("Rename track", systemImage: "pencil") { name = deck.track.name; rename = true }
                    if deck.trackIndex > 0 {
                        Button("Delete track", systemImage: "trash", role: .destructive) { removing = true }
                    }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 44, height: 42).contentShape(Rectangle())
                }.accessibilityLabel("Track options")
                Button { deck.arm() } label: {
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
