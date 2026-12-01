import SwiftUI
import LocalAuthentication

@main struct StillApp: App {
    @StateObject private var store: NotebookStore
    @Environment(\.scenePhase) private var phase
    @State private var unlocked = false
    @State private var privacyCover = false
    init() {
        #if DEBUG && targetEnvironment(simulator)
        if let run = FocusedNotebookFixture.runID {
            _store = StateObject(wrappedValue: FocusedNotebookFixture.store(for: run))
            return
        }
        if let root = FocusedReaderFixture.root {
            _store = StateObject(wrappedValue: NotebookStore(root: root.appendingPathComponent("notebooks"), seed: false))
            return
        }
        #endif
        _store = StateObject(wrappedValue: NotebookStore())
    }
    @ViewBuilder private var startView: some View {
        #if DEBUG && targetEnvironment(simulator)
        if let run = FocusedNotebookFixture.runID {
            Group {
                if FocusedNotebookFixture.closedCover {
                    FocusedClosedCover(store: store)
                } else if FocusedNotebookFixture.shredderLibrary {
                    LibraryView(store: store)
                } else {
                    LinkedNotebookView(store: store, bookID: run, pageID: nil, reading: false)
                }
            }
            .modifier(NotebookRainScope(open: true))
        } else if let root = FocusedReaderFixture.root {
            FocusedReaderFixture(root: root)
        } else {
            LibraryView(store: store)
        }
        #else
        LibraryView(store: store)
        #endif
    }
    var body: some Scene {
        WindowGroup {
            ZStack {
                startView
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
            .onChange(of: phase) { _, value in
                privacyCover = value != .active
                if value == .background { store.saveNow(); unlocked = false }
                if value == .active && store.library.preferences.appLock && !unlocked { authenticate() }
            }
            .onChange(of: store.library.preferences.appLock) { _, enabled in
                if enabled { unlocked = false; authenticate() }
            }
            .alert("Library", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
                Button("OK") { store.error = nil }
            } message: { Text(store.error ?? "") }
        }
    }
    private func authenticate() {
        let context = LAContext()
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Open your private notebooks") { success, _ in
            DispatchQueue.main.async { unlocked = success }
        }
    }
}
