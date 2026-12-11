import Foundation

/// Vector artwork split from a preserved page. This is a reference to original
/// appearance, not a reconstruction of individual native strokes or layer IDs.
struct ReferenceArtwork: Codable, Equatable {
    var paper: PDFPageReference
    var ink: PDFPageReference
    var showsPaper = true
    var showsInk = true
}

extension NotePage {
    var pdfReferences: [PDFPageReference] {
        [pdf, referenceArtwork?.paper, referenceArtwork?.ink].compactMap { $0 }
    }

    /// Every asset, including a placed note's separate reference ink and paper,
    /// follows the same validated remapping during import/restore.
    mutating func remapAssets(_ mapping: [String: String]) throws {
        func mapped(_ name: String) throws -> String {
            guard let value = mapping[name] else { throw NotebookStore.StoreError.invalidBackup }
            return value
        }
        if let name = background { background = try mapped(name) }
        if let name = imageBackground { imageBackground = try mapped(name) }
        if let name = geometry?.shredBackdrop?.file { geometry?.shredBackdrop?.file = try mapped(name) }
        if let value = pdf { pdf?.file = try mapped(value.file) }
        if let value = referenceArtwork {
            referenceArtwork?.paper.file = try mapped(value.paper.file)
            referenceArtwork?.ink.file = try mapped(value.ink.file)
        }
        if var items = attachments {
            for i in items.indices { items[i].asset = try mapped(items[i].asset) }
            attachments = items
        }
        if var notes = quickNotes {
            for index in notes.indices { try notes[index].content.remapAssets(mapping) }
            quickNotes = notes
        }
    }
}
