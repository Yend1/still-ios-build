import SwiftUI
import LocalAuthentication

struct SettingsView: View {
    @ObservedObject var store: NotebookStore
    @Environment(\.dismiss) private var dismiss
    @State private var share: SharedFile?
    @State private var exportingBackup = false
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Text("Settings").font(.system(size: 24,design: .serif))
                    Spacer()
                    Button("Done") { dismiss() }.fontWeight(.semibold).accessibilityIdentifier("settings-done")
                }.padding(.horizontal,24).padding(.vertical,16).background(Palette.paper)
            Form {
                Section("Writing") {
                    NavigationLink("Pen thickness presets") { PenThicknessSettings(store: store) }
                        .accessibilityIdentifier("pen-thickness-settings")
                    Toggle("Left-handed toolbar", isOn: binding(\.leftHanded))
                    Toggle("Warm paper", isOn: binding(\.warmPaper))
                    Toggle("Page curl animation", isOn: binding(\.pageCurl))
                    Toggle("Gentle haptics", isOn: binding(\.haptics))
                }
                PaperDisplaySettingsSection()
                Section("Privacy") {
                    Toggle("Require device authentication", isOn: Binding(get: { store.library.preferences.appLock }, set: { value in
                        if value {
                            let context = LAContext(); var error: NSError?
                            if context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) { store.library.preferences.appLock = true; store.scheduleSave() }
                            else { store.error = "Set a device passcode in iOS Settings before enabling the notebook lock." }
                        } else { store.library.preferences.appLock = false; store.scheduleSave() }
                    }))
                    Text("Notebooks are stored on this device. Export or sync to make a copy.").font(.caption).foregroundStyle(.secondary)
                }
                Section("Backups") {
                    Button("Export notebook backup", systemImage: "externaldrive") {
                        exportingBackup = true
                        Task {
                            defer { exportingBackup = false }
                            do { share = SharedFile(url: try await store.exportBackup()) }
                            catch { store.error = error.localizedDescription }
                        }
                    }
                    .disabled(exportingBackup)
                    if exportingBackup { ProgressView("Preparing backup…") }
                    Text("Restore notebooks and their original reMarkable files from the library’s import menu. For books and reading annotations, use Back up books in Books.").font(.caption).foregroundStyle(.secondary)
                }
                SyncSettingsSection(controller: store.syncController)
                Section("About") {
                    if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                       let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
                        LabeledContent("Version") {
                            Text(verbatim: "\(version) (Build \(build))")
                        }
                    }
                }
            }.accessibilityIdentifier("settings-form")
            }.toolbar(.hidden, for: .navigationBar)
                .sheet(item: $share) { ActivitySheet(items: [$0.url]) }
                .modifier(SyncReviewPresentation(controller: store.syncController))
        }
    }
    private func binding(_ path: WritableKeyPath<Preferences, Bool>) -> Binding<Bool> {
        Binding(get: { store.library.preferences[keyPath: path] }, set: { store.library.preferences[keyPath: path] = $0; store.scheduleSave() })
    }
}
