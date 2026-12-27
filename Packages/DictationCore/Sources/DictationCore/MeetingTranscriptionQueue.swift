import Foundation

/// Decodes the segments of a recording, one at a time, in the order each
/// channel produced them — and keeps going when one fails.
///
/// Holds no audio. A submission is a `MeetingSegmentRef`, and the samples are
/// read back from the file when the decode's turn comes, so a backlog of a
/// hundred segments behind a dictation costs a few kilobytes rather than a
/// hundred megabytes. That is the whole reason the transcript is a
/// projection over the WAV.
///
/// Not `StreamedSegmentRecognizer`: its first failure stops the stream and
/// asks the owner to re-decode the whole take, which is right for twenty
/// seconds and catastrophic for ninety minutes. Here a failed decode becomes
/// one failed paragraph and the next segment proceeds. Three consecutive
/// read or decode failures pause the queue and hold what follows until
/// someone asks to resume.
public actor MeetingTranscriptionQueue {
    public enum Outcome: Sendable, Equatable {
        case decoded(text: String)
        case failed(String)
    }

    /// Recognition worked, but a required speaker check could not run.
    /// Report the gap without pausing recognition of later segments.
    public struct VoiceNotCompared: Error {
        public init() {}
    }

    public typealias Read = @Sendable (MeetingSegmentRef) throws -> [Float]
    public typealias Decode = @Sendable ([Float]) async throws -> String
    public typealias AwaitTurn = @Sendable () async -> Void
    public typealias Emit = @Sendable (MeetingSegmentRef, Outcome) async -> Void

    public static let failuresBeforePause = 3

    private let read: Read
    private let decode: @Sendable (MeetingSegmentRef, [Float]) async throws -> String
    private let awaitTurn: AwaitTurn
    private let emit: Emit
    private let sampleRate: Int
    private let deadline: @Sendable (TimeInterval) -> Duration
    private let shouldRetry: @Sendable (Error) -> Bool

    private static let maxTransientRetriesPerSegment = 20

    private var tail: Task<Void, Never>?
    private var pending = 0
    private var held: [MeetingSegmentRef] = []
    private var consecutiveFailures = 0
    public private(set) var isPaused = false
    /// The end of the last decoded segment per channel — where a relaunch
    /// would resume.
    public private(set) var decodedFrames: [MeetingChannel: Int] = [:]

    /// - Parameters:
    ///   - deadline: how long a decode may take, given the segment's seconds.
    ///     Generous because nobody is waiting for it, bounded because a wedged
    ///     engine must not stall the queue forever.
    public init(
        sampleRate: Int = 16_000,
        read: @escaping Read,
        decode: @escaping Decode,
        awaitTurn: @escaping AwaitTurn,
        emit: @escaping Emit,
        deadline: @escaping @Sendable (TimeInterval) -> Duration = { .seconds(max(60, $0 * 8)) },
        shouldRetry: @escaping @Sendable (Error) -> Bool = { _ in false }
    ) {
        self.init(
            sampleRate: sampleRate, read: read, decodeSegment: { _, samples in try await decode(samples) },
            awaitTurn: awaitTurn, emit: emit, deadline: deadline, shouldRetry: shouldRetry
        )
    }

    /// A delayed decode, including a retry, still belongs to exactly the
    /// frames submitted. Use this form when a setting can change mid-note.
    public init(
        sampleRate: Int = 16_000,
        read: @escaping Read,
        decodeSegment: @escaping @Sendable (MeetingSegmentRef, [Float]) async throws -> String,
        awaitTurn: @escaping AwaitTurn,
        emit: @escaping Emit,
        deadline: @escaping @Sendable (TimeInterval) -> Duration = { .seconds(max(60, $0 * 8)) },
        shouldRetry: @escaping @Sendable (Error) -> Bool = { _ in false }
    ) {
        self.sampleRate = sampleRate
        self.read = read
        self.decode = decodeSegment
        self.awaitTurn = awaitTurn
        self.emit = emit
        self.deadline = deadline
        self.shouldRetry = shouldRetry
    }

    /// Segments submitted and not yet finished.
    public var backlog: Int { pending + held.count }

    public func submit(_ segment: MeetingSegmentRef) {
        guard segment.frameCount > 0 else { return }
        if isPaused {
            held.append(segment)
            return
        }
        enqueue(segment)
    }

    /// Take the held segments up again after failures paused the queue.
    public func resume() {
        guard isPaused else { return }
        isPaused = false
        consecutiveFailures = 0
        let resumed = held
        held = []
        for segment in resumed { enqueue(segment) }
    }

    /// Wait for everything submitted so far.
    public func drain() async {
        while let task = tail {
            await task.value
            if tail == task { break }
        }
    }

    private func enqueue(_ segment: MeetingSegmentRef) {
        pending += 1
        let previous = tail
        tail = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            await self.process(segment)
        }
    }

    private func process(_ segment: MeetingSegmentRef) async {
        defer { pending -= 1 }
        let seconds = Double(segment.frameCount) / Double(sampleRate)
        var transientRetries = 0
        while true {
            if isPaused {
                held.append(segment)
                return
            }
            let waitStart = ContinuousClock.now
            await awaitTurn()
            let waited = waitStart.duration(to: .now)
            if isPaused {
                held.append(segment)
                return
            }
            do {
                let samples = try read(segment)
                let text = try await Self.withDeadline(deadline(seconds)) { [decode] in
                    try await decode(segment, samples)
                }
                consecutiveFailures = 0
                decodedFrames[segment.channel] = max(decodedFrames[segment.channel] ?? 0, segment.endFrame)
                await emit(segment, .decoded(text: text.trimmingCharacters(in: .whitespacesAndNewlines)))
                return
            } catch {
                if shouldRetry(error), transientRetries < Self.maxTransientRetriesPerSegment {
                    transientRetries += 1
                    // Yield briefly if awaitTurn returned immediately (e.g. an
                    // engine reload hasn't marked not-ready yet) so we don't spin.
                    if waited < .milliseconds(10) {
                        try? await Task.sleep(for: .milliseconds(50))
                    }
                    continue
                }
                if error is VoiceNotCompared {
                    consecutiveFailures = 0
                } else {
                    consecutiveFailures += 1
                    if consecutiveFailures >= Self.failuresBeforePause { isPaused = true }
                }
                decodedFrames[segment.channel] = max(decodedFrames[segment.channel] ?? 0, segment.endFrame)
                await emit(segment, .failed(String(describing: error)))
                return
            }
        }
    }

    struct TimedOut: Error {}

    private static func withDeadline<T: Sendable>(
        _ limit: Duration,
        _ work: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(for: limit)
                throw TimedOut()
            }
            let first = try await group.next()!
            group.cancelAll()
            return first
        }
    }
}
