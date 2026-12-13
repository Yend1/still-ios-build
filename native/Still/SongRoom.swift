import SwiftUI
import UniformTypeIdentifiers

/// Song and Reel share the same transport, track files and playhead.
struct SongRoom: View {
    @ObservedObject var deck: VoiceDeck
    let open: () -> Void
    let capture: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("voice.lastSong") private var last = ""
    @State private var sources = false
    @State private var library = false
    @State private var arrange = false
    @State private var removing = false
    @State private var naming = false
    @State private var songName = false
    @State private var name = ""
    @State private var expanded: UUID?
    @State private var delivery: DeckDelivery?
    @State private var sharing = false
    @State private var point = 0.0
    @State private var seeking: Double?
    @State private var draggingPosition = false
    private let coral = Color(red: 0.81, green: 0.18, blue: 0.1)
    private let colors: [Color] = [.indigo, .teal, .orange, .pink, .blue, .purple]
    private var playing: Bool { deck.mode == .playing }
    private var busy: Bool { deck.recording || deck.waiting }
    private var full: Bool { deck.mix.tracks.count >= DeckMix.limit }
    private var current: DeckFile? { deck.recordings.first { $0.url == deck.selected } }
    private var recent: DeckFile? { deck.recordings.first { $0.url.lastPathComponent == last } ?? deck.recordings.first }
    private var title: String { current?.name ?? deck.selected?.deletingPathExtension().lastPathComponent ?? "New recording" }
    private var count: Int { deck.selected == nil ? 0 : deck.mix.tracks.count }
    private var position: Double { seeking ?? deck.elapsed }

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height && geo.size.width >= 510
            Group {
                if busy { live(wide, geo.size.height) }
                else if deck.selected == nil { home(wide, geo.size.height) }
                else { song(wide) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, wide ? 18 : 16).padding(.bottom, 10)
        }
        .buttonStyle(.plain)
        .onChange(of: deck.selected, initial: true) { _, url in
            if let url { last = url.lastPathComponent }
            expanded = nil
            seeking = nil
        }
        .fileImporter(isPresented: $sources, allowedContentTypes: DeckMusic.formats, allowsMultipleSelection: true) { result in
            do {
                let files = try result.get()
                guard !files.isEmpty else { return }
                Task {
                    if deck.selected == nil { await deck.startSong(files) }
                    else { await deck.importParts(files, at: point) }
                    deck.mixing = false
                }
            } catch { deck.error = error.localizedDescription }
        }
        .sheet(isPresented: $library) {
            NavigationStack {
                List(deck.recordings) { item in
                    Button(item.name, systemImage: "waveform") {
                        library = false
                        Task {
                            await deck.addRecording(item.url, at: point)
                            deck.mixing = false
                        }
                    }
                }
                .navigationTitle("Add a recording").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { library = false } } }
            }
        }
        .sheet(isPresented: $arrange) { BeatEditor(deck: deck) }
        .sheet(item: $delivery) { DeckShare(delivery: $0) }
        .alert(songName ? "Name your song" : "Name this part", isPresented: $naming) {
            TextField(songName ? "Song name" : "Guitar, vocals…", text: $name)
            Button("Save") { rename() }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Remove this part from the song?", isPresented: $removing, titleVisibility: .visible) {
            Button("Delete part", role: .destructive) { expanded = nil; deck.removeTrack() }
        }
        .onDisappear { deck.flushMix() }
    }

    private func home(_ wide: Bool, _ height: CGFloat) -> some View {
        let size = min(218, max(94, height * (wide ? 0.46 : 0.29)))
        let layout = wide ? AnyLayout(HStackLayout(spacing: 24)) : AnyLayout(VStackLayout(spacing: 22))
        return ScrollView {
            layout {
                VStack(spacing: 14) {
                    DeckReel(angle: 0, number: 1).frame(width: size, height: size)
                        .shadow(color: .black.opacity(0.16), radius: 10, y: 7)
                        .accessibilityHidden(true)
                    Text("Make music").font(.system(.largeTitle, design: .rounded).bold()).minimumScaleFactor(0.8)
                }.frame(maxWidth: wide ? 260 : .infinity)
                VStack(spacing: 10) {
                    choice("Record", "Guitar, voice or any sound", "record.circle.fill", coral, action: capture)
                    choice("Add audio", "Choose MP3s or other files", "music.note", .indigo) { pick() }
                    choice("Open a song", "Recordings and backups", "folder.fill", .teal, action: open)
                    if let recent {
                        Button { deck.select(recent) } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "clock.arrow.circlepath")
                                Text("Continue").fontWeight(.semibold)
                                Text(recent.name).foregroundStyle(.secondary).lineLimit(1)
                                Spacer(minLength: 0)
                            }.font(.subheadline).padding(.horizontal, 12).frame(minHeight: 44).contentShape(Rectangle())
                        }.accessibilityIdentifier("continue-song")
                    }
                }.frame(maxWidth: 440)
            }
            .frame(maxWidth: .infinity, minHeight: max(0, height - 12))
        }.scrollBounceBehavior(.basedOnSize)
    }

    private func choice(_ label: String, _ subtitle: String, _ icon: String, _ color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.title2).foregroundStyle(color)
                    .frame(width: 44, height: 44).background(color.opacity(0.11), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(label).font(.headline)
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
            }.padding(.vertical, 11).padding(.horizontal, 14)
                .background(.white, in: RoundedRectangle(cornerRadius: 20))
        }.accessibilityLabel(label).accessibilityHint(subtitle)
    }

    private func song(_ wide: Bool) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    deck.select(nil)
                } label: {
                    Image(systemName: "house").frame(width: 44, height: 44).background(.white, in: Circle())
                }.accessibilityLabel("All songs and new recording")
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.title3.bold()).lineLimit(1).truncationMode(.middle)
                    Text(count == 1 ? "1 part" : "\(count) parts").font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if sharing { ProgressView() }
                else {
                    Button { export(false) } label: { Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44) }
                        .accessibilityLabel("Share song").disabled(!deck.canPlay)
                }
                options
            }
            if wide {
                HStack(spacing: 14) {
                    VStack(spacing: 12) {
                        player
                        actions
                    }.frame(maxWidth: 270)
                    parts
                }
            } else {
                player
                parts
                actions
            }
        }.disabled(sharing)
    }

    private var options: some View {
        Menu {
            Button("Rename song", systemImage: "pencil") { pause(); songName = true; name = title; naming = true }
            Button("Add a saved recording", systemImage: "waveform.badge.plus") {
                pause(); point = deck.elapsed; library = true
            }.disabled(full || !deck.canPlay)
            Button("Back up all parts", systemImage: "square.and.arrow.down") { export(true) }
            Divider()
            Button("Open a song", systemImage: "folder", action: open)
            Button("New song", systemImage: "plus") { deck.select(nil) }
        } label: { Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44) }
            .accessibilityLabel("Song options")
    }

    private var player: some View {
        VStack(spacing: 2) {
            HStack {
                Button { deck.play() } label: {
                    Label(playing ? "Pause" : "Play", systemImage: playing ? "pause.fill" : "play.fill")
                        .font(.headline).frame(minWidth: 76, minHeight: 44).contentShape(Rectangle())
                }
                Spacer()
                Button {
                    deck.pressStop()
                    deck.loopOn = false
                    deck.scrub(to: 0)
                } label: {
                    Label("To start", systemImage: "backward.end.fill")
                        .font(.subheadline.weight(.medium)).frame(minHeight: 44).contentShape(Rectangle())
                }.accessibilityLabel("Back to start")
            }
            HStack(spacing: 8) {
                Text(DeckMotion.time(position))
                Slider(value: Binding(get: { min(position, deck.duration) }, set: { if draggingPosition { seeking = $0 } else { deck.scrub(to: $0) } }),
                       in: 0...max(0.01, deck.duration), onEditingChanged: { active in
                    draggingPosition = active
                    if !active, let seeking { deck.scrub(to: seeking); self.seeking = nil }
                }).tint(.indigo).accessibilityLabel("Song position")
                Text(DeckMotion.time(deck.duration)).foregroundStyle(.secondary)
            }.font(.footnote.monospacedDigit())
        }.padding(.horizontal, 15).padding(.bottom, 10).padding(.top, 2)
            .background(.white, in: RoundedRectangle(cornerRadius: 20)).disabled(!deck.canPlay)
    }

    private var actions: some View {
        VStack(spacing: 6) {
            Text(full ? "All 12 parts are in use" : "Starts at \(DeckMotion.time(position)) · Keeps your \(count == 1 ? "first part" : "other parts")")
                .font(.footnote).foregroundStyle(.secondary).monospacedDigit().multilineTextAlignment(.center)
            Button(action: capture) {
                Label("Record another part", systemImage: "record.circle")
                    .font(.headline).foregroundStyle(.white).frame(maxWidth: .infinity, minHeight: 52)
                    .background(coral, in: Capsule())
            }.accessibilityLabel("Record another part")
            Button { pick() } label: {
                Label("Add audio", systemImage: "plus").font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 44).background(.white, in: Capsule())
            }
        }.disabled(full || !deck.canPlay)
    }

    private var parts: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: 9) {
                    ForEach(deck.mix.tracks.indices, id: \.self) { i in
                        row(i).id(deck.mix.tracks[i].id)
                    }
                }.padding(.vertical, 3)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: expanded) { _, id in
                if let id { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { scroll.scrollTo(id, anchor: .top) } }
            }
            .onChange(of: deck.trackIndex, initial: true) { _, i in
                if deck.mix.tracks.indices.contains(i) { scroll.scrollTo(deck.mix.tracks[i].id, anchor: .center) }
            }
        }
    }

    private func row(_ i: Int) -> some View {
        let t = deck.mix.tracks[i]
        let color = colors[i % colors.count]
        let active = expanded == t.id
        let label = (t.name == "Original" || t.name == "Track \(i + 1)") ? "Part \(i + 1)" : t.name
        let silenced = deck.mix.gain(i) == 0
        return VStack(spacing: 8) {
            HStack(spacing: 10) {
                Button {
                    deck.flushMix()
                    deck.trackIndex = i
                    expanded = active ? nil : t.id
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Text(label).font(.headline).lineLimit(1)
                            if t.solo || silenced {
                                Text(t.solo ? "Only" : t.muted ? "Muted" : "Silent").font(.caption.bold()).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 2)
                            Image(systemName: active ? "chevron.up" : "chevron.down").font(.caption.bold()).foregroundStyle(.secondary)
                        }
                        PartWave(values: deck.envelopes.indices.contains(i) ? deck.envelopes[i] : [],
                                 color: silenced ? .gray : color, fraction: position / max(0.01, deck.duration))
                            .frame(height: 31)
                    }.contentShape(Rectangle())
                }.accessibilityLabel(label).accessibilityHint("Show volume and beat controls")
                    .accessibilityIdentifier("song-part-\(i + 1)")
                Button {
                    deck.flushMix()
                    if deck.trackIndex != i { expanded = nil }
                    deck.trackIndex = i
                    deck.editTrack { part in
                        part.muted.toggle()
                        if part.muted { part.solo = false }
                    }
                } label: {
                    Image(systemName: t.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .foregroundStyle(t.muted ? .secondary : .primary)
                        .frame(width: 44, height: 44).background(Color(uiColor: .systemGray6), in: Circle())
                }.accessibilityLabel("\(t.muted ? "Unmute" : "Mute") part \(i + 1)")
            }
            if active && deck.trackIndex == i { details(t, color) }
        }
        .padding(13).background(.white, in: RoundedRectangle(cornerRadius: 18))
        .disabled(!deck.canPlay)
    }

    private func details(_ t: DeckTrack, _ color: Color) -> some View {
        VStack(spacing: 3) {
            HStack {
                Text("Volume")
                Slider(value: Binding(get: { Double(deck.track.level) }, set: { value in
                    deck.editTrack({ $0.level = Int(value.rounded()) }, commit: false)
                }), in: 0...100, step: 1, onEditingChanged: { if !$0 { deck.flushMix() } })
                    .tint(color).accessibilityLabel("Part volume")
                Text("\(t.level)%").monospacedDigit()
            }
            HStack(spacing: 6) {
                Button(t.solo ? "Hear all" : "Hear only this") {
                    let index = deck.trackIndex
                    var draft = deck.mix
                    for n in draft.tracks.indices { draft.tracks[n].solo = n == index && !t.solo }
                    if !t.solo { draft.tracks[index].muted = false }
                    do { try deck.applyArrangement(draft) }
                    catch { deck.error = error.localizedDescription }
                }.frame(maxWidth: .infinity, minHeight: 44)
                Button("Beat & timing") { pause(); deck.flushMix(); arrange = true }
                    .frame(maxWidth: .infinity, minHeight: 44)
                Menu {
                    Button("Rename part", systemImage: "pencil") { songName = false; name = t.name; naming = true }
                    if deck.trackIndex > 0 {
                        Button("Delete part", systemImage: "trash", role: .destructive) { pause(); removing = true }
                    }
                } label: { Image(systemName: "ellipsis.circle").font(.title3).frame(width: 44, height: 44) }
                    .accessibilityLabel("Part options")
            }.fontWeight(.semibold).foregroundStyle(Color.indigo)
        }.font(.subheadline).lineLimit(1).minimumScaleFactor(0.75)
    }

    private func live(_ wide: Bool, _ h: CGFloat) -> some View {
        let part = count + 1
        let size = min(240, max(90, h * (wide ? 0.50 : 0.32)))
        let layout = wide ? AnyLayout(HStackLayout(spacing: 24)) : AnyLayout(VStackLayout(spacing: 16))
        let lead = deck.beatsLeft > 0
        let held = deck.mode == .held
        return ScrollView {
            layout {
                DeckReel(angle: reduceMotion ? 0 : deck.elapsed * 60, number: part)
                    .frame(width: size, height: size).shadow(color: .black.opacity(0.16), radius: 10, y: 7)
                    .overlay { RecordingReelTouch(deck: deck) }
                    .accessibilityElement(children: .ignore).accessibilityLabel("Recording disc")
                    .accessibilityValue(held ? "Paused" : "Recording")
                    .accessibilityAddTraits(.isButton).accessibilityAction { deck.toggleReelForAccessibility() }
                VStack(spacing: 10) {
                    Text(deck.waiting ? "Getting ready…" : lead ? "Get ready" : held ? "Paused" : "Recording part \(part)")
                        .font(.title2.bold())
                    Text(lead ? "\(deck.beatsLeft)" : DeckMotion.time(deck.elapsed))
                        .font(.system(size: 46, weight: .medium, design: .rounded)).monospacedDigit()
                        .foregroundStyle(coral)
                    PartWave(values: deck.levels, color: coral, fraction: 1).frame(height: 36)
                    if count > 0 {
                        Text(count == 1 ? "Your first part is safe." : "Your \(count) earlier parts are safe.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    Button { deck.pressStop() } label: {
                        Label(lead || deck.waiting ? "Cancel" : "Stop and save", systemImage: "stop.fill")
                            .font(.headline).foregroundStyle(.white).frame(maxWidth: .infinity, minHeight: 52)
                            .background(coral, in: Capsule())
                    }
                    if !lead && !deck.waiting {
                        Button(held ? "Resume recording" : "Pause recording") { deck.toggleReelForAccessibility() }
                            .font(.headline).frame(minHeight: 44)
                    }
                }.frame(maxWidth: 390)
            }.frame(maxWidth: .infinity, minHeight: max(0, h - 12))
        }.scrollBounceBehavior(.basedOnSize)
    }

    private func pause() {
        if playing { deck.play() }
        deck.flushMix()
    }

    private func pick() {
        pause()
        point = deck.elapsed
        sources = true
    }

    private func rename() {
        let value = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(48))
        guard !value.isEmpty else { return }
        if !songName { deck.editTrack { $0.name = value }; return }
        guard let original = deck.selected else { return }
        do {
            let dest = try DeckFiles.destination(in: original.deletingLastPathComponent(), name: value, ext: original.pathExtension)
            if dest != original { try DeckMix.move(original, to: dest) }
            VoiceNoteNaming.shared.forget(original)
            deck.select(DeckFile(url: dest, date: Date()))
            Task { await deck.reload(prefer: dest) }
        } catch { deck.error = error.localizedDescription }
    }

    private func export(_ backup: Bool) {
        guard let original = deck.selected, !sharing else { return }
        pause()
        let song = title
        sharing = true
        Task {
            defer { sharing = false }
            do {
                let url = try await Task.detached {
                    if backup { return try DeckArchive.write(original, title: song) }
                    return try await DeckMix.snapshot(original)
                }.value
                delivery = DeckDelivery(url: url, temporary: url != original)
            } catch { deck.error = error.localizedDescription }
        }
    }
}

private struct PartWave: View {
    let values: [CGFloat]
    let color: Color
    let fraction: Double
    var body: some View {
        Canvas { context, size in
            guard size.width > 0, size.height > 0 else { return }
            let n = max(1, values.count)
            let step = size.width / CGFloat(n)
            let at = size.width * CGFloat(min(1, max(0, fraction)))
            let width = max(1, step * 0.64)
            for (i, v) in values.enumerated() {
                let height = max(2, min(1, v) * size.height)
                let x = CGFloat(i) * step
                let rect = CGRect(x: x, y: (size.height - height) / 2, width: width, height: height)
                context.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(color.opacity(x < at ? 1 : 0.54)))
            }
            if fraction < 1 {
                context.fill(Path(CGRect(x: at, y: 0, width: 2, height: size.height)), with: .color(.primary))
            }
        }.background(color.opacity(0.055), in: RoundedRectangle(cornerRadius: 6))
            .accessibilityHidden(true)
    }
}
