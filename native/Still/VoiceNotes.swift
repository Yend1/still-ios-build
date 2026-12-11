import SwiftUI
import AVFoundation
import QuickLook

struct VoiceNotes: View {
    var initiallyClosed: Bool
    var showFiles = false
    var haptics = true
    @StateObject private var deck = VoiceDeck()
    @StateObject private var feedback = DeckFeedback()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var posture: NotebookFoldIntent.Status?
    @State private var browsing = false
    @State private var launched = false
    @State private var reelAngle: Double?
    @State private var position = 0.0
    @State private var resumeAfterDrag = false
    private var closed: Bool { posture.map { $0 == .closed } ?? initiallyClosed }
    private var clips: [DeckFile] { deck.recordings }
    private var number: Int {
        if let i = clips.firstIndex(where: { $0.url == deck.selected }) { return clips.count - i }
        return clips.count + 1
    }
    private var alerting: Binding<Bool> {
        Binding(get: { deck.error != nil && !browsing }, set: { if !$0 { deck.error = nil } })
    }
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack {
                LinearGradient(colors: [Color(white: 0.94), Color(white: 0.82), Color(white: 0.75)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    .ignoresSafeArea()
                Image("StickyPaperGrain").resizable(resizingMode: .tile).opacity(0.145).blendMode(.multiply)
                    .ignoresSafeArea().allowsHitTesting(false)
                if closed && w <= h {
                    logo.frame(width: w * 0.31, height: 44).position(x: w * 0.178, y: h * 0.083)
                    filesButton.position(x: w * 0.387, y: h * 0.083)
                    display.frame(width: w * 0.35, height: h * 0.103).position(x: w * 0.651, y: h * 0.083)
                    reel(min(w * 0.89, h * 0.61)).position(x: w * 0.5, y: h * 0.467)
                    DeckGrille().frame(width: w * 0.14, height: h * 0.041).position(x: w * 0.127, y: h * 0.754)
                    keys.frame(width: w * 0.74, height: h * 0.2).position(x: w * 0.37, y: h * 0.9)
                    VStack(spacing: 3) { level; knob(min(w * 0.211, h * 0.147)) }
                        .position(x: w * 0.871, y: h * 0.891)
                } else if closed {
                    reel(min(w * 0.56, h * 0.87)).position(x: w * 0.313, y: h * 0.5)
                    logo.frame(width: w * 0.24, height: 44).position(x: w * 0.72, y: h * 0.107)
                    filesButton.position(x: w * 0.924, y: h * 0.107)
                    display.frame(width: w * 0.35, height: h * 0.218).position(x: w * 0.793, y: h * 0.325)
                    DeckGrille().frame(width: w * 0.146, height: h * 0.102).position(x: w * 0.69, y: h * 0.558)
                    level.position(x: w * 0.69, y: h * 0.68)
                    knob(min(w * 0.173, h * 0.25)).position(x: w * 0.878, y: h * 0.598)
                    keys.frame(width: w * 0.4, height: h * 0.25).position(x: w * 0.8, y: h * 0.875)
                } else if w <= h {
                    logo.frame(width: w * 0.31, height: 44).position(x: w * 0.19, y: h * 0.066)
                    DeckGrille().frame(width: w * 0.31, height: h * 0.04).position(x: w * 0.794, y: h * 0.065)
                    reel(min(w * 0.558, h * 0.435)).position(x: w * 0.316, y: h * 0.357)
                    display.frame(width: w * 0.33, height: h * 0.106).position(x: w * 0.79, y: h * 0.176)
                    wave.frame(width: w * 0.33, height: h * 0.121).position(x: w * 0.79, y: h * 0.313)
                    level.position(x: w * 0.697, y: h * 0.505)
                    knob(min(w * 0.175, h * 0.162)).position(x: w * 0.865, y: h * 0.497)
                    recent.frame(width: w * 0.90, height: h * 0.226).position(x: w * 0.5, y: h * 0.71)
                    keys.frame(width: w, height: h * 0.17).position(x: w * 0.5, y: h * 0.915)
                } else {
                    logo.frame(width: w * 0.23, height: 44).position(x: w * 0.147, y: h * 0.075)
                    DeckGrille().frame(width: w * 0.21, height: h * 0.042).position(x: w * 0.406, y: h * 0.077)
                    reel(min(w * 0.52, h * 0.66)).position(x: w * 0.292, y: h * 0.486)
                    display.frame(width: w * 0.371, height: h * 0.15).position(x: w * 0.769, y: h * 0.132)
                    wave.frame(width: w * 0.371, height: h * 0.136).position(x: w * 0.769, y: h * 0.303)
                    recent.frame(width: w * 0.371, height: h * 0.331).position(x: w * 0.769, y: h * 0.573)
                    level.position(x: w * 0.738, y: h * 0.89)
                    knob(min(w * 0.15, h * 0.18)).position(x: w * 0.887, y: h * 0.89)
                    keys.frame(width: w * 0.55, height: h * 0.166).position(x: w * 0.275, y: h * 0.917)
                }
            }.frame(width: w, height: h).foregroundStyle(Color(white: 0.13))
        }
        .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
        .preferredColorScheme(.light).statusBarHidden().persistentSystemOverlays(.hidden)
        .modifier(NotebookHingeObserver { status, _ in if status != .unavailable { posture = status } })
        .task {
            guard !launched else { return }
            launched = true
            feedback.enabled = haptics
            feedback.prime()
            browsing = showFiles
            await deck.reload()
        }
        .onChange(of: phase) { _, value in
            if value == .background { deck.stop() }
            if value == .active && !deck.recording && !deck.waiting { Task { await deck.reload() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { note in
            if (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue {
                deck.stop()
            }
        }
        .onDisappear { deck.stop() }
        .sheet(isPresented: $browsing) { DeckBrowser(deck: deck) }
        .alert("Voice notes", isPresented: alerting) { Button("OK") {} } message: { Text(deck.error ?? "") }
    }

    private var logo: some View {
        Button { deck.stop(); dismiss() } label: {
            HStack(spacing: 5) {
                Image(systemName: "chevron.left").font(.system(size: 14, weight: .medium))
                Text("Still").font(.system(size: 36, weight: .bold, design: .serif)).italic()
            }.lineLimit(1).minimumScaleFactor(0.58).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("Back and save")
    }

    private var filesButton: some View {
        Button { browsing = true } label: { Image(systemName: "list.bullet").font(.system(size: 16, weight: .medium)) }
            .buttonStyle(DeckButtonStyle(feedback: feedback, round: true)).frame(width: 44, height: 44)
            .disabled(deck.recording || deck.waiting).accessibilityLabel("Recordings and files")
    }

    private var level: some View {
        Text(String(format: "VOL %02d", deck.volume)).font(.system(size: 11, weight: .medium, design: .monospaced))
            .foregroundStyle(Color(white: 0.28)).fixedSize()
    }

    private func knob(_ diameter: CGFloat) -> some View {
        DeckKnob(level: deck.volume, feedback: feedback, set: deck.setLevel)
            .frame(width: diameter, height: diameter).disabled(deck.recording)
    }

    private var display: some View {
        GeometryReader { g in
            let h = g.size.height
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    Circle().fill(Color(red: 1, green: 0.31, blue: 0)).frame(width: 7, height: 7)
                    Text(deck.waiting ? "MIC" : (deck.recording ? "REC" : deck.mode.rawValue.uppercased())).foregroundStyle(.orange)
                    Spacer()
                    Text(String(format: "%02d", number)).foregroundStyle(.white.opacity(0.73))
                }.font(.system(size: max(9, h * 0.175), weight: .bold, design: .monospaced))
                Text(DeckMotion.time(deck.mode == .ready ? deck.duration : deck.elapsed))
                    .font(.system(size: h * 0.47, weight: .bold, design: .monospaced)).foregroundStyle(Color(white: 0.965))
            }.lineLimit(1).minimumScaleFactor(0.55).padding(.horizontal, g.size.width * 0.075)
                .frame(width: g.size.width, height: h, alignment: .leading)
                .background(Color(white: 0.075), in: RoundedRectangle(cornerRadius: h * 0.16))
                .shadow(color: .black.opacity(0.76), radius: 1, y: -1).shadow(color: .white, radius: 1, y: 1)
        }
    }

    private var wave: some View {
        Canvas { ctx, size in
            let levels = deck.levels
            let n = max(1, min(96, Int(size.width / 3)))
            let stride = size.width / CGFloat(n)
            for i in 0..<n {
                let f = Double(i) / Double(n)
                let v = levels.isEmpty ? 0 : levels[i * levels.count / n]
                let h = max(1.5, size.height * v)
                let rect = CGRect(x: CGFloat(i) * stride, y: (size.height - h) / 2, width: stride * 0.58, height: h)
                let played = deck.recording || (deck.duration > 0 && f < deck.elapsed / deck.duration)
                ctx.fill(Path(rect), with: .color(played ? .orange : Color(white: 0.79)))
            }
        }.padding(8).background(Color(white: 0.09), in: RoundedRectangle(cornerRadius: 8))
            .shadow(color: .black.opacity(0.7), radius: 1, y: -1).shadow(color: .white, radius: 1, y: 1)
    }

    private func reel(_ d: CGFloat) -> some View {
        DeckReel(angle: reduced ? 0 : deck.elapsed * 60, number: number)
            .frame(width: d, height: d).contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 3).onChanged { v in
                guard deck.canPlay, deck.duration > 0 else { return }
                let x = v.location.x - d/2, y = v.location.y - d/2
                guard hypot(x, y) > d * 0.08 else { reelAngle = nil; return }
                let angle = atan2(Double(y), Double(x))
                if let reelAngle {
                    let next = min(deck.duration, max(0, position + DeckMotion.delta(reelAngle, angle) * 3 / .pi))
                    if Int(next * 2) != Int(position * 2) { feedback.tick(reel: true) }
                    position = next
                    deck.scrub(to: next)
                } else {
                    if deck.mode == .playing { resumeAfterDrag = true; deck.play() }
                    position = deck.elapsed
                }
                reelAngle = angle
            }.onEnded { _ in
                reelAngle = nil
                if resumeAfterDrag && deck.mode == .paused { deck.play() }
                resumeAfterDrag = false
            })
            .accessibilityElement(children: .ignore).accessibilityLabel("Seek recording")
            .accessibilityValue(DeckMotion.time(deck.elapsed))
            .accessibilityAdjustableAction { deck.scrub(to: deck.elapsed + ($0 == .increment ? 5 : -5)) }
    }

    private var keys: some View {
        HStack(spacing: 3) {
            key("Record", "circle.fill", deck.recording, !deck.recording && !deck.waiting, deck.record)
            key(deck.mode == .playing ? "Pause" : "Play", deck.mode == .playing ? "pause.fill" : "play.fill", deck.mode == .playing, deck.canPlay, deck.play)
            key("Stop", "square.fill", false, deck.mode != .ready || deck.waiting) {
                let saving = deck.recording
                deck.stop()
                if saving { feedback.push() }
            }
        }.padding(.top, 4).padding(.horizontal, 1).background { Rectangle().fill(Color(white: 0.1)) }.clipped()
    }

    private func key(_ title: String, _ symbol: String, _ active: Bool, _ enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 20, weight: .medium))
                    .foregroundStyle(symbol == "circle.fill" ? Color(red: 1, green: 0.32, blue: 0) : Color(white: 0.11))
                Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1).minimumScaleFactor(0.7)
            }
        }.buttonStyle(DeckButtonStyle(feedback: feedback, engaged: active)).disabled(!enabled)
    }

    private var recent: some View {
        VStack(spacing: 0) {
            Button { browsing = true } label: {
                HStack { Text("Recordings").bold(); Spacer(); Image(systemName: "plus") }
                    .frame(maxHeight: .infinity).contentShape(Rectangle())
            }.accessibilityLabel("All recordings and files")
            Divider()
            if clips.isEmpty {
                Text("No recordings").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            } else {
                ForEach(clips.prefix(2)) { clip in
                    Button { deck.select(clip); feedback.tick() } label: {
                        HStack {
                            Capsule().fill(clip.url == deck.selected ? Color.orange : Color.gray).frame(width: 4, height: 18)
                            Text(clip.name).lineLimit(1)
                            Spacer()
                            ClipDuration(url: clip.url)
                        }.frame(maxHeight: .infinity).contentShape(Rectangle())
                    }
                    Divider()
                }
            }
        }.buttonStyle(.plain).font(.subheadline).disabled(deck.recording || deck.waiting)
    }
}

private struct ClipDuration: View {
    let url: URL
    @State private var label = ""
    var body: some View {
        Text(label).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
            .task(id: url) {
                if let time = try? await AVURLAsset(url: url).load(.duration) { label = DeckMotion.time(time.seconds) }
            }
    }
}
