import Foundation
import CryptoKit
import PDFKit
import SwiftUI

extension RecoveryArchiveIndex {
    func readRequest(at url: URL) throws -> RemarkableImportRequest {
        try Task.checkCancellation()
        // Each PDF document and rendering context belongs to this synchronous read.
        // Only the validated package values cross back to the notebook store.
        return try autoreleasepool { try RemarkableImportRequest.read(url) }
    }
}

/// An unchanged notebook archive and tablet-rendered PDF, with inspectable source
/// metadata. Optional translated handwriting is reviewed separately from originals.
struct RemarkablePackage: Decodable {
    struct Document: Decodable { var id: String; var name: String; var folderPath: [String] }
    struct File: Decodable { var name: String; var byteCount: Int; var sha256: String; var data: Data }
    struct SourceIdentity: Equatable {
        let version: Int
        let documentID: String
        let name: String
        let folderPath: [String]
        let originalHashes: [String: String]
    }
    var format: String
    var version: Int
    var document: Document
    var files: [String: File]
    var displayReferencePDF: File? { files[version == 2 ? "recoveredReferencePDF" : "referencePDF"] }
    var sourceIdentity: SourceIdentity {
        SourceIdentity(version: version, documentID: document.id, name: document.name,
                       folderPath: document.folderPath,
                       originalHashes: files.filter { $0.key != "inspection" }.mapValues(\.sha256))
    }

    static func decode(_ data: Data) throws -> RemarkablePackage {
        guard data.count <= 100 * 1024 * 1024 else { throw RemarkableImportError.tooLarge }
        let value = try JSONDecoder().decode(Self.self, from: data)
        let originalRoles = Set(["native", "referencePDF", "inspection", "preservation", "captureRecord"])
        let expectedRoles = value.version == 2 ? originalRoles.union(["recoveredReferencePDF","referenceRecovery"]) : originalRoles
        guard value.format == "still.remarkable-preservation", [1,2].contains(value.version),
              UUID(uuidString: value.document.id) != nil,
              value.document.folderPath.count <= 100,
              Set(value.files.keys) == expectedRoles else {
            throw RemarkableImportError.invalid
        }
        for file in value.files.values {
            try Task.checkCancellation()
            let hash = SHA256.hash(data: file.data).map { String(format: "%02x", $0) }.joined()
            guard file.byteCount == file.data.count, file.sha256 == hash else { throw RemarkableImportError.checksum }
        }
        guard value.files["native"]?.data.starts(with: [0x50, 0x4b, 0x03, 0x04]) == true else {
            throw RemarkableImportError.invalid
        }
        _ = try value.sourceFolders()
        return value
    }

    private struct CaptureRecord: Decodable {
        struct CapturedDocument: Decodable { var id: UUID; var name: String; var folder_path: [String] }
        struct Item: Decodable {
            var id: UUID; var name: String; var parent: String; var folder_path: [String]; var type: String
        }
        var schema: Int
        var document: CapturedDocument
        var inventory_record: Item
        var folder_ancestors: [Item]
    }

    func sourceFolders() throws -> [NotebookFolder] {
        guard let data = files["captureRecord"]?.data, let documentID = UUID(uuidString: document.id) else { throw RemarkableImportError.invalid }
        let capture = try JSONDecoder().decode(CaptureRecord.self, from: data)
        let item = capture.inventory_record
        guard capture.schema == 1, capture.document.id == documentID, item.id == documentID,
              capture.document.name == document.name, item.name == document.name,
              capture.document.folder_path == document.folderPath, item.folder_path == document.folderPath,
              item.type == "DocumentType", capture.folder_ancestors.count == document.folderPath.count else { throw FolderError.invalid }
        var result: [NotebookFolder] = [], sourceParent: UUID?, seen: Set<UUID> = [documentID]
        func parentMatches(_ text: String, _ parent: UUID?) -> Bool {
            if let parent { return UUID(uuidString: text) == parent }
            return text.isEmpty
        }
        for (index, record) in capture.folder_ancestors.enumerated() {
            guard record.type == "CollectionType", seen.insert(record.id).inserted,
                  record.name == document.folderPath[index],
                  record.folder_path == Array(document.folderPath.prefix(index)),
                  parentMatches(record.parent, sourceParent) else { throw FolderError.invalid }
            result.append(NotebookFolder(name: record.name, parentID: result.last?.id, remarkableID: record.id))
            sourceParent = record.id
        }
        guard parentMatches(item.parent, sourceParent) else { throw FolderError.invalid }
        return result
    }
}

struct RemarkablePreservationReport: Decodable {
    struct Layer: Decodable { var id: String?; var name: String; var visible: Bool; var visible_through_ancestors: Bool; var path: [String]? = nil }
    struct Settings: Decodable { var paper_size: [Double]?; var template_visible: Bool? }
    struct Scene: Decodable { var parser_status: String; var groups_in_scene_order: [Layer]; var page_settings: Settings? }
    struct Template: Decodable { var reference: String?; var artwork_verified: Bool }
    struct Page: Decodable { var number: Int; var id: String; var template: Template; var ink: [Scene] }
    var schema: Int
    var pages: [Page]
    var issues: [String]
    var native_page_count: Int?
    var reference_pdf_page_count: Int?
    var reference_pdf_structure_passed: Bool? = nil
    var recovered_reference_pdf_page_count: Int? = nil
}

struct RemarkableImportRequest: Identifiable {
    var id = UUID()
    let package: RemarkablePackage
    let report: RemarkablePreservationReport
    let backup: PortableBackup
    let editableCandidate: RemarkableEditableCandidate?
    let highlighterCandidate: RemarkableHighlighterCandidate?
    var referenceCandidate: RemarkableReferenceCandidate? = nil
    var recoveryCandidate: RemarkableReferenceRecovery? = nil
    var vectorCandidate: RemarkableOriginalVectorCandidate? = nil

    var translatedPageIndices: Set<Int> {
        Set((editableCandidate?.pages.map(\.referencePageIndex) ?? [])
            + (highlighterCandidate?.pages.map(\.referencePageIndex) ?? [])
            + (vectorCandidate?.pages.map(\.referencePageIndex) ?? []))
    }
    var canTranslate: Bool { !translatedPageIndices.isEmpty }
    var translatedPageCount: Int { translatedPageIndices.count }

    func separatedReferencePageCount(translating: Bool) -> Int {
        let references = Set((referenceCandidate?.pages.map(\.referencePageIndex) ?? [])
            + (recoveryCandidate?.pages.map(\.referencePageIndex) ?? []))
        guard translating else { return references.count }
        return references.subtracting(translatedPageIndices).count
    }
    func translatedBackup() throws -> PortableBackup {
        let declaredCount = (editableCandidate?.pages.count ?? 0)
            + (highlighterCandidate?.pages.count ?? 0) + (vectorCandidate?.pages.count ?? 0)
        guard translatedPageIndices.count == declaredCount else { throw RemarkableImportError.invalid }
        var result = backup
        if let editableCandidate { result = try editableCandidate.translatedBackup(from: result) }
        if let highlighterCandidate { result = try highlighterCandidate.translatedBackup(from: result) }
        if let vectorCandidate { result = try vectorCandidate.translatedBackup(from: result) }
        if canTranslate { result.library.notebooks[0].subtitle = "\(translatedPageCount) pages with translated handwriting" }
        return result
    }

    static func read(_ url: URL) throws -> Self {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
        guard size > 0, size <= 100 * 1024 * 1024 else { throw RemarkableImportError.tooLarge }
        return try prepare(Data(contentsOf: url))
    }

    static func prepare(_ data: Data) throws -> Self {
        let package = try RemarkablePackage.decode(data)
        guard let pdfData = package.displayReferencePDF?.data,
              let reportData = package.files["preservation"]?.data,
              let pdf = PDFDocument(data: pdfData), !pdf.isLocked,
              pdf.pageCount > 0, pdf.pageCount <= 500 else { throw RemarkableImportError.invalid }
        guard let cgPDF = pdf.documentRef else { throw RemarkableImportError.invalid }
        let affected = PDFResourceCheck.affectedPages(cgPDF)
        guard affected.isEmpty else { throw RemarkableImportError.referenceQuality(affected) }
        let report = try JSONDecoder().decode(RemarkablePreservationReport.self, from: reportData)
        guard report.schema == 1, report.reference_pdf_page_count == pdf.pageCount else { throw RemarkableImportError.invalid }
        let recovery = try RemarkableReferenceRecovery.read(from: package, report: report)
        let pdfName = "\(UUID().uuidString).pdf", archiveName = "\(UUID().uuidString).stillremarkable"
        var book = Notebook(title: package.document.name.isEmpty ? "reMarkable notebook" : package.document.name,
                            subtitle: recovery == nil ? "reMarkable reference • new ink is editable" : "Recovered reMarkable reference • new ink is editable", color: "#697560")
        let folders = try package.sourceFolders()
        book.folderID = folders.last?.id
        book.folder = package.document.folderPath.isEmpty ? nil : package.document.folderPath.joined(separator: " / ")
        book.sourceArchive = archiveName
        book.pages = try (0..<pdf.pageCount).map { index in
            try Task.checkCancellation()
            guard let original = pdf.page(at: index), let cg = original.pageRef else { throw RemarkableImportError.invalid }
            guard let geometry = NotebookPDF.canvasGeometry(cg) else { throw RemarkableImportError.pageSize(index + 1) }
            var page = NotePage(paper: .blank, layers: [InkLayer(name: "New ink")])
            page.geometry = geometry
            page.pdf = PDFPageReference(file: pdfName, index: index)
            page.sourceText = original.string
            return page
        }
        let outline = try NotebookPDF.navigation(in: pdf, pages: &book.pages)
        book.outline = outline.isEmpty ? nil : outline
        var library = Library(); library.notebooks = [book]; library.folderNodes = folders
        try library.prepareFolders()
        let editable = try RemarkableEditableCandidate.read(from: package, report: report)
        let highlights = try RemarkableHighlighterCandidate.read(from: package, report: report)
        guard Set(editable?.pages.map(\.referencePageIndex) ?? [])
            .isDisjoint(with: Set(highlights?.pages.map(\.referencePageIndex) ?? [])) else { throw RemarkableImportError.invalid }
        let references = try RemarkableReferenceCandidate.read(from: package, report: report)
        let vectors = try RemarkableOriginalVectorCandidate.read(from: package, report: report, separatedReference: references)
        if vectors != nil {
            guard (package.version == 2 ? recovery != nil : references != nil),
                  editable == nil, highlights == nil else { throw RemarkableImportError.invalid }
        }
        var backup = PortableBackup(library: library, assets: [pdfName: pdfData, archiveName: data])
        if let references { backup = try references.addingArtwork(to: backup) }
        if let recovery { backup = try recovery.addingArtwork(to: backup) }
        return Self(package: package, report: report, backup: backup,
                    editableCandidate: editable, highlighterCandidate: highlights, referenceCandidate: references,
                    recoveryCandidate: recovery, vectorCandidate: vectors)
    }

    func exportOriginal(_ key: String) throws -> URL {
        guard ["native", "referencePDF"].contains(key), let file = package.files[key] else { throw RemarkableImportError.invalid }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(key == "native" ? "document.rmdoc" : "document.pdf")
        try file.data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return url
    }
}

enum RemarkableImportError: LocalizedError {
    case invalid, checksum, tooLarge, packageNeeded, pageSize(Int), referenceRendering, referenceQuality([Int])
    var errorDescription: String? {
        switch self {
        case .referenceQuality(let pages):
            return "The original PDF needs a fresh export for pages \(pages.map(String.init).joined(separator: ", ")). Some page artwork may display incorrectly. Keep your PC capture and export these pages again from the reMarkable. Your notebooks have not changed."
        case .referenceRendering: return "The page artwork does not reproduce its reference on this device. Keep your PC capture and try a newly verified package. Your notebooks have not changed."
        case .invalid: return "This reMarkable package is incomplete or uses an unsupported format. Your notebooks have not changed."
        case .checksum: return "A file in this package failed its integrity check. Create another package from the verified capture."
        case .tooLarge: return "Choose a reMarkable notebook package smaller than 100 MB."
        case .packageNeeded: return "Prepare a .stillremarkable package with the PC extraction tool, then import it here. It keeps the original .rmdoc and the tablet-rendered PDF together."
        case .pageSize(let page): return "Page \(page) is too tall or wide for the current notebook canvas. The preserved package is unchanged."
        }
    }
}

struct RemarkableImportView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: NotebookStore
    let request: RemarkableImportRequest
    let completion: (UUID) -> Void
    @State private var error: String?
    @State private var editable = false
    @State private var showOriginal = false
    @State private var previewOriginalExport = false
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(request.package.document.name).font(.title2).fontDesign(.serif)
                    Text("\(request.backup.library.notebooks[0].pages.count) pages")
                    if !request.package.document.folderPath.isEmpty {
                        Text(request.package.document.folderPath.joined(separator: " / ")).foregroundStyle(.secondary)
                    }
                }
                Section("What you can do") {
                    if request.recoveryCandidate != nil {
                        Text("These recovered pages keep the original appearance. Your original notebook and tablet export stay available separately.")
                    }
                    if request.separatedReferencePageCount(translating: editable) > 0 {
                        Text("\(request.separatedReferencePageCount(translating: editable)) pages have separate original ink and template controls. You can show or hide each without flattening the original artwork.")
                    }
                    if request.vectorCandidate != nil {
                        Text("After importing, use the Layers button on the notebook cover to review the original layers.")
                    } else if request.canTranslate {
                        Toggle("Import handwriting for editing", isOn: $editable)
                        if request.highlighterCandidate != nil || (request.editableCandidate?.version ?? 0) >= 5 {
                            Text("\(request.translatedPageCount) of \(request.report.pages.count) pages support translated handwriting. Other pages keep their original appearance and a separate layer for new ink.")
                            if editable { Text("Supported marks remain separate and movable, with their original layer order. Their appearance still needs review on this device.") }
                        } else {
                            Text(editable ? "Creates editable copies of the supported handwriting, with its separate layers and hidden ink. Pen appearance may differ from the original."
                                          : "Read your preserved pages and add new handwriting or notes.")
                        }
                        if editable, (request.editableCandidate?.backgroundPDF != nil || request.highlighterCandidate != nil) {
                            Text("Page backgrounds stay separate from the editable handwriting.")
                        }
                        Text("Original pages and files stay available. The translated handwriting and source settings still need review.")
                    } else {
                        Text("Read your preserved pages and add new handwriting or notes.")
                        Text("This package does not include a supported handwriting translation. Its original strokes, layers and metadata stay in the preserved archive.")
                    }
                    Button(request.recoveryCandidate == nil ? "View original pages" : "View recovered pages") {
                        previewOriginalExport = false; showOriginal = true
                    }
                    if request.recoveryCandidate != nil {
                        Button("View original tablet export") { previewOriginalExport = true; showOriginal = true }
                        Text("The original export has a display issue. Use the recovered pages for reading and keep the original files for preservation.")
                    }
                    Text("Importing adds a new notebook. Your existing notebooks stay as they are.")
                }
                RemarkablePageDataView(report: request.report)
                Section {
                    Text("Keep the PC capture until you have checked the imported pages and a second backup. Template artwork and restoration still require review.")
                }
            }
            .navigationTitle("Import reMarkable")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import") {
                        do {
                            let backup: PortableBackup
                            if editable {
                                backup = try request.translatedBackup()
                            } else { backup = request.backup }
                            let ids = try store.installBackup(backup, titleSuffix: "")
                            guard let id = ids.first else { throw RemarkableImportError.invalid }
                            completion(id); dismiss()
                        } catch { self.error = error.localizedDescription }
                    }
                }
            }
            .alert("Import could not finish", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK") { error = nil }
            } message: { Text(error ?? "") }
            .sheet(isPresented: $showOriginal) {
                RemarkableReferenceView(data: previewOriginalExport ? request.package.files["referencePDF"]!.data : request.package.displayReferencePDF!.data,
                    title: request.recoveryCandidate != nil && !previewOriginalExport ? "Recovered pages" : "Original pages")
            }
        }
    }
}

struct RemarkablePageDataView: View {
    let report: RemarkablePreservationReport
    var body: some View {
        Section {
            if report.pages.isEmpty { Text("Page metadata needs further review. All original data remains in the archive.") }
            ForEach(Array(report.pages.enumerated()), id: \.offset) { _, page in
                DisclosureGroup("Page \(page.number)") {
                    Text("Template: \(page.template.reference ?? "Unresolved")")
                    ForEach(Array(page.ink.enumerated()), id: \.offset) { _, scene in
                        ForEach(Array(scene.groups_in_scene_order.enumerated()), id: \.offset) { _, layer in
                            Label(layer.name.isEmpty ? "Unnamed layer" : layer.name,
                                  systemImage: layer.visible_through_ancestors ? "eye" : "eye.slash")
                        }
                        if scene.parser_status != "parsed" { Text("Some source data still needs interpretation.").foregroundStyle(.secondary) }
                    }
                }
            }
        } header: { Text("Archived page data") } footer: {
            Text("These are records from the original notebook. Matching page counts alone does not verify their correspondence to the rendered PDF.")
        }
    }
}

struct RemarkableSourceView: View {
    @Environment(\.dismiss) private var dismiss
    let request: RemarkableImportRequest
    @State private var share: SharedFile?
    @State private var error: String?
    @State private var showOriginal = false
    @State private var showRecovered = false
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(request.package.document.name).font(.title2).fontDesign(.serif)
                    Text("These files are unchanged from the import. To include your edits, export the notebook PDF or a Still backup.")
                    Button("Read original pages") { showOriginal = true }
                    if request.recoveryCandidate != nil {
                        Button("Read recovered pages") { showRecovered = true }
                        Text("The original tablet export has a display issue. The recovered pages are available separately for reading.")
                    }
                    Button("Export original reMarkable notebook") { export("native") }
                    Button("Export original reference PDF") { export("referencePDF") }
                }
                RemarkablePageDataView(report: request.report)
            }
            .navigationTitle("Preserved originals")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(item: $share) { ActivitySheet(items: [$0.url]) }
            .sheet(isPresented: $showOriginal) { RemarkableReferenceView(data: request.package.files["referencePDF"]!.data) }
            .sheet(isPresented: $showRecovered) {
                RemarkableReferenceView(data: request.package.displayReferencePDF!.data, title: "Recovered pages")
            }
            .alert("Export could not finish", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("OK") { error = nil }
            } message: { Text(error ?? "") }
        }
    }
    private func export(_ key: String) {
        do { share = SharedFile(url: try request.exportOriginal(key)) }
        catch { self.error = error.localizedDescription }
    }
}

struct RemarkableReferenceView: View {
    @Environment(\.dismiss) private var dismiss
    let data: Data
    var title: String = "Original pages"
    var body: some View {
        NavigationStack {
            OriginalPDF(data: data).ignoresSafeArea(edges: .bottom)
                .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
    private struct OriginalPDF: UIViewRepresentable {
        let data: Data
        func makeUIView(context: Context) -> PDFView {
            let view = PDFView(); view.autoScales = true; view.displayMode = .singlePageContinuous
            view.document = PDFDocument(data: data); return view
        }
        func updateUIView(_ view: PDFView, context: Context) {}
    }
}
