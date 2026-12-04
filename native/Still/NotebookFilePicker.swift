import SwiftUI
import UniformTypeIdentifiers
import UIKit

enum NotebookImportKind: String, Identifiable {
    case document, backup, libraryFolder, books
    var id: Self { self }
}

/// Give each request its own controller. Folder selection and file selection
/// are different UIDocumentPicker modes and cannot be switched after creation.
private struct NotebookFilePicker: UIViewControllerRepresentable {
    let kind: NotebookImportKind
    var multiple = false
    let finished: ([URL]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(finished: finished) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let types: [UTType] = kind == .libraryFolder ? [.folder] : [.data]
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: kind == .backup || kind == .books)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = multiple
        picker.shouldShowFileExtensions = true
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--focused-backup-picker") {
            picker.directoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        }
        #endif
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let finished: ([URL]) -> Void
        init(finished: @escaping ([URL]) -> Void) { self.finished = finished }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            finished(urls)
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finished([]) }
    }
}

struct NotebookImportSheet: ViewModifier {
    @Binding var kind: NotebookImportKind?
    let selected: (NotebookImportKind, [URL]) -> Void
    @State private var pending: (NotebookImportKind, [URL])?

    func body(content: Content) -> some View {
        content.sheet(item: $kind, onDismiss: {
            guard let request = pending else { return }
            pending = nil
            selected(request.0, request.1)
        }) { request in
            if request == .backup || request == .books {
                StillImportFiles(kind: request) { urls in finish(request, urls) }
            } else {
                NotebookFilePicker(kind: request) { urls in finish(request, urls) }.ignoresSafeArea()
            }
        }
    }

    private func finish(_ request: NotebookImportKind, _ urls: [URL]) {
        pending = urls.isEmpty ? nil : (request, urls)
        kind = nil
    }
}

/// Files copied into Still's Documents folder are readable without a provider session.
private struct StillImportFiles: View {
    let kind: NotebookImportKind
    let finished: ([URL]) -> Void
    @Environment(\.scenePhase) private var phase
    @State private var localFiles: [URL] = []
    @State private var listError: String?
    @State private var browser: Browser?
    @State private var selection: [URL] = []

    private enum Browser: Int, Identifiable {
        case single, multiple
        var id: Self { self }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button("Browse Files", systemImage: "folder") { browser = .single }
                    if kind == .books {
                        Button("Select multiple books", systemImage: "checklist") { browser = .multiple }
                    }
                }
                Section {
                    ForEach(localFiles, id: \.self) { file in
                        Button { finished([file]) } label: {
                            Label(file.lastPathComponent, systemImage: "doc")
                        }.accessibilityIdentifier("local-import-" + file.lastPathComponent)
                    }
                    if let listError { Text(listError) }
                } header: { Text("On My iPhone › Still") } footer: {
                    Text("In Files, copy a file to On My iPhone › Still. It will appear here.")
                }
            }
            .navigationTitle(kind == .books ? "Add books" : "Restore notebook backup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { finished([]) } } }
            .task(id: phase) { if phase == .active { reload() } }
            .refreshable { reload() }
            .sheet(item: $browser, onDismiss: {
                if !selection.isEmpty { let urls = selection; selection = []; finished(urls) }
            }) { choice in
                NotebookFilePicker(kind: kind, multiple: choice == .multiple) { urls in
                    selection = urls
                    browser = nil
                }.ignoresSafeArea()
            }
        }
    }

    private func reload() {
        do {
            let manager = FileManager.default
            let root = try manager.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let files = try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isRegularFileKey], options: .skipsHiddenFiles)
            localFiles = files.filter { url in
                let matches = kind == .books ? BookFormat.accepts(url) : ["stillbackup", "json"].contains(url.pathExtension.lowercased())
                return matches && (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            listError = nil
        } catch { listError = error.localizedDescription }
    }
}
