import Foundation
import CryptoKit
import SwiftUI

enum RemarkableLibraryError: LocalizedError {
    case invalid, changed, missing, cancelled
    var errorDescription: String? {
        switch self {
        case .invalid: return "This library transfer is incomplete or inconsistent. Create a new transfer from the complete PC capture."
        case .changed: return "A transfer file changed or failed its checksum. Your existing library has not changed."
        case .missing: return "A required transfer file is missing, linked elsewhere, or too large. Keep the complete transfer folder together."
        case .cancelled: return "Import cancelled. Your existing library has not changed."
        }
    }
}

struct TransferFile: Codable, Equatable {
    var file: String
    var byteCount: Int
    var sha256: String
    func matches(_ data: Data) -> Bool { data.count == byteCount && Self.hash(data) == sha256 }
    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    static func measure(_ url: URL) throws -> TransferFile {
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        var hash = SHA256(), count = 0
        while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty { hash.update(data: data); count += data.count }
        return TransferFile(file: url.lastPathComponent, byteCount: count, sha256: hash.finalize().map { String(format: "%02x", $0) }.joined())
    }
}

struct RemarkableLibraryManifest: Decodable {
    struct Folder: Decodable, Equatable { var id: UUID; var name: String; var parentID: UUID? }
    struct Book: Decodable, Identifiable {
        var id: UUID; var name: String; var parentID: UUID?
        var file: String; var byteCount: Int; var sha256: String; var editableCandidate: Bool
        var recoveredReference: Bool? = nil
        var integrity: TransferFile { TransferFile(file: file, byteCount: byteCount, sha256: sha256) }
    }
    struct InventoryItem: Decodable {
        var id: UUID; var name: String; var parent: String; var folder_path: [String]; var type: String
        func parentID() throws -> UUID? {
            if parent.isEmpty { return nil }
            guard let id = UUID(uuidString: parent) else { throw RemarkableLibraryError.invalid }; return id
        }
    }
    struct Capture: Decodable {
        struct Original: Decodable { var bytes: Int; var sha256: String }
        struct Book: Decodable {
            var id: UUID; var name: String; var folder_path: [String]; var files: [String: Original]; var errors: [String]
            var inspections: [String: Original]? = nil
            var retainsNativeInspections: Bool {
                guard let inspections else { return false }
                return Set(inspections.keys).isSuperset(of:["rmdoc","preservation"])
            }
        }
        var scope: String; var selected_id: String?; var transfer_complete: Bool; var inventory_stable: Bool
        var inventories: [String: String]; var documents: [Book]; var errors: [String]
        var schema: Int? = nil
    }
    struct Omitted: Decodable, Identifiable { var id: UUID; var reason: String }
    struct Selection: Decodable { var kind: String; var includedIDs: [UUID]; var omitted: [Omitted] }
    var format: String; var version: Int; var complete: Bool
    var capture: [String: TransferFile]; var folders: [Folder]; var notebooks: [Book]
    var selection: Selection? = nil
    static let indexName = "library.stillremarkablelibrary"
    static let capturePaths = ["manifest": "capture/manifest.json", "before": "capture/inventory-before.json", "after": "capture/inventory-after.json"]
    static let metadataLimit = 64 * 1024 * 1024

    static func checked(index: Data, records: [String: Data]) throws -> Self {
        let decoder = JSONDecoder(), value = try decoder.decode(Self.self, from: index)
        guard index.count <= metadataLimit, value.format == "still.remarkable-library", [1,2].contains(value.version), value.complete,
              Set(value.capture.keys) == Set(capturePaths.keys), Set(records.keys) == Set(capturePaths.keys),
              !value.notebooks.isEmpty, Set(value.notebooks.map(\.id)).count == value.notebooks.count else { throw RemarkableLibraryError.invalid }
        for (key, path) in capturePaths {
            guard let file = value.capture[key], let data = records[key], data.count <= metadataLimit,
                  file.file == path, file.matches(data) else { throw RemarkableLibraryError.changed }
        }
        let capture = try decoder.decode(Capture.self, from: records["manifest"]!)
        guard let captureObject = try JSONSerialization.jsonObject(with: records["manifest"]!) as? [String: Any],
              captureObject["selected_ids"] == nil,
              capture.scope == "USB-visible library", capture.selected_id == nil,
              capture.inventory_stable, capture.errors.isEmpty,
              capture.inventories["before"] == TransferFile.hash(records["before"]!),
              capture.inventories["after"] == TransferFile.hash(records["after"]!),
              Set(capture.documents.map(\.id)).count == capture.documents.count else { throw RemarkableLibraryError.invalid }
        if value.version == 1 {
            guard capture.transfer_complete, value.selection == nil,
                  value.notebooks.allSatisfy({ $0.recoveredReference == nil }) else { throw RemarkableLibraryError.invalid }
        } else {
            guard capture.schema == 2, let selected = value.selection,
                  selected.includedIDs == value.notebooks.map(\.id),
                  Set(selected.includedIDs).count == selected.includedIDs.count,
                  Set(selected.omitted.map(\.id)).count == selected.omitted.count,
                  Set(selected.includedIDs).isDisjoint(with:Set(selected.omitted.map(\.id))),
                  selected.kind == (selected.omitted.isEmpty ? "all" : "selected"),
                  selected.omitted.allSatisfy({ !$0.reason.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && $0.reason.count <= 2000 }),
                  capture.transfer_complete == capture.documents.allSatisfy({ $0.errors.isEmpty }),
                  capture.documents.allSatisfy({ Set($0.files.keys) == Set(["rmdoc","pdf"])
                      && $0.retainsNativeInspections })
            else { throw RemarkableLibraryError.invalid }
        }
        // Compare every original metadata field, allowing only inventory row order to differ.
        func canonicalInventory(_ data: Data) throws -> Data {
            guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]], rows.allSatisfy({ $0["id"] is String }) else { throw RemarkableLibraryError.invalid }
            return try JSONSerialization.data(withJSONObject: rows.sorted { ($0["id"] as! String) < ($1["id"] as! String) }, options: [.sortedKeys])
        }
        guard try canonicalInventory(records["before"]!) == canonicalInventory(records["after"]!) else { throw RemarkableLibraryError.invalid }
        let rows = try decoder.decode([InventoryItem].self, from: records["before"]!)
        guard Set(rows.map(\.id)).count == rows.count,
              rows.allSatisfy({ ["CollectionType", "DocumentType"].contains($0.type) }) else { throw RemarkableLibraryError.invalid }
        let rowMap = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        let sourceFolders = try rows.filter { $0.type == "CollectionType" }.map { Folder(id: $0.id, name: $0.name, parentID: try $0.parentID()) }
        let sourceFolderMap = Dictionary(uniqueKeysWithValues: sourceFolders.map { ($0.id, $0) })
        guard Set(value.folders.map(\.id)).count == value.folders.count, value.folders.count == sourceFolders.count,
              value.folders.allSatisfy({ sourceFolderMap[$0.id] == $0 }) else { throw RemarkableLibraryError.invalid }
        let expected = Set(value.notebooks.map(\.id)).union(value.selection?.omitted.map(\.id) ?? [])
        guard Set(rows.filter { $0.type == "DocumentType" }.map(\.id)) == expected,
              Set(capture.documents.map(\.id)) == expected else { throw RemarkableLibraryError.invalid }
        var tree = Library(notebooks: [], folders: [], folderNodes: value.folders.map { NotebookFolder(id: $0.id, name: $0.name, parentID: $0.parentID, remarkableID: $0.id) })
        try tree.prepareFolders()
        var paths: [UUID: [String]] = [:]
        for folder in tree.orderedFolders { paths[folder.id] = (folder.parentID.flatMap { paths[$0] } ?? []) + [folder.name] }
        for row in rows {
            let parent = try row.parentID()
            guard parent == nil || paths[parent!] != nil,
                  row.folder_path == (parent.flatMap { paths[$0] } ?? []) else { throw RemarkableLibraryError.invalid }
        }
        let originals = Dictionary(uniqueKeysWithValues: capture.documents.map { ($0.id, $0) })
        // The retained manifest may record original PDF failures; each included
        // failure needs a separately qualified recovered package at staging.
        for original in capture.documents {
            guard let row = rowMap[original.id], original.name == row.name,
                  original.folder_path == row.folder_path else { throw RemarkableLibraryError.invalid }
        }
        for book in value.notebooks {
            guard let row = rowMap[book.id], let original = originals[book.id],
                  book.name == row.name, book.parentID == (try row.parentID()), original.name == row.name,
                  original.folder_path == row.folder_path,
                  book.file == "notebooks/\(book.id.uuidString.lowercased()).stillremarkable",
                  book.byteCount > 0, book.byteCount <= 100 * 1024 * 1024 else { throw RemarkableLibraryError.invalid }
            if value.version == 2, book.recoveredReference == true {
                guard !book.editableCandidate,
                      original.errors == ["pdf: Unresolved PDF graphics state /GSa on page 1; preserve the original and obtain a fresh export."]
                else { throw RemarkableLibraryError.invalid }
            } else {
                guard original.errors.isEmpty, value.version == 1 || book.recoveredReference == false else { throw RemarkableLibraryError.invalid }
            }
        }
        return value
    }

    func validate(_ request: RemarkableImportRequest, entry: Book, original: Capture.Book) throws {
        guard original.id == entry.id, UUID(uuidString: request.package.document.id) == entry.id, request.package.document.name == entry.name,
              request.package.document.folderPath == original.folder_path,
              request.canTranslate == entry.editableCandidate else { throw RemarkableLibraryError.invalid }
        if version == 2 {
            guard (request.recoveryCandidate != nil) == (entry.recoveredReference == true) else { throw RemarkableLibraryError.invalid }
        } else {
            guard request.package.version == 1 else { throw RemarkableLibraryError.invalid }
        }
        for (key, source) in [("native", "rmdoc"), ("referencePDF", "pdf")] {
            guard let file = request.package.files[key], let expected = original.files[source],
                  file.byteCount == expected.bytes, file.sha256 == expected.sha256 else { throw RemarkableLibraryError.changed }
        }
        let chain = try request.package.sourceFolders()
        var parent: UUID? = nil
        for node in chain {
            guard let source = node.remarkableID, let folder = folders.first(where: { $0.id == source }),
                  folder.name == node.name, folder.parentID == parent else { throw RemarkableLibraryError.invalid }
            parent = source
        }
        guard parent == entry.parentID else { throw RemarkableLibraryError.invalid }
    }
}

struct RemarkableLibraryRecord: Codable {
    var format = "still.remarkable-library-record"
    var version = 1
    var index: Data
    var capture: [String: Data]
    static func decode(_ data: Data) throws -> Self {
        let result = try JSONDecoder().decode(Self.self, from: data)
        guard result.format == "still.remarkable-library-record", result.version == 1 else { throw RemarkableLibraryError.invalid }
        _ = try RemarkableLibraryManifest.checked(index: result.index, records: result.capture)
        return result
    }
}

struct RemarkableLibraryRequest: Identifiable {
    var id = UUID()
    let root: URL
    let index: Data
    let records: [String: Data]
    let manifest: RemarkableLibraryManifest
    struct OmittedReview: Identifiable { let id: UUID; let name: String; let reason: String }
    var omittedNotebooks: [OmittedReview] {
        guard let selected = manifest.selection, let data = records["manifest"],
              let capture = try? JSONDecoder().decode(RemarkableLibraryManifest.Capture.self, from:data) else { return [] }
        let names = Dictionary(uniqueKeysWithValues:capture.documents.map { ($0.id,$0.name) })
        return selected.omitted.map { OmittedReview(id:$0.id,name:names[$0.id] ?? $0.id.uuidString,reason:$0.reason) }
    }

    private static func readFile(_ name: String, root: URL, limit: Int, expected: TransferFile? = nil) throws -> Data {
        let parts = name.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains(":") && !$0.contains("\\") }) else { throw RemarkableLibraryError.missing }
        var url = root
        let base = root.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        for part in parts {
            url.appendPathComponent(part)
            let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey])
            guard values.isSymbolicLink != true, url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(base) else { throw RemarkableLibraryError.missing }
        }
        var coordinationError: NSError?, result: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { coordinated in
            result = Result {
                let values = try coordinated.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard values.isRegularFile == true, let size = values.fileSize, size <= limit else { throw RemarkableLibraryError.missing }
                let data = try Data(contentsOf: coordinated)
                guard data.count <= limit, expected?.matches(data) != false else { throw RemarkableLibraryError.changed }
                return data
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw RemarkableLibraryError.missing }; return try result.get()
    }

    static func read(_ root: URL) throws -> Self {
        let access = root.startAccessingSecurityScopedResource(); defer { if access { root.stopAccessingSecurityScopedResource() } }
        let index = try readFile(RemarkableLibraryManifest.indexName, root: root, limit: RemarkableLibraryManifest.metadataLimit)
        var records: [String: Data] = [:]
        for (key, path) in RemarkableLibraryManifest.capturePaths { records[key] = try readFile(path, root: root, limit: RemarkableLibraryManifest.metadataLimit) }
        let manifest = try RemarkableLibraryManifest.checked(index: index, records: records)
        return Self(root: root, index: index, records: records, manifest: manifest)
    }

    @MainActor func stage(editable: Bool, progress: (Int, Int, String) -> Void) async throws -> StagedRemarkableLibrary {
        let access = root.startAccessingSecurityScopedResource(); defer { if access { root.stopAccessingSecurityScopedResource() } }
        let fresh = try Self.read(root)
        guard fresh.index == index, fresh.records == records else { throw RemarkableLibraryError.changed }
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("StillImport-\(UUID().uuidString)", isDirectory: true)
        let store = NotebookStore(root: temporary, seed: false)
        var retained = false
        defer { store.cancelPendingSave(); if !retained { try? FileManager.default.removeItem(at: temporary) } }
        store.library = Library(notebooks: [], folders: [], folderNodes: [])
        let folderIDs = Dictionary(uniqueKeysWithValues: manifest.folders.map { ($0.id, UUID()) })
        var library = Library(notebooks: [], folders: [], folderNodes: manifest.folders.map {
            NotebookFolder(id: folderIDs[$0.id]!, name: $0.name, parentID: $0.parentID.flatMap { folderIDs[$0] }, remarkableID: $0.id)
        })
        let recordName = "\(UUID().uuidString).stilllibraryrecord"
        library.sourceArchives = [recordName]
        let recordData = try JSONEncoder().encode(RemarkableLibraryRecord(index: index, capture: records))
        _ = try store.installBackup(PortableBackup(library: library, assets: [recordName: recordData]), titleSuffix: "")
        store.cancelPendingSave()
        let captured = try JSONDecoder().decode(RemarkableLibraryManifest.Capture.self, from: records["manifest"]!)
        let originals = Dictionary(uniqueKeysWithValues: captured.documents.map { ($0.id, $0) })
        for (offset, entry) in manifest.notebooks.enumerated() {
            try Task.checkCancellation(); progress(offset, manifest.notebooks.count, entry.name); await Task.yield()
            try Task.checkCancellation()
            try autoreleasepool {
                let data = try Self.readFile(entry.file, root: root, limit: 100 * 1024 * 1024, expected: entry.integrity)
                let request = try RemarkableImportRequest.prepare(data)
                try manifest.validate(request, entry: entry, original: originals[entry.id]!)
                let backup: PortableBackup
                if editable { backup = try request.translatedBackup() }
                else { backup = request.backup }
                _ = try store.installBackup(backup, titleSuffix: "")
                store.cancelPendingSave()
            }
        }
        try Task.checkCancellation()
        var files: [String: TransferFile] = [:]
        for name in store.library.referencedAssetNames { files[name] = try TransferFile.measure(store.assets.appendingPathComponent(name)) }
        progress(manifest.notebooks.count, manifest.notebooks.count, "Ready to save")
        let result = StagedRemarkableLibrary(root: temporary, library: store.library, files: files)
        retained = true; return result
    }
}

@MainActor final class StagedRemarkableLibrary {
    let root: URL
    let library: Library
    let files: [String: TransferFile]
    var assets: URL { root.appendingPathComponent("Assets", isDirectory: true) }
    fileprivate init(root: URL, library: Library, files: [String: TransferFile]) { self.root = root; self.library = library; self.files = files }
    func discard() { try? FileManager.default.removeItem(at: root) }
}

extension Library {
    var referencedAssetNames: Set<String> {
        let live = notebooks.flatMap { $0.pages.flatMap(\.assetNames) + [$0.sourceArchive, $0.coverDesign?.photo].compactMap { $0 } }
        return Set(live + (sourceArchives ?? []) + (shredder?.records.flatMap { $0.archivedPages.flatMap(\.assetNames) } ?? []))
    }
}

struct RemarkableLibraryImportView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: NotebookStore
    let request: RemarkableLibraryRequest
    let completion: (Int) -> Void
    @State private var editable = false
    @State private var working = false
    @State private var completed = 0
    @State private var currentName = ""
    @State private var error: String?
    @State private var job: Task<Void, Never>?
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Your reMarkable library").font(.title2).fontDesign(.serif)
                    if !request.omittedNotebooks.isEmpty {
                        Text("\(request.manifest.notebooks.count) of \(request.manifest.notebooks.count+request.omittedNotebooks.count) captured notebooks · \(request.manifest.folders.count) folders")
                    } else { Text("\(request.manifest.notebooks.count) notebooks · \(request.manifest.folders.count) folders") }
                    Text("Includes empty folders and the original library records. Existing notebooks stay in place; imported notebooks are added as new copies.")
                }
                if !request.omittedNotebooks.isEmpty {
                    Section("Not included in this import") {
                        ForEach(request.omittedNotebooks) { notebook in
                            DisclosureGroup(notebook.name) { Text(notebook.reason) }
                        }
                        Text("These notebooks stay on your reMarkable. Their inventory records remain in this transfer; keep the complete PC capture for their original files.")
                    }
                }
                let recovered = request.manifest.notebooks.filter { $0.recoveredReference == true }.count
                if recovered > 0 {
                    Section("Recovered pages") {
                        Text("\(recovered) notebooks use separately recovered page references. Original notebook files and tablet exports remain preserved, including their recorded export issues.")
                    }
                }
                Section("Handwriting") {
                    let count = request.manifest.notebooks.filter(\.editableCandidate).count
                    if count > 0 {
                        Toggle("Use supported editable handwriting", isOn: $editable).disabled(working)
                        Text("\(count) notebooks include supported handwriting translations. Any pages without a translation retain their original appearance and a separate layer for new ink.")
                    } else { Text("Original pages and files stay available. You can add new handwriting on separate layers.") }
                    Text("Original-stroke appearance and editing still need review before you rely on a translated copy.")
                }
                if working {
                    Section {
                        ProgressView(value: Double(completed), total: Double(max(1, request.manifest.notebooks.count)))
                        Text(currentName).lineLimit(2)
                        Text("Checking notebook \(min(completed + 1, request.manifest.notebooks.count)) of \(request.manifest.notebooks.count)").font(.caption)
                    }
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
                Section { Text("Keep your PC capture and a second verified copy until you have checked your pages and tested restoration.") }
            }
            .navigationTitle("Import library").navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(working)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(working ? "Cancel import" : "Cancel") { if working { job?.cancel() } else { dismiss() } }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Import") { begin() }.disabled(working) }
            }
            .onDisappear { job?.cancel() }
        }
    }
    private func begin() {
        working = true; error = nil; completed = 0
        job = Task { @MainActor in
            var staged: StagedRemarkableLibrary?
            defer { staged?.discard(); working = false; job = nil }
            do {
                staged = try await request.stage(editable: editable) { done, _, name in completed = done; currentName = name }
                try Task.checkCancellation()
                let ids = try store.installStagedLibrary(staged!)
                completion(ids.count); dismiss()
            } catch is CancellationError { error = RemarkableLibraryError.cancelled.localizedDescription }
            catch { self.error = error.localizedDescription }
        }
    }
}
