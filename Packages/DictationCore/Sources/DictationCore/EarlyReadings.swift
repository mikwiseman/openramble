import Foundation

/// What a second recognizer hears in a take that is still being spoken.
///
/// The recognizer of the take reads every pause and every finished piece while
/// the key is still down (`StreamedSegmentRecognizer`). A second one asked only
/// at the end makes the person wait for all of its work. This lets it follow the
/// first one: when the key goes up in a pause, both have read it by then.
///
/// **It never stands in the way of the take.** It begins a stretch when the
/// first recognizer is done with it, reads one at a time, and gives a pause up
/// as soon as the person speaks on. A reading that fails or is late is missing,
/// and the first one's words stand.
///
/// Several recognizers follow one take side by side, each through its own
/// `EarlyReadings`; `wants` is where each one says which language is its own.
public final class EarlyReadings<Reading: Sendable>: @unchecked Sendable {
    public enum Reach: Sendable {
        /// In every pause the whole take up to there, as long as it is no longer
        /// than this many samples. What it hears is what it would hear at the
        /// end, except for the quiet after the last word.
        case takeSoFar(upTo: Int)
        /// Every pause and every piece for itself. The take is put together from
        /// them, and what is heard may differ from one reading of it all.
        case pieces
    }

    private struct Started {
        let task: Task<Reading?, Never>
        var isDone = false
    }

    private let reach: Reach
    private let wants: @Sendable (_ text: String) -> Bool
    private let read: @Sendable (_ samples: [Float]) async -> Reading?

    private let lock = NSLock()
    /// The pieces cut so far, in samples of the take. They stay as they are.
    private var pieces: Set<Range<Int>> = []
    private var end = 0
    /// The pause that is running, which holds only until the person speaks on.
    private var pause: Range<Int>?
    /// The sound and the text of the pieces cut so far, for `takeSoFar`.
    private var spoken: [Float] = []
    private var written: [Int: String] = [:]
    /// Where a piece was cut inside the running pause. Up to there the take has
    /// the same words as up to the end of what was read in that pause.
    private var cutInPause: Int?
    private var readings: [Range<Int>: Started] = [:]
    /// The end of the chain that keeps the readings one at a time.
    private var last: Task<Reading?, Never>?
    private var isOver = false

    /// - Parameters:
    ///   - wants: whether a stretch in which the first recognizer wrote `text`
    ///     is for this one.
    ///   - read: what it hears, or nothing. It stops when its task is cancelled.
    public init(
        reach: Reach,
        wants: @escaping @Sendable (_ text: String) -> Bool,
        read: @escaping @Sendable (_ samples: [Float]) async -> Reading?
    ) {
        self.reach = reach
        self.wants = wants
        self.read = read
    }

    /// The same events the recognizer of the take gets, just before it.
    public func submit(_ event: LiveSegmentEvent) {
        let given: Started? = lock.withLock {
            guard !isOver else { return nil }
            switch event {
            case let .commit(samples):
                guard !samples.isEmpty else { return nil }
                let piece = end..<end + samples.count
                end = piece.upperBound
                pieces.insert(piece)
                if case let .takeSoFar(limit) = reach {
                    // Beyond the limit nothing is read any more.
                    if end <= limit { spoken += samples } else { spoken = [] }
                    if pause != nil { cutInPause = end }
                    return nil
                }
                // The pause that became this piece goes on, any other is over.
                return changePause(to: nil, keeping: piece)
            case let .startSpeculative(samples, baseOffset):
                return changePause(to: baseOffset..<baseOffset + samples.count, keeping: nil)
            case .cancelSpeculative:
                return changePause(to: nil, keeping: nil)
            case .look:
                return nil  // for whoever shows the words
            }
        }
        given?.task.cancel()
    }

    /// The recognizer of the take has written `text` for a stretch.
    public func heard(_ text: String, in samples: [Float], baseOffset: Int) {
        lock.withLock {
            let stretch = baseOffset..<baseOffset + samples.count, key = key(of: stretch)
            var text = text, samples = samples
            // The person may have spoken on, or cancelled, while it was written.
            var isCurrent = !isOver && stretch == pause
            switch reach {
            case let .takeSoFar(limit):
                written[baseOffset] = text
                guard isCurrent, key.upperBound <= limit, spoken.count >= baseOffset else { return }
                text = written.filter { $0.key <= baseOffset }.sorted { $0.key < $1.key }
                    .map(\.value).joined(separator: " ")
                samples = spoken.prefix(baseOffset) + samples
            case .pieces:
                isCurrent = isCurrent || !isOver && pieces.contains(stretch)
            }
            guard isCurrent, readings[key] == nil, wants(text) else { return }
            let before = last
            let task = Task { [weak self, read, samples] () -> Reading? in
                _ = await before?.value
                guard !Task.isCancelled else { return nil }
                let reading = await read(samples)
                self?.finish(key)
                return reading
            }
            readings[key] = Started(task: task)
            last = task
        }
    }

    /// The key is up and the take consists of `stretches`: what else was being
    /// read is given up. Later events change nothing.
    public func close(keeping stretches: [Range<Int>]) {
        let given: [Started] = lock.withLock {
            isOver = true
            let kept = Set(stretches.map(known))
            defer { readings = readings.filter { kept.contains($0.key) } }
            return readings.filter { !kept.contains($0.key) }.map(\.value)
        }
        given.forEach { $0.task.cancel() }
    }

    public func cancel() { close(keeping: []) }

    /// Whether `stretch` was begun early, and whether that reading is over.
    public func progress(of stretch: Range<Int>) -> (isStarted: Bool, isDone: Bool) {
        lock.withLock {
            let started = readings[known(stretch)]
            return (started != nil, started?.isDone ?? false)
        }
    }

    /// What was heard in a stretch that was begun early, once it is there.
    /// Cancelling the caller stops the reading.
    public func reading(of stretch: Range<Int>) async -> Reading? {
        guard let task = lock.withLock({ readings[known(stretch)]?.task }) else { return nil }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    private func finish(_ key: Range<Int>) {
        lock.withLock { readings[key]?.isDone = true }
    }

    // MARK: - With the lock held

    /// Which part of the take is read when the first recognizer reads `stretch`.
    private func key(of stretch: Range<Int>) -> Range<Int> {
        if case .takeSoFar = reach { 0..<stretch.upperBound } else { stretch }
    }

    /// The reading that stands for `stretch`.
    private func known(_ stretch: Range<Int>) -> Range<Int> {
        guard let pause, stretch.upperBound == cutInPause, stretch.lowerBound == 0 else { return stretch }
        return key(of: pause)
    }

    private func changePause(to new: Range<Int>?, keeping piece: Range<Int>?) -> Started? {
        defer {
            pause = new
            cutInPause = nil
        }
        guard let old = pause, old != new, old != piece else { return nil }
        if case .pieces = reach, pieces.contains(old) { return nil }
        return readings.removeValue(forKey: key(of: old))
    }
}
