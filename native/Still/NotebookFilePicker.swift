import SwiftUI
import UniformTypeIdentifiers
import UIKit

enum NotebookImportKind: String, Identifiable {
    case document, backup, books, files
    var id: Self { self }
}

/// UIKit owns the Files presentation and reports its result directly to the import sheet.
private struct ImportPanel: UIViewControllerRepresentable {
    let kind: NotebookImportKind
    let finished: ([URL]) -> Void

    func makeUIViewController(context: Context) -> Controller {
        Controller(kind: kind, finished: finished)
    }

    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
        let kind: NotebookImportKind
        private var finished: (([URL]) -> Void)?
        private var openedDocumentPicker = false

        init(kind: NotebookImportKind, finished: @escaping ([URL]) -> Void) {
            self.kind = kind
            self.finished = finished
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .systemBackground
            guard kind != .document && kind != .files else { return }
            let list = StillImportFiles(kind: kind, browse: { [weak self] multiple in
                self?.browse(multiple: multiple)
            }, finished: { [weak self] urls in self?.finish(urls) })
            let host = UIHostingController(rootView: list)
            addChild(host)
            host.view.frame = view.bounds
            host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(host.view)
            host.didMove(toParent: self)
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            if (kind == .document || kind == .files) && !openedDocumentPicker {
                openedDocumentPicker = true
                browse(multiple: kind == .files)
            }
        }

        private func browse(multiple: Bool) {
            guard presentedViewController == nil, finished != nil else { return }
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: kind != .document)
            picker.allowsMultipleSelection = multiple
            picker.shouldShowFileExtensions = true
            picker.delegate = self
            present(picker, animated: true)
            picker.presentationController?.delegate = self
        }

        private func finish(_ urls: [URL]) {
            let deliver = finished
            finished = nil
            deliver?(urls)
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            // Capture the URLs in the delegate call. Files can already be dismissing itself.
            guard let selected = finished else { return }
            finished = nil
            let deliver = { selected(urls) }
            if controller.isBeingDismissed, let transition = controller.transitionCoordinator,
               transition.animate(alongsideTransition: nil, completion: { _ in deliver() }) {
                return
            }
            if controller.presentingViewController != nil {
                controller.dismiss(animated: true, completion: deliver)
            } else {
                deliver()
            }
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            if kind == .document || kind == .files { finish([]) }
        }

        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            if kind == .document || kind == .files { finish([]) }
        }
    }
}

struct NotebookImportSheet: ViewModifier {
    @Binding var kind: NotebookImportKind?
    let selected: (NotebookImportKind, [URL]) -> Void
    @State private var delivery = Delivery()

    // Keep the selection independent of SwiftUI render timing while the panel closes.
    private final class Delivery {
        var action: (() -> Void)?
        func drain() {
            let deliver = action
            action = nil
            deliver?()
        }
    }

    func body(content: Content) -> some View {
        content.sheet(item: $kind, onDismiss: { delivery.drain() }) { request in
            ImportPanel(kind: request) { urls in
                if !urls.isEmpty {
                    delivery.action = { selected(request, urls) }
                }
                kind = nil
            }
            .ignoresSafeArea()
        }
    }
}

/// Files copied into Still's Documents folder are readable without a provider session.
private struct StillImportFiles: View {
    let kind: NotebookImportKind
    let browse: (Bool) -> Void
    let finished: ([URL]) -> Void
    @Environment(\.scenePhase) private var phase
    @State private var localFiles: [URL] = []
    @State private var listError: String?
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button("Browse Files", systemImage: "folder") { browse(false) }
                    if kind == .books {
                        Button("Select multiple books", systemImage: "checklist") { browse(true) }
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
            .onAppear { reload() }
            .onChange(of: phase) { _, phase in if phase == .active { reload() } }
            .refreshable { reload() }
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
