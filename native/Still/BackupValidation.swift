import Foundation
import PDFKit
import ImageIO

extension NotebookStore {
    /// Validate on a value copy before any library or asset writes.
    nonisolated static func validatedBackupLibrary(_ backup: PortableBackup) throws -> Library {
        guard (1...Library.currentVersion).contains(backup.version), (1...Library.currentVersion).contains(backup.library.version),
              backup.version >= backup.library.version else { throw StoreError.invalidBackup }
        var incoming = backup.library
        try incoming.prepareFolders()
        try incoming.validateShredder()
        for name in incoming.sourceArchives ?? [] {
            guard name.hasSuffix(".stilllibraryrecord"), let data = backup.assets[name] else { throw StoreError.invalidBackup }
            _ = try RemarkableLibraryRecord.decode(data)
        }
        guard incoming.notebooks.allSatisfy({ !$0.pages.isEmpty && $0.pages.allSatisfy { !$0.layers.isEmpty } }) else { throw StoreError.invalidBackup }
        // Validate the entire import before adding any notebook to the library.
        var validatedPDFs: [String: PDFDocument] = [:]
        for book in incoming.notebooks {
            guard Set(book.pages.map(\.id)).count == book.pages.count else { throw StoreError.invalidBackup }
            if let name = book.sourceArchive, backup.assets[name] == nil { throw StoreError.invalidBackup }
            if let name = book.coverDesign?.photo {
                guard let bytes = backup.assets[name], bytes.count <= 4 * 1024 * 1024,
                      let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                      let size = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                      let width = size[kCGImagePropertyPixelWidth] as? Int,
                      let height = size[kCGImagePropertyPixelHeight] as? Int,
                      (1...1024).contains(width), (1...1024).contains(height),
                      CGImageSourceCreateImageAtIndex(source, 0, nil) != nil else { throw StoreError.invalidBackup }
            }
            if let name = book.sourceArchive, name.hasSuffix(".stillremarkable"), let data = backup.assets[name] {
                _ = try RemarkablePackage.decode(data)
            }
            let pages = book.pages + (incoming.shredder?.records.filter { $0.bookID == book.id }.flatMap(\.archivedPages) ?? [])
            for parent in pages { try parent.validateQuickNotes() }
            for page in pages.flatMap(\.archivePages) {
                guard !page.layers.isEmpty, page.layers.count <= 100,
                      Set(page.layers.map(\.id)).count == page.layers.count else { throw StoreError.invalidBackup }
                if let items = page.attachments {
                    guard Set(items.map(\.id)).count == items.count,
                          items.allSatisfy({ $0.valid && backup.assets[$0.asset] != nil }) else { throw StoreError.invalidBackup }
                }
                for name in page.rasterAssets where backup.assets[name] == nil { throw StoreError.invalidBackup }
                if let geometry = page.geometry, geometry.shredBackdrop != nil {
                    guard geometry.isValid, let name = geometry.shredBackdrop?.file, backup.assets[name] != nil else { throw StoreError.invalidBackup }
                }
                for pdf in page.pdfReferences {
                    if validatedPDFs[pdf.file] == nil {
                        guard let data = backup.assets[pdf.file], let document = PDFDocument(data: data), !document.isLocked else { throw StoreError.invalidBackup }
                        validatedPDFs[pdf.file] = document
                    }
                    guard let document = validatedPDFs[pdf.file], pdf.index >= 0, pdf.index < document.pageCount else { throw StoreError.invalidBackup }
                }
                for layer in page.layers {
                    try layer.validateInk()
                }
            }
        }
        return incoming
    }
}
