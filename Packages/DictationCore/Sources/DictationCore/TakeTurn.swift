import Foundation

/// When a take may use the recognizer.
///
/// The next take can be said while the last one is still being written, and is
/// cut into pieces as it is said. Its pieces wait here: a person waits for the
/// words of the last one, and the recognizer can only be asked about the sound
/// it heard last.
final class TakeTurn: @unchecked Sendable {
    private let lock = NSLock()
    /// Nil until it is decided.
    private var decision: Bool?
    private var waiting: [UUID: CheckedContinuation<Void, Never>] = [:]

    var hasCome: Bool { lock.withLock { decision == true } }

    /// The recognizer is free for this take.
    func come() { decide(true) }

    /// The take was thrown away, and nothing of it is recognized any more.
    func neverComes() { decide(false) }

    /// Throws when the take, or the task that asks, was thrown away meanwhile.
    func wait() async throws {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let isOver = lock.withLock {
                    if decision != nil || Task.isCancelled { return true }
                    waiting[id] = continuation
                    return false
                }
                if isOver { continuation.resume() }
            }
        } onCancel: {
            lock.withLock { waiting.removeValue(forKey: id) }?.resume()
        }
        guard hasCome, !Task.isCancelled else { throw CancellationError() }
    }

    private func decide(_ comes: Bool) {
        let freed = lock.withLock {
            if decision == nil { decision = comes }
            defer { waiting = [:] }
            return Array(waiting.values)
        }
        freed.forEach { $0.resume() }
    }
}
