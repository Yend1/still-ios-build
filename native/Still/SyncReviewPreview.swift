import Foundation
import Darwin

/// A disposable, read-only rendering copy of one reviewed page. Only its visual
/// assets are loaded; notebook archives and unrelated pages are never copied.
final class SyncReviewPreview {
    let page: NotePage
    let assets: URL
    private let device: dev_t
    private let inode: ino_t

    init(version: SyncReview.PageVersion, history: SyncHistory) throws {
        page = version.page
        assets = FileManager.default.temporaryDirectory.appendingPathComponent("Still-Sync-Review-" + UUID().uuidString, isDirectory: true)
        try Task.checkCancellation()
        guard Set(version.assets.keys) == Set(page.assetNames), mkdir(assets.path, 0o700) == 0 else { throw SyncHistory.Failure.invalid }
        var info = stat()
        guard lstat(assets.path, &info) == 0 else {
            try? FileManager.default.removeItem(at: assets); throw SyncHistory.Failure.invalid
        }
        device = info.st_dev; inode = info.st_ino
        do {
            for (name, record) in version.assets {
                try Task.checkCancellation()
                guard URL(fileURLWithPath: name).lastPathComponent == name, !name.contains("\\") else { throw SyncHistory.Failure.invalid }
                try history.reviewAsset(record).write(to: assets.appendingPathComponent(name), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
            try Task.checkCancellation()
        } catch { removeOwnedDirectory(); throw error }
    }
    deinit { removeOwnedDirectory() }
    private func removeOwnedDirectory() {
        var info = stat()
        if lstat(assets.path, &info) == 0, info.st_dev == device, info.st_ino == inode,
           info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) { try? FileManager.default.removeItem(at: assets) }
    }
}
