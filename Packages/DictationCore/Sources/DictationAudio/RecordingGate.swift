import Foundation

/// One at a time in the whole app, so that a disk that hangs costs one thread and one file and
/// not one for every dictation.
///
/// Whoever comes while somebody is in waits a moment. Mostly that is the take before this one,
/// which is just closing its file, and that is over in milliseconds. Giving up at once cost the
/// new take its file, so its sound was missing in History, and a take longer than the memory
/// holds ended there.
final class RecordingGate: @unchecked Sendable {
    /// Bytes on their way into a file.
    static let writing = RecordingGate()
    /// At most one `fsync` that can't be stopped. If storage wedges, later recordings close
    /// their WAVs, which can be read already.
    static let settling = RecordingGate()

    /// No healthy disk needs so long, and one that hangs holds up nobody for longer.
    static let patience: Duration = .seconds(1)

    private let lock = NSLock()
    private var isTaken = false

    func tryEnter() -> Bool {
        lock.withLock {
            guard !isTaken else { return false }
            isTaken = true
            return true
        }
    }

    /// False: somebody was in for all that time, and the caller goes on without.
    func enter(within patience: Duration = RecordingGate.patience) async -> Bool {
        let end = ContinuousClock.now + patience
        while !tryEnter() {
            // No thread waits here: whoever is in may need this one to get out.
            guard ContinuousClock.now < end, (try? await Task.sleep(for: .milliseconds(5))) != nil else { return tryEnter() }
        }
        return true
    }

    func leave() {
        lock.withLock {
            precondition(isTaken)
            isTaken = false
        }
    }
}
