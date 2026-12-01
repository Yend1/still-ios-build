import Foundation

/// An immutable cut request. Rasterization, validation and PNG encoding can
/// run away from the editor while the rollers continue to advance.
struct ShredderCut {
    let mark: ShredderLedger.Mark
    let page: NotePage
    let prior: ShredderLedger.Record?
    let fraction: Double
    let assets: URL
    let warm: Bool

    struct Result {
        let cut: ShredderCut
        let remnant: NotePage?
        let files: [URL]
        func discard() { for file in files { try? FileManager.default.removeItem(at: file) } }
    }

    func prepare() throws -> Result {
        var files: [URL] = []
        do {
            if prior == nil || fraction == 1 {
                try PageRenderer.validateAssets(page: page, assets: assets)
                if let prior { try PageRenderer.validateAssets(page: prior.original, assets: assets) }
            }
            let remaining = fraction < 1
                ? try ShredderPage.remnant(page, newHeight: (prior?.original ?? page).canvas.height * (1 - fraction),
                                           assets: assets, warm: warm, created: &files)
                : nil
            return Result(cut: self, remnant: remaining, files: files)
        } catch {
            for file in files { try? FileManager.default.removeItem(at: file) }
            throw error
        }
    }
}

actor ShredderCutWorker {
    func prepare(_ cut: ShredderCut) throws -> ShredderCut.Result {
        try Task.checkCancellation()
        return try autoreleasepool { try cut.prepare() }
    }
}
