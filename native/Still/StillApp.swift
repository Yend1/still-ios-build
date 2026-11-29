import SwiftUI
import LocalAuthentication

@main struct StillApp: App {
    @StateObject private var store: NotebookStore
    @Environment(\.scenePhase) private var phase
    @State private var unlocked = false
    @State private var privacyCover = false
    init() {
        _store = StateObject(wrappedValue: NotebookStore())
    }
    var body: some Scene {
        WindowGroup {
            ZStack {
                LibraryView(store: store)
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
