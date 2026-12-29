import Foundation

/// What a second recognizer hears in the finished pieces of a long take, while
/// the person still speaks.
///
/// The recognizer of the take reads every piece as soon as it is cut
/// (`StreamedSegmentRecognizer`). A second one asked only at the end would let
/// the person wait for the whole of a long take. This lets it follow the first
/// one, so that only the last piece is left when the key goes up.
///
/// - Pieces wait until the take is longer than `beyond` or the first stretch
///   ends without a pause. A short take is still read whole at the end.
/// - It begins a piece when the first recognizer has written it, and reads one
///   at a time.
/// - Where nobody pauses, a stretch ends for this one alone (`QuietestPlace`).
///   The first one hasn't written it, so it is read at once, as nobody's
///   language yet. What is left of a piece behind such stretches is read when
///   the piece is written.
/// - It reads each piece once and no pauses. Reading every pause was tried: the
///   key goes up so soon after the last word that it saves next to nothing, for
///   three times the work.
/// - A reading that fails is missing, and the first one's words stand.
///
/// A take may change its language between two pieces, so a reading is told what
/// the first recognizer wrote there.
public final class EarlyReadings<Reading: Sendable>: @unchecked Sendable {
    private struct Started {
        /// The same piece may be begun again after it was dropped.
        let number: Int
        let task: Task<Reading?, Never>
        var isDone = false
        /// What was heard, once it is done.
        var reading: Reading?
    }

    /// Reads `samples`, of which the first `before` belong to the stretch before.
    /// The first one's words have the times of the piece, not of that sound.
    typealias Reader = @Sendable (_ samples: [Float], _ before: Int, _ first: Written?) async -> Reading?

    /// What the first recognizer wrote in a piece, with the times of the piece.
    struct Written: Sendable {
        let text: String
        var words: [ASRResult.Word] = []
    }

    /// A stretch the first one reads in pieces, up to its pause.
    private struct InPieces {
        private(set) var pieces: [Range<Int>] = []
        private(set) var samples: [Float] = []
        private(set) var isOver = false
        var heard: [Range<Int>: Written] = [:]

        var range: Range<Int>? {
            guard let first = pieces.first, let last = pieces.last else { return nil }
            return first.lowerBound..<last.upperBound
        }

        mutating func add(_ piece: Range<Int>, _ sound: ArraySlice<Float>, isLast: Bool) {
            pieces.append(piece)
            samples += sound
            isOver = isLast
        }

        func sound(of piece: Range<Int>) -> ArraySlice<Float>? {
            guard pieces.contains(piece), let start = range?.lowerBound else { return nil }
            return samples[piece.lowerBound - start..<piece.upperBound - start]
        }

        /// What it wrote in all of them, with times from `start` on.
        func first(from start: Int) -> Written {
            let all = pieces.compactMap { piece in heard[piece].map { (piece, $0) } }
            return Written(
                text: all.map(\.1.text).filter { !$0.isEmpty }.joined(separator: " "),
                words: all.flatMap { piece, first in first.words.shifted(by: piece.lowerBound - start) }
            )
        }
    }

    /// The English one follows the same take in pieces of its own.
    var english: EarlyEnglish? {
        get { lock.withLock { follower } }
        set { lock.withLock { follower = newValue } }
    }
    private var follower: EarlyEnglish?
    /// The Russian one that leads reads the same pieces, listening for the person.
    var leading: EarlyReadings<LeadingEarSource.Part>?
    /// Whether a stretch is to end for this one where nobody pauses.
    var endsUnbrokenSpeech = true
    /// Whether anybody here wants that.
    var wantsUnbrokenSpeech: Bool { endsUnbrokenSpeech || leading?.endsUnbrokenSpeech == true }

    /// A queued take can collect pieces while its predecessor finishes.
    var turn: TakeTurn?

    private let beyond: Int
    private let wants: @Sendable (_ text: String) -> Bool
    private let read: Reader
    /// So much of the stretch before is read once more where nobody paused: the
    /// quietest place may lie in a word.
    private let overlap: Int

    private let lock = NSLock()
    /// The pieces cut so far, in samples of the take, that nobody has written yet.
    private var unwritten: [Range<Int>: [Float]] = [:]
    private var end = 0
    /// The stretches the first one reads in pieces, because nobody paused in them.
    private var inPieces: [InPieces] = []
    /// What was written in the last pause: it may become a piece as it is.
    private var pause: (stretch: Range<Int>, first: Written, samples: [Float])?
    /// The stretches that ended without a pause, in their order.
    private var unbroken: [Range<Int>] = []
    /// The last sound of the last of them.
    private var tail: [Float] = []
    /// Pieces for this recognizer in a take that is still short.
    private var waiting: [(piece: Range<Int>, samples: [Float], before: Int, first: Written?)] = []
    private var isLong = false
    /// What a stretch has so far, read while it goes on, in case the key goes up
    /// before its end. Then less is left to read.
    private var ahead: [Range<Int>] = []
    /// The end of the take, begun at the key, and how much of the sound before it
    /// is read with it.
    private var rest: (piece: Range<Int>, before: Int)?
    private var readings: [Range<Int>: Started] = [:]
    private var begun = 0
    /// The end of the chain that keeps the readings one at a time.
    private var last: Task<Reading?, Never>?
    private var isOver = false

    /// - Parameters:
    ///   - beyond: how many samples a take has before anything is read.
    ///   - wants: whether a piece in which the first recognizer wrote `text` is
    ///     for this one.
    ///   - read: what it hears in a piece in which the first recognizer wrote
    ///     `text`, or nothing. It stops when its task is cancelled. Without a
    ///     text the first one hasn't written the piece yet.
    public init(
        beyond: Int,
        wants: @escaping @Sendable (_ text: String) -> Bool,
        read: @escaping @Sendable (_ samples: [Float], _ text: String?) async -> Reading?
    ) {
        (self.beyond, self.wants, overlap) = (beyond, wants, 0)
        self.read = { await read($0, $2?.text) }
    }

    /// The same with the first one's words, and with the sound before a piece.
    init(
        beyond: Int, overlap: Int, isFor wants: @escaping @Sendable (_ text: String) -> Bool, read: @escaping Reader
    ) {
        (self.beyond, self.overlap, self.wants, self.read) = (beyond, overlap, wants, read)
    }

    /// The same events the recognizer of the take gets, just before it.
    public func submit(_ event: LiveSegmentEvent) {
        leading?.submit(event)
        if case let .joined(samples, baseOffset) = event { return follow(samples, from: baseOffset) }
        lock.withLock {
            guard !isOver else { return }
            switch event {
            case let .commit(samples):
                guard !samples.isEmpty else { return }
                let piece = end..<end + samples.count
                end = piece.upperBound
                if let pause, pause.stretch == piece, pause.samples == samples {
                    written(pause.first, piece: piece, samples: samples)
                } else {
                    unwritten[piece] = samples
                }
                pause = nil
                dropAhead()
                grown(to: end)
            case let .commitOverlapped(samples, baseOffset, coreCount, _, endedUnbroken):
                guard coreCount > 0, coreCount <= samples.count else { return }
                // The first one reads a stretch without a pause in pieces of its
                // own. Here it stays one stretch, up to the next pause.
                let piece = baseOffset..<baseOffset + coreCount
                if inPieces.last?.isOver != false { inPieces.append(InPieces()) }
                inPieces[inPieces.count - 1].add(piece, samples.suffix(coreCount), isLast: !endedUnbroken)
                if !endedUnbroken {
                    end = max(end, piece.upperBound)
                    wholeStretches()
                }
                pause = nil
                grown(to: piece.upperBound)
                if endedUnbroken { readAhead(to: piece.upperBound) } else { dropAhead() }
            case let .startSpeculative(samples, baseOffset):
                grown(to: baseOffset + samples.count)
            case let .unbroken(samples, baseOffset):
                guard endsUnbrokenSpeech, !samples.isEmpty else { return }
                let piece = baseOffset..<baseOffset + samples.count
                let before = unbroken.last?.upperBound == piece.lowerBound ? tail : []
                dropAhead()
                unbroken.append(piece)
                tail = samples.suffix(overlap)
                waiting.append((piece, before + samples, before.count, nil))
                // Nothing would say when the take gets longer than `beyond`:
                // the next event may be the key. Waiting for it, the person
                // would wait for this stretch as well.
                isLong = true
                start()
            case .cancelSpeculative:
                follower?.goesOn()
            case .look, .joined:
                break
            }
        }
    }

    /// From the first joined stretch on the English one follows that sound: what it read
    /// of the other isn't the take.
    private func follow(_ samples: [Float], from start: Int) {
        let english: EarlyEnglish? = lock.withLock {
            if start == 0, !isOver { follower = follower?.followingJoined() }
            return follower
        }
        if let english, english.followsJoined { english.hear(samples) }
    }

    /// The recognizer of the take has written `text` for a stretch.
    public func heard(_ text: String, in samples: [Float], baseOffset: Int) {
        heard(Written(text: text), in: samples, baseOffset: baseOffset)
    }

    func heard(_ result: ASRResult, in samples: [Float], baseOffset: Int) {
        english?.heard(result, in: samples, baseOffset: baseOffset)
        leading?.heard(result, in: samples, baseOffset: baseOffset)
        heard(Written(text: result.text, words: result.words), in: samples, baseOffset: baseOffset)
    }

    private func heard(_ first: Written, in samples: [Float], baseOffset: Int) {
        lock.withLock {
            guard !isOver else { return }
            let stretch = baseOffset..<baseOffset + samples.count
            if let committed = unwritten[stretch] {
                guard committed == samples else { return }
                unwritten[stretch] = nil
                written(first, piece: stretch, samples: samples)
            } else if let place = inPieces.firstIndex(where: { $0.pieces.contains(stretch) }) {
                guard inPieces[place].sound(of: stretch)?.elementsEqual(samples) == true else { return }
                inPieces[place].heard[stretch] = first
                wholeStretches()
            } else {
                pause = (stretch, first, samples)
            }
        }
    }

    /// How `stretch`, as the first recognizer read it, is divided for this one:
    /// as it is, unless it went on without a pause.
    public func parts(of stretch: Range<Int>) -> [Range<Int>] {
        lock.withLock { unbroken.filter { stretch.contains($0.lowerBound) } + [rest(of: stretch)].filter { !$0.isEmpty } }
    }

    /// Whether anything was read, or is being read.
    var hasBegun: Bool { lock.withLock { !readings.isEmpty } }

    /// What of `stretch` was begun while the person spoke, in its order.
    func begun(in stretch: Range<Int>) -> [Range<Int>] {
        lock.withLock {
            readings.keys.filter { stretch.lowerBound <= $0.lowerBound && $0.upperBound <= stretch.upperBound }
                .filter { $0 != rest?.piece && !ahead.contains($0) }.sorted { $0.lowerBound < $1.lowerBound }
        }
    }

    /// What was heard so far.
    var heard: [Reading] { lock.withLock { readings.values.compactMap(\.reading) } }

    /// The key is up and the take is `samples`. What is left of it behind the
    /// pieces is read at once, beside the first one, which has yet to write it.
    /// So it is read whole, with the pauses, and nobody asks for the language: the
    /// take has had one for a while.
    /// - Parameter inPieces: the first one reads the take in pieces, too, and its last
    ///   piece begins earlier where little is left.
    func readRest(of samples: [Float], inPieces: Bool = false) {
        lock.withLock {
            guard !isOver, rest == nil else { return }
            keepAhead(of: samples.count)
            let cut = unbroken.last?.upperBound ?? 0, from = max(end, cut)
            guard from < samples.count else { return }
            let piece = from..<samples.count
            let wanted = inPieces ? max(overlap, OverlappedStreamPolicy.before(last: piece.count)) : overlap
            let before = cut > end ? min(wanted, cut) : 0
            rest = (piece, before)
            waiting.append((piece, Array(samples[(from - before)...]), before, Written(text: "")))
            start()
        }
    }

    /// Whether that is `piece`, with as much of the sound before it.
    func hasBegunRest(_ piece: Range<Int>, after before: Int) -> Bool {
        lock.withLock { rest.map { $0 == (piece, before) } ?? false }
    }

    /// With how much of the sound before it `piece` is read since the key.
    func before(rest piece: Range<Int>) -> Int? { lock.withLock { rest?.piece == piece ? rest?.before : nil } }

    /// What was heard in each piece of the whole take, once its end is read too, or by `end`.
    func heard(until end: ContinuousClock.Instant) async -> [Range<Int>: Reading] {
        if let rest = lock.withLock({ rest?.piece }), !progress(of: rest).isDone {
            _ = await DictationController.inTime(end) { await self.reading(of: rest) }
        }
        return lock.withLock { readings.compactMapValues(\.reading) }
    }

    /// The key is up and the take consists of `stretches`: what else was being
    /// read is given up. Later events change nothing.
    public func close(keeping stretches: [Range<Int>]) { close(keeping: stretches, andRest: false) }

    func close(keeping stretches: [Range<Int>], andRest keepsRest: Bool) {
        let given: [Started] = lock.withLock {
            isOver = true
            dropAhead()
            waiting = []
            unwritten = [:]
            var kept = Set(stretches)
            if keepsRest, let rest { kept.insert(rest.piece) }
            defer { readings = readings.filter { kept.contains($0.key) } }
            return readings.filter { !kept.contains($0.key) }.map(\.value)
        }
        given.forEach { $0.task.cancel() }
    }

    /// The key is up, and nobody waits for more than was heard by now.
    func stop() { close(keeping: lock.withLock { readings.filter(\.value.isDone).map(\.key) }) }

    public func cancel() {
        english?.cancel()
        leading?.cancel()
        close(keeping: [])
    }

    /// Cancels untimed early readers (`english` and `self`) while preserving the
    /// timed Russian leader (`leading`), whose words are filtered by `RefusedSound`.
    func cancelUntimed() {
        english?.cancel()
        close(keeping: [])
    }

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

    /// What of `stretch` lies behind the stretches that ended without a pause.
    private func rest(of stretch: Range<Int>) -> Range<Int> {
        let end = unbroken.last { $0.lowerBound < stretch.upperBound }?.upperBound ?? 0
        return min(max(stretch.lowerBound, end), stretch.upperBound)..<stretch.upperBound
    }

    private func written(_ first: Written, piece: Range<Int>, samples: [Float]) {
        let rest = rest(of: piece)
        guard !rest.isEmpty, wants(first.text) else { return }
        let left = rest == piece ? first : Written(
            text: first.text, words: first.words.within(rest.lowerBound - piece.lowerBound..<piece.count)
        )
        let before = min(overlap, rest.lowerBound - piece.lowerBound)
        waiting.append((rest, rest == piece ? samples : Array(samples.suffix(before + rest.count)), before, left))
        if isLong { start() }
    }

    /// Hands on every stretch the first one has read all pieces of.
    private func wholeStretches() {
        while let place = inPieces.firstIndex(where: { $0.isOver && $0.heard.count == $0.pieces.count }) {
            let whole = inPieces.remove(at: place)
            guard let piece = whole.range else { continue }
            written(whole.first(from: piece.lowerBound), piece: piece, samples: whole.samples)
        }
    }

    /// Reads the running stretch up to `cut`, where the first one has just ended a
    /// piece of its own.
    private func readAhead(to cut: Int) {
        guard endsUnbrokenSpeech, overlap > 0, let sound = inPieces.last, let range = sound.range else { return }
        let from = max(end, unbroken.last?.upperBound ?? 0), before = min(overlap, from - range.lowerBound)
        guard before >= 0, cut - from >= OverlappedStreamPolicy.unbrokenReach else { return }
        let piece = from..<cut
        ahead.append(piece)
        waiting.append((piece, sound.samples.suffix(before + piece.count), before, nil))
        if isLong { start() }
    }

    /// The stretch has ended, so it is read whole.
    private func dropAhead(but kept: Range<Int>? = nil) {
        waiting.removeAll { ahead.contains($0.piece) && $0.piece != kept }
        for piece in ahead where piece != kept { readings.removeValue(forKey: piece)?.task.cancel() }
        ahead = []
    }

    /// The key is up after `count` samples. What is left is read in one go. Only where
    /// that is more than `longestRest` the last that was heard ahead of it stands, and
    /// the sound behind it is still to read.
    private func keepAhead(of count: Int) {
        let from = max(end, unbroken.last?.upperBound ?? 0)
        let kept = count - from <= OverlappedStreamPolicy.longestRest ? nil : ahead.last {
            $0.lowerBound == from && $0.upperBound < count && readings[$0]?.reading != nil
        }
        dropAhead(but: kept)
        if let kept { unbroken.append(kept) }
    }

    private func grown(to count: Int) {
        guard !isLong, count > beyond else { return }
        isLong = true
        start()
    }

    private func start() {
        for (piece, samples, before, first) in waiting {
            begun += 1
            let previous = last, number = begun
            let task = Task { [weak self, read, turn] () -> Reading? in
                _ = await previous?.value
                do { try await turn?.wait() } catch { return nil }
                // Closing drops all unwanted pieces before cancelling their tasks.
                // Cancelling the previous task can wake this one in between.
                guard !Task.isCancelled, self?.progress(of: piece).isStarted == true else { return nil }
                let reading = await read(samples, before, first)
                self?.finish(piece, number, reading)
                return reading
            }
            readings[piece] = Started(number: number, task: task)
            last = task
        }
        waiting = []
    }

    private func finish(_ piece: Range<Int>, _ number: Int, _ reading: Reading?) {
        lock.withLock {
            guard readings[piece]?.number == number else { return }
            readings[piece]?.isDone = true
            readings[piece]?.reading = reading
        }
    }
}
