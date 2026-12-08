import Foundation
import CryptoKit

/// A proposed change to one existing notebook. Planning writes no live files.
/// The store must recheck the complete before state and asset hashes, compare
/// native rendering, and persist the result atomically before exposing it.
@MainActor struct RemarkableNotebookUpgrade {
    enum Failure: LocalizedError, Equatable {
        case sourceMismatch, invalidReference, noEligiblePages, editableRecoveryNeeded, combinedPages, tooManyLayers, identityCollision
        var errorDescription: String? {
            switch self {
            case .sourceMismatch: return "The preserved files no longer match this notebook. Your current pages have been kept."
            case .invalidReference: return "The original page information could not be verified. Your current pages have been kept."
            case .noEligiblePages: return "Original layers are already available, or these pages use a changed background. Your current pages have been kept."
            case .editableRecoveryNeeded: return "Paper and ink are already separate. Choose a recovery file that contains editable original layers for this notebook."
            case .combinedPages: return "The original template and handwriting are combined on these pages. Choose a recovery file verified for this notebook to separate them."
            case .tooManyLayers: return "This notebook has too many layers to add its original handwriting. Your current pages have been kept."
            case .identityCollision: return "Some original layers conflict with existing layers. Your current pages have been kept."
            }
        }
    }

    let before: Notebook
    let after: Notebook
    let addedAssets: [String: Data]
    let expectedInputHashes: [String: String]
    let changedPageIDs: [UUID]
    let translatedPageIDs: [UUID]
    let revisedReferencePageIDs: Set<UUID>
    let unchangedSourcePageIDs: Set<UUID>
    let originalNativeVisibility: [UUID: Set<UUID>]

    enum LayerPreview: Hashable {
        case fullPage, template, layer(UUID)
    }

    func recoveredLayers(on index: Int) -> ArraySlice<InkLayer> {
        let page = after.pages[index]
        guard originalNativeVisibility[page.id] != nil else { return [] }
        return page.layers.prefix(page.layers.count - before.pages[index].layers.count)
    }

    func previewPage(at index: Int, showing selection: LayerPreview) -> NotePage {
        var page = after.pages[index]
        guard originalNativeVisibility[page.id] != nil, selection != .fullPage else { return page }
        page.text = ""
        page.textLayout = nil
        page.quickNotes = nil
        page.layers = []
        page.originalTemplateVisible = selection == .template
        if case .layer(let id) = selection, var layer = recoveredLayers(on: index).first(where: { $0.id == id }) {
            layer.visible = true
            page.layers = [layer]
        }
        return page
    }

    private init(before: Notebook, after: Notebook, addedAssets: [String: Data],
                 expectedInputHashes: [String: String], changedPageIDs: [UUID], translatedPageIDs: [UUID],
                 revisedReferencePageIDs: Set<UUID>, unchangedSourcePageIDs: Set<UUID>,
                 originalNativeVisibility: [UUID: Set<UUID>]) {
        self.before = before; self.after = after; self.addedAssets = addedAssets
        self.expectedInputHashes = expectedInputHashes; self.changedPageIDs = changedPageIDs
        self.translatedPageIDs = translatedPageIDs
        self.revisedReferencePageIDs = revisedReferencePageIDs
        self.unchangedSourcePageIDs = unchangedSourcePageIDs
        self.originalNativeVisibility = originalNativeVisibility
    }

    static func prepare(book: Notebook, request: RemarkableImportRequest, translating: Bool,
                        readAsset: (String) throws -> Data) throws -> Self {
        guard book.deletedAt == nil, let archive = book.sourceArchive,
              URL(fileURLWithPath: archive).pathExtension.lowercased() == "stillremarkable",
              request.backup.library.notebooks.count == 1,
              let preparedArchive = request.backup.library.notebooks[0].sourceArchive,
              let preparedSource = request.backup.assets[preparedArchive],
              let display = request.package.displayReferencePDF?.data,
              Set(book.pages.map(\.id)).count == book.pages.count else { throw Failure.sourceMismatch }
        var readFiles: [String: Data] = [:], inputHashes: [String: String] = [:]
        func original(_ name: String) throws -> Data {
            guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\\"),
                  !name.contains(":"), !name.utf8.contains(0),
                  URL(fileURLWithPath: name).lastPathComponent == name else { throw Failure.invalidReference }
            if let cached = readFiles[name] { return cached }
            let data = try readAsset(name)
            readFiles[name] = data
            inputHashes[name] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            return data
        }
        let archived = try original(archive)
        if archived != preparedSource {
            // A freshly verified separation can add evidence in inspection.json.
            // Every original payload bound to this saved notebook must still match.
            guard let notebookSource = try? RemarkablePackage.decode(archived),
                  notebookSource.sourceIdentity == request.package.sourceIdentity
            else { throw Failure.sourceMismatch }
        }
        let incoming = translating ? try request.translatedBackup() : request.backup
        guard incoming.library.notebooks.count == 1,
              incoming.library.notebooks[0].pages.count == request.report.pages.count else { throw Failure.invalidReference }
        let sourcePages = incoming.library.notebooks[0].pages
        let translatedIndices = translating ? request.translatedPageIndices : []
        var added: [String: Data] = [:], remapped: [String: String] = [:]
        func reference(_ value: PDFPageReference) throws -> PDFPageReference {
            guard value.index >= 0, let data = incoming.assets[value.file], !data.isEmpty else { throw Failure.invalidReference }
            let name: String
            if let existing = remapped[value.file] { name = existing }
            else {
                name = UUID().uuidString + ".pdf"
                remapped[value.file] = name; added[name] = data
            }
            return PDFPageReference(file: name,index: value.index)
        }
        func sameArtwork(_ current: PDFPageReference, _ replacement: PDFPageReference) throws -> Bool {
            let bytes = try original(current.file)
            guard let proposed = incoming.assets[replacement.file] else { throw Failure.invalidReference }
            return current.index == replacement.index && bytes == proposed
        }
        var updated = book, changed: [UUID] = [], translated: [UUID] = []
        var revisedReferences = Set<UUID>()
        var matchedSourcePages = Set<UUID>()
        var originalNativeVisibility: [UUID: Set<UUID>] = [:]
        var hasCombinedPages = false
        var hasSeparatedPages = false
        for index in book.pages.indices {
            let current = book.pages[index]
            guard current.imageBackground == nil, current.background == nil, current.originalTemplateVisible == nil, let pdf = current.pdf else { continue }
            guard try original(pdf.file) == display else { continue }
            guard sourcePages.indices.contains(pdf.index), current.inkRevision < Int.max else { throw Failure.invalidReference }
            matchedSourcePages.insert(current.id)
            let source = sourcePages[pdf.index]
            var page = current
            if translatedIndices.contains(pdf.index) {
                // A blank candidate can have no preserved paper PDF. Keep its
                // complete original view until that background is qualified:
                // removing it would let the warm-paper preference tint it.
                guard let paper = source.pdf else { continue }
                if let previous = current.referenceArtwork {
                    _ = try original(previous.paper.file)
                    _ = try original(previous.ink.file)
                }
                var layers = try RemarkableInkRebase.layers(source.layers,from: source.sourceCanvas,to: current.sourceCanvas).map { original in
                    var layer = original; layer.belowText = true; return layer
                }
                guard layers.count + current.layers.count <= 100 else { throw Failure.tooManyLayers }
                let ids = layers.map(\.id) + current.layers.map(\.id)
                guard Set(ids).count == ids.count else { throw Failure.identityCollision }
                originalNativeVisibility[page.id] = Set(layers.filter(\.visible).map(\.id))
                if current.referenceArtwork?.showsInk == false {
                    for index in layers.indices { layers[index].visible = false }
                }
                page.layers = layers + current.layers // Original marks remain below new writing.
                page.pdf = try reference(paper)
                page.referenceArtwork = nil
                page.originalTemplateVisible = current.referenceArtwork?.showsPaper ?? true
                translated.append(page.id)
            } else if var artwork = source.referenceArtwork {
                if let previous = current.referenceArtwork {
                    let samePaper = try sameArtwork(previous.paper, artwork.paper)
                    let sameInk = try sameArtwork(previous.ink, artwork.ink)
                    if samePaper && sameInk {
                        hasSeparatedPages = true
                        continue
                    }
                    artwork.showsPaper = previous.showsPaper
                    artwork.showsInk = previous.showsInk
                    revisedReferences.insert(page.id)
                }
                artwork.paper = try reference(artwork.paper)
                artwork.ink = try reference(artwork.ink)
                page.referenceArtwork = artwork
                page.originalTemplateVisible = nil
                // Retain the exact complete original PDF for the unchanged view.
            } else {
                if current.referenceArtwork == nil { hasCombinedPages = true }
                else { hasSeparatedPages = true }
                continue
            }
            page.inkRevision += 1
            updated.pages[index] = page; changed.append(page.id)
        }
        guard !changed.isEmpty else {
            if hasCombinedPages { throw Failure.combinedPages }
            if hasSeparatedPages { throw Failure.editableRecoveryNeeded }
            throw Failure.noEligiblePages
        }
        return Self(before: book,after: updated,addedAssets: added,expectedInputHashes: inputHashes,
                    changedPageIDs: changed,translatedPageIDs: translated,
                    revisedReferencePageIDs: revisedReferences,
                    unchangedSourcePageIDs: matchedSourcePages.subtracting(changed),
                    originalNativeVisibility: originalNativeVisibility)
    }

    /// Only pages whose entire appearance check passed may reach the commit.
    func retainingPages(_ verified: Set<UUID>) -> Self {
        var approved = before
        for index in approved.pages.indices where verified.contains(approved.pages[index].id) {
            approved.pages[index] = after.pages[index]
        }
        let assets = Library(notebooks: [approved],folders: [],folderNodes: []).referencedAssetNames
        return Self(before: before,after: approved,
                    addedAssets: addedAssets.filter { assets.contains($0.key) },
                    expectedInputHashes: expectedInputHashes,
                    changedPageIDs: changedPageIDs.filter { verified.contains($0) },
                    translatedPageIDs: translatedPageIDs.filter { verified.contains($0) },
                    revisedReferencePageIDs: revisedReferencePageIDs.intersection(verified),
                    unchangedSourcePageIDs: unchangedSourcePageIDs,
                    originalNativeVisibility: originalNativeVisibility.filter { verified.contains($0.key) })
    }

    /// A review can become stale while another editor is open. Recheck again
    /// immediately before committing; a plan never authorizes replacing new work.
    func matchesCurrent(_ book: Notebook, readAsset: (String) throws -> Data) throws -> Bool {
        guard book == before else { return false }
        for (name,expected) in expectedInputHashes {
            let actual = SHA256.hash(data: try readAsset(name)).map { String(format: "%02x", $0) }.joined()
            guard actual == expected else { return false }
        }
        return true
    }
}

extension Notebook {
    var hasOriginalLayersToRecover: Bool {
        deletedAt == nil && sourceArchive?.lowercased().hasSuffix(".stillremarkable") == true
            && pages.contains { $0.pdf != nil && $0.background == nil && $0.imageBackground == nil && $0.originalTemplateVisible == nil }
    }
}
