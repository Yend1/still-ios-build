import Foundation

struct SyncCheckpoint: Codable, Equatable {
    var spaceID: UUID
    var snapshotID: String
}

/// One atomic local save contains both the library and its applied sync revision.
/// Portable backups still contain Library only, so restoring one never reconnects
/// a device to another installation's sync session.
struct LocalLibraryState: Codable {
    enum ReadError: LocalizedError {
        case unsupported
        var errorDescription: String? { "This library uses a newer or unsupported Still format. Its saved data has been preserved." }
    }
    var format = "still.local-library"
    var version = 1
    var library: Library
    var checkpoint: SyncCheckpoint? = nil

    private struct Header: Decodable { var format: String? }
    static func decode(_ data: Data) throws -> LocalLibraryState {
        let decoder = JSONDecoder()
        let header = try decoder.decode(Header.self, from: data)
        var state: LocalLibraryState
        if let format = header.format {
            guard format == "still.local-library" else { throw ReadError.unsupported }
            state = try decoder.decode(LocalLibraryState.self, from: data)
            guard state.version == 1 else { throw ReadError.unsupported }
            if let checkpoint = state.checkpoint {
                guard SyncSnapshot.isDigest(checkpoint.snapshotID) else { throw NotebookStore.StoreError.invalidBackup }
            }
        } else {
            state = LocalLibraryState(library: try decoder.decode(Library.self, from: data))
        }
        guard (1...Library.currentVersion).contains(state.library.version) else { throw ReadError.unsupported }
        try state.library.prepareFolders()
        return state
    }
}
