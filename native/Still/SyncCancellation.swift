import Foundation

/// A cancellation handler may run on any thread while file coordination waits.
/// All mutable state is protected by the lock; no notebook data is stored here.
final class SyncCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var coordinator: NSFileCoordinator?
    func cancel() {
        lock.lock(); cancelled = true; let current = coordinator; lock.unlock()
        current?.cancel()
    }
    func check() throws {
        lock.lock(); let value = cancelled; lock.unlock()
        if value { throw CancellationError() }
    }
    func register(_ value: NSFileCoordinator) {
        lock.lock(); coordinator = value; let stopped = cancelled; lock.unlock()
        if stopped { value.cancel() }
    }
    func unregister(_ value: NSFileCoordinator) {
        lock.lock(); if coordinator === value { coordinator = nil }; lock.unlock()
    }
}
