import Foundation
import CryptoKit
import PDFKit
import CoreGraphics

struct RemarkableReferenceCandidate: Decodable {
    struct Pixels: Decodable {
        var dpi: Int; var pixels: Int; var changed_pixels: Int; var max_channel_difference: Int
    }
    struct Proof: Decodable {
        var schema: Int
        var source_scene_sha256: String
        var reference_pdf_sha256: String
        var reference_page_index: Int
        var template_name: String
        var paper_sha256: String
        var ink_sha256: String
        var geometry_and_style_preserved: Bool
        var recomposition_pixels: [Pixels]
        var editable_strokes_reconstructed: Bool
        var native_layer_identity_recovered_from_pdf: Bool
        var original_template_svg_recovered: Bool
        var native_app_verified: Bool
        var witness_scene_sha256: String? = nil
        var witness_pdf_sha256: String? = nil
        var witness_page_index: Int? = nil
        var device_copy_scene_bytes_verified: Bool? = nil
        var root_text_tail_meaning_verified: Bool? = nil
    }
    struct Page: Decodable {
        var sourceID: String; var referencePageIndex: Int; var template: String
        var paperPDF: RemarkablePackage.File; var inkPDF: RemarkablePackage.File
        var proof: Proof
    }
    struct PageResult: Decodable {
        var sourceID: String; var referencePageIndex: Int; var status: String; var reason: String?
    }
    private struct Inspection: Decodable { var still_reference_candidate: RemarkableReferenceCandidate? }
    var format: String; var version: Int
    var nativeSHA256: String; var referencePDFSHA256: String
    var editableStrokesReconstructed: Bool; var nativeLayerIdentityRecovered: Bool
    var nativeRenderingVerified: Bool
    var pages: [Page]; var pageResults: [PageResult]

    static func read(from package: RemarkablePackage, report: RemarkablePreservationReport) throws -> Self? {
        guard let data = package.files["inspection"]?.data else { throw RemarkableImportError.invalid }
        let value = try JSONDecoder().decode(Inspection.self, from: data).still_reference_candidate
        try value?.validate(package: package, report: report)
        return value
    }

    func validate(package: RemarkablePackage, report: RemarkablePreservationReport) throws {
        guard format == "still.remarkable-reference-candidate", version == 1,
              !editableStrokesReconstructed, !nativeLayerIdentityRecovered, !nativeRenderingVerified,
              nativeSHA256 == package.files["native"]?.sha256,
              referencePDFSHA256 == package.files["referencePDF"]?.sha256,
              let data = package.files["referencePDF"]?.data, let pdf = PDFDocument(data: data), !pdf.isLocked,
              (1...500).contains(report.pages.count), pdf.pageCount == report.pages.count,
              pageResults.count == report.pages.count, !pages.isEmpty, pages.count <= report.pages.count,
              Set(pages.map(\.referencePageIndex)).count == pages.count,
              Set(pages.map(\.sourceID)).count == pages.count,
              Set(pageResults.map(\.sourceID)).count == pageResults.count else { throw RemarkableImportError.invalid }
        let selected = Set(pages.map(\.referencePageIndex))
        for (index, row) in pageResults.enumerated() {
            guard row.referencePageIndex == index, row.sourceID == report.pages[index].id,
                  UUID(uuidString: row.sourceID) != nil,
                  row.status == (selected.contains(index) ? "separated-vector-reference" : "reference-only"),
                  selected.contains(index) ? row.reason == nil : (row.reason?.isEmpty == false && (row.reason?.count ?? 0) <= 4000)
            else { throw RemarkableImportError.invalid }
        }
        for page in pages {
            guard report.pages.indices.contains(page.referencePageIndex) else { throw RemarkableImportError.invalid }
            let source = report.pages[page.referencePageIndex], proof = page.proof
            guard page.sourceID == source.id, page.template == source.template.reference,
                  !page.template.isEmpty, page.template.count <= 1000,
                  proof.schema == 1, proof.reference_pdf_sha256 == referencePDFSHA256,
                  proof.reference_page_index == page.referencePageIndex, proof.template_name == page.template,
                  proof.geometry_and_style_preserved, !proof.editable_strokes_reconstructed,
                  !proof.native_layer_identity_recovered_from_pdf, !proof.original_template_svg_recovered,
                  !proof.native_app_verified, proof.source_scene_sha256.count == 64,
                  proof.source_scene_sha256.allSatisfy({ $0.isHexDigit }),
                  proof.paper_sha256 == page.paperPDF.sha256, proof.ink_sha256 == page.inkPDF.sha256,
                  proof.recomposition_pixels.map(\.dpi) == [72,144,288],
                  proof.recomposition_pixels.allSatisfy({ $0.pixels > 0 && $0.pixels <= 16_000_000 && $0.changed_pixels == 0 && $0.max_channel_difference == 0 }),
                  source.ink.count == 1, source.ink[0].page_settings?.template_visible == true,
                  let original = pdf.page(at: page.referencePageIndex)?.pageRef else { throw RemarkableImportError.invalid }
            let media = original.getBoxRect(.mediaBox)
            guard original.rotationAngle == 0, original.getBoxRect(.cropBox) == media,
                  media.origin == .zero, media.width.isFinite, media.height.isFinite,
                  media.width > 0, media.height > 0 else { throw RemarkableImportError.invalid }
            var parts: [CGPDFPage] = []
            for file in [page.paperPDF, page.inkPDF] {
                guard file.byteCount > 0, file.byteCount <= 100*1024*1024,
                      file.byteCount == file.data.count,
                      file.sha256 == SHA256.hash(data: file.data).map({ String(format: "%02x", $0) }).joined(),
                      let provider = CGDataProvider(data: file.data as CFData), let document = CGPDFDocument(provider),
                      !document.isEncrypted, document.numberOfPages == 1, let part = document.page(at: 1),
                      part.rotationAngle == 0, part.getBoxRect(.mediaBox) == media,
                      part.getBoxRect(.cropBox) == media else { throw RemarkableImportError.invalid }
                parts.append(part)
            }
            // Check Apple's renderer too: a producer's recorded pass alone cannot
            // establish that our display/export engine recomposes the same marks.
            for scale in [1,2] {
                guard try Self.pixels([original], scale: scale) == Self.pixels(parts, scale: scale, referenceInkOnBackdrop: true) else {
                    throw RemarkableImportError.referenceRendering
                }
            }
        }
    }

    static func pixels(_ pages: [CGPDFPage], scale: Int, referenceInkOnBackdrop: Bool = false) throws -> Data {
        try Task.checkCancellation()
        guard let first = pages.first else { throw RemarkableImportError.invalid }
        let size = first.getBoxRect(.mediaBox).size
        let w = ceil(size.width * CGFloat(scale)), h = ceil(size.height * CGFloat(scale))
        guard w.isFinite, h.isFinite, w > 0, h > 0, w*h <= 16_000_000 else { throw RemarkableImportError.tooLarge }
        let width = Int(w), height = Int(h)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width*4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = context.data else { throw RemarkableImportError.invalid }
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0,y: 0,width: width,height: height))
        context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        for (index, page) in pages.enumerated() {
            context.saveGState()
            // Match NotebookPDF.draw(fillPaper:false): supported ink is replayed
            // against the destination paper. CGPDF page isolation can otherwise
            // change Darken and translucent marks at the paper/ink boundary.
            if referenceInkOnBackdrop, index > 0, let ink = PDFReferenceInk.parse(page) {
                ink.draw(in: context)
            } else { context.drawPDFPage(page) }
            context.restoreGState()
        }
        return Data(bytes: bytes, count: width*height*4)
    }

    func addingArtwork(to backup: PortableBackup) throws -> PortableBackup {
        guard backup.library.notebooks.count == 1 else { throw RemarkableImportError.invalid }
        var result = backup
        for source in pages {
            guard result.library.notebooks[0].pages.indices.contains(source.referencePageIndex) else { throw RemarkableImportError.invalid }
            let paperName = "\(UUID().uuidString).pdf", inkName = "\(UUID().uuidString).pdf"
            result.assets[paperName] = source.paperPDF.data; result.assets[inkName] = source.inkPDF.data
            result.library.notebooks[0].pages[source.referencePageIndex].referenceArtwork = ReferenceArtwork(
                paper: PDFPageReference(file: paperName, index: 0), ink: PDFPageReference(file: inkName, index: 0))
        }
        return result
    }
}
