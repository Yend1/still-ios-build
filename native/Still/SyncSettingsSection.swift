import SwiftUI
import UniformTypeIdentifiers

struct SyncSettingsSection: View {
    @ObservedObject var controller: NotebookSyncController
    @State private var pickingFolder = false
    @State private var creatingFolder = false
    @State private var confirmingDisconnect = false

    var body: some View {
        Section("Sync notebooks") {
            if let connection = controller.connection {
                Label(connection.name, systemImage: "folder")
                if let date = connection.lastSynced {
                    Text("Last synced \(date.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button("Sync now", systemImage: "arrow.triangle.2.circlepath") { controller.syncNow() }
                    .disabled(controller.isBusy).accessibilityIdentifier("sync-now")
                Button("Choose folder again", systemImage: "folder") { pick(creating: false) }
                    .disabled(controller.isBusy)
                Button("Disconnect", role: .destructive) { confirmingDisconnect = true }
                    .disabled(controller.isBusy)
            } else {
                Button("Create a sync folder", systemImage: "folder.badge.plus") { pick(creating: true) }
                    .disabled(controller.isBusy).accessibilityIdentifier("sync-create-folder")
                Button("Connect an existing folder", systemImage: "folder") { pick(creating: false) }
                    .disabled(controller.isBusy).accessibilityIdentifier("sync-connect-folder")
            }
            if controller.isBusy {
                HStack { ProgressView(); Text(controller.status).font(.subheadline) }
                Button("Stop sync", role: .cancel) { controller.cancel() }
            } else {
                Text(controller.status).font(.caption).foregroundStyle(.secondary)
            }
            Text("Choose a folder available on your devices through Files. Sync copies your notebooks and original imported files there. Anyone with access to that folder can read those copies. Local notes stay available offline.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            do { if let url = try result.get().first { controller.connect(url, creating: creatingFolder) } }
            catch { controller.error = error.localizedDescription }
        }
        .confirmationDialog("Disconnect this folder?", isPresented: $confirmingDisconnect, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) { controller.disconnect() }
        } message: { Text("Your local notebooks and files in the folder will stay intact. You can reconnect the same folder later.") }
        .alert("Sync needs attention", isPresented: Binding(get: { controller.error != nil }, set: { if !$0 { controller.error = nil } })) {
            Button("OK") { controller.error = nil }
        } message: { Text(controller.error ?? "") }
    }
    private func pick(creating: Bool) { creatingFolder = creating; pickingFolder = true }
}
