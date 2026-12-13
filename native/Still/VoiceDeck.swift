import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

struct DeckFile: Identifiable, Equatable {
    let url: URL
    let date: Date
    var title: String? = nil
    var id: URL { url }
    var name: String { title ?? url.deletingPathExtension().lastPathComponent }
    var audio: Bool { UTType(filenameExtension: url.pathExtension)?.conforms(to: .audio) == true }
}

enum DeckFiles {
    static func directory() throws -> URL {
        let fm = FileManager.default
        let base = try fm.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let folder = base.appendingPathComponent("Files and Recordings", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func list() throws -> [DeckFile] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .creationDateKey, .contentModificationDateKey]
        let urls = try FileManager.default.contentsOfDirectory(at: directory(), includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
        let titles = UserDefaults.standard.dictionary(forKey: VoiceNoteNaming.titlesKey) as? [String: String] ?? [:]
        return urls.compactMap { url -> DeckFile? in
            guard let v = try? url.resourceValues(forKeys: keys), v.isRegularFile == true, v.isSymbolicLink != true else { return nil }
            return DeckFile(url: url, date: v.creationDate ?? v.contentModificationDate ?? .distantPast, title: titles[url.lastPathComponent])
        }.sorted { $0.date > $1.date }
    }

    static func destination(in folder: URL, name: String, ext: String) throws -> URL {
        let stem = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stem.isEmpty, !stem.hasPrefix("."), !stem.contains("/"), !stem.contains(":"),
              !stem.contains("\0") else { throw CocoaError(.fileWriteInvalidFileName) }
        let file = folder.appendingPathComponent(stem)
        return ext.isEmpty ? file : file.appendingPathExtension(ext)
    }

    static func add(_ source: URL) throws -> URL {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw CocoaError(.fileReadUnsupportedScheme) }
        let dir = try directory()
        let manager = FileManager.default
        let stem = source.deletingPathExtension().lastPathComponent
        var target = try destination(in: dir, name: stem, ext: source.pathExtension)
        var number = 2
        while manager.fileExists(atPath: target.path) {
            target = try destination(in: dir, name: "\(stem) \(number)", ext: source.pathExtension)
            number += 1
        }
        let temp = dir.appendingPathComponent("." + UUID().uuidString)
        defer { try? manager.removeItem(at: temp) }
        try manager.copyItem(at: source, to: temp)
        try? manager.setAttributes([.creationDate: Date()], ofItemAtPath: temp.path)
        try manager.moveItem(at: temp, to: target)
        return target
    }
}

enum DeckMotion {
    static func delta(_ previous: Double, _ next: Double) -> Double {
        atan2(sin(next - previous), cos(next - previous))
    }
    // Hysteresis prevents a resting finger from bouncing across a detent.
    static func step(_ value: Double, current: Int) -> Int {
        guard value.isFinite, abs(value - Double(current)) >= 0.58 else { return current }
        return Int(min(10, max(0, value)).rounded())
    }
    static func time(_ seconds: Double) -> String {
        let s = Int(max(0, seconds.isFinite ? seconds : 0))
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}

@MainActor final class VoiceDeck: NSObject, ObservableObject, AVAudioRecorderDelegate {
    enum Mode: String { case ready, recording, held, playing, paused }
    @Published private(set) var mode: Mode = .ready
    @Published private(set) var files: [DeckFile] = []
    @Published private(set) var selected: URL?
    @Published private(set) var elapsed = 0.0
    @Published private(set) var duration = 0.0
    @Published private(set) var levels: [CGFloat] = []
    @Published private(set) var volume = min(10, max(0, UserDefaults.standard.object(forKey: "voice.playbackLevel") as? Int ?? 7))
    @Published var error: String?
    @Published var waiting = false
    @Published private(set) var scan: DeckScan?
    private var effects: DeckSounds?
    private var recorder: AVAudioRecorder?
    private var player: DeckTransport?
    @Published private(set) var mix = DeckMix()
    @Published var trackIndex = 0
    @Published var mixing = false
    @Published private(set) var armed = false
    private var takeStart: Double?
    private var dirty = false
    private var envelopes: [[CGFloat]] = []
    private func redrawWave() {
        guard envelopes.count == mix.tracks.count else { return }
        var result = [CGFloat](repeating: 0, count: 96)
        for i in mix.tracks.indices {
            let gain = CGFloat(mix.gain(i))
            for j in envelopes[i].indices { result[j] = min(1, result[j] + envelopes[i][j] * gain) }
        }
        levels = result
    }
    private func loadWave(_ url: URL) {
        waveform?.cancel()
        let snapshot = mix, length = duration
        envelopes = []
        waveform = Task {
            let task = Task.detached(priority: .utility) {
                snapshot.tracks.indices.map { i in
                    Self.samples(snapshot.source(i, url), start: snapshot.tracks[i].start, timeline: length)
                }
            }
            let points = await withTaskCancellationHandler(operation: { await task.value }, onCancel: { task.cancel() })
            if !Task.isCancelled, selected == url, !recording {
                envelopes = points
                redrawWave()
            }
        }
    }
    var track: DeckTrack { mix.tracks[trackIndex] }

    func arm() {
        guard canPlay, mix.tracks.count < DeckMix.limit else { return }
        if mode == .playing { play() }
        mixing = false
        armed = true
        mode = .paused
    }

    func disarm() { armed = false }

    func editTrack(_ change: (inout DeckTrack) -> Void, commit: Bool = true) {
        guard canPlay, selected != nil else { return }
        var next = mix
        change(&next.tracks[trackIndex])
        next.tracks[trackIndex].level = min(100, max(0, next.tracks[trackIndex].level))
        mix = next
        player?.balance(mix, volume: volume)
        redrawWave()
        dirty = true
        if commit { flushMix() }
    }

    func flushMix() {
        guard dirty, let selected else { return }
        do { try mix.save(selected); dirty = false }
        catch {
            self.error = "Couldn’t save the balance. " + error.localizedDescription
            if let saved = try? DeckMix.read(selected), saved.tracks.count == mix.tracks.count {
                mix = saved
                player?.balance(saved, volume: volume)
                dirty = false
            }
        }
    }

    func removeTrack() {
        guard canPlay, let selected, trackIndex > 0 else { return }
        let url = mix.source(trackIndex, selected)
        var next = mix
        next.tracks.remove(at: trackIndex)
        do {
            let updated = try DeckTransport(next, selected)
            try next.save(selected)
            dirty = false
            stop()
            trackIndex = 0
            mix = next
            player = updated
            duration = updated.duration
            updated.balance(mix, volume: volume)
            loadWave(selected)
            try FileManager.default.removeItem(at: url)
        } catch { self.error = error.localizedDescription }
    }

    func interruptTake() {
        guard recording || waiting else { return }
        let active = recording
        stop()
        if active && error == nil { error = "Recording interrupted. Check the saved take in Recordings." }
    }
    private var timer: Timer?
    private var ownsSession = false
    private var restoreOutput: Task<Void, Never>?
    private var request = UUID()
    private var reloadID = UUID()
    private var waveform: Task<Void, Never>?
    var recordings: [DeckFile] { files.filter(\.audio) }
    private var reelContact: UUID?
    var recording: Bool { mode == .recording || mode == .held }
    var canPlay: Bool { player != nil && !waiting && !recording && scan == nil }

    func prepareControls(level: Double) {
        guard !recording, !waiting else { return }
        let sounds = effects ?? DeckSounds()
        effects = sounds
        sounds.setLevel(level)
        sounds.prepare()
    }

    func closeControls() {
        flushMix()
        restoreOutput?.cancel()
        effects?.close()
        effects = nil
        stop()
    }

    func sound(_ effect: StillDeckSound) {
        guard !recording, !waiting else { return }
        effects?.strike(effect)
    }

    func setEffectsLevel(_ level: Double) {
        effects?.setLevel(level)
    }

    @discardableResult func beginScan(_ direction: DeckScan.Direction) -> Bool {
        guard canPlay, let player, duration > 0 else { return false }
        let playing = mode == .playing
        if playing {
            elapsed = player.position
            player.pause()
        }
        let start = ProcessInfo.processInfo.systemUptime
        scan = DeckScan(direction: direction, origin: elapsed, started: start, resume: playing)
        mode = .paused
        sound(.rocker)
        startClock()
        return true
    }

    func finishScan(released: Bool = true) {
        guard let scan, player != nil else { return }
        updateScan(scan, released: released)
        endScan()
        sound(.release)
        if scan.resume && elapsed < duration { play() }
    }

    private func updateScan(_ movement: DeckScan, released: Bool = false) {
        let point = movement.position(at: ProcessInfo.processInfo.systemUptime, duration: duration, released: released)
        elapsed = point.time
        let moving = elapsed > 0 && elapsed < duration
        effects?.wind(moving ? point.speed / DeckScan.maximum : 0)
    }

    private func endScan() {
        scan = nil
        effects?.wind(0)
        timer?.invalidate()
        timer = nil
    }

    func reload(prefer: URL? = nil) async {
        let token = UUID()
        reloadID = token
        do {
            let found = try await Task.detached(priority: .userInitiated) { try DeckFiles.list() }.value
            guard reloadID == token else { return }
            files = found
            guard !recording, !waiting else { return }
            let choice = recordings.first(where: { $0.url == prefer }) ?? recordings.first(where: { $0.url == selected }) ?? recordings.first
            if choice?.url != selected || (choice != nil && player == nil) { select(choice) }
        } catch { self.error = error.localizedDescription }
    }

    func select(_ file: DeckFile?) {
        guard !recording, !waiting else { return }
        stop()
        waveform?.cancel()
        trackIndex = 0
        mixing = false
        dirty = false
        mix = DeckMix()
        selected = file?.url
        player = nil
        levels = []
        elapsed = 0
        duration = 0
        guard let url = selected else { return }
        do {
            mix = try DeckMix.read(url)
            let transport = try DeckTransport(mix, url)
            transport.balance(mix, volume: volume)
            player = transport
            duration = transport.duration
            loadWave(url)
        } catch { self.error = "This clip can’t be played. You can still share the file." }
    }

    nonisolated static func samples(_ url: URL, start: Double = 0, timeline: Double? = nil) -> [CGFloat] {
        guard let f = try? AVAudioFile(forReading: url), f.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 1024) else { return [] }
        var values: [CGFloat] = []
        let length = f.length
        for i in 0..<96 {
            if Task.isCancelled { return [] }
            let frame = timeline.map { Int64(($0 * Double(i) / 96 - start) * f.processingFormat.sampleRate) } ?? Int64(i) * length / 96
            guard frame >= 0, frame < length else { values.append(0); continue }
            f.framePosition = frame
            guard (try? f.read(into: buffer, frameCount: 1024)) != nil, let data = buffer.floatChannelData else { break }
            var peak: Float = 0
            for n in 0..<Int(buffer.frameLength) { peak = max(peak, abs(data[0][n])) }
            values.append(CGFloat(min(1, sqrt(peak))))
        }
        return values
    }

    func setLevel(_ value: Int) {
        volume = min(10, max(0, value))
        player?.balance(mix, volume: volume)
        UserDefaults.standard.set(volume, forKey: "voice.playbackLevel")
    }

    func scrub(to time: Double) {
        guard canPlay, let player, time.isFinite else { return }
        elapsed = min(duration, max(0, time))
        if mode == .playing {
            do { try player.start(at: elapsed) }
            catch { stop(); self.error = error.localizedDescription }
        } else if mode == .ready { mode = .paused }
    }

    private func startClock() {
        timer?.invalidate()
        let ticker = Timer(timeInterval: 1.0 / (scan == nil ? 30 : 60), repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(ticker, forMode: .common)
        timer = ticker
    }

    private func tick() {
        if let scan {
            updateScan(scan)
        } else if let recorder {
            guard mode == .recording else { return }
            elapsed = (takeStart ?? 0) + recorder.currentTime
            recorder.updateMeters()
            levels.append(CGFloat(max(0, min(1, (recorder.averagePower(forChannel: 0) + 55) / 55))))
            if levels.count > 96 { levels.removeFirst() }
        } else if let player, mode == .playing {
            elapsed = player.position
            if elapsed >= duration { stop(); sound(.release) }
        }
    }

    private func activatePlayback() throws {
        let session = AVAudioSession.sharedInstance()
        if effects != nil && (session.category == .playback || session.category == .playAndRecord) {
            return
        }
        try session.setCategory(.playback, mode: .default)
        try session.setActive(true)
        ownsSession = true
    }

    private func deactivate() {
        timer?.invalidate()
        timer = nil
        // Return to playback only after the click has rendered. Never tear
        // down the graph in the middle of a new take, seek or playback.
        if effects != nil && AVAudioSession.sharedInstance().category == .playAndRecord {
            restoreOutput?.cancel()
            restoreOutput = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
                guard let self, !self.waiting, !self.recording, self.mode != .playing,
                      self.scan == nil else { return }
                self.effects?.prepare()
            }
        }
        guard ownsSession else { return }
        ownsSession = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func record(haptics: Bool) {
        guard !waiting, !recording, scan == nil else { return }
        let point = armed ? elapsed : nil
        stop()
        mixing = false
        waiting = true
        let token = UUID()
        request = token
        Task {
            let allowed = await AVAudioApplication.requestRecordPermission()
            guard token == request else { return }
            guard allowed else {
                waiting = false
                error = "Allow microphone access for Still in Settings to record a voice note."
                return
            }
            do {
                guard let effects else { throw CocoaError(.fileWriteUnknown) }
                try await effects.prepareForCapture(haptics: haptics)
                guard token == request else { return }
                waiting = false
                let format = DateFormatter()
                format.dateFormat = "yyyy-MM-dd HH.mm.ss"
                let stem = (point == nil ? "Voice " : "Recovered take ") + format.string(from: Date())
                let folder = try DeckFiles.directory()
                var url = folder.appendingPathComponent(stem + ".m4a")
                if FileManager.default.fileExists(atPath: url.path) {
                    url = folder.appendingPathComponent(stem + " " + UUID().uuidString + ".m4a")
                }
                let mic = try AVAudioRecorder(url: url, settings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100.0,
                    AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 96000
                ])
                try startCapture(mic, offset: point)
            } catch {
                guard token == request else { return }
                waiting = false
                deactivate()
                effects?.prepare()
                self.error = "Recording couldn’t start. " + error.localizedDescription
            }
        }
    }

    func startCapture(_ mic: AVAudioRecorder, offset: Double? = nil) throws {
        mic.isMeteringEnabled = true
        mic.delegate = self
        if let offset {
            guard let player, selected != nil, mic.prepareToRecord() else { throw MixError.schedule }
            try player.start(at: offset, microphone: mic)
        } else {
            guard mic.record() else { throw CocoaError(.fileWriteUnknown) }
            player = nil
            selected = nil
            trackIndex = 0
            mix = DeckMix()
            duration = 0
        }
        takeStart = offset
        waveform?.cancel()
        recorder = mic
        elapsed = offset ?? 0
        levels = []
        mode = .recording
        startClock()
    }

    @discardableResult func holdReel() -> UUID? {
        guard mode == .recording, let recorder else { return nil }
        recorder.pause()
        player?.pause()
        elapsed = (takeStart ?? 0) + recorder.currentTime
        timer?.invalidate()
        timer = nil
        let contact = UUID()
        reelContact = contact
        mode = .held
        return contact
    }

    func releaseReel(_ contact: UUID, cancelled: Bool) {
        guard mode == .held, reelContact == contact, let recorder else { return }
        reelContact = nil
        if cancelled { stop(); return }
        do {
            if let player, takeStart != nil { try player.start(at: elapsed, microphone: recorder) }
            else if !recorder.record() { throw MixError.schedule }
        } catch {
            stop()
            self.error = "Recording couldn’t resume. Check the saved take in Recordings."
            return
        }
        mode = .recording
        startClock()
    }

    func toggleReelForAccessibility() {
        if let reelContact { releaseReel(reelContact, cancelled: false) }
        else { holdReel() }
    }

    func play() {
        guard canPlay, let player else { return }
        if mode == .playing {
            elapsed = player.position
            player.pause()
            mode = .paused
            deactivate()
            return
        }
        do {
            try activatePlayback()
            armed = false
            if elapsed >= duration { elapsed = 0 }
            try player.start(at: elapsed)
            mode = .playing
            startClock()
        } catch { deactivate(); self.error = error.localizedDescription }
    }

    func pressStop() {
        // Touch-down and the accessibility action share this idempotent path.
        guard mode != .ready || waiting else { return }
        if mode == .recording { recorder?.pause() }
        if !waiting { effects?.strike(.stop) }
        stop()
    }

    func stop() {
        flushMix()
        armed = false
        if scan != nil { endScan() }
        let wasWaiting = waiting
        reelContact = nil
        request = UUID()
        waiting = false
        let clip = recorder
        recorder = nil
        clip?.stop()
        player?.pause()
        let point = takeStart
        takeStart = nil
        mode = .ready
        elapsed = 0
        deactivate()
        if wasWaiting { effects?.prepare() }
        if let url = clip?.url {
            if let point, let selected {
                do {
                    let updated = try mix.appending(url, at: point, to: selected)
                    select(files.first(where: { $0.url == selected }) ?? DeckFile(url: selected, date: Date()))
                    if player != nil { trackIndex = updated.tracks.count - 1 }
                } catch {
                    self.error = "Earlier tracks are unchanged. Check \(url.lastPathComponent) in Recordings. " + error.localizedDescription
                    Task { await reload(prefer: selected) }
                }
            } else {
                VoiceNoteNaming.shared.enqueue(url)
                Task { await reload(prefer: url) }
            }
        }
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor in
            if self.recorder === recorder { self.stop() }
            if !flag { self.error = "Recording was interrupted. Check the saved clip in Files." }
        }
    }

    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        Task { @MainActor in
            if self.recorder === recorder { self.stop() }
            self.error = "Still couldn’t finish the recording. Check free space and the saved clip."
        }
    }
}
