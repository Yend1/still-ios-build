import SwiftUI
import AVFoundation

/// Practice with a private temporary copy. Neither the user's selected memo nor
/// its mixer is mutated by playback, a drag, Back, or completing the guide.
@MainActor final class MixLesson: ObservableObject {
    @Published var practice = DeckMix(tracks: [
        DeckTrack(name: "Guitar", level: 80), DeckTrack(name: "Lead", start: 6, level: 65),
        DeckTrack(name: "Harmony", start: 18, level: 35)
    ])
    @Published var playing = false
    @Published var problem: String?
    private var transport: DeckTransport?
    private var folder: URL?
    private var loop: Task<Void, Never>?

    @Published var time = 0.0
    @Published var manual = false
    private var segment = -1

    private func prepare() throws {
        if transport == nil {
            if let folder { try? FileManager.default.removeItem(at: folder) }
            guard let resource = Bundle.main.url(forResource: "MorningLight", withExtension: "stillmix") else { throw MixError.invalid }
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            folder = dir
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
            let source = try DeckArchive.restore(resource, into: dir)
            let saved = try DeckMix.read(source)
            guard saved.tracks.count == practice.tracks.count else { throw MixError.invalid }
            transport = try DeckTransport(saved, source)
        }
        try AVAudioSession.sharedInstance().setActive(true)
    }

    func demonstrate(volume: Int, replay: Bool = false) {
        if playing && !replay { pause(); return }
        pause()
        if replay || time >= MixCue.length || manual { time = 0 }
        manual = false
        problem = nil
        do {
            try prepare()
            segment = -1
            try apply(volume)
            playing = true
            let began = ProcessInfo.processInfo.systemUptime - time
            loop = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(nanoseconds: 33_333_333) } catch { return }
                    guard let self, self.playing else { return }
                    self.time = min(MixCue.length, ProcessInfo.processInfo.systemUptime - began)
                    if self.time >= MixCue.length { self.tryIt(volume: volume); return }
                    do { try self.apply(volume) }
                    catch { self.pause(); self.problem = error.localizedDescription; return }
                }
            }
        } catch {
            pause()
            problem = error.localizedDescription
        }
    }

    private func apply(_ volume: Int) throws {
        let cue = MixCue(t: time)
        let solo = cue.part == .solo
        if segment != cue.segment || practice.tracks[2].level != cue.level || practice.tracks[2].solo != solo {
            update(volume: volume) {
                $0.level = cue.level
                $0.solo = solo
                $0.muted = cue.t < 6.5
            }
        }
        if segment != cue.segment {
            segment = cue.segment
            if segment == 0 { transport?.pause() }
            else { try transport?.start(at: cue.position) }
        }
    }

    func tryIt(volume: Int) {
        pause()
        manual = true
        update(volume: volume) { $0.level = 35; $0.muted = false; $0.solo = false }
    }

    func start(volume: Int) {
        if playing { pause(); return }
        do {
            try prepare()
            transport?.balance(practice, volume: volume)
            try transport?.start(at: 18)
            playing = true
            problem = nil
            loop = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(nanoseconds: 160_000_000) } catch { return }
                    guard let self, let transport = self.transport, self.playing else { return }
                    if transport.position > 25.45 {
                        do { try transport.start(at: 18) }
                        catch { self.pause(); self.problem = error.localizedDescription }
                    }
                }
            }
        } catch {
            finish()
            problem = "Couldn’t play the example. " + error.localizedDescription
        }
    }

    func update(volume: Int, _ body: (inout DeckTrack) -> Void) {
        var next = practice
        body(&next.tracks[2])
        next.tracks[2].level = max(0, min(100, next.tracks[2].level))
        practice = next
        transport?.balance(next, volume: volume)
    }

    func pause() {
        loop?.cancel()
        loop = nil
        transport?.pause()
        playing = false
    }

    func finish() {
        pause()
        transport = nil
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = nil
    }
}

struct DeckGuide: View {
    var enter: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduced
    @AppStorage("voice.playbackLevel") private var volume = 7
    @StateObject private var lesson = MixLesson()
    @State private var details = false
    @State private var previous: Double?
    @State private var position = 0.0
    private var track: DeckTrack { lesson.practice.tracks[2] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if lesson.manual {
                    sample
                    Button("Replay demo", systemImage: "arrow.counterclockwise") {
                        lesson.demonstrate(volume: volume, replay: true)
                    }.frame(maxWidth: .infinity)
                } else {
                    demonstration
                }
                DisclosureGroup("Quick reference", isExpanded: $details) {
                    VStack(alignment: .leading, spacing: 20) {
                        step("headphones", "Find your entrance", "Use wired headphones to keep the backing track out of the mic. Outside Mix, turn the reel to the moment your next part begins.")
                        step("plus.circle", "Add your voice", "Tap the black display, then + Track. When ARMED appears, press Record and sing along. Tap the display before recording to cancel.")
                        step("hand.raised", "Take a breath", "Hold the reel to pause every part together. Lift to continue. Press Stop to save, then Play to hear the result.")
                        step("dial.medium", "Set the balance", "In Mix, tap a row. Turn left to soften it or right to bring it forward. The little knob changes only what you hear. Tap Done to scrub again.")
                        step("slider.horizontal.3", "Listen closely", "Mute remembers your level. Solo lets just the soloed parts through. Tap … in Mix to rename a part or delete an added take. A recording holds up to 12 tracks.")
                        step("book", "Keep a moment", "Voice note on a notebook page captures today’s mix. To transcribe just your words, solo the spoken track before choosing Insert voice note as text on a supported device.")
                        step("square.and.arrow.up", "Take it with you", "In Recordings, tap … beside a title. Share audio sends the current sound. Back up tracks saves every part, even muted ones. Restore a mix opens the backup as a new recording.")
                    }.padding(.top, 18)
                }
                Text("You can revisit this guide in Recordings.").font(.footnote).foregroundStyle(.secondary)
                Button {
                    lesson.finish()
                    if let enter { enter() } else { dismiss() }
                } label: {
                    Text(enter == nil ? "Done" : "Open Mix").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 9)
                }.buttonStyle(.borderedProminent).tint(Color(uiColor: .label)).foregroundStyle(Color(uiColor: .systemBackground))
                    .accessibilityIdentifier("mix-guide-finish")
            }.padding(18).frame(maxWidth: 540)
        }
        .accessibilityIdentifier("mix-guide-scroll")
        .navigationTitle("A little guide to Mix").navigationBarTitleDisplayMode(.inline)
        .onDisappear { lesson.finish() }
        .onChange(of: phase) { _, next in if next != .active { lesson.pause() } }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in lesson.pause() }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { note in
            if (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { lesson.pause() }
        }
    }

    private var demonstration: some View {
        let cue = MixCue(t: lesson.time)
        return VStack(spacing: 12) {
            Text("MORNING LIGHT    /    24 SEC").font(.caption.bold().monospaced()).foregroundStyle(.secondary)
            DemoDeck(cue: cue).frame(maxWidth: 292)
            Text(lesson.time == 0 ? "Watch a harmony take shape." : cue.caption)
                .font(.headline).multilineTextAlignment(.center).accessibilityAddTraits(.updatesFrequently)
            ProgressView(value: lesson.time, total: MixCue.length).tint(.orange).frame(maxWidth: 302)
            HStack(spacing: 14) {
                Button { lesson.demonstrate(volume: volume, replay: true) } label: {
                    Image(systemName: "arrow.counterclockwise").frame(width: 32, height: 32)
                }.accessibilityLabel("Replay demo")
                Button {
                    lesson.demonstrate(volume: volume)
                } label: {
                    Label(lesson.playing ? "Pause" : lesson.time > 0 ? "Resume" : "Play demo",
                          systemImage: lesson.playing ? "pause.fill" : "play.fill")
                        .font(.subheadline.bold()).frame(minHeight: 30)
                }.buttonStyle(.borderedProminent).accessibilityIdentifier("mix-demo-play")
                Button("Try it") { lesson.tryIt(volume: volume) }.font(.subheadline.bold())
                    .frame(minHeight: 44).accessibilityIdentifier("mix-demo-try")
            }
            if let problem = lesson.problem { Text(problem).font(.footnote).foregroundStyle(.red) }
            Text("Practice audio only. Your microphone stays off.").font(.footnote)
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity)
    }

    private var sample: some View {
        VStack(spacing: 14) {
            Text("Try the reel").font(.headline)
            Text("Play Morning Light and turn the reel. Only the harmony changes. Your own recording stays untouched.")
                .font(.subheadline).multilineTextAlignment(.center).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            practiceReel
            HStack {
                Text("03   Harmony")
                Spacer()
                Text("\(track.level)").monospacedDigit().bold()
            }.font(.system(.body, design: .monospaced)).padding(12)
                .foregroundStyle(.orange).background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 10))
            HStack {
                Button {
                    lesson.start(volume: volume)
                } label: {
                    Image(systemName: lesson.playing ? "stop.fill" : "play.fill").frame(width: 40, height: 32)
                }.accessibilityLabel(lesson.playing ? "Stop example" : "Play example").accessibilityIdentifier("mix-guide-play")
                Button("Mute") { lesson.update(volume: volume) { $0.muted.toggle(); $0.solo = false } }
                    .tint(track.muted ? Color.orange : .primary).accessibilityValue(track.muted ? "On" : "Off")
                Button("Solo") { lesson.update(volume: volume) { $0.solo.toggle(); $0.muted = false } }
                    .tint(track.solo ? Color.orange : .primary).accessibilityValue(track.solo ? "On" : "Off")
            }.buttonStyle(.bordered).font(.subheadline.bold())
            if let problem = lesson.problem { Text(problem).font(.caption).foregroundStyle(.red) }
            Text(track.muted ? "Harmony is silent. Tap Mute to bring it back." :
                track.solo ? "Only Harmony plays. Tap Solo to hear all three." :
                "Scroll down to record your own part ↓")
                .font(.footnote).multilineTextAlignment(.center).foregroundStyle(.secondary)
        }.padding(16).background(Color.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 24))
    }

    private var practiceReel: some View {
        DeckReel(angle: reduced ? 0 : Double(track.level) * 3, number: 1)
            .frame(width: 164, height: 164).contentShape(Circle())
            .highPriorityGesture(DragGesture(minimumDistance: 0).onChanged { touch in
                let x = Double(touch.location.x) - 82
                let y = Double(touch.location.y) - 82
                guard hypot(x, y) > 13 else { previous = nil; return }
                let angle = atan2(y, x)
                if let previous {
                    position = max(0, min(100, position + DeckMotion.delta(previous, angle) * 60 / .pi))
                    lesson.update(volume: volume) { $0.level = Int(position.rounded()) }
                } else { position = Double(track.level) }
                previous = angle
            }.onEnded { _ in previous = nil })
            .accessibilityElement(children: .ignore).accessibilityLabel("Practice reel")
            .accessibilityValue(String(track.level))
            .accessibilityAdjustableAction { direction in
                lesson.update(volume: volume) { $0.level += direction == .increment ? 5 : -5 }
            }
    }

    private func step(_ symbol: String, _ title: String, _ body: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.title2).foregroundStyle(.orange).frame(width: 32).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.headline)
                Text(body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
