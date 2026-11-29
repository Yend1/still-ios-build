import Foundation
import PDFKit

extension NotebookStore {
    /// Validate on a value copy before any library or asset writes.
    nonisolated static func validatedBackupLibrary(_ backup: PortableBackup) throws -> Library {
        guard (1...Library.currentVersion).contains(backup.version), (1...Library.currentVersion).contains(backup.library.version),
              backup.version >= backup.library.version else { throw StoreError.invalidBackup }
        var incoming = backup.library
        try incoming.prepareFolders()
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
            if let name = book.sourceArchive, name.hasSuffix(".stillremarkable"), let data = backup.assets[name] {
                _ = try RemarkablePackage.decode(data)
            }
            for parent in book.pages { try parent.validateQuickNotes() }
            for page in book.pages.flatMap(\.archivePages) {
                guard !page.layers.isEmpty, page.layers.count <= 100,
                      Set(page.layers.map(\.id)).count == page.layers.count else { throw StoreError.invalidBackup }
                if let name = page.background, backup.assets[name] == nil { throw StoreError.invalidBackup }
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
