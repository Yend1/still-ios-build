import AVFoundation
import SwiftUI

// A four-beat PCM click scheduled on the same device clock as the tracks.
// It only plays through the monitor. It is never inserted into a mix or backup.
enum PracticeClick {
    static func make(bpm: Int) throws -> AVAudioPlayer {
        let rate = 44100
        let frames = Int((Double(rate) * 240 / Double(bpm)).rounded())
        var wav = Data("RIFF".utf8)
        func put<T: FixedWidthInteger>(_ n: T) {
            var value = n.littleEndian
            withUnsafeBytes(of: &value) { wav.append(contentsOf: $0) }
        }
        put(UInt32(36 + frames * 2))
        wav.append(Data("WAVEfmt ".utf8)); put(UInt32(16)); put(UInt16(1)); put(UInt16(1))
        put(UInt32(rate)); put(UInt32(rate * 2)); put(UInt16(2)); put(UInt16(16))
        wav.append(Data("data".utf8)); put(UInt32(frames * 2))
        var samples = [Int16](repeating: 0, count: frames)
        for beat in 0..<4 {
            let frequency = beat == 0 ? 1480.0 : 990.0
            for i in 0..<1800 {
                let seconds = Double(i) / Double(rate)
                let value = sin(2 * Double.pi * frequency * seconds) * exp(-115 * seconds)
                samples[beat * frames / 4 + i] = Int16(value * 16500).littleEndian
            }
        }
        samples.withUnsafeBytes { wav.append(contentsOf: $0) }
        return try AVAudioPlayer(data: wav)
    }
}

struct GuitarPractice: View {
    @ObservedObject var deck: VoiceDeck
    @Environment(\.dismiss) private var dismiss
    @State private var taps = [Double]()
    @State private var showLoop = false
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Stepper("\(deck.bpm) BPM", value: Binding(get: { deck.bpm }, set: { deck.setTempo($0) }), in: 40...240)
                    Button("Tap tempo", systemImage: "hand.tap") {
                        let now = ProcessInfo.processInfo.systemUptime
                        if let last = taps.last, now - last > 1.6 { taps.removeAll() }
                        taps.append(now)
                        if taps.count > 6 { taps.removeFirst() }
                        if let first = taps.first, now > first {
                            deck.setTempo(min(240, max(40, Int((60 * Double(taps.count - 1) / (now - first)).rounded()))))
                        }
                    }
                    Toggle("Count in four beats", isOn: $deck.countIn)
                    Toggle("Metronome", isOn: $deck.metronome)
                } header: { Text("Keep time") } footer: {
                    Text("Tap along to set the beat. Use headphones so the microphone only picks up your playing.")
                }
                if deck.selected != nil {
                    Section("Practice speed") {
                        Picker("Speed", selection: $deck.practiceRate) {
                            ForEach([0.5, 0.75, 0.9, 1.0], id: \.self) { rate in
                                Text("\(Int(rate * 100))%").tag(rate)
                            }
                        }.pickerStyle(.segmented)
                        Text("Slow down a tricky passage. Recording and sharing always use full speed.").font(.footnote)
                    }
                    Section {
                        DisclosureGroup("Repeat a section", isExpanded: $showLoop) {
                        HStack {
                            Text("Start"); Slider(value: $deck.loopA, in: 0...max(0.01, deck.duration))
                            Text(String(format: "%.2fs", deck.loopA)).monospacedDigit()
                        }
                        Button("Start here") { deck.loopA = deck.elapsed }
                        HStack {
                            Text("End"); Slider(value: $deck.loopB, in: 0...max(0.01, deck.duration))
                            Text(String(format: "%.2fs", deck.loopB)).monospacedDigit()
                        }
                        Button("End here") { deck.loopB = deck.elapsed }
                        Toggle("Repeat while playing", isOn: $deck.loopOn).disabled(!deck.validLoop && !deck.loopOn)
                        if !deck.validLoop { Text("Choose at least half a second to repeat.").font(.footnote) }
                        Button("Play this section") {
                            deck.loopOn = true
                            deck.scrub(to: deck.loopA)
                            dismiss()
                            deck.play()
                        }.disabled(!deck.validLoop)
                        }
                    }
                }
            }.onAppear { showLoop = deck.loopOn }.navigationTitle("Practice").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
