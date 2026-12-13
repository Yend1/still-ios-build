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

    func start(volume: Int) {
        if playing { pause(); return }
        do {
            if transport == nil {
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
    @State private var previous: Double?
    @State private var position = 0.0
    private var track: DeckTrack { lesson.practice.tracks[2] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("NEW IN STILL").font(.caption.bold().monospaced()).tracking(1.7).foregroundStyle(.secondary)
                    Text("Sing with yourself.").font(.largeTitle.bold())
                    Text("Add a harmony to a melody, or narrate a rainy afternoon. Even an old voice note can be track one.")
                        .font(.title3).foregroundStyle(.secondary)
                }
                sample
                step("headphones", "Find your entrance", "Use wired headphones to keep the backing track out of the mic. Outside Mix, turn the reel to the moment your next part begins.")
                step("plus.circle", "Add your voice", "Tap the black display, then + Track. When ARMED appears, press Record and sing along. Tap the display before recording to cancel.")
                step("hand.raised", "Take a breath", "Hold the reel to pause every part together. Lift to continue. Press Stop to save, then Play to hear the result.")
                step("dial.medium", "Set the balance", "In Mix, tap a row. Turn left to soften it or right to bring it forward. The little knob changes only what you hear. Tap Done to scrub again.")
                step("slider.horizontal.3", "Listen closely", "Mute remembers your level. Solo lets just the soloed parts through. Tap … in Mix to rename a part or delete an added take. A recording holds up to 12 tracks.")
                step("book", "Keep a moment", "Voice note on a notebook page captures today’s mix. To transcribe just your words, solo the spoken track before choosing Insert voice note as text on a supported device.")
                step("square.and.arrow.up", "Take it with you", "In Recordings, tap … beside a title. Share audio sends the current sound. Back up tracks saves every part, even muted ones. Restore a mix opens the backup as a new recording.")
                Text("You can revisit this guide in Recordings.").font(.footnote).foregroundStyle(.secondary)
                Button {
                    lesson.finish()
                    if let enter { enter() } else { dismiss() }
                } label: {
                    Text(enter == nil ? "Done" : "Open Mix").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 9)
                }.buttonStyle(.borderedProminent).tint(Color(uiColor: .label)).foregroundStyle(Color(uiColor: .systemBackground))
                    .accessibilityIdentifier("mix-guide-finish")
            }.padding(22).frame(maxWidth: 540)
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
