import SwiftUI

/// Owned by the notebook presentation, above individual pages and linked editors.
@MainActor final class NotebookRainSession: ObservableObject {
    @Published private(set) var enabled = false
    @Published private(set) var error: String?
    @Published var autoStart: Bool {
        didSet { defaults.set(autoStart, forKey: Self.autoKey) }
    }
    @Published var volume: Double {
        didSet {
            defaults.set(RainPlayback.volume(volume), forKey: Self.volumeKey)
            playback.setVolume(volume, for: id)
        }
    }
    private static let autoKey = "still.notebooks.autoRain"
    private static let volumeKey = "still.notebooks.rainVolume"
    private let defaults: UserDefaults
    private let playback: RainPlayback
    private let id = UUID()
    private var open = false
    private var foreground = false

    init(defaults: UserDefaults, playback: RainPlayback) {
        self.defaults = defaults
        self.playback = playback
        autoStart = defaults.bool(forKey: Self.autoKey)
        volume = RainPlayback.volume((defaults.object(forKey: Self.volumeKey) as? NSNumber)?.doubleValue ?? 0.45)
    }

    func update(open: Bool, foreground: Bool) {
        guard self.open != open || self.foreground != foreground else { return }
        if self.open != open {
            enabled = open && autoStart
            error = nil
        }
        self.open = open
        self.foreground = foreground
        synchronize()
    }

    func setEnabled(_ value: Bool) {
        guard open else { return }
        enabled = value
        error = nil
        synchronize()
    }

    private func synchronize() {
        guard enabled, open, foreground else { playback.stop(for: id); return }
        do { try playback.play(for: id, volume: volume) }
        catch {
            playback.stop(for: id)
            enabled = false
            self.error = error.localizedDescription
        }
    }

    deinit {
        let released = id
        let audio = playback
        Task { @MainActor in audio.stop(for: released) }
    }
}

@MainActor struct NotebookRainScope: ViewModifier {
    let open: Bool
    @Environment(\.scenePhase) private var phase
    @StateObject private var rain = NotebookRainSession(defaults: .standard, playback: .shared)

    func body(content: Content) -> some View {
        content
            .environmentObject(rain)
            .onChange(of: open, initial: true) { _, value in rain.update(open: value, foreground: phase == .active) }
            .onChange(of: phase) { _, value in rain.update(open: open, foreground: value == .active) }
    }
}

struct NotebookRainSettings: View {
    @EnvironmentObject private var rain: NotebookRainSession

    var body: some View {
        Form {
            Toggle("Play rain now", isOn: Binding(get: { rain.enabled }, set: { rain.setEnabled($0) }))
                .accessibilityIdentifier("notebook-rain-now")
            Toggle("Start when opening a notebook", isOn: $rain.autoStart)
            VStack(alignment: .leading) {
                Text("Rain volume")
                Slider(value: $rain.volume, in: 0...1) { Text("Rain volume") }
            }
            if let error = rain.error { Text(error).foregroundStyle(.secondary) }
        }
    }
}
