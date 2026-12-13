import SwiftUI

struct BeatEditor: View {
    @ObservedObject var deck: VoiceDeck
    @Environment(\.dismiss) private var dismiss
    @State private var draft: DeckMix
    @State private var index: Int
    @State private var problem: String?
    @State private var playing = false
    @State private var preview: DeckTransport?
    @State private var ticker: Task<Void, Never>?
    @State private var step = -1
    @Environment(\.scenePhase) private var phase

    init(deck: VoiceDeck) {
        self.deck = deck
        _draft = State(initialValue: deck.mix)
        _index = State(initialValue: deck.trackIndex)
    }

    private var part: DeckTrack { draft.tracks[index] }
    private var enabled: Bool { part.steps != nil }
    private var sixteenth: Double { 15 / Double(draft.tempo) }
    private var beat: Double { sixteenth * 4 }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Part", selection: $index) {
                        ForEach(draft.tracks.indices, id: \.self) { i in
                            Text("\(i + 1)   \(draft.tracks[i].name)").tag(i)
                        }
                    }
                    Stepper("\(draft.tempo) BPM", value: Binding(get: { draft.tempo }, set: { draft.bpm = $0 }), in: 40...240)
                    Toggle("Make a beat", isOn: Binding(get: { enabled }, set: { on in
                        draft.tracks[index].steps = on ? 0x1111 : nil
                    }))
                    if enabled { grid }
                    Stepper("\(enabled ? "Bars" : "Plays")   × \(part.cycles)",
                            value: Binding(get: { part.cycles }, set: { draft.tracks[index].plays = $0 }), in: 1...64)
                } footer: {
                    Text(enabled ? "Each row is one beat. Tap a square to play your sound there. Orange squares are on." : "Increase Plays to repeat the whole part. For a short sound like a drum, try Make a beat.")
                }
                Section {
                    DisclosureGroup("Move this part") {
                    HStack {
                        Text(String(format: "%.3f s", part.start)).monospacedDigit().font(.headline)
                        Spacer()
                        Button("Start") { shift(to: 0) }
                        Button("Current time") { shift(to: deck.elapsed) }
                    }.buttonStyle(.bordered)
                    HStack {
                        Button("− Beat") { shift(to: part.start - beat) }
                        Button("− 1/16") { shift(to: part.start - sixteenth) }
                        Button("+ 1/16") { shift(to: part.start + sixteenth) }
                        Button("+ Beat") { shift(to: part.start + beat) }
                    }.buttonStyle(.bordered).font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.7)
                    Stepper("Nudge 10 ms", onIncrement: { shift(to: part.start + 0.01) },
                            onDecrement: { shift(to: part.start - 0.01) })
                    Button("Snap to nearest beat") { shift(to: (part.start / beat).rounded() * beat) }
                    }
                }
            }
            .navigationTitle("Beat & timing").navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                Button { if playing { stop() } else { listen() } } label: {
                    Label(playing ? "Stop preview" : "Preview mix", systemImage: playing ? "stop.fill" : "play.fill")
                        .frame(maxWidth: .infinity, minHeight: 38)
                }.buttonStyle(.borderedProminent).padding(.horizontal).padding(.vertical, 6).background(.bar)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        stop()
                        do {
                            draft.version = 2
                            try deck.applyArrangement(draft)
                            deck.trackIndex = index
                            dismiss()
                        } catch { problem = error.localizedDescription }
                    }
                }
            }
            .onChange(of: draft) { _, _ in stop() }
            .onChange(of: phase) { _, state in if state != .active { stop() } }
            .onDisappear { stop() }
            .alert("Arrange", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                Button("OK") {}
            } message: { Text(problem ?? "") }
        }
    }

    private var grid: some View {
        VStack(spacing: 10) {
            HStack {
                ForEach(0..<4, id: \.self) { col in
                    Text(["Beat", "e", "&", "a"][col]).font(.caption).frame(maxWidth: .infinity)
                }
            }
            ForEach(0..<4, id: \.self) { row in
                HStack(spacing: 8) {
                    ForEach(0..<4, id: \.self) { col in pad(row * 4 + col) }
                }
            }
            HStack {
                Button("Beats") { draft.tracks[index].steps = 0x1111 }
                Button("Beats 2 & 4") { draft.tracks[index].steps = 0x1010 }
                Button("Eighths") { draft.tracks[index].steps = 0x5555 }
                Button("Clear") { draft.tracks[index].steps = 0 }
            }.buttonStyle(.borderless).font(.footnote)
        }.padding(.vertical, 6)
    }

    private func pad(_ n: Int) -> some View {
        let mask = UInt16(1) << n
        let lit = ((part.steps ?? 0) & mask) != 0
        return Button {
            draft.tracks[index].steps = (part.steps ?? 0) ^ mask
        } label: {
            Text(n % 4 == 0 ? "\(n / 4 + 1)" : ["", "e", "&", "a"][n % 4])
                .font(.system(.body, design: .monospaced).bold())
                .frame(maxWidth: .infinity, minHeight: 42)
                .foregroundStyle(lit ? Color.black : Color.white)
                .background(lit ? Color.orange : Color(white: 0.18), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(step == n ? Color.blue : Color.clear, lineWidth: 3))
        }.buttonStyle(.plain).accessibilityLabel("Step \(n + 1)").accessibilityValue(lit ? "On" : "Off")
    }

    private func shift(to value: Double) { draft.tracks[index].start = min(86400, max(0, value)) }

    private func listen() {
        guard let url = deck.selected else { return }
        do {
            let transport = try DeckTransport(draft, url)
            transport.balance(draft, volume: deck.volume)
            try transport.start(at: part.start)
            preview = transport
            playing = true
            ticker = Task {
                while !Task.isCancelled {
                    do { try await Task.sleep(nanoseconds: 33_000_000) } catch { return }
                    let t = transport.position
                    if t >= transport.duration { stop(); return }
                    step = t >= part.start && t < part.start + Double(part.cycles) * 16 * sixteenth
                        ? Int((t - part.start) / sixteenth) % 16 : -1
                }
            }
        } catch { problem = error.localizedDescription }
    }

    private func stop() {
        ticker?.cancel()
        ticker = nil
        preview?.pause()
        preview = nil
        playing = false
        step = -1
    }
}
