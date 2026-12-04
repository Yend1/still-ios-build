import SwiftUI
import UniformTypeIdentifiers
import UIKit

enum NotebookImportKind: String, Identifiable {
    case document, backup, libraryFolder
    var id: Self { self }
}

/// Give each request its own controller. Folder selection and file selection
/// are different UIDocumentPicker modes and cannot be switched after creation.
private struct NotebookFilePicker: UIViewControllerRepresentable {
    let kind: NotebookImportKind
    let finished: (URL?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(finished: finished) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let types: [UTType] = kind == .libraryFolder ? [.folder] : [.item]
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: false)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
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
        let finished: (URL?) -> Void
        init(finished: @escaping (URL?) -> Void) { self.finished = finished }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            finished(urls.first)
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finished(nil) }
    }
}

struct NotebookImportSheet: ViewModifier {
    @Binding var kind: NotebookImportKind?
    let selected: (NotebookImportKind, URL) -> Void
    @State private var pending: (NotebookImportKind, URL)?

    func body(content: Content) -> some View {
        content.sheet(item: $kind, onDismiss: {
            guard let request = pending else { return }
            pending = nil
            selected(request.0, request.1)
        }) { request in
            NotebookFilePicker(kind: request) { url in
                pending = url.map { (request, $0) }
                kind = nil
            }.ignoresSafeArea()
        }
    }
}
