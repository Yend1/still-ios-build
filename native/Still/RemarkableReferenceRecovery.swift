import Foundation
import CryptoKit
import CoreGraphics

/// A recovered display reference is separate from both original source files.
/// Producer evidence is checked again with Apple's renderer before import.
struct RemarkableReferenceRecovery: Decodable {
    struct Witness: Decodable {
        var documentID: String; var pageIndex: Int; var template: String
        var sceneSHA256: String
        var native: RemarkablePackage.File; var pdf: RemarkablePackage.File
        var paperPDF: RemarkablePackage.File; var inkPDF: RemarkablePackage.File
    }
    struct Page: Decodable {
        var sourceID: String; var copiedPageID: String; var referencePageIndex: Int
        var sourceSceneSHA256: String; var copiedSceneSHA256: String
        var originalTemplate: String; var copiedTemplate: String
        var blankPaperPDF: RemarkablePackage.File
        var devicePaperPDF: RemarkablePackage.File; var inkPDF: RemarkablePackage.File
        var separationProof: RemarkableReferenceCandidate.Proof
        var originalExportPixelControls: [RemarkableReferenceCandidate.Pixels]
    }
    private struct SourceInspection: Decodable {
        struct Member: Decodable { var name: String; var bytes: Int; var sha256: String }
        var members: [Member]; var page_order: [String]
        private enum CodingKeys: String, CodingKey {
            case members, page_order, still_editable_candidate, still_highlighter_candidate, still_reference_candidate
        }
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            members = try container.decode([Member].self, forKey: .members)
            page_order = try container.decode([String].self, forKey: .page_order)
            for key in [CodingKeys.still_editable_candidate, .still_highlighter_candidate, .still_reference_candidate] {
                if container.contains(key) {
                    guard try container.decodeNil(forKey: key) else { throw RemarkableImportError.invalid }
                }
            }
        }
    }
    var format: String; var version: Int
    var sourceNativeSHA256: String; var sourcePDFSHA256: String; var referencePDFSHA256: String
    var originalIssue: String; var copiedDocumentID: String
    var copiedNative: RemarkablePackage.File; var copiedPDF: RemarkablePackage.File
    var witness: Witness; var pages: [Page]
    var nativeAppVerified: Bool; var editableStrokesReconstructed: Bool
    var rootTextTailMeaningVerified: Bool; var readyToSell: Bool

    static func read(from package: RemarkablePackage, report: RemarkablePreservationReport) throws -> Self? {
        guard package.version == 2 else { return nil }
        guard let data = package.files["referenceRecovery"]?.data else { throw RemarkableImportError.invalid }
        let value = try JSONDecoder().decode(Self.self, from: data)
        try value.validate(package: package, report: report)
        return value
    }

    private static func checked(_ file: RemarkablePackage.File) throws {
        guard file.byteCount > 0, file.byteCount <= 100*1024*1024,
              file.byteCount == file.data.count,
              file.sha256 == SHA256.hash(data: file.data).map({ String(format: "%02x", $0) }).joined()
        else { throw RemarkableImportError.checksum }
    }
    private static func pdf(_ file: RemarkablePackage.File, count: Int? = nil,
                            original: Bool = false) throws -> CGPDFDocument {
        try checked(file)
        guard let provider = CGDataProvider(data: file.data as CFData), let pdf = CGPDFDocument(provider),
              !pdf.isEncrypted, (1...500).contains(pdf.numberOfPages),
              count == nil || pdf.numberOfPages == count else { throw RemarkableImportError.invalid }
        if !original, !PDFResourceCheck.affectedPages(pdf).isEmpty { throw RemarkableImportError.invalid }
        return pdf
    }
    private static func page(_ document: CGPDFDocument, _ index: Int) throws -> CGPDFPage {
        guard index >= 0, let page = document.page(at: index+1) else { throw RemarkableImportError.invalid }
        let media = page.getBoxRect(.mediaBox)
        guard page.rotationAngle == 0, media.origin == .zero, page.getBoxRect(.cropBox) == media,
              media.width.isFinite, media.height.isFinite, media.width > 0, media.height > 0
        else { throw RemarkableImportError.invalid }
        return page
    }
    private static func zeroComparisons(_ rows: [RemarkableReferenceCandidate.Pixels]) -> Bool {
        rows.map(\.dpi) == [72,144,288] && rows.allSatisfy {
            $0.pixels > 0 && $0.pixels <= 16_000_000 && $0.changed_pixels == 0 && $0.max_channel_difference == 0
        }
    }
    private static func samePixels(_ first: [CGPDFPage], _ second: [CGPDFPage], stage: String) throws {
        for scale in [1,2] {
            let a = try RemarkableReferenceCandidate.pixels(first, scale: scale)
            let b = try RemarkableReferenceCandidate.pixels(second, scale: scale, referenceInkOnBackdrop: second.count > 1)
            guard a == b else {
                let different = zip(a,b).filter { pair in pair.0 != pair.1 }.count
                print("STILL_RECOVERY_RENDER_MISMATCH stage=\(stage) scale=\(scale) differentBytes=\(different) sizes=\(a.count),\(b.count)")
                throw RemarkableImportError.referenceRendering
            }
        }
    }

    func validate(package: RemarkablePackage, report: RemarkablePreservationReport) throws {
        guard format == "still.remarkable-reference-recovery", version == 1, package.version == 2,
              !nativeAppVerified, !editableStrokesReconstructed, !rootTextTailMeaningVerified, !readyToSell,
              originalIssue == "unresolved-gsa", UUID(uuidString: copiedDocumentID) != nil,
              copiedDocumentID != package.document.id, UUID(uuidString: witness.documentID) != nil,
              witness.template == "P Lines small", witness.sceneSHA256.count == 64,
              witness.sceneSHA256.allSatisfy(\.isHexDigit),
              sourceNativeSHA256 == package.files["native"]?.sha256,
              sourcePDFSHA256 == package.files["referencePDF"]?.sha256,
              referencePDFSHA256 == package.files["recoveredReferencePDF"]?.sha256,
              (1...500).contains(pages.count), report.pages.count == pages.count,
              report.native_page_count == pages.count, report.reference_pdf_page_count == pages.count,
              report.reference_pdf_structure_passed == false,
              report.recovered_reference_pdf_page_count == pages.count,
              let originalFile = package.files["referencePDF"], let activeFile = package.files["recoveredReferencePDF"],
              let inspectionData = package.files["inspection"]?.data else { throw RemarkableImportError.invalid }
        let inspection = try JSONDecoder().decode(SourceInspection.self, from: inspectionData)
        guard inspection.page_order == report.pages.map(\.id),
              Set(inspection.members.map(\.name)).count == inspection.members.count,
              Set(pages.map(\.sourceID)).count == pages.count,
              Set(pages.map(\.copiedPageID)).count == pages.count else { throw RemarkableImportError.invalid }
        let members = Dictionary(uniqueKeysWithValues: inspection.members.map { ($0.name,$0) })
        for archive in [copiedNative,witness.native] {
            try Self.checked(archive)
            guard archive.data.starts(with: [0x50,0x4b,0x03,0x04]) else { throw RemarkableImportError.invalid }
        }
        let original = try Self.pdf(originalFile, count: pages.count, original: true)
        guard PDFResourceCheck.affectedPages(original) == Array(1...pages.count) else { throw RemarkableImportError.invalid }
        let active = try Self.pdf(activeFile, count: pages.count)
        let copied = try Self.pdf(copiedPDF, count: pages.count)
        let witnessDocument = try Self.pdf(witness.pdf)
        let witnessPaper = try Self.pdf(witness.paperPDF, count: 1)
        let witnessInk = try Self.pdf(witness.inkPDF, count: 1)
        let witnessPage = try Self.page(witnessDocument,witness.pageIndex)
        let paperWitness = try Self.page(witnessPaper,0), inkWitness = try Self.page(witnessInk,0)
        guard paperWitness.getBoxRect(.mediaBox) == witnessPage.getBoxRect(.mediaBox),
              inkWitness.getBoxRect(.mediaBox) == witnessPage.getBoxRect(.mediaBox) else { throw RemarkableImportError.invalid }
        try Self.samePixels([witnessPage],[paperWitness,inkWitness],stage:"witness")
        for (index,row) in pages.enumerated() {
            let source = report.pages[index], proof = row.separationProof
            guard source.number == index+1, row.referencePageIndex == index,
                  row.sourceID == source.id, UUID(uuidString: row.sourceID) != nil,
                  UUID(uuidString: row.copiedPageID) != nil,
                  row.originalTemplate == "Blank", source.template.reference == row.originalTemplate,
                  row.copiedTemplate == witness.template,
                  row.sourceSceneSHA256 == row.copiedSceneSHA256,
                  row.sourceSceneSHA256 == members[package.document.id+"/"+row.sourceID+".rm"]?.sha256,
                  source.ink.count == 1, source.ink[0].page_settings?.template_visible == true,
                  proof.schema == 1, proof.source_scene_sha256 == row.sourceSceneSHA256,
                  proof.reference_pdf_sha256 == copiedPDF.sha256, proof.reference_page_index == index,
                  proof.template_name == witness.template, proof.witness_scene_sha256 == witness.sceneSHA256,
                  proof.witness_pdf_sha256 == witness.pdf.sha256, proof.witness_page_index == witness.pageIndex,
                  proof.device_copy_scene_bytes_verified == true, proof.root_text_tail_meaning_verified == false,
                  proof.geometry_and_style_preserved, !proof.editable_strokes_reconstructed,
                  !proof.native_layer_identity_recovered_from_pdf, !proof.original_template_svg_recovered,
                  !proof.native_app_verified, proof.paper_sha256 == row.devicePaperPDF.sha256,
                  proof.ink_sha256 == row.inkPDF.sha256, Self.zeroComparisons(proof.recomposition_pixels),
                  Self.zeroComparisons(row.originalExportPixelControls) else { throw RemarkableImportError.invalid }
            let activePage = try Self.page(active,index), copiedPage = try Self.page(copied,index)
            let originalPage = try Self.page(original,index)
            let blankDocument = try Self.pdf(row.blankPaperPDF,count:1)
            let paperDocument = try Self.pdf(row.devicePaperPDF,count:1)
            let inkDocument = try Self.pdf(row.inkPDF,count:1)
            let blank = try Self.page(blankDocument,0), paper = try Self.page(paperDocument,0), ink = try Self.page(inkDocument,0)
            let bounds = activePage.getBoxRect(.mediaBox)
            guard [originalPage,copiedPage,blank,paper,ink,paperWitness].allSatisfy({ $0.getBoxRect(.mediaBox) == bounds })
            else { throw RemarkableImportError.invalid }
            try withExtendedLifetime([original,active,copied,witnessDocument,witnessPaper,witnessInk,blankDocument,paperDocument,inkDocument]) {
                try Self.samePixels([paper],[paperWitness],stage:"paper-\(index)")
                try Self.samePixels([copiedPage],[paper,ink],stage:"copy-\(index)")
                try Self.samePixels([activePage],[blank,ink],stage:"display-parts-\(index)")
                try Self.samePixels([activePage],[ink],stage:"display-ink-\(index)")
            }
        }
    }

    func addingArtwork(to backup: PortableBackup) throws -> PortableBackup {
        guard backup.library.notebooks.count == 1, backup.library.notebooks[0].pages.count == pages.count else { throw RemarkableImportError.invalid }
        var result = backup
        for row in pages {
            let paperName = "\(UUID().uuidString).pdf", inkName = "\(UUID().uuidString).pdf"
            result.assets[paperName] = row.blankPaperPDF.data; result.assets[inkName] = row.inkPDF.data
            result.library.notebooks[0].pages[row.referencePageIndex].referenceArtwork = ReferenceArtwork(
                paper: PDFPageReference(file: paperName,index:0), ink: PDFPageReference(file:inkName,index:0))
        }
        return result
    }
}
