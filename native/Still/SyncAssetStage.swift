import Foundation
import Darwin

/// Prepare immutable local assets away from the UI actor. The final commit only
/// checks file identities and renames prepared files; it never rereads payloads.
/// A stage has one owner and is consumed synchronously by the store.
final class SyncAssetStage {
    private static let leaseName = ".still-sync-owner"
    private struct Ownership: Codable {
        var format = "still.sync-stage"
        var version = 1
        let name: String
        let rootDevice: Int64
        let rootInode: UInt64
        let stageDevice: Int64
        let stageInode: UInt64
    }
    private struct Stamp: Equatable {
        let device: dev_t
        let inode: ino_t
        let mode: mode_t
        let owner: uid_t
        let size: off_t
        let modifiedSeconds: Int
        let modifiedNanos: Int
        let changedSeconds: Int
        let changedNanos: Int

        init(_ url: URL, directory: Bool = false) throws {
            var value = stat()
            guard lstat(url.path, &value) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            guard value.st_mode & mode_t(S_IFMT) == mode_t(directory ? S_IFDIR : S_IFREG) else {
                throw SyncHistory.Failure.invalid
            }
            device = value.st_dev; inode = value.st_ino; mode = value.st_mode; owner = value.st_uid
            size = value.st_size
            modifiedSeconds = value.st_mtimespec.tv_sec; modifiedNanos = value.st_mtimespec.tv_nsec
            changedSeconds = value.st_ctimespec.tv_sec; changedNanos = value.st_ctimespec.tv_nsec
        }
        func sameDirectory(as other: Stamp) -> Bool {
            device == other.device && inode == other.inode && mode == other.mode && owner == other.owner
        }
    }
    private struct Entry {
        let name: String
        let existing: Bool
        let stamp: Stamp
    }
    let directory: URL
    private let root: URL
    private let assets: URL
    private let rootStamp: Stamp
    private let assetsStamp: Stamp
    private let stageStamp: Stamp
    private var entries: [Entry] = []
    private var consumed = false
    private var leaseDescriptor: Int32 = -1

    init(files: [String: Data], root: URL, cancellation: SyncCancellation,
         progress: @Sendable () -> Void = {}) throws {
        self.root = root
        assets = root.appendingPathComponent("Assets", isDirectory: true)
        rootStamp = try Stamp(root, directory: true)
        assetsStamp = try Stamp(assets, directory: true)
        _ = try Self.removeAbandoned(root: root, cancellation: cancellation)
        directory = root.appendingPathComponent(".sync-stage-" + UUID().uuidString, isDirectory: true)
        try cancellation.check(); try Task.checkCancellation()
        guard mkdir(directory.path, 0o700) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        do { stageStamp = try Stamp(directory, directory: true) }
        catch { try? FileManager.default.removeItem(at: directory); throw error }
        do {
            leaseDescriptor = try Self.createLease(directory: directory, rootStamp: rootStamp, stageStamp: stageStamp)
            for name in files.keys.sorted() {
                try cancellation.check(); try Task.checkCancellation()
                guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains("\\"),
                      let data = files[name], !data.isEmpty, data.count <= SyncSnapshot.maximumAssetBytes else {
                    throw SyncHistory.Failure.invalid
                }
                let destination = assets.appendingPathComponent(name)
                let existing: Stamp?
                do { existing = try Stamp(destination) }
                catch let error as POSIXError where error.code == .ENOENT { existing = nil }
                if let existing {
                    guard existing.size == data.count, try Data(contentsOf: destination) == data,
                          try Stamp(destination) == existing else { throw SyncHistory.Failure.invalid }
                    entries.append(Entry(name: name, existing: true, stamp: existing))
                } else {
                    let staged = directory.appendingPathComponent(name)
                    try data.write(to: staged, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                    entries.append(Entry(name: name, existing: false, stamp: try Stamp(staged)))
                }
                progress()
            }
            try cancellation.check(); try Task.checkCancellation()
            try validateDirectories()
        } catch { discard(); throw error }
    }

    deinit { discard() }

    func discard() {
        // Only remove the exact directory created by this stage. A replaced
        // directory or symlink belongs to somebody else and must be preserved.
        if let current = try? Stamp(directory, directory: true), stageStamp.sameDirectory(as: current) {
            try? FileManager.default.removeItem(at: directory)
        }
        consumed = true
        if leaseDescriptor >= 0 { close(leaseDescriptor); leaseDescriptor = -1 }
    }

    /// Only completed ownership records with an available exclusive lease qualify.
    /// Legacy/unmarked stages and anything with an unexpected identity are retained.
    @discardableResult static func removeAbandoned(root: URL, cancellation: SyncCancellation) throws -> Int {
        try cancellation.check(); try Task.checkCancellation()
        let rootStamp = try Stamp(root, directory: true)
        guard rootStamp.owner == geteuid() else { return 0 }
        let children = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        var removed = 0
        for child in children where child.lastPathComponent.hasPrefix(".sync-stage-") {
            try cancellation.check(); try Task.checkCancellation()
            guard let id = UUID(uuidString: String(child.lastPathComponent.dropFirst(".sync-stage-".count))),
                  child.lastPathComponent == ".sync-stage-" + id.uuidString else { continue }
            if removeIfAbandoned(child, root: root, rootStamp: rootStamp) { removed += 1 }
        }
        return removed
    }

    private static func createLease(directory: URL, rootStamp: Stamp, stageStamp: Stamp) throws -> Int32 {
        let url = directory.appendingPathComponent(leaseName)
        let fd = open(url.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        do {
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw POSIXError(.EBUSY) }
            let record = Ownership(name: directory.lastPathComponent,
                rootDevice: Int64(rootStamp.device), rootInode: UInt64(rootStamp.inode),
                stageDevice: Int64(stageStamp.device), stageInode: UInt64(stageStamp.inode))
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            try handle.write(contentsOf: JSONEncoder().encode(record))
            guard fsync(fd) == 0 else { throw POSIXError(.EIO) }
            return fd
        } catch { close(fd); throw error }
    }

    private static func removeIfAbandoned(_ directory: URL, root: URL, rootStamp: Stamp) -> Bool {
        guard let stageStamp = try? Stamp(directory, directory: true), stageStamp.owner == geteuid() else { return false }
        let url = directory.appendingPathComponent(leaseName)
        let fd = open(url.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var lease = stat()
        guard fstat(fd, &lease) == 0, lease.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              lease.st_uid == geteuid(), lease.st_nlink == 1, lease.st_size > 0, lease.st_size <= 4096,
              flock(fd, LOCK_EX | LOCK_NB) == 0 else { return false }
        do {
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            guard let bytes = try handle.read(upToCount: 4097), bytes.count <= 4096 else { return false }
            let record = try JSONDecoder().decode(Ownership.self, from: bytes)
            guard record.format == "still.sync-stage", record.version == 1,
                  record.name == directory.lastPathComponent,
                  record.rootDevice == Int64(rootStamp.device), record.rootInode == UInt64(rootStamp.inode),
                  record.stageDevice == Int64(stageStamp.device), record.stageInode == UInt64(stageStamp.inode),
                  rootStamp.sameDirectory(as: try Stamp(root, directory: true)),
                  stageStamp.sameDirectory(as: try Stamp(directory, directory: true)) else { return false }
            let currentLease = try Stamp(url)
            guard currentLease.device == lease.st_dev, currentLease.inode == lease.st_ino else { return false }
            try FileManager.default.removeItem(at: directory)
            return true
        } catch { return false }
    }

    func commit(_ save: () throws -> Void) throws {
        guard !consumed else { throw SyncHistory.Failure.invalid }
        consumed = true
        var installed: [(URL, Stamp)] = [], saved = false
        defer {
            if !saved {
                for (file, stamp) in installed {
                    if let current = try? Stamp(file), current == stamp { try? FileManager.default.removeItem(at: file) }
                }
            }
            discard()
        }
        try validateDirectories()
        // Check every verified file before installing any of the new files.
        // ctime detects in-place edits even when size and mtime are restored.
        for entry in entries {
            let source = (entry.existing ? assets : directory).appendingPathComponent(entry.name)
            guard try Stamp(source) == entry.stamp else { throw SyncHistory.Failure.invalid }
        }
        for entry in entries where !entry.existing {
            let source = directory.appendingPathComponent(entry.name)
            let destination = assets.appendingPathComponent(entry.name)
            // FileManager refuses an existing destination instead of replacing it.
            try FileManager.default.moveItem(at: source, to: destination)
            installed.append((destination, try Stamp(destination)))
        }
        try save()
        saved = true
    }

    private func validateDirectories() throws {
        guard rootStamp.sameDirectory(as: try Stamp(root, directory: true)),
              assetsStamp.sameDirectory(as: try Stamp(assets, directory: true)),
              stageStamp.sameDirectory(as: try Stamp(directory, directory: true)) else { throw SyncHistory.Failure.invalid }
    }
}
