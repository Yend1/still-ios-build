import Foundation
import UIKit
import CryptoKit
import Darwin

/// An isolated, rendered proposal. Construction never writes the live library
/// or adds files to its Assets directory. Only the store can apply the proposal.
@MainActor final class RemarkableNotebookUpgradeStage {
    enum Failure: LocalizedError, Equatable {
        case changed, differentStore, appearance, consumed
        var errorDescription: String? {
            switch self {
            case .changed: return "This notebook changed after review. Review it again to include your latest work."
            case .differentStore: return "This review belongs to a different library."
            case .appearance: return "The editable page does not exactly reproduce its original appearance. Your current notebook was kept."
            case .consumed: return "This review has already been applied or dismissed. Review the current notebook again."
            }
        }
    }
    struct Comparison {
        let pageID: UUID
        let originalArtworkOnly: Bool
        let warm: Bool
        let scale: Int
        let pixels: Int
        let sha256: String
    }

    let plan: RemarkableNotebookUpgrade
    let root: URL
    let comparisons: [Comparison]
    let skippedPageIDs: Set<UUID>
    /// Frozen before/after inputs for the read-only review. Live Assets stays untouched.
    let previewAssets: URL
    private let previewDevice: dev_t
    private let previewInode: ino_t
    private let files: SyncAssetStage
    private var consumed = false

    private init(plan: RemarkableNotebookUpgrade, root: URL, comparisons: [Comparison], skippedPageIDs: Set<UUID>,
                 files: SyncAssetStage, previewAssets: URL) throws {
        self.plan = plan; self.root = root; self.comparisons = comparisons; self.files = files
        self.skippedPageIDs = skippedPageIDs
        self.previewAssets = previewAssets
        var stamp = stat()
        guard lstat(previewAssets.path, &stamp) == 0,
              stamp.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else { throw Failure.changed }
        previewDevice = stamp.st_dev; previewInode = stamp.st_ino
    }

    deinit { Self.removePreview(previewAssets,device: previewDevice,inode: previewInode) }

    private nonisolated static func removePreview(_ url: URL, device: dev_t, inode: ino_t) {
        var stamp = stat()
        if lstat(url.path, &stamp) == 0, stamp.st_dev == device, stamp.st_ino == inode,
           stamp.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) { try? FileManager.default.removeItem(at: url) }
    }

    static func readAsset(_ name: String, assets: URL) throws -> Data {
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains("\\"),
              !name.contains(":"), !name.utf8.contains(0),
              URL(fileURLWithPath: name).lastPathComponent == name else { throw NotebookStore.StoreError.invalidBackup }
        let url = assets.appendingPathComponent(name)
        let values = try url.resourceValues(forKeys: [.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size > 0, size <= 100*1024*1024 else { throw NotebookStore.StoreError.invalidBackup }
        let data = try Data(contentsOf: url)
        guard data.count == size else { throw Failure.changed }
        return data
    }

    static func prepare(plan: RemarkableNotebookUpgrade, root: URL,
                        progress: (Int,Int) -> Void = { _,_ in }) async throws -> RemarkableNotebookUpgradeStage {
        try Task.checkCancellation()
        let assets = root.appendingPathComponent("Assets",isDirectory: true)
        let sourceNames = Library(notebooks: [plan.before],folders: [],folderNodes: []).referencedAssetNames
        var payloads: [String: Data] = [:]
        for name in sourceNames {
            try Task.checkCancellation()
            payloads[name] = try readAsset(name,assets: assets)
        }
        guard try plan.matchesCurrent(plan.before,readAsset: { name in
            guard let value = payloads[name] else { throw Failure.changed }; return value
        }) else { throw Failure.changed }
        for (name,data) in plan.addedAssets {
            guard payloads[name] == nil, !FileManager.default.fileExists(atPath: assets.appendingPathComponent(name).path)
            else { throw Failure.changed }
            payloads[name] = data
        }
        // The containing library owns the folder graph. Validate both notebooks
        // without changing that graph or the real notebook's folder identity.
        for var book in [plan.before,plan.after] {
            book.folder = nil; book.folderID = nil
            _ = try NotebookStore.validatedBackupLibrary(PortableBackup(
                library: Library(notebooks: [book],folders: [],folderNodes: []),assets: payloads))
        }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("Still-upgrade-"+UUID().uuidString,isDirectory: true)
        try FileManager.default.createDirectory(at: scratch,withIntermediateDirectories: true)
        var retainedForReview = false
        defer { if !retainedForReview { try? FileManager.default.removeItem(at: scratch) } }
        // Rendering needs page artwork, not another copy of the raw tablet
        // archive. Its bytes remain checked above and guarded again at commit.
        let previewNames = Set((plan.before.pages + plan.after.pages).flatMap(\.assetNames))
        for (name,data) in payloads where previewNames.contains(name) {
            try Task.checkCancellation()
            // Validation above checks references; this also checks every name
            // before it is used to write an isolated rendering input.
            guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains("\\"),
                  !name.contains(":"), !name.utf8.contains(0),
                  URL(fileURLWithPath: name).lastPathComponent == name else { throw NotebookStore.StoreError.invalidBackup }
            let url = scratch.appendingPathComponent(name)
            try data.write(to: url,options: [.atomic,.completeFileProtectionUntilFirstUserAuthentication])
            guard try Data(contentsOf: url) == data else { throw Failure.changed }
        }
        var comparisons: [Comparison] = []
        var verified = Set<UUID>()
        var completed = 0
        let changed = Set(plan.changedPageIDs), translated = Set(plan.translatedPageIDs)
        let total = changed.count * 8
        for index in plan.before.pages.indices where changed.contains(plan.before.pages[index].id) {
            let before = plan.before.pages[index], after = plan.after.pages[index]
            var originalBefore = before, originalAfter = after
            var comparisonBefore = before, comparisonAfter = after
            originalBefore.layers = []; originalBefore.text = ""; originalBefore.quickNotes = nil
            originalAfter.text = ""; originalAfter.quickNotes = nil
            if translated.contains(before.id) {
                // Check the fully visible original independently of the
                // user's current paper/ink switches. The second comparison
                // below verifies their actual saved display state.
                originalBefore.referenceArtwork = nil
                originalAfter.originalTemplateVisible = true
                let visible = plan.originalNativeVisibility[before.id] ?? []
                originalAfter.layers = plan.recoveredLayers(on: index).map { layer in
                    var layer = layer
                    layer.visible = visible.contains(layer.id)
                    return layer
                }
            } else {
                originalAfter.layers = []
                // Force the separated paper/ink path for this comparison. The
                // normal unchanged view intentionally retains the complete PDF.
                originalAfter.pdf = nil
                if plan.revisedReferencePageIDs.contains(before.id) {
                    // Reassigning art changes isolated views by design. Check
                    // the whole page against the original export and retain
                    // the user's switch choices in the proposed notebook.
                    originalBefore.referenceArtwork = nil
                    originalAfter.referenceArtwork?.showsPaper = true
                    originalAfter.referenceArtwork?.showsInk = true
                    comparisonBefore.referenceArtwork?.showsPaper = true
                    comparisonBefore.referenceArtwork?.showsInk = true
                    comparisonAfter.referenceArtwork?.showsPaper = true
                    comparisonAfter.referenceArtwork?.showsInk = true
                }
            }
            var pageComparisons: [Comparison] = []
            checkPage: for originalOnly in [true,false] {
                for warm in [false,true] {
                    for scale in [1,2] {
                        await Task.yield()
                        try Task.checkCancellation()
                        let comparison = try autoreleasepool { () throws -> Comparison? in
                            let a = try pixels(originalOnly ? originalBefore : comparisonBefore,assets: scratch,warm: warm,scale: scale)
                            let b = try pixels(originalOnly ? originalAfter : comparisonAfter,assets: scratch,warm: warm,scale: scale)
                            guard a.width == b.width, a.height == b.height, a.data == b.data else { return nil }
                            return Comparison(pageID: before.id,originalArtworkOnly: originalOnly,warm: warm,
                                scale: scale,pixels: a.width*a.height,
                                sha256: SHA256.hash(data: a.data).map { String(format: "%02x",$0) }.joined())
                        }
                        guard let comparison else { break checkPage }
                        pageComparisons.append(comparison)
                        progress(completed + pageComparisons.count,total)
                    }
                }
            }
            completed += 8
            if pageComparisons.count == 8 {
                verified.insert(before.id)
                comparisons.append(contentsOf: pageComparisons)
            } else {
                progress(completed,total)
            }
        }
        guard !verified.isEmpty else { throw Failure.appearance }
        try Task.checkCancellation()
        let approved = plan.retainingPages(verified)
        for name in plan.addedAssets.keys where approved.addedAssets[name] == nil {
            payloads.removeValue(forKey: name)
            try FileManager.default.removeItem(at: scratch.appendingPathComponent(name))
        }
        // Include all existing notebook assets: their verified file identities
        // are checked again at commit, even if they were not changed by the plan.
        let files = try SyncAssetStage(files: payloads,root: root,cancellation: SyncCancellation())
        let result = try RemarkableNotebookUpgradeStage(plan: approved,root: root,comparisons: comparisons,
                                                       skippedPageIDs: changed.subtracting(verified),
                                                       files: files,previewAssets: scratch)
        retainedForReview = true
        return result
    }

    private static func pixels(_ page: NotePage, assets: URL, warm: Bool, scale: Int) throws -> (data: Data,width: Int,height: Int) {
        let size = page.canvas.size
        let width = ceil(size.width*CGFloat(scale)), height = ceil(size.height*CGFloat(scale))
        guard page.canvas.isValid, width > 0, height > 0, width*height <= 16_000_000,
              width <= 8192, height <= 8192 else { throw RemarkableImportError.tooLarge }
        let format = UIGraphicsImageRendererFormat(); format.scale = CGFloat(scale); format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(size: size,format: format).image { renderer in
            PageRenderer.draw(page: page,assets: assets,in: renderer.cgContext,warm: warm)
        }
        guard let cg = image.cgImage,
              let context = CGContext(data: nil,width: cg.width,height: cg.height,bitsPerComponent: 8,
                bytesPerRow: cg.width*4,space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let bytes = context.data
        else { throw Failure.appearance }
        context.draw(cg,in: CGRect(x: 0,y: 0,width: cg.width,height: cg.height))
        return (Data(bytes: bytes,count: cg.width*cg.height*4),cg.width,cg.height)
    }

    func commit(_ save: () throws -> Void) throws {
        guard !consumed else { throw Failure.consumed }
        consumed = true
        try files.commit(save)
    }
    func discard() {
        consumed = true; files.discard()
        Self.removePreview(previewAssets,device: previewDevice,inode: previewInode)
    }
}
