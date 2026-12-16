import SwiftUI
import AVFoundation
import QuickLook

struct VoiceNotes: View {
    var initiallyClosed: Bool
    var haptics = true
    @StateObject private var deck = VoiceDeck()
    @StateObject private var feedback = DeckFeedback()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var posture: NotebookFoldIntent.Status?
    @State private var browsing = false
    @State private var practice = false
    @State private var launched = false
    @AppStorage(DeckSounds.levelKey) private var effectsLevel = DeckSounds.defaultLevel
    @AppStorage(ReelFeel.enabledKey) private var reelHaptics = true
    @AppStorage(ReelFeel.captureKey) private var recordingHaptics = true
    @State private var reelAngle: Double?
    @GestureState private var handlingReel = false
    @State private var dragging = false
    @State private var position = 0.0
    @State private var resumeAfterDrag = false
    private var allowRecordingFeedback: Bool { haptics && reelHaptics && recordingHaptics }
    private var reelFeel: ReelFeel {
        guard phase == .active, haptics, reelHaptics else { return .still }
        if let scan = deck.scan {
            guard deck.elapsed > 0, deck.elapsed < deck.duration else { return .still }
            let speed = scan.position(at: ProcessInfo.processInfo.systemUptime, duration: deck.duration).speed
            return .moving(at: deck.reelDegrees / 60, speed: speed, recording: false)
        }
        switch deck.mode {
        case .playing: return .moving(at: deck.reelDegrees / 60, speed: 1, recording: false)
        case .recording where recordingHaptics: return .moving(at: deck.reelDegrees / 60, speed: 1, recording: true)
        default: return .still
        }
    }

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
                if deck.mixing {
                    mixLayout(width: w, height: h)
                } else if closed && w <= h {
                    // The folded camera and microphone indicator occupy the upper
                    // trailing corner even when the full-bleed view reports no inset.
                    HStack(spacing: min(12, max(5, (w - 300) * 0.08))) {
                        logo.frame(height: 44)
                        practiceButton
                        filesButton
                        display.frame(width: w * 0.35, height: h * 0.103)
                    }.frame(width: w * 0.802).position(x: w * 0.424, y: h * 0.083)
                    transport(width: w * 0.98, height: h * 0.61, rockerOnRight: true).position(x: w * 0.5, y: h * 0.467)
                    DeckGrille().frame(width: w * 0.14, height: h * 0.041).position(x: w * 0.127, y: h * 0.754)
                    keys.frame(width: w * 0.74, height: h * 0.2).position(x: w * 0.63, y: h * 0.9)
                    VStack(spacing: 3) { level; knob(min(w * 0.211, h * 0.147)) }
                        .position(x: w * 0.129, y: h * 0.891)
                } else if closed {
                    transport(width: w * 0.58, height: h * 0.87).position(x: w * 0.30, y: h * 0.5)
                    HStack(spacing: 12) {
                        logo.frame(height: 44)
                        practiceButton
                        filesButton
                    }.frame(width: w * 0.35).position(x: w * 0.793, y: h * 0.107)
                    display.frame(width: w * 0.35, height: h * 0.218).position(x: w * 0.793, y: h * 0.325)
                    DeckGrille().frame(width: w * 0.146, height: h * 0.102).position(x: w * 0.69, y: h * 0.558)
                    level.position(x: w * 0.69, y: h * 0.68)
                    knob(min(w * 0.173, h * 0.25)).position(x: w * 0.878, y: h * 0.598)
                    keys.frame(width: w * 0.4, height: h * 0.25).position(x: w * 0.8, y: h * 0.875)
                } else if w <= h {
                    logo.frame(width: w * 0.31, height: 44).position(x: w * 0.19, y: h * 0.066)
                    DeckGrille().frame(width: w * 0.31, height: h * 0.04).position(x: w * 0.794, y: h * 0.065)
                    transport(width: w * 0.59, height: h * 0.435).position(x: w * 0.31, y: h * 0.357)
                    display.frame(width: w * 0.33, height: h * 0.106).position(x: w * 0.79, y: h * 0.176)
                    wave.frame(width: w * 0.33, height: h * 0.121).position(x: w * 0.79, y: h * 0.313)
                    level.position(x: w * 0.697, y: h * 0.505)
                    knob(min(w * 0.175, h * 0.162)).position(x: w * 0.865, y: h * 0.497)
                    recent.frame(width: w * 0.90, height: h * 0.226).position(x: w * 0.5, y: h * 0.71)
                    keys.frame(width: w, height: h * 0.17).position(x: w * 0.5, y: h * 0.915)
                } else {
                    logo.frame(width: w * 0.23, height: 44).position(x: w * 0.147, y: h * 0.075)
                    DeckGrille().frame(width: w * 0.21, height: h * 0.042).position(x: w * 0.406, y: h * 0.077)
                    transport(width: w * 0.542, height: h * 0.66).position(x: w * 0.286, y: h * 0.486)
                    display.frame(width: w * 0.371, height: h * 0.15).position(x: w * 0.769, y: h * 0.132)
                    wave.frame(width: w * 0.371, height: h * 0.136).position(x: w * 0.769, y: h * 0.303)
                    recent.frame(width: w * 0.371, height: h * 0.331).position(x: w * 0.769, y: h * 0.573)
                    level.position(x: w * 0.738, y: h * 0.89)
                    knob(min(w * 0.15, h * 0.18)).position(x: w * 0.887, y: h * 0.89)
                    keys.frame(width: w * 0.55, height: h * 0.166).position(x: w * 0.275, y: h * 0.917)
                }
                if !deck.mixing && !closed {
                    practiceButton.position(x: w * (w <= h ? 0.523 : 0.547), y: h * 0.068)
                }
                if deck.importing {
                    ProgressView("Importing audio…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }.frame(width: w, height: h).foregroundStyle(Color(white: 0.13)).disabled(deck.importing)
        }
        .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
        .preferredColorScheme(.light).statusBarHidden().persistentSystemOverlays(.hidden)
        .modifier(NotebookHingeObserver { status, _ in if status != .unavailable { posture = status } })
        .task {
            guard !launched else { return }
            launched = true
            deck.prepareControls(level: effectsLevel)
            await deck.reload()
        }
        .onReceive(NotificationCenter.default.publisher(for: VoiceNoteNaming.changed)) { _ in
            Task { await deck.reload() }
        }
        .onChange(of: effectsLevel) { _, level in deck.setEffectsLevel(level) }
        .onChange(of: reelFeel, initial: true) { _, motion in feedback.spin(motion) }
        .onChange(of: phase == .active && !deck.waiting && (!deck.recording || allowRecordingFeedback) && haptics, initial: true) { _, ready in
            feedback.enabled = haptics
            if ready { feedback.preparePress() } else { feedback.suspend() }
        }
        .onChange(of: phase) { _, value in
            if value == .background || (value != .active && (deck.mode == .held || deck.scan != nil)) {
                deck.closeControls()
            }
            if value == .active && !deck.recording && !deck.waiting {
                deck.prepareControls(level: effectsLevel)
                Task { await deck.reload() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { note in
            if (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                if deck.recording || deck.waiting { deck.interruptTake() }
                else if deck.mode == .playing { deck.play() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { note in
            if (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue {
                deck.interruptTake()
                deck.closeControls()
            } else if phase == .active {
                deck.prepareControls(level: effectsLevel)
            }
        }
        .onDisappear { feedback.spin(.still); feedback.suspend(); deck.closeControls() }
        .sheet(isPresented: $practice) { GuitarPractice(deck: deck) }
        .sheet(isPresented: $browsing) { DeckBrowser(deck: deck) }
        .alert("Voice notes", isPresented: alerting) { Button("OK") {} } message: { Text(deck.error ?? "") }
    }

    private var logo: some View {
        Button { deck.closeControls(); dismiss() } label: {
            HStack(spacing: 5) {
                Image(systemName: "chevron.left").font(.system(size: 14, weight: .medium))
                Text("Still").font(.system(size: 36, weight: .bold, design: .serif)).italic()
            }.lineLimit(1).minimumScaleFactor(0.58).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("Back and save")
    }

    private func openRecordings() {
        if deck.mode == .playing { deck.play() }
        browsing = true
    }

    private var practiceButton: some View {
        Button {
            if deck.mode == .playing { deck.play() }
            practice = true
        } label: {
            Image(systemName: "metronome").font(.system(size: 17, weight: .medium))
                .foregroundStyle(deck.countIn || deck.metronome || deck.loopOn || deck.practiceRate != 1 ? Color.orange : Color.primary)
        }.buttonStyle(DeckButtonStyle(feedback: feedback, round: true)).frame(width: 44, height: 44)
            .disabled(deck.recording || deck.waiting || deck.scan != nil || dragging).accessibilityLabel("Practice")
    }

    private var filesButton: some View {
        Button { openRecordings() } label: { Image(systemName: "list.bullet").font(.system(size: 16, weight: .medium)) }
            .buttonStyle(DeckButtonStyle(feedback: feedback, round: true)).frame(width: 44, height: 44)
            .disabled(deck.recording || deck.waiting || deck.scan != nil || dragging).accessibilityLabel("Recordings")
    }

    private var level: some View {
        Text(String(format: "VOL %02d", deck.volume)).font(.system(size: 11, weight: .medium, design: .monospaced))
            .foregroundStyle(Color(white: 0.28)).fixedSize()
    }

    private func knob(_ diameter: CGFloat) -> some View {
        DeckKnob(level: deck.volume, feedback: feedback) { value in
            guard deck.volume != value else { return }
            deck.setLevel(value)
            deck.sound(.detent)
        }
            .frame(width: diameter, height: diameter).disabled(deck.recording)
    }

    private var display: some View {
        let label: String
        if deck.beatsLeft > 0 { label = "COUNT \(deck.beatsLeft)" }
        else if deck.waiting { label = "MIC" }
        else if deck.mode == .held { label = "PAUSED" }
        else if deck.recording { label = "REC \(deck.selected == nil ? 1 : deck.mix.tracks.count + 1)" }
        else { label = deck.mode.rawValue.uppercased() }
        let title = deck.armed ? "ARMED \(deck.mix.tracks.count + 1)" : deck.scan?.direction.rawValue ?? label
        let badge = deck.mixing ? String(format: "TRK %02d  %d", deck.trackIndex + 1, deck.track.level)
            : deck.armed ? "CANCEL" : "MIX \(deck.mix.tracks.count) TRK"
        return RecorderReadout(status: title,
                       seconds: deck.mode == .ready ? deck.duration : deck.elapsed, number: number,
                       mixLabel: deck.canPlay ? badge : nil)
            .contentShape(Rectangle())
            .onTapGesture { toggleMix() }
            .accessibilityAddTraits(deck.canPlay ? .isButton : [])
            .accessibilityHint(deck.armed ? "Cancel overdub" : deck.mixing ? "Close Mix" : "Open Mix")
            .accessibilityAction { toggleMix() }
    }

    private func toggleMix() {
        guard deck.canPlay, !dragging else { return }
        if deck.armed { deck.disarm() }
        else { deck.mixing.toggle() }
        feedback.tick()
    }

    @ViewBuilder private func mixLayout(width w: CGFloat, height h: CGFloat) -> some View {
        let wide = w > h
        let keyHeight = min(110, max(66, h * 0.16))
        let panelWidth = wide ? w * 0.45 : w - 32
        let dial = min(wide ? w * 0.44 : w * 0.77, h * (wide ? 0.68 : 0.405))
        let x = wide ? w * 0.736 : w * 0.5
        let top = min(84, max(55, h * 0.12))
        let headerWidth = closed && !wide ? w * 0.80 : panelWidth
        let headerX = closed && !wide ? w * 0.425 : x
        display.frame(width: headerWidth * 0.64, height: top).position(x: headerX - headerWidth * 0.16, y: top * 0.62)
        Button("Done") { toggleMix() }.font(.headline)
            .frame(width: headerWidth * 0.32, height: 48).position(x: headerX + headerWidth * 0.34, y: top * 0.62)
        playbackReel(dial).position(x: wide ? w * 0.257 : w / 2, y: wide ? (h - keyHeight) / 2 : top * 1.29 + dial / 2)
        let panelTop = top * 1.32 + (wide ? 0 : dial + 6)
        let panelHeight = max(102, h - keyHeight - panelTop - 9)
        DeckMixer(deck: deck).frame(width: panelWidth, height: panelHeight)
            .position(x: x, y: panelTop + panelHeight / 2)
        knob(keyHeight * 0.78).position(x: w * 0.13, y: h - keyHeight * 0.53)
        keys.frame(width: w * 0.74, height: keyHeight).position(x: w * 0.63, y: h - keyHeight / 2)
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

    private func transport(width: CGFloat, height: CGFloat, rockerOnRight: Bool = false) -> some View {
        let diameter = min(width - 46, height)
        let rocker = DeckRocker(deck: deck, feedback: feedback)
            .frame(width: 44, height: max(96, diameter * 0.52))
            .allowsHitTesting(!dragging)
        return HStack(spacing: 2) {
            if !rockerOnRight { rocker }
            reel(diameter)
            if rockerOnRight { rocker }
        }
        .frame(width: width, height: height)
    }

    @ViewBuilder private func reel(_ d: CGFloat) -> some View {
        if deck.recording {
            DeckReel(angle: reduced ? 0 : deck.reelDegrees, number: number)
                .frame(width: d, height: d)
                .overlay { RecordingReelTouch(deck: deck) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Recording disc")
                .accessibilityValue(deck.mode == .held ? "Paused" : "Recording")
                .accessibilityHint("Hold to pause. Lift to resume the same take.")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { deck.toggleReelForAccessibility() }
        } else { playbackReel(d) }
    }

    private func playbackReel(_ d: CGFloat) -> some View {
        DeckReel(angle: reduced ? 0 : deck.reelDegrees, number: number)
            .frame(width: d, height: d).contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0).updating($handlingReel) { _, held, _ in
                held = true
            }.onChanged { v in
                guard deck.canPlay, deck.duration > 0 else { return }
                if !dragging {
                    dragging = true
                    resumeAfterDrag = !deck.mixing && deck.mode == .playing
                    if resumeAfterDrag {
                        deck.play()
                        deck.sound(.brake)
                    }
                    position = deck.mixing ? Double(deck.track.level) : deck.elapsed
                }
                let x = v.location.x - d/2, y = v.location.y - d/2
                guard hypot(x, y) > d * 0.08 else { reelAngle = nil; return }
                let angle = atan2(Double(y), Double(x))
                if let reelAngle {
                    if deck.mixing {
                        position = min(100, max(0, position + DeckMotion.delta(reelAngle, angle) * 60 / .pi))
                        let level = Int(position.rounded())
                        if deck.track.level != level {
                            deck.editTrack({ $0.level = level }, commit: false)
                            if reelHaptics { feedback.tick(end: level == 0 || level == 100) }
                        }
                        self.reelAngle = angle
                        return
                    }
                    let next = min(deck.duration, max(0, position + DeckMotion.delta(reelAngle, angle) * 3 / .pi))
                    if reelHaptics && Int(next * 6) != Int(position * 6) { feedback.tick(reel: true) }
                    position = next
                    deck.scrub(to: next)
                }
                reelAngle = angle
            }.onEnded { _ in releasePlaybackReel() })
            .onChange(of: handlingReel) { _, held in if !held { releasePlaybackReel() } }
            .onDisappear { releasePlaybackReel() }
            .accessibilityElement(children: .ignore).accessibilityLabel(deck.mixing ? "Track level" : "Seek recording")
            .accessibilityValue(deck.mixing ? String(deck.track.level) : DeckMotion.time(deck.elapsed))
            .accessibilityAdjustableAction { direction in
                if deck.mixing { deck.editTrack { $0.level += direction == .increment ? 1 : -1 } }
                else { deck.scrub(to: deck.elapsed + (direction == .increment ? 5 : -5)) }
            }
    }

    private func releasePlaybackReel() {
        guard dragging else { return }
        deck.flushMix()
        dragging = false
        reelAngle = nil
        if resumeAfterDrag && deck.mode == .paused && deck.elapsed < deck.duration {
            deck.play()
            deck.sound(.restart)
        }
        resumeAfterDrag = false
    }

    private var keys: some View {
        HStack(spacing: 3) {
            key("Record", "circle.fill", deck.recording, !deck.recording && !deck.waiting && deck.scan == nil && !dragging, .record) {
                deck.record(haptics: allowRecordingFeedback)
            }
            key(deck.mode == .playing ? "Pause" : "Play", deck.mode == .playing ? "pause.fill" : "play.fill", deck.mode == .playing || deck.scan?.resume == true || resumeAfterDrag, deck.canPlay && !dragging, deck.mode == .playing ? .pause : .play, deck.play)
            key("Stop", "square.fill", false, deck.mode != .ready || deck.waiting, .stop, stopTransport)
        }.padding(.top, 4).padding(.horizontal, 1).background { Rectangle().fill(Color(white: 0.1)) }.clipped()
    }

    private func stopTransport() {
        resumeAfterDrag = false
        deck.pressStop()
        feedback.spin(.still)
    }

    private func key(_ title: String, _ symbol: String, _ active: Bool, _ enabled: Bool, _ click: StillDeckSound?, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: 20, weight: .medium))
                    .foregroundStyle(symbol == "circle.fill" ? Color(red: 1, green: 0.32, blue: 0) : Color(white: 0.11))
                Text(title == "Record" && deck.selected != nil && !deck.recording
                     ? (deck.mix.tracks.count == DeckMix.limit ? "12 max" : "Record +\(deck.mix.tracks.count + 1)") : title)
                    .font(.system(size: 12, weight: .medium)).lineLimit(1).minimumScaleFactor(0.7)
            }
        }.buttonStyle(DeckButtonStyle(feedback: feedback, engaged: active, onPress: {
            if click == .stop { stopTransport() }
            else if let click { deck.sound(click) }
        })).disabled(!enabled).accessibilityLabel(title)
            .accessibilityHint(title == "Record" && deck.selected != nil ? "Add a new track to this song" : "")
    }

    private var recent: some View {
        VStack(spacing: 0) {
            Button { openRecordings() } label: {
                HStack { Text("Recordings").bold(); Spacer(); Image(systemName: "plus") }
                    .frame(maxHeight: .infinity).contentShape(Rectangle())
            }.accessibilityLabel("All recordings")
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
                            if clip.url == deck.selected {
                                Text(DeckMotion.time(deck.duration)).monospacedDigit().foregroundStyle(.secondary)
                            } else { ClipDuration(url: clip.url) }
                        }.frame(maxHeight: .infinity).contentShape(Rectangle())
                    }
                    Divider()
                }
            }
        }.buttonStyle(.plain).font(.subheadline).disabled(deck.recording || deck.waiting || deck.scan != nil || dragging)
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
