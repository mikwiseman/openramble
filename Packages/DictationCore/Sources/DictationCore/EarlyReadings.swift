import Foundation

/// What a second recognizer hears in the finished pieces of a long take, while
/// the person still speaks.
///
/// The recognizer of the take reads every piece as soon as it is cut
/// (`StreamedSegmentRecognizer`). A second one asked only at the end would let
/// the person wait for the whole of a long take. This lets it follow the first
/// one, so that only the last piece is left when the key goes up.
///
/// - Nothing is read before the take is longer than `beyond`: a shorter one is
///   read as a whole, at the end. The pieces cut until then are read when it
///   gets there.
/// - It begins a piece when the first recognizer has written it, and reads one
///   at a time.
/// - It reads each piece once and no pauses. Reading every pause was tried: the
///   key goes up so soon after the last word that it saves next to nothing, for
///   three times the work.
/// - A reading that fails is missing, and the first one's words stand.
///
/// A take may change its language between two pieces, so a reading is told what
/// the first recognizer wrote there.
public final class EarlyReadings<Reading: Sendable>: @unchecked Sendable {
    private struct Started {
        let task: Task<Reading?, Never>
        var isDone = false
    }

    private let beyond: Int
    private let wants: @Sendable (_ text: String) -> Bool
    private let read: @Sendable (_ samples: [Float], _ text: String) async -> Reading?

    private let lock = NSLock()
    /// The pieces cut so far, in samples of the take, that nobody has written yet.
    private var unwritten: [Range<Int>: [Float]] = [:]
    private var end = 0
    /// What was written in the last pause: it may become a piece as it is.
    private var pause: (stretch: Range<Int>, text: String)?
    /// Pieces for this recognizer in a take that is still short.
    private var waiting: [(piece: Range<Int>, samples: [Float], text: String)] = []
    private var isLong = false
    private var readings: [Range<Int>: Started] = [:]
    /// The end of the chain that keeps the readings one at a time.
    private var last: Task<Reading?, Never>?
    private var isOver = false

    /// - Parameters:
    ///   - beyond: how many samples a take has before anything is read.
    ///   - wants: whether a piece in which the first recognizer wrote `text` is
    ///     for this one.
    ///   - read: what it hears in a piece in which the first recognizer wrote
    ///     `text`, or nothing. It stops when its task is cancelled.
    public init(
        beyond: Int,
        wants: @escaping @Sendable (_ text: String) -> Bool,
        read: @escaping @Sendable (_ samples: [Float], _ text: String) async -> Reading?
    ) {
        self.beyond = beyond
        self.wants = wants
        self.read = read
    }

    /// The same events the recognizer of the take gets, just before it.
    public func submit(_ event: LiveSegmentEvent) {
        lock.withLock {
            guard !isOver else { return }
            switch event {
            case let .commit(samples):
                guard !samples.isEmpty else { return }
                let piece = end..<end + samples.count
                end = piece.upperBound
                if let pause, pause.stretch == piece {
                    written(pause.text, piece: piece, samples: samples)
                } else {
                    unwritten[piece] = samples
                }
                grown(to: end)
            case let .startSpeculative(samples, baseOffset):
                grown(to: baseOffset + samples.count)
            case .cancelSpeculative, .look:
                break
            }
        }
    }

    /// The recognizer of the take has written `text` for a stretch.
    public func heard(_ text: String, in samples: [Float], baseOffset: Int) {
        lock.withLock {
            guard !isOver else { return }
            let stretch = baseOffset..<baseOffset + samples.count
            if let samples = unwritten.removeValue(forKey: stretch) {
                written(text, piece: stretch, samples: samples)
            } else {
                pause = (stretch, text)
            }
        }
    }

    /// The key is up and the take consists of `stretches`: what else was being
    /// read is given up. Later events change nothing.
    public func close(keeping stretches: [Range<Int>]) {
        let given: [Started] = lock.withLock {
            isOver = true
            waiting = []
            unwritten = [:]
            let kept = Set(stretches)
            defer { readings = readings.filter { kept.contains($0.key) } }
            return readings.filter { !kept.contains($0.key) }.map(\.value)
        }
        given.forEach { $0.task.cancel() }
    }

    public func cancel() { close(keeping: []) }

    /// Whether `piece` was begun early, and whether that reading is over.
    public func progress(of piece: Range<Int>) -> (isStarted: Bool, isDone: Bool) {
        lock.withLock { (readings[piece] != nil, readings[piece]?.isDone ?? false) }
    }

    /// What was heard in a piece that was begun early, once it is there.
    /// Cancelling the caller stops the reading.
    public func reading(of piece: Range<Int>) async -> Reading? {
        guard let task = lock.withLock({ readings[piece]?.task }) else { return nil }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    // MARK: - With the lock held

    private func written(_ text: String, piece: Range<Int>, samples: [Float]) {
        guard wants(text) else { return }
        waiting.append((piece, samples, text))
        if isLong { start() }
    }

    private func grown(to count: Int) {
        guard !isLong, count > beyond else { return }
        isLong = true
        start()
    }

    private func start() {
        for (piece, samples, text) in waiting {
            let before = last
            let task = Task { [weak self, read] () -> Reading? in
                _ = await before?.value
                // Closing drops all unwanted pieces before cancelling their tasks.
                // Cancelling the previous task can wake this one in between.
                guard !Task.isCancelled, self?.progress(of: piece).isStarted == true else { return nil }
                let reading = await read(samples, text)
                self?.finish(piece)
                return reading
            }
            readings[piece] = Started(task: task)
            last = task
        }
        waiting = []
    }

    private func finish(_ piece: Range<Int>) {
        lock.withLock { readings[piece]?.isDone = true }
    }
}
