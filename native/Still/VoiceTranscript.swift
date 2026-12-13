import AVFoundation
import Speech
import SwiftUI

struct TranscriptPlacement: Equatable {
    let sourcePageID: UUID
    let text: String

    func block(at point: CGPoint, canvas: CGSize) -> PageTextBlock {
        let width = canvas.width * 0.72
        let height = canvas.height * 0.78
        let x = max(0, min(canvas.width - width, point.x * canvas.width))
        let y = max(0, min(canvas.height - height, point.y * canvas.height))
        var block = PageTextBlock(text: text, fitting: CGRect(x: x, y: y, width: width, height: height))
        block.fontSize = min(block.fontSize, canvas.width * 0.029)
        block.edit(text)
        block.center.y = min(canvas.height - block.size.height / 2, point.y * canvas.height + block.size.height / 2)
        return block
    }
}

struct VoiceTranscript: View {
    let haptics: Bool
    let place: (String) -> Void
    @State private var clips: [DeckFile] = []
    @State private var clip: DeckFile?
    @State private var text = ""
    @State private var issue: String?
    @State private var busy = false
    @State private var loading = true
    @State private var operation: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var language = Locale.current.identifier
    @State private var options: [Locale] = []
    @State private var showRecorder = false
    @State private var closed = false
    @State private var filterPauses = true
    @State private var confirmRetry = false

    var body: some View {
        List {
            if let clip {
                Section {
                    Text(clip.name).font(.headline)
                    if busy {
                        ProgressView("Transcribing on this device…")
                        Button("Cancel transcription") { cancel(); self.clip = nil; text = "" }
                    } else {
                        TextEditor(text: $text).frame(minHeight: 168).accessibilityLabel("Transcript")
                        if filterPauses {
                            Button("Retry with full recording") {
                                if text.isEmpty { filterPauses = false; begin(clip) }
                                else { confirmRetry = true }
                            }
                            .confirmationDialog("Replace the current draft with a new transcript?", isPresented: $confirmRetry, titleVisibility: .visible) {
                                Button("Retry") { filterPauses = false; begin(clip) }
                            }
                        }
                        Button("Place on page", systemImage: "text.badge.plus") {
                            place(text.trimmingCharacters(in: .whitespacesAndNewlines))
                        }.disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Button("Choose another recording") { self.clip = nil; text = ""; issue = nil }
                    }
                } footer: {
                    Text("Review the words or trim to an excerpt before placing. The recording stays in Recordings.")
                }
            } else {
                Section {
                    Button("Record a voice note", systemImage: "mic") { showRecorder = true }
                    Toggle("Skip long pauses", isOn: $filterPauses)
                    if !options.isEmpty {
                        Picker("Spoken language", selection: $language) {
                            ForEach(options, id: \.identifier) { locale in
                                Text(Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier).tag(locale.identifier)
                            }
                        }
                    }
                } footer: {
                    Text("Speech is processed on this device. The first use of a language may download a speech model.")
                }
                Section("Select a recording") {
                    if loading { ProgressView() }
                    else if clips.isEmpty { Text("No recordings yet").foregroundStyle(.secondary) }
                    ForEach(clips) { item in
                        Button(item.name, systemImage: "waveform") { begin(item) }
                    }
                }
            }
            if let issue { Text(issue).foregroundStyle(.secondary) }
        }
        .task {
            await refresh()
            if #available(iOS 26, *), SpeechTranscriber.isAvailable {
                let available = await SpeechTranscriber.supportedLocales
                let preferred = await SpeechTranscriber.supportedLocale(equivalentTo: .current)
                options = available.sorted { $0.identifier < $1.identifier }
                if let first = preferred ?? options.first { language = first.identifier }
            }
        }
        .modifier(NotebookHingeObserver { status, _ in if status != .unavailable { closed = status == .closed } })
        .fullScreenCover(isPresented: $showRecorder, onDismiss: { Task { await refresh() } }) {
            VoiceNotes(initiallyClosed: closed, haptics: haptics)
        }
        .onReceive(NotificationCenter.default.publisher(for: VoiceNoteNaming.changed)) { _ in Task { await refresh() } }
        .onDisappear { cancel() }
    }

    private func refresh() async {
        defer { loading = false }
        do { clips = try await Task.detached { try DeckFiles.list().filter(\.audio) }.value }
        catch { issue = error.localizedDescription }
    }

    private func cancel() {
        generation = UUID()
        operation?.cancel()
        operation = nil
        busy = false
    }

    private func begin(_ item: DeckFile) {
        guard #available(iOS 26, *), SpeechTranscriber.isAvailable else {
            issue = "On-device transcription requires a supported device running iOS 26 or later."
            return
        }
        cancel()
        let id = generation
        clip = item
        issue = nil
        text = ""
        busy = true
        operation = Task {
            defer { if generation == id { busy = false } }
            do {
                guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: language)) else {
                    if generation == id { issue = "Choose a supported spoken language." }
                    return
                }
                let source = try await DeckMix.snapshot(item.url)
                defer { if source != item.url { try? FileManager.default.removeItem(at: source) } }
                let words = try await LocalTranscript.recognize(url: source, locale: locale, filter: filterPauses)
                guard !Task.isCancelled, generation == id else { return }
                if words.isEmpty { issue = "No speech detected. Check the recording and spoken language." }
                text = words
            } catch {
                if !Task.isCancelled, generation == id { issue = "Couldn’t transcribe this recording. " + error.localizedDescription }
            }
        }
    }
}

@available(iOS 26, *)
enum LocalTranscript {
    static func recognize(url: URL, locale: Locale, filter: Bool) async throws -> String {
        try Task.checkCancellation()
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let source: URL? = filter ? try VoiceActivity.prepare(url, temporary: temporary) : url
        guard let input = source else { return "" }
        let speech = SpeechTranscriber(locale: locale, preset: .transcription)
        // Gate the decoder on detected speech. Audio on disk is never shortened.
        let modules: [any SpeechModule] = [SpeechDetector(), speech]
        if let request = try await AssetInventory.assetInstallationRequest(supporting: modules) {
            try await request.downloadAndInstall()
        }
        try Task.checkCancellation()
        let analyzer = SpeechAnalyzer(modules: modules)
        let file = try AVAudioFile(forReading: input)
        return try await withTaskCancellationHandler {
            do {
                try await analyzer.start(inputAudioFile: file, finishAfterFile: true)
                var pieces: [String] = []
                var lastRange: CMTimeRange?
                for try await result in speech.results {
                    try Task.checkCancellation()
                    guard result.isFinal else { continue }
                    let words = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !words.isEmpty else { continue }
                    // Dedupe re-deliveries only. Repeated words at later times are intentional.
                    if let lastRange, lastRange.start == result.range.start, lastRange.duration == result.range.duration, pieces.last == words { continue }
                    pieces.append(words)
                    lastRange = result.range
                }
                return pieces.joined(separator: " ")
            } catch {
                await analyzer.cancelAndFinishNow()
                throw error
            }
        } onCancel: { Task { await analyzer.cancelAndFinishNow() } }
    }
}
