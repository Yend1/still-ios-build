import SwiftUI
import LocalAuthentication
import UniformTypeIdentifiers

extension UTType {
    static let notebookBackup = UTType(exportedAs: "com.personal.still.notebook-backup", conformingTo: .json)
}

struct SettingsView: View {
    @ObservedObject var store: NotebookStore
    @Environment(\.dismiss) private var dismiss
    @AppStorage(FountainPlayback.setting) private var fountainSound = false
    @AppStorage(FountainVolume.key) private var fountainVolume = FountainVolume.defaultTarget
    @State private var aligningPencil = false
    @State private var share: SharedFile?
    @State private var exportingBackup = false
    @State private var importKind: NotebookImportKind?
    @State private var restoringBackup = false
    @State private var restoreMessage: String?
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Text("Settings").font(.system(size: 24,design: .serif))
                    Spacer()
                    Button("Done") { dismiss() }.fontWeight(.semibold).accessibilityIdentifier("settings-done").disabled(restoringBackup)
                }.padding(.horizontal,24).padding(.vertical,16).background(Palette.paper)
            Form {
                Section("Writing") {
                    NavigationLink("Pen thickness presets") { PenThicknessSettings(store: store) }
                        .accessibilityIdentifier("pen-thickness-settings")
                    Button("Pencil alignment") { aligningPencil = true }
                        .fullScreenCover(isPresented: $aligningPencil) { PencilAlignmentView() }
                    Toggle("Left-handed toolbar", isOn: binding(\.leftHanded))
                    Toggle("Warm paper", isOn: binding(\.warmPaper))
                    Toggle("Page curl animation", isOn: binding(\.pageCurl))
                    Toggle("Gentle haptics", isOn: binding(\.haptics))
                }
                Section("Experimental") {
                    Toggle("Fountain pen sound", isOn: $fountainSound)
                    if fountainSound {
                        VStack(alignment: .leading) {
                            LabeledContent("Pen volume") { Text(fountainVolume, format: .percent) }
                            Slider(value: $fountainVolume, in: 0...1, step: 0.05)
                                .accessibilityLabel("Pen volume")
                                .onChange(of: fountainVolume) { _, _ in FountainPlayback.shared.calibrateVolume() }
                        }
                        Button("Preview pen stroke", systemImage: "speaker.wave.2") {
                            FountainPlayback.shared.preview()
                        }
                        .onDisappear { FountainPlayback.shared.cancelPreview() }
                    }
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
                    Button("Restore notebook backup", systemImage: "externaldrive.badge.plus") {
                        importKind = .backup
                    }
                    if restoringBackup { ProgressView("Restoring notebooks…") }
                    Text("Restoring adds copies of the notebooks in the backup. For books and reading annotations, use Back up books in Books.").font(.caption).foregroundStyle(.secondary)
                }
                .disabled(restoringBackup || exportingBackup || store.isLoading)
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
                .interactiveDismissDisabled(restoringBackup)
                .modifier(NotebookImportSheet(kind: $importKind) { _, urls in
                    guard let url = urls.first else { return }
                    guard ["stillbackup", "json"].contains(url.pathExtension.lowercased()) else {
                        restoreMessage = "Choose a .stillbackup file or a Still backup saved as .json."
                        return
                    }
                    restoringBackup = true
                    Task {
                        defer { restoringBackup = false }
                        do {
                            let count = try await store.restoreNotebookBackup(from: url)
                            restoreMessage = "Added \(count) notebook(s) to the library."
                        } catch { restoreMessage = error.localizedDescription }
                    }
                })
                .alert("Notebook restore", isPresented: Binding(get: { restoreMessage != nil }, set: { if !$0 { restoreMessage = nil } })) {
                    Button("Done") { restoreMessage = nil }
                } message: { Text(restoreMessage ?? "") }
                .sheet(item: $share) { ActivitySheet(items: [$0.url]) }
                .modifier(SyncReviewPresentation(controller: store.syncController))
        }
    }
    private func binding(_ path: WritableKeyPath<Preferences, Bool>) -> Binding<Bool> {
        Binding(get: { store.library.preferences[keyPath: path] }, set: { store.library.preferences[keyPath: path] = $0; store.scheduleSave() })
    }
}
