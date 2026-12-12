import SwiftUI
import LocalAuthentication

@main struct StillApp: App {
    @StateObject private var store: NotebookStore
    @Environment(\.scenePhase) private var phase
    @State private var unlocked = false
    @State private var authentication: LAContext?
    @State private var attemptedAutomaticUnlock = false
    @State private var privacyCover = false
    init() {
        #if DEBUG && targetEnvironment(simulator)
        if let run = FocusedNotebookFixture.runID {
            let fixture = FocusedNotebookFixture.store(for: run)
            if FocusedNotebookFixture.launchPosture != nil {
                _store = StateObject(wrappedValue: NotebookStore(root: fixture.root, seed: false, deferLoading: true))
            } else { _store = StateObject(wrappedValue: fixture) }
            return
        }
        if let root = FocusedReaderFixture.root {
            _store = StateObject(wrappedValue: NotebookStore(root: root.appendingPathComponent("notebooks"), seed: false))
            return
        }
        #endif
        _store = StateObject(wrappedValue: NotebookStore(deferLoading: true))
    }
    @ViewBuilder private var startView: some View {
        #if DEBUG && targetEnvironment(simulator)
        if let run = FocusedNotebookFixture.runID {
            Group {
                if FocusedNotebookFixture.launchPosture != nil || FocusedNotebookFixture.shredderLibrary {
                    NotebookLaunchRoot(store: store)
                } else if FocusedNotebookFixture.closedCover {
                    FocusedClosedCover(store: store)
                } else {
                    LinkedNotebookView(store: store, bookID: run, pageID: nil, reading: false)
                }
            }
            .modifier(NotebookRainScope(open: true))
            .task { await FocusedNotebookFixture.offerFilesForExport() }
        } else if let root = FocusedReaderFixture.root {
            FocusedReaderFixture(root: root)
        } else {
            NotebookLaunchRoot(store: store)
        }
        #else
        NotebookLaunchRoot(store: store)
        #endif
    }
    var body: some Scene {
        WindowGroup {
            ZStack {
                startView
                    .allowsHitTesting(!store.library.preferences.appLock || unlocked)
                    .environment(\.automaticCaptureAllowed, phase == .active && (!store.library.preferences.appLock || unlocked))
                if store.library.preferences.appLock && !unlocked {
                    Palette.paper.ignoresSafeArea()
                    VStack(spacing: 20) {
                        Image(systemName: "book.closed").font(.system(size: 42, weight: .ultraLight))
                        Button("Unlock Still") { authenticate() }.buttonStyle(.borderedProminent).tint(Palette.accent)
                    }
                }
                if privacyCover && store.library.preferences.appLock { Palette.paper.ignoresSafeArea().overlay(Text("Still").font(.system(size: 42, design: .serif))) }
            }
            .tint(Palette.accent)
            .preferredColorScheme(.light)
            .task { await store.loadForLaunch(); VoiceNoteNaming.shared.resume() }
            .onChange(of: !store.isLoading && phase == .active && store.library.preferences.appLock && !unlocked,
                      initial: true) { _, requiresUnlock in
                if requiresUnlock && !attemptedAutomaticUnlock {
                    attemptedAutomaticUnlock = true
                    authenticate()
                }
            }
            .onChange(of: phase) { _, value in
                if value == .active { VoiceNoteNaming.shared.resume() }
                privacyCover = value != .active
                if value == .background {
                    authentication?.invalidate()
                    authentication = nil
                    attemptedAutomaticUnlock = false
                    store.saveNow()
                    unlocked = false
                }
            }
            .onChange(of: store.library.preferences.appLock) { _, enabled in
                if enabled { unlocked = false } else { attemptedAutomaticUnlock = false }
            }
            .alert("Library", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
                Button("OK") { store.error = nil }
            } message: { Text(store.error ?? "") }
        }
    }
    private func authenticate() {
        guard authentication == nil else { return }
        let context = LAContext()
        authentication = context
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Open your private notebooks") { success, _ in
            DispatchQueue.main.async {
                guard authentication === context else { return }
                authentication = nil
                unlocked = success
            }
        }
    }
}

/// Decide the initial surface as soon as both the saved library and first posture are available.
/// Later folds belong to the visible library or editor, which can defer navigation during writing.
private struct NotebookLaunchRoot: View {
    private enum Surface { case waiting, library, cover }
    @ObservedObject var store: NotebookStore
    @Environment(\.automaticCaptureAllowed) private var allowed
    @State private var surface: Surface = .waiting
    @State private var posture: NotebookFoldIntent.Status?
    @AppStorage("still.launch.lastHingeClosed") private var lastHingeClosed = false
    @State private var pendingBackups: [URL] = []
    @State private var pendingBookFiles: [URL] = []

    @State private var hingeGraceElapsed = false

    private struct RoutingInput: Equatable {
        let ready: Bool
        let posture: NotebookFoldIntent.Status?
        let fallback: Bool
    }
    private var routingInput: RoutingInput {
        RoutingInput(ready: allowed && !store.isLoading, posture: posture, fallback: hingeGraceElapsed)
    }

    var body: some View {
        ZStack {
            switch surface {
            case .waiting, .library:
                if surface == .waiting && (posture == .closed || (posture == nil && lastHingeClosed)) {
                    Palette.desk.ignoresSafeArea()
                } else {
                    LibraryView(store: store, pendingBookFiles: $pendingBookFiles, pendingBackups: $pendingBackups, initialPosture: posture,
                                didChooseStickyNotes: { if surface == .waiting { surface = .library } })
                        .allowsHitTesting(!store.isLoading)
                        .environment(\.automaticCaptureAllowed, surface == .library && allowed)
                }
            case .cover:
                ClosedStickyStack(store: store, returnsOnUnfold: false, closeToLibrary: { surface = .library }, initialPosture: posture)
                    .modifier(NotebookRainScope(open: true))
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("launch-closed-cover")
            }
        }
        .modifier(NotebookHingeObserver { status, _ in
            if status != .unavailable, lastHingeClosed != (status == .closed) { lastHingeClosed = status == .closed }
            if posture != status && (status != .unavailable || posture == nil) { posture = status }
        })
        .task {
            // This fallback runs concurrently with the file read. It never gates shelf taps.
            guard posture == nil else { return }
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            hingeGraceElapsed = true
        }
        .onChange(of: routingInput, initial: true) { _, _ in resolveSurface() }
        .onOpenURL { url in
            guard url.isFileURL else { return }
            if url.pathExtension.lowercased() == "stillbackup" {
                if !pendingBackups.contains(url) { pendingBackups.append(url) }
            } else if BookFormat.accepts(url) {
                if !pendingBookFiles.contains(url) { pendingBookFiles.append(url) }
            } else { return }
            resolveSurface()
        }
    }

    private func resolveSurface() {
        guard allowed, !store.isLoading else { return }
        if !pendingBookFiles.isEmpty || !pendingBackups.isEmpty {
            if surface == .cover { store.flushNavigationEdits() }
            if surface != .library { surface = .library }
            return
        }
        guard surface == .waiting, posture != nil || hingeGraceElapsed else { return }
        if posture == .closed, store.error == nil {
            do {
                _ = try store.resumeClosedCapture()
                surface = .cover
            } catch {
                store.error = error.localizedDescription
                surface = .library
            }
        } else {
            surface = .library
        }
    }
}
