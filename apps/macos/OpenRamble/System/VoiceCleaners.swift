import DictationCore
import Foundation
import LocalASR
import os

/// One streaming voice-cleaner take backed by `OreVoiceCleanerTake` (or a test double).
protocol VoiceCleanerTakeBacking: AnyObject, Sendable {
    func hear(_ samples: [Float])
    func finish(tail: [Float]) async -> [Float]?
    /// What is cleaned already, from the first sample on.
    func cleanedSoFar() async -> [Float]
    func cancel()
}

extension OreVoiceCleanerTake: VoiceCleanerTakeBacking {}

/// The voice cleaner loaded on this Mac (`OreVoiceCleaner` or a test double).
protocol VoiceCleanerBacking: AnyObject, Sendable {
    var file: URL { get }
    func owner(from samples: [Float]) async -> [Float]?
    func startStreamingTake(
        owner: [Float],
        pieceSeconds: Float,
        afterSeconds: Float,
        threads: Int
    ) -> (any VoiceCleanerTakeBacking)?
    func rest()
}

extension OreVoiceCleaner: VoiceCleanerBacking {
    func startStreamingTake(
        owner: [Float],
        pieceSeconds: Float,
        afterSeconds: Float,
        threads: Int
    ) -> (any VoiceCleanerTakeBacking)? {
        beginTake(owner: owner, pieceSeconds: pieceSeconds, afterSeconds: afterSeconds, threads: threads)
    }
}

/// Coordinates one dictation take's live voice-cleaning lifecycle:
/// 1. Accumulates live 16 kHz frames while the person speaks.
/// 2. Periodically checks Voice Lock marks on a `.utility` task (lower priority
///    than recording). Until `VoiceCleaning.shouldStart` is true, no cleaner
///    take is opened and cleaning costs nothing.
/// 3. Once `VoiceCleaning.shouldStart` triggers, calls `begin(owner, 2, 1, 2)`,
///    hands it all sound heard so far, then each new piece as it arrives.
/// 4. At key-up, beside the plain recognition, finishes the cleaning and looks
///    at the voices of the whole take. What anybody reads is half of the cleaned
///    sound and half of the recorded one (`HalfCleaned`).
/// 5. If the share of other voices is >= 0.20 and the cleaned sound is no less
///    like the owner, Voice 5.1 reads that half cleaned take with the Lock's
///    numbers for it, and `VoiceCleaning.shouldUseCleaned` decides. Any failure,
///    cancellation, or deleted owner falls back to plain.
/// 6. Where the second recognizer leads instead (`LeadingEar`), nobody reads
///    anything cleaned.
/// 7. An English take is written by the second recognizer from `mix`. A take in
///    which nobody else speaks has none, and is read as it was recorded. Counted
///    on practice takes the two ways hear a quiet room alike.
/// 8. Where the camera saw the mouth, `finish` is asked with what it saw
///    (`RecognitionHints`). Then Voice 5.1 reads the half cleaned take in which
///    the owner is hard to hear (`EyesDoor`) with that, and its words stand.
///    Cleaning still begins while the key is held only once somebody else is
///    heard (`VoiceCleaning.shouldStart`), so the owner alone in a quiet room
///    pays nothing; where `EyesDoor` opens with nobody else heard, cleaning
///    runs at key-up.
///
/// The first mark check or key-up starts the file lookup, never key-down.
final class VoiceCleanerSession: VoiceCleanerTakeRunning, @unchecked Sendable {
    /// Minimum buffered samples (~1.0 s) before checking live marks.
    static let defaultFirstMarkCheckSamples = 16_000
    /// Minimum new samples (~0.5 s) between live mark checks before triggering.
    static let defaultMarkCheckStepSamples = 8_000
    /// Ceiling matching `OreSpeakerEngine.voiceScan` (120 s at 16 kHz); longer
    /// takes cannot be scored for likeness and must not grow live buffers.
    static let defaultMaxTrackedSamples = 120 * 16_000
    static let streamingPieceSeconds: Float = 2
    static let streamingAfterSeconds: Float = 1
    static let streamingThreads = 2

    typealias Ready = (cleaner: any VoiceCleanerBacking, owner: [Float])

    private let canRead: @Sendable () -> Bool
    private let lookUp: @Sendable () async -> Ready?
    private let isOwnerStillValid: @Sendable () -> Bool
    /// The look at the whole take, shared with the recognizer where it reads
    /// the same samples.
    private let hearTake: @Sendable ([Float], _ isReadWhole: Bool) async -> SpeakerConditioning?
    private let hearVoice: @Sendable ([Float]) async -> SpeakerConditioning?
    /// Gets the marks of what the microphone heard, while the person speaks, and
    /// never those of a cleaned sound.
    private let heardMarks: @Sendable ([Float]) -> Void
    /// Has the voices looked at ahead in a sound that will grow, so that the
    /// next look at it is short. Nothing instead of a sound forgets it.
    private let followVoice: @Sendable ([Float]?, _ goesOn: @escaping @Sendable () -> Bool) async -> Void
    /// The look at the half cleaned sound, on another engine than `hearVoice`,
    /// so that both looks run side by side.
    private let hearHalfCleaned: @Sendable ([Float]) async -> SpeakerConditioning?
    /// Whether the camera looks at the mouth in this take.
    private let seesMouth: Bool
    /// Whether the voices in the cleaned sound are looked at before anybody asks.
    /// Where the second recognizer writes the take from it, mostly nobody does,
    /// and the graphics processor is his.
    private let looksAhead: Bool
    let readsWordlessTakes: Bool
    /// How near a sound is to the owner; the look at it knows already.
    typealias LikenessScan = @Sendable ([Float], SpeakerConditioning) async -> Float?
    private let scanLikeness: LikenessScan
    private let scanSpokenLikeness: LikenessScan
    private let readCleaned: @Sendable (
        [Float], SpeakerConditioning, @escaping @Sendable () -> Bool
    ) async throws -> ASRResult
    private let levelSamples: @Sendable ([Float]) -> [Float]
    private let firstCheckSamples: Int
    private let checkStepSamples: Int
    private let maxTrackedSamples: Int

    private let lock = NSLock()
    /// The take so far, and `streamingTake` has heard all of it.
    private var heard: [Float] = []
    private var lastCheckedAt = 0
    private var isCheckingMarks = false
    private var isFollowed = false
    private var lookingUp: Task<Ready?, Never>?
    private var missing = false
    private var markCheckTask: Task<Void, Never>?
    private var streamingTake: (any VoiceCleanerTakeBacking)?
    private var mixing: Task<Mixed?, Never>?
    private var looking: Task<SpeakerConditioning?, Never>?
    private var ending: Task<Cleaned?, Never>?
    private var endingSampleCount: Int?
    private var recordedScore: Task<Float?, Never>?
    private var cleanedScore: Task<Float?, Never>?
    private var invokedRecognizer = false
    private var knownNotToClean = false
    private var liveChecksStopped = false
    private var isClosed = false
    private var isCancelled = false
    private let keepExactWhisper: Bool

    /// The cleaned sound as it comes, and half of it with half of the recorded one.
    private struct Mixed: Sendable {
        let cleaned: [Float]
        let half: [Float]
        /// The same at the usual loudness.
        let levelled: [Float]
        /// Only during a private comparison, until the take ends.
        let exactInput: [Float]?
    }

    /// A cleaned take, all but its words.
    private struct Cleaned: Sendable {
        let mixed: Mixed
        /// What is found of the owner in the half cleaned sound: for Voice 5.1.
        let conditioning: Once<SpeakerConditioning?>
        let summary: VoiceCleaning.MarksSummary
        /// Of the recorded take, see `EyesDoor`.
        let door: Float?
        /// Heard by the owner’s whispered mark.
        let isWhispered: Bool
        /// Nothing where nobody else speaks. The lips don't ask: they know whose
        /// words they are.
        let nearness: Once<Nearness?>
    }

    /// Done once, when the first one asks.
    private final class Once<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private let work: @Sendable () async -> Value
        private var task: Task<Value, Never>?

        init(_ work: @escaping @Sendable () async -> Value) { self.work = work }

        @discardableResult
        func begin() -> Task<Value, Never> {
            lock.withLock {
                if let task { return task }
                let task = Task.detached(priority: .userInitiated, operation: work)
                self.task = task
                return task
            }
        }
    }

    /// How like the owner the two sounds are.
    private struct Nearness: Sendable {
        let plain: Float
        let cleaned: Float
        var isNearer: Bool { VoiceCleaning.isNearer(cleaned: cleaned, plain: plain) }
    }

    var isOwnerValid: Bool { isOwnerStillValid() && !lock.withLock { missing } }

    var touchedRecognizer: Bool {
        lock.withLock { invokedRecognizer }
    }

    var isKnownNotToClean: Bool {
        lock.withLock { knownNotToClean && !isCancelled }
    }

    init(
        canRead: @escaping @Sendable () -> Bool = { true },
        lookUp: @escaping @Sendable () async -> Ready?,
        isOwnerStillValid: @escaping @Sendable () -> Bool,
        hearTake: (@Sendable ([Float], _ isReadWhole: Bool) async -> SpeakerConditioning?)? = nil,
        hearVoice: @escaping @Sendable ([Float]) async -> SpeakerConditioning?,
        heardMarks: @escaping @Sendable ([Float]) -> Void = { _ in },
        hearHalfCleaned: (@Sendable ([Float]) async -> SpeakerConditioning?)? = nil,
        seesMouth: Bool = false,
        looksAhead: Bool = true,
        keepExactWhisper: Bool = false,
        readsWordlessTakes: Bool = false,
        followVoice: @escaping @Sendable ([Float]?, _ goesOn: @escaping @Sendable () -> Bool) async -> Void = { _, _ in },
        scanLikeness: @escaping LikenessScan,
        scanSpokenLikeness: LikenessScan? = nil,
        readCleaned: @escaping @Sendable (
            [Float], SpeakerConditioning, @escaping @Sendable () -> Bool
        ) async throws -> ASRResult,
        levelSamples: @escaping @Sendable ([Float]) -> [Float] = { LocalTranscriber.levelled($0) },
        firstCheckSamples: Int = VoiceCleanerSession.defaultFirstMarkCheckSamples,
        checkStepSamples: Int = VoiceCleanerSession.defaultMarkCheckStepSamples,
        maxTrackedSamples: Int = VoiceCleanerSession.defaultMaxTrackedSamples
    ) {
        self.canRead = canRead
        self.lookUp = lookUp
        self.isOwnerStillValid = isOwnerStillValid
        self.hearTake = hearTake ?? { samples, _ in await hearVoice(samples) }
        self.hearVoice = hearVoice
        self.heardMarks = heardMarks
        self.hearHalfCleaned = hearHalfCleaned ?? hearVoice
        self.seesMouth = seesMouth
        self.looksAhead = looksAhead
        self.keepExactWhisper = keepExactWhisper
        self.readsWordlessTakes = readsWordlessTakes
        self.followVoice = followVoice
        self.scanLikeness = scanLikeness
        self.scanSpokenLikeness = scanSpokenLikeness ?? scanLikeness
        self.readCleaned = readCleaned
        self.levelSamples = levelSamples
        self.firstCheckSamples = firstCheckSamples
        self.checkStepSamples = checkStepSamples
        self.maxTrackedSamples = maxTrackedSamples
    }

    /// Called on a serial utility queue off the microphone thread.
    func hear(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        guard isOwnerStillValid() else { return cancel() }
        var snapshotToCheck: [Float]?
        var abandonedTask: Task<Void, Never>?
        var abandonedTake: (any VoiceCleanerTakeBacking)?
        lock.withLock {
            guard !isClosed, !isCancelled else { return }
            if heard.count + samples.count > maxTrackedSamples {
                isClosed = true
                heard = []
                abandonedTask = markCheckTask
                markCheckTask = nil
                abandonedTake = streamingTake
                streamingTake = nil
                return
            }
            heard.append(contentsOf: samples)
            if let take = streamingTake {
                // Enqueued under the lock so `finish(tail:)` can never interleave
                // ahead of a chunk already in `heard`.
                take.hear(samples)
            }
            snapshotToCheck = nextLook()
        }
        if abandonedTask != nil || abandonedTake != nil {
            abandonedTask?.cancel()
            abandonedTake?.cancel()
            return
        }
        if let snapshotToCheck {
            let task = Task.detached(priority: .utility) { [weak self] in
                _ = await self?.runLiveMarkCheck(snapshot: snapshotToCheck)
            }
            lock.withLock {
                if isClosed || isCancelled {
                    task.cancel()
                } else {
                    markCheckTask = task
                }
            }
        }
    }

    /// The take so far, when enough of it is new for another look. Under the lock.
    private func nextLook() -> [Float]? {
        guard !isClosed, !isCancelled, !isCheckingMarks, heard.count >= firstCheckSamples,
              heard.count - lastCheckedAt >= (streamingTake == nil ? checkStepSamples : 2 * checkStepSamples) else {
            return nil
        }
        isCheckingMarks = true
        lastCheckedAt = heard.count
        return heard
    }

    /// The cleaner and the owner's numbers, looked up once for the take. Not
    /// before the engine that would read the cleaned sound is there.
    private func startLookup() -> Task<Ready?, Never>? {
        guard canRead() else { return nil }
        return lock.withLock {
            guard !isCancelled else { return nil }
            if let lookingUp { return lookingUp }
            let task = Task.detached(priority: .utility) { [weak self, lookUp] in
                let result = await lookUp()
                if result == nil, let self { lock.withLock { missing = true } }
                return result
            }
            lookingUp = task
            return task
        }
    }

    private func ready() async -> Ready? {
        let result = await startLookup()?.value
        guard !Task.isCancelled, !isCancelledNow(), isOwnerStillValid() else { return nil }
        return result
    }

    private func runLiveMarkCheck(snapshot: [Float]) async {
        guard !Task.isCancelled, !isCancelledNow(), isOwnerStillValid(), let ready = await ready() else {
            lock.withLock { isCheckingMarks = false }
            return
        }
        // Once the cleaner is at work, only the look after the key is prepared.
        let (isCleaning, isFirst) = lock.withLock {
            defer { isFollowed = true }
            return (streamingTake != nil, !isFollowed)
        }
        if isCleaning || isFirst {
            await followVoice(snapshot) { [weak self] in self.map { me in me.lock.withLock { !me.isClosed } } ?? false }
        }
        if isCleaning {
            if let next = lock.withLock({ isCheckingMarks = false; return nextLook() }) {
                await runLiveMarkCheck(snapshot: next)
            }
            return
        }
        let marks = await hearVoice(snapshot)?.fddt
        guard !Task.isCancelled, !isLiveLookEnded(), isOwnerStillValid() else {
            lock.withLock { isCheckingMarks = false }
            return
        }
        if let marks, !marks.isEmpty { heardMarks(marks) }
        if marks.map(VoiceCleaning.shouldStart(marks:)) == true {
            lock.withLock {
                isCheckingMarks = false
                guard !isClosed, !isCancelled, streamingTake == nil, isOwnerStillValid() else { return }
                guard let take = ready.cleaner.startStreamingTake(
                    owner: ready.owner,
                    pieceSeconds: Self.streamingPieceSeconds,
                    afterSeconds: Self.streamingAfterSeconds,
                    threads: Self.streamingThreads
                ) else {
                    return
                }
                // Queued before releasing the lock so subsequent live chunks
                // strictly follow the prefix on the take's serial queue.
                if !heard.isEmpty { take.hear(heard) }
                streamingTake = take
            }
            return
        }

        if let next = lock.withLock({ isCheckingMarks = false; return nextLook() }) {
            await runLiveMarkCheck(snapshot: next)
        }
    }

    func takeIsOver(_ samples: [Float], isReadWhole: Bool) {
        stopLiveChecks()
        _ = end(samples, isReadWhole: isReadWhole)
    }

    /// Begins with what is left of the cleaning, once for the take.
    private func end(_ samples: [Float], isReadWhole: Bool) -> Task<Cleaned?, Never>? {
        guard isOwnerStillValid(), samples.count >= OreVoiceCleaner.minimumTakeSamples,
              samples.count <= maxTrackedSamples else { return nil }
        var oldEnding: Task<Cleaned?, Never>?
        var oldMixing: Task<Mixed?, Never>?
        var oldLooking: Task<SpeakerConditioning?, Never>?
        var oldRecordedScore: Task<Float?, Never>?
        var oldCleanedScore: Task<Float?, Never>?
        var oldStreamingTake: (any VoiceCleanerTakeBacking)?
        let task: Task<Cleaned?, Never>? = lock.withLock {
            guard !isCancelled else { return nil }
            if let ending, endingSampleCount == samples.count { return ending }
            if ending != nil {
                // Re-entered on an allowed slice after a refusal: discard cached
                // full-take mix and likeness so refused audio cannot be reused.
                (oldEnding, oldMixing, oldLooking, oldRecordedScore, oldCleanedScore, oldStreamingTake) = (
                    ending, mixing, looking, recordedScore, cleanedScore, streamingTake
                )
                (ending, mixing, looking, recordedScore, cleanedScore, streamingTake) = (nil, nil, nil, nil, nil, nil)
                knownNotToClean = false
            }
            endingSampleCount = samples.count
            // Whatever still comes in belongs to `samples` already.
            liveChecksStopped = true
            isClosed = true
            markCheckTask?.cancel()
            markCheckTask = nil
            if streamingTake != nil { _ = mixing(samples) }
            heard = []
            let look = Task.detached(priority: .userInitiated) { [weak self, hearTake] in
                // Without the file nobody looks at anything.
                await self?.ready() == nil ? nil : await hearTake(samples, isReadWhole)
            }
            looking = look
            let created = Task.detached(priority: .userInitiated) { [weak self] in
                await self?.cleaned(samples, look: look)
            }
            ending = created
            return created
        }
        oldEnding?.cancel()
        oldMixing?.cancel()
        oldLooking?.cancel()
        oldRecordedScore?.cancel()
        oldCleanedScore?.cancel()
        oldStreamingTake?.cancel()
        return task
    }

    /// The rest of the cleaning, once for the take. Under the lock. What was asked
    /// about the sound before a refusal answers nothing any more.
    private func mixing(_ samples: [Float]) -> Task<Mixed?, Never> {
        guard endingSampleCount == samples.count else { return Task { nil } }
        if let mixing { return mixing }
        let begun = streamingTake, fed = heard
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            await self?.mixed(samples, begun: begun, fed: fed)
        }
        mixing = task
        return task
    }

    private func mixed(_ samples: [Float], begun: (any VoiceCleanerTakeBacking)?, fed: [Float]) async -> Mixed? {
        let sound: [Float]?
        let exactInput: [Float]?
        // A take may be finished with another sound of the same moments than the
        // one that came in (three microphones joined). What was cleaned while the
        // person spoke goes into the mix with it then: cleaned from the start
        // again, a take of 20 s would come too late.
        if let begun, Self.isSameTake(fed, samples) {
            // A joined three-mic prefix may still be a useful ordinary mix.
            // Subtracting it as if it were this exact source would be wrong.
            exactInput = keepExactWhisper && samples.starts(with: fed) ? samples : nil
            sound = await begun.finish(tail: Array(samples.dropFirst(fed.count)))
        } else {
            exactInput = keepExactWhisper ? samples : nil
            begun?.cancel()
            guard let ready = await ready(), let fresh = ready.cleaner.startStreamingTake(
                owner: ready.owner,
                pieceSeconds: Self.streamingPieceSeconds,
                afterSeconds: Self.streamingAfterSeconds,
                threads: Self.streamingThreads
            ) else { return nil }
            let isAccepted: Bool = lock.withLock {
                guard !isCancelled, endingSampleCount == samples.count else { return false }
                streamingTake = fresh
                return true
            }
            guard isAccepted else {
                fresh.cancel()
                return nil
            }
            sound = await fresh.finish(tail: samples)
        }
        guard let sound, sound.count >= OreVoiceCleaner.minimumTakeSamples, isGoingOn,
              let half = HalfCleaned.mix(samples, with: sound) else { return nil }
        return Mixed(cleaned: sound, half: half, levelled: levelSamples(half), exactInput: exactInput)
    }

    /// Whether a finished take began with the sound that came in, or with the
    /// same moments heard by more microphones. On 60 takes with a loud room that
    /// likeness was 0.54 or more, and it is 0 between two takes.
    static func isSameTake(_ heard: [Float], _ finished: [Float]) -> Bool {
        guard heard.count <= finished.count else { return false }
        if finished.starts(with: heard) { return true }
        var both = 0.0, one = 0.0, other = 0.0
        for (a, b) in zip(heard, finished) {
            both += Double(a) * Double(b)
            one += Double(a) * Double(a)
            other += Double(b) * Double(b)
        }
        return both > 0.2 * (one * other).squareRoot()
    }

    /// What the voices say about the take, beside the cleaning. Where nobody
    /// else spoke, that is told to stop.
    private func cleaned(_ samples: [Float], look: Task<SpeakerConditioning?, Never>) async -> Cleaned? {
        func stopCleaning() {
            lock.withLock { endingSampleCount == samples.count ? streamingTake : nil }?.cancel()
        }
        guard let plain = await look.value, isGoingOn else {
            stopCleaning()
            return nil
        }
        let summary = VoiceCleaning.summarize(marks: plain.fddt)
        let door = seesMouth && !plain.usedWhisperedMark ? plain.eyesDoor : nil
        guard summary.shouldClean || EyesDoor.isOpen(door) else {
            lock.withLock { if endingSampleCount == samples.count { knownNotToClean = true } }
            stopCleaning()
            return nil
        }
        guard let mixed = await lock.withLock({ mixing(samples) }).value, isGoingOn else { return nil }

        // The cleaned sound says whether the owner is left in it, the half
        // cleaned one is what will be read. With a non-whispered camera take,
        // `finish` reads with hints and skips `nearness`, so start `conditioning`
        // (`half's voice`) eagerly to overlap with plain words while leaving
        // `nearness` lazy for the rare missing-hints fallback.
        let nearness = Once<Nearness?> { [weak self] in
            summary.shouldClean ? await self?.nearness(of: mixed.cleaned, to: samples, plain) : nil
        }
        let conditioning = Once<SpeakerConditioning?> { [weak self, hearHalfCleaned] in
            guard self?.isGoingOn == true else { return nil }
            return await hearHalfCleaned(mixed.levelled)
        }
        let mayReadWithLips = seesMouth && !plain.usedWhisperedMark
        if looksAhead || mayReadWithLips {
            conditioning.begin()
        }
        if looksAhead && !mayReadWithLips {
            nearness.begin()
        }
        return Cleaned(
            mixed: mixed, conditioning: conditioning, summary: summary, door: door,
            isWhispered: plain.usedWhisperedMark, nearness: nearness
        )
    }

    // The original decides which marks count, even if cleaning changes the apparent style.
    private func scan(for original: SpeakerConditioning) -> LikenessScan {
        original.usedWhisperedMark ? scanLikeness : scanSpokenLikeness
    }

    /// Recorded-take likeness, computed once per take and shared between cleaning and hold.
    private func recordedLikeness(of samples: [Float], plain: SpeakerConditioning) -> Task<Float?, Never> {
        lock.withLock {
            guard endingSampleCount == samples.count else { return Task { nil } }
            if let recordedScore { return recordedScore }
            let task = Task.detached(priority: .userInitiated) { [weak self] () async -> Float? in
                guard let self else { return nil }
                return await self.scan(for: plain)(samples, plain)
            }
            recordedScore = task
            return task
        }
    }

    /// Cleaned-take likeness, computed once per take and shared between cleaning and hold.
    private func cleanedLikeness(
        of cleaned: [Float], in samples: [Float], plain: SpeakerConditioning
    ) -> Task<Float?, Never> {
        lock.withLock {
            guard endingSampleCount == samples.count else { return Task { nil } }
            if let cleanedScore { return cleanedScore }
            let task = Task.detached(priority: .userInitiated) { [weak self] () async -> Float? in
                guard let self else { return nil }
                let levelled = self.levelSamples(cleaned)
                guard let look = await self.hearVoice(levelled), self.isOwnerStillValid() else { return nil }
                return await self.scan(for: plain)(levelled, look)
            }
            cleanedScore = task
            return task
        }
    }

    private func nearness(of cleaned: [Float], to samples: [Float], _ plain: SpeakerConditioning) async -> Nearness? {
        guard let plainLikeness = await recordedLikeness(of: samples, plain: plain).value, isGoingOn,
              let likeness = await cleanedLikeness(of: cleaned, in: samples, plain: plain).value, isGoingOn else { return nil }
        return Nearness(plain: plainLikeness, cleaned: likeness)
    }

    func hearsOthers(_ samples: [Float]) async -> Bool {
        guard isGoingOn, end(samples, isReadWhole: false) != nil, let look = lock.withLock({ looking }),
              let found = await look.value else { return false }
        return VoiceCleaning.summarize(marks: found.fddt).shouldClean
    }

    func likeness(of samples: [Float]) async -> Float? {
        // The reading can finish and stop the cleaner before this question starts.
        guard end(samples, isReadWhole: false) != nil
            || lock.withLock({ mixing != nil && endingSampleCount == samples.count }),
              let look = lock.withLock({ looking }),
              let plain = await look.value, !plain.usedWhisperedMark, isOwnerStillValid(),
              let recorded = await recordedLikeness(of: samples, plain: plain).value,
              recorded.isFinite, isOwnerStillValid() else { return nil }
        guard recorded < DraftHoldRule.defaultConfig.normalConfirmThreshold,
              VoiceCleaning.summarize(marks: plain.fddt).shouldClean else {
            return recorded
        }
        // With another voice, share the cleaned sound or start cleaning it now.
        guard let mixed = await lock.withLock({ mixing ?? (isCancelled ? nil : mixing(samples)) })?.value else { return nil }
        guard let cleaned = await cleanedLikeness(of: mixed.cleaned, in: samples, plain: plain).value,
              cleaned.isFinite, isOwnerStillValid() else { return nil }
        return max(recorded, cleaned)
    }

    /// Whether the take is cleaned at all: another voice was heard, or (with a
    /// camera and no whisper) the owner is hard to hear (`EyesDoor`).
    private func needsMix(_ samples: [Float]) async -> Bool {
        guard isGoingOn, end(samples, isReadWhole: false) != nil, let look = lock.withLock({ looking }),
              let found = await look.value else { return false }
        if VoiceCleaning.summarize(marks: found.fddt).shouldClean { return true }
        return seesMouth && !found.usedWhisperedMark && EyesDoor.isOpen(found.eyesDoor)
    }

    func mix(_ samples: [Float]) async -> [Float]? {
        guard isGoingOn, end(samples, isReadWhole: false) != nil else { return nil }
        guard await needsMix(samples) else { return nil }
        return await lock.withLock { isCancelled ? nil : mixing(samples) }?.value?.levelled
    }

    /// This check may observe an exact, completed half. It cannot initiate
    /// cleaning or accept a different source, level adjustment or speaker.
    func spokenMix(_ samples: [Float], used: [Float]) async -> LeadingEarSource.Voice? {
        guard keepExactWhisper, isGoingOn,
              let task = lock.withLock({ ending }), let result = await task.value,
              !task.isCancelled, !result.isWhispered, result.mixed.exactInput == samples,
              result.mixed.levelled == used, result.mixed.half == used, samples != used,
              let selected = await result.conditioning.begin().value, !selected.usedWhisperedMark,
              isGoingOn, lock.withLock({ ending == task && !isCancelled && !knownNotToClean })
        else { return nil }
        return LeadingEarSource.Voice(selected)
    }

    func exactWhisperMix(_ samples: [Float]) async -> [Float]? {
        guard keepExactWhisper, isGoingOn,
              let task = lock.withLock({ mixing }), let result = await task.value,
              !task.isCancelled, result.exactInput == samples, isGoingOn,
              lock.withLock({ mixing == task && !isCancelled && !knownNotToClean }) else { return nil }
        return result.half
    }

    func mixSoFar(_ stretch: Range<Int>) async -> [Float]? {
        let (take, recorded) = lock.withLock { isClosed || isCancelled ? (nil, []) : (streamingTake, heard) }
        guard let take, !stretch.isEmpty, stretch.upperBound <= recorded.count, isOwnerStillValid() else { return nil }
        let cleaned = await take.cleanedSoFar()
        guard isGoingOn else { return nil }
        return HalfCleaned.mix(recorded, with: cleaned, in: stretch).map(levelSamples)
    }

    func halfCleaned(_ samples: [Float]) async -> HalfCleanedTake? {
        guard isGoingOn, let ending = end(samples, isReadWhole: false),
              let (cleaned, voice, nearness) = await settled(ending), let nearness, isGoingOn else { return nil }
        return .init(
            sound: nearness.isNearer ? .init(samples: cleaned.mixed.half, voice: .init(voice)) : nil,
            likeness: nearness.cleaned
        )
    }

    func mixVoice(of samples: [Float]) async -> LeadingEarSource.Voice? {
        guard isGoingOn, let ending = end(samples, isReadWhole: false) else { return nil }
        defer { forgetVoices() }
        return await withTaskCancellationHandler {
            guard let cleaned = await ending.value, !cleaned.isWhispered, isGoingOn,
                  let voice = await cleaned.conditioning.begin().value, isGoingOn else { return nil }
            return .init(voice)
        } onCancel: { cancel() }
    }

    func recordedVoice(of samples: [Float]) async -> LeadingEarSource.Voice? {
        guard isGoingOn, end(samples, isReadWhole: false) != nil,
              let look = lock.withLock({ looking }),
              let plain = await look.value, isGoingOn else { return nil }
        return .init(plain)
    }

    func readCleanedStretch(_ range: Range<Int>, of samples: [Float]) async -> ASRResult? {
        guard isGoingOn, !range.isEmpty, range.lowerBound >= 0, range.upperBound <= samples.count,
              let ending = end(samples, isReadWhole: false),
              let cleaned = await ending.value, !cleaned.isWhispered, isGoingOn,
              cleaned.mixed.levelled.count == samples.count else { return nil }
        let slice = Array(cleaned.mixed.levelled[range])
        guard let voice = await hearHalfCleaned(slice), isGoingOn else { return nil }
        let stop = StopFlag()
        lock.withLock { invokedRecognizer = true }
        let result: ASRResult? = await withTaskCancellationHandler {
            try? await readCleaned(slice, voice) { [weak self] in
                stop.isCancelled || (self?.isCancelledNow() ?? true)
            }
        } onCancel: {
            stop.cancel()
        }
        guard let result, result.usedSpeakerConditioning, isGoingOn else { return nil }
        return result
    }

    private var isGoingOn: Bool { !Task.isCancelled && !isCancelledNow() && isOwnerStillValid() }

    /// The cleaned take, once everything is known that is asked about it.
    private func settled(
        _ ending: Task<Cleaned?, Never>, asksNearness: Bool = true
    ) async -> (cleaned: Cleaned, voice: SpeakerConditioning, nearness: Nearness?)? {
        defer { forgetVoices() }
        return await withTaskCancellationHandler {
            guard let cleaned = await ending.value else { return nil }
            let nearness = asksNearness || cleaned.isWhispered ? cleaned.nearness.begin() : nil
            guard let voice = await cleaned.conditioning.begin().value, isGoingOn else { return nil }
            return (cleaned, voice, await nearness?.value)
        } onCancel: { cancel() }
    }

    func finish(plainSamples: [Float], plainResult: ASRResult) async -> CleanedTakeReading? {
        let hints = RecognitionHints.current
        let isEmpty = plainResult.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard isGoingOn, hints != nil || !isEmpty || readsWordlessTakes,
              let ending = end(plainSamples, isReadWhole: false) else {
            cancel()
            return nil
        }
        guard let (cleaned, voice, nearness) = await settled(ending, asksNearness: hints == nil && !isEmpty),
              isGoingOn else { return nil }
        // Nobody has asked the lips about a whisper.
        let isForLips = hints != nil && !cleaned.isWhispered
        guard isForLips || (isEmpty ? readsWordlessTakes && !cleaned.isWhispered : nearness?.isNearer == true) else { return nil }

        let stop = StopFlag()
        lock.withLock { invokedRecognizer = true }
        let cleanedResult: ASRResult? = await withTaskCancellationHandler {
            await RecognitionHints.$current.withValue(isForLips ? hints : nil) {
                try? await readCleaned(cleaned.mixed.levelled, voice) { [weak self] in
                    stop.isCancelled || (self?.isCancelledNow() ?? true)
                }
            }
        } onCancel: {
            stop.cancel()
        }

        // Read without the Lock it would bring the strangers back.
        guard let cleanedResult, cleanedResult.usedSpeakerConditioning, isGoingOn else { return nil }
        if isForLips {
            return CleanedTakeReading(
                result: cleanedResult, cleanedSamples: cleaned.mixed.levelled, lips: .init(door: cleaned.door)
            )
        }
        // There are no other words to hold it against.
        if isEmpty { return CleanedTakeReading(result: cleanedResult, cleanedSamples: cleaned.mixed.levelled) }
        guard let nearness, VoiceCleaning.shouldUseCleaned(
            summary: cleaned.summary, plainText: plainResult.text, cleanedText: cleanedResult.text,
            plainLikeness: nearness.plain, cleanedLikeness: nearness.cleaned
        ) else { return nil }
        return CleanedTakeReading(result: cleanedResult, cleanedSamples: cleaned.mixed.levelled)
    }

    func stopLiveChecks() {
        let task: Task<Void, Never>? = lock.withLock {
            liveChecksStopped = true
            if streamingTake == nil {
                isClosed = true
                heard = []
            }
            let t = markCheckTask
            markCheckTask = nil
            return t
        }
        task?.cancel()
        // Even a short take can settle a missing file during plain recognition.
        _ = startLookup()
    }

    func cancel() {
        let (task, take): (Task<Void, Never>?, (any VoiceCleanerTakeBacking)?) = lock.withLock {
            liveChecksStopped = true
            isCancelled = true
            isClosed = true
            heard = []
            let t = markCheckTask
            markCheckTask = nil
            lookingUp?.cancel()
            mixing?.cancel()
            looking?.cancel()
            ending?.cancel()
            return (t, streamingTake)
        }
        task?.cancel()
        take?.cancel()
        forgetVoices()
    }

    /// The sound of the take stays with the speaker engine no longer than the take.
    private func forgetVoices() {
        guard lock.withLock({ defer { isFollowed = false }; return isFollowed }) else { return }
        Task { [followVoice] in await followVoice(nil) { true } }
    }

    private func isCancelledNow() -> Bool {
        lock.withLock { isCancelled }
    }

    private func isLiveLookEnded() -> Bool {
        lock.withLock { isCancelled || isClosed || liveChecksStopped }
    }

    private final class StopFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        var isCancelled: Bool { lock.withLock { stopped } }
        func cancel() { lock.withLock { stopped = true } }
    }
}

/// Manages the manually installed voice-cleaner weights on this Mac.
///
/// Never instantiated while the hidden `cleansOtherVoices` setting is off, so
/// off means zero file reads, zero memory, and zero threads.
@MainActor
final class VoiceCleaners {
    let modelsFolder: URL
    /// Background takes must see a reset or a new lesson without waiting for the main actor.
    let ownerGeneration = OSAllocatedUnfairLock<UInt64>(initialState: 0)
    /// Its own, beside Voice Lock's. One look at a voice cannot be stopped in
    /// the middle, and the plain words must never wait for the cleaner's.
    let diarizer = CoreMLSpeakerDiarizer()
    var makeCleaner: (URL) -> any VoiceCleanerBacking
    var locateFile: @Sendable (URL) -> URL?

    private var backing: (any VoiceCleanerBacking)?

    init(
        modelsFolder: URL,
        makeCleaner: @escaping (URL) -> any VoiceCleanerBacking = { OreVoiceCleaner(file: $0) },
        locateFile: @escaping @Sendable (URL) -> URL? = { OreVoiceCleaner.file(inModels: $0) }
    ) {
        self.modelsFolder = modelsFolder
        self.makeCleaner = makeCleaner
        self.locateFile = locateFile
    }

    /// The folder is looked at off the main thread: a slow disk holds up no key.
    func currentBacking(while valid: @Sendable () -> Bool = { true }) async -> (any VoiceCleanerBacking)? {
        let look = Task.detached(priority: .utility) { [locateFile, modelsFolder] in locateFile(modelsFolder) }
        let located = await look.value
        guard !Task.isCancelled, valid() else { return nil }
        guard let file = located else {
            backing?.rest()
            backing = nil
            return nil
        }
        if backing?.file != file {
            backing?.rest()
            backing = makeCleaner(file)
        }
        return backing
    }

    func rest() {
        backing?.rest()
    }
}
