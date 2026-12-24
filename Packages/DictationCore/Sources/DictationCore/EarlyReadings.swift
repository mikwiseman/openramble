import Foundation

/// What a second recognizer hears in a take that is still being spoken.
///
/// The recognizer of the take reads every pause and every finished piece while
/// the key is still down (`StreamedSegmentRecognizer`). A second one asked only
/// at the end makes the person wait for all of its work. This lets it follow the
/// first one, stretch by stretch: what the first has just read, it reads too. At
/// the end only the stretch nobody has read yet is left.
///
/// **It never stands in the way of the take.** It begins a stretch when the
/// first recognizer is done with it, reads one at a time, and gives a pause up
/// as soon as the person speaks on. A reading that fails or is late is missing,
/// and the first one's words stand.
///
/// Several recognizers follow one take side by side, each through its own
/// `EarlyReadings`; `wants` is where each one says which language is its own.
public final class EarlyReadings<Reading: Sendable>: @unchecked Sendable {
    private struct Started {
        let task: Task<Reading?, Never>
        var isDone = false
    }

    private let readsPieces: Bool
    private let wants: @Sendable (_ text: String) -> Bool
    private let read: @Sendable (_ samples: [Float]) async -> Reading?

    private let lock = NSLock()
    /// The pieces cut so far, in samples of the take. They stay as they are.
    private var pieces: Set<Range<Int>> = []
    private var end = 0
    /// The pause that is running, which holds only until the person speaks on.
    private var pause: Range<Int>?
    private var readings: [Range<Int>: Started] = [:]
    /// The end of the chain that keeps the readings one at a time.
    private var last: Task<Reading?, Never>?
    private var isOver = false

    /// - Parameters:
    ///   - readsPieces: whether a take of several pieces is put together from
    ///     their readings. Without it only a stretch that begins with the take
    ///     is read early, because only that may turn out to be all of it.
    ///   - wants: whether a stretch in which the first recognizer wrote `text`
    ///     is for this one.
    ///   - read: what it hears, or nothing. It stops when its task is cancelled.
    public init(
        readsPieces: Bool,
        wants: @escaping @Sendable (_ text: String) -> Bool,
        read: @escaping @Sendable (_ samples: [Float]) async -> Reading?
    ) {
        self.readsPieces = readsPieces
        self.wants = wants
        self.read = read
    }

    /// The same events the recognizer of the take gets, just before it.
    public func submit(_ event: LiveSegmentEvent) {
        switch event {
        case let .commit(samples):
            guard !samples.isEmpty else { return }
            let piece = lock.withLock {
                let piece = end..<end + samples.count
                end = piece.upperBound
                pieces.insert(piece)
                return piece
            }
            // The pause that became this piece goes on, any other is over.
            changePause(to: nil, keeping: piece)
        case let .startSpeculative(samples, baseOffset):
            changePause(to: baseOffset..<baseOffset + samples.count, keeping: nil)
        case .cancelSpeculative:
            changePause(to: nil, keeping: nil)
        case .look:
            break  // for whoever shows the words
        }
    }

    /// The recognizer of the take has written `text` for a stretch.
    public func heard(_ text: String, in samples: [Float], baseOffset: Int) {
        let stretch = baseOffset..<baseOffset + samples.count
        guard readsPieces || baseOffset == 0, wants(text) else { return }
        lock.withLock {
            // The person may have spoken on, or cancelled, while it was written.
            guard !isOver, readings[stretch] == nil, stretch == pause || pieces.contains(stretch) else { return }
            let before = last
            let task = Task { [weak self, read] () -> Reading? in
                _ = await before?.value
                guard !Task.isCancelled else { return nil }
                let reading = await read(samples)
                self?.finish(stretch)
                return reading
            }
            readings[stretch] = Started(task: task)
            last = task
        }
    }

    /// The key is up and the take consists of `stretches`: what else was being
    /// read is given up. Later events change nothing.
    public func close(keeping stretches: [Range<Int>]) {
        let given: [Started] = lock.withLock {
            isOver = true
            let kept = Set(stretches)
            defer { readings = readings.filter { kept.contains($0.key) } }
            return readings.filter { !kept.contains($0.key) }.map(\.value)
        }
        given.forEach { $0.task.cancel() }
    }

    public func cancel() { close(keeping: []) }

    /// Whether `stretch` was begun early, and whether that reading is over.
    public func progress(of stretch: Range<Int>) -> (isStarted: Bool, isDone: Bool) {
        lock.withLock { (readings[stretch] != nil, readings[stretch]?.isDone ?? false) }
    }

    /// What was heard in a stretch that was begun early, once it is there.
    /// Cancelling the caller stops the reading.
    public func reading(of stretch: Range<Int>) async -> Reading? {
        guard let task = lock.withLock({ readings[stretch]?.task }) else { return nil }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    private func finish(_ stretch: Range<Int>) {
        lock.withLock { readings[stretch]?.isDone = true }
    }

    private func changePause(to new: Range<Int>?, keeping piece: Range<Int>?) {
        let given: Started? = lock.withLock {
            defer { pause = new }
            guard let old = pause, old != new, old != piece, !pieces.contains(old) else { return nil }
            return readings.removeValue(forKey: old)
        }
        given?.task.cancel()
    }
}
