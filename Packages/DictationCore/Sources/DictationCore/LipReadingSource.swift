import Foundation

/// Tracks strictly monotonic take numbers (`1, 2, 3, ...`) and any active
/// lip-reading resolution across takes so:
/// - Every take carries an explicit `takeNumber` and `deadline`.
/// - When Take 2 begins (or enters lip reading), any in-flight Take 1 lip
///   resolution is superseded and cancelled immediately: Take 1 returns today's
///   text byte-for-byte without waiting for a slow or cancellation-deaf reader,
///   and Take 2 never queues behind Take 1.
/// - A late result from an earlier `takeNumber` can never replace a later take.
public final class LipTakeCoordinator: @unchecked Sendable {
    private struct InFlight {
        let takeNumber: UInt64
        let sessionID: DictationSessionID
        let supersede: @Sendable () -> Void
    }

    private let lock = NSLock()
    private var nextNumber: UInt64 = 0
    private var latestNumber: UInt64 = 0
    private var cancelledThrough: UInt64 = 0
    private var inFlight: InFlight?

    public init() {}

    /// Most recently issued take number (`0` before any take begins).
    public var currentTakeNumber: UInt64 {
        lock.withLock { latestNumber }
    }

    /// Allocates the next strictly increasing take number and immediately
    /// supersedes any in-flight lip-reading work from an earlier take so the
    /// new take never waits behind the previous one.
    public func beginTake(sessionID: DictationSessionID) -> UInt64 {
        let (allocated, previous): (UInt64, InFlight?) = lock.withLock {
            nextNumber &+= 1
            if nextNumber == 0 { nextNumber = 1 }
            let number = nextNumber
            latestNumber = number
            if let old = inFlight, old.takeNumber < number {
                inFlight = nil
                return (number, old)
            }
            return (number, nil)
        }
        previous?.supersede()
        return allocated
    }

    /// Marks `takeNumber` cancelled and supersedes it immediately if it is the
    /// currently in-flight resolution. Never disturbs any later take.
    public func cancelTake(takeNumber: UInt64) {
        guard takeNumber > 0 else { return }
        let matching: InFlight? = lock.withLock {
            if takeNumber > cancelledThrough {
                cancelledThrough = takeNumber
            }
            guard let current = inFlight, current.takeNumber == takeNumber else {
                return nil
            }
            inFlight = nil
            return current
        }
        matching?.supersede()
    }

    /// Whether `takeNumber` is still the latest live take (neither cancelled
    /// nor superseded by a newer take).
    public func isCurrent(takeNumber: UInt64) -> Bool {
        lock.withLock {
            takeNumber > 0
                && takeNumber > cancelledThrough
                && takeNumber == latestNumber
        }
    }

    /// Registers an active resolution flight for `takeNumber`. Returns `false`
    /// without registering if `takeNumber` was already cancelled or superseded.
    fileprivate func registerFlight(
        takeNumber: UInt64,
        sessionID: DictationSessionID,
        supersede: @escaping @Sendable () -> Void
    ) -> Bool {
        let (accepted, staleOlder): (Bool, InFlight?) = lock.withLock {
            guard takeNumber > 0, takeNumber > cancelledThrough else {
                return (false, nil)
            }
            if latestNumber > takeNumber {
                return (false, nil)
            }
            if takeNumber > latestNumber {
                latestNumber = takeNumber
                if nextNumber < takeNumber { nextNumber = takeNumber }
            }
            let old = inFlight
            inFlight = InFlight(takeNumber: takeNumber, sessionID: sessionID, supersede: supersede)
            return (true, old)
        }
        if let staleOlder, staleOlder.takeNumber != takeNumber {
            staleOlder.supersede()
        }
        return accepted
    }

    /// Removes `takeNumber` from `inFlight` if it is still the registered flight.
    fileprivate func clearFlight(takeNumber: UInt64) {
        lock.withLock {
            if inFlight?.takeNumber == takeNumber {
                inFlight = nil
            }
        }
    }
}

/// Per-take bundle of lip-reading dependencies supplied by the Mac app to
/// `DictationController` when the hidden switch is on and eligible.
///
/// When the hidden switch is off (or in Release builds), `DictationController`'s
/// `lipReading` closure returns `nil`, so nothing in this file runs, opens the
/// camera, checks permissions, reads files, or allocates memory.
public struct LipReadingSource: Sendable {
    public let config: LipReadingPolicy.Configuration
    public let camera: any LipCameraCapturing
    public let joiner: any LipPieceJoining
    public let acoustics: any LipAcousticClassifying
    public let cropFinder: any LipCropFinding
    public let keyboardLanguage: String?
    public let isEnglishDetector: (@Sendable (String) -> Bool)?
    public let nowSeconds: @Sendable () -> Double
    public let useVoiceLock: Bool
    /// Optional shared take coordinator for monotonic take numbers and immediate
    /// superseding of Take 1 when Take 2 begins.
    public let coordinator: LipTakeCoordinator?
    /// Whether compact cuts are forwarded to `joiner.beginTake` / `feedCut` while
    /// the key is held. Defaults to `false` so quiet, unknown, Cyrillic, and
    /// no-face takes NEVER call any method on `joiner` (preventing GGUF/Metal
    /// loading on quiet takes until `WhenToLook` confirms loud room or whisper).
    public let feedCutsWhileRecording: Bool

    public init(
        config: LipReadingPolicy.Configuration,
        camera: any LipCameraCapturing,
        joiner: any LipPieceJoining,
        acoustics: any LipAcousticClassifying = WhenToLook(),
        cropFinder: any LipCropFinding = GridLipCropFinder(),
        keyboardLanguage: String? = "en",
        isEnglishDetector: (@Sendable (String) -> Bool)? = nil,
        nowSeconds: @escaping @Sendable () -> Double = { LipMonotonicClock.seconds() },
        useVoiceLock: Bool = false,
        coordinator: LipTakeCoordinator? = nil,
        feedCutsWhileRecording: Bool = false
    ) {
        self.config = config
        self.camera = camera
        self.joiner = joiner
        self.acoustics = acoustics
        self.cropFinder = cropFinder
        self.keyboardLanguage = keyboardLanguage
        self.isEnglishDetector = isEnglishDetector
        self.nowSeconds = nowSeconds
        self.useVoiceLock = useVoiceLock
        self.coordinator = coordinator
        self.feedCutsWhileRecording = feedCutsWhileRecording
    }
}

/// Manages one push-to-talk take's active camera capture and optional
/// incremental front-end feeding, guaranteeing:
/// - `finish` stops the camera immediately on key-up (never waiting for ASR).
/// - `cancel` stops the camera immediately and drops buffered cuts.
/// - A late `finish` or `cancel` of one take never stops a later take.
/// - When `feedCutsWhileRecording == false` (the default), `joiner` is never
///   touched during key-hold so quiet takes never load the lip reader.
public final class LipTakeCaptureHandle: @unchecked Sendable {
    private enum Phase {
        case active
        case finished
        case cancelled
    }

    public let sessionID: DictationSessionID
    public let takeNumber: UInt64
    public let audioStartTimestamp: Double

    private let source: LipReadingSource
    private let lock = NSLock()
    private var phase: Phase = .active
    private var startTask: Task<(any LipCameraTake)?, Never>?
    private var feedTask: Task<Void, Never>?
    private var didTouchJoiner = false

    public init(
        sessionID: DictationSessionID,
        takeNumber: UInt64 = 0,
        source: LipReadingSource
    ) {
        self.sessionID = sessionID
        self.takeNumber = takeNumber
        self.source = source
        let startTimestamp = source.nowSeconds()
        self.audioStartTimestamp = startTimestamp

        let camera = source.camera
        let joiner = source.joiner
        let shouldFeedLive = source.feedCutsWhileRecording
        let task = Task<(any LipCameraTake)?, Never>(priority: .userInitiated) { [weak self] in
            guard let take = await camera.startCapture(
                session: sessionID,
                audioStartTimestamp: startTimestamp
            ) else {
                return nil
            }
            guard let self else {
                await take.cancel()
                return nil
            }
            let cancelledNow: Bool = self.lock.withLock { self.phase == .cancelled }
            if cancelledNow {
                await take.cancel()
                return nil
            }
            if shouldFeedLive {
                // Opt-in incremental cut forwarding while the key is held so Metal
                // ConvNeXt work can stay ahead of key release without piling up raw frames.
                let forwarder = Task(priority: .userInitiated) {
                    await joiner.beginTake(session: sessionID)
                    for await cut in take.cuts {
                        if Task.isCancelled { break }
                        await joiner.feedCut(cut, session: sessionID)
                    }
                }
                let shouldCancelForwarder: Bool = self.lock.withLock {
                    if self.phase != .active {
                        return true
                    }
                    self.didTouchJoiner = true
                    self.feedTask = forwarder
                    return false
                }
                if shouldCancelForwarder {
                    forwarder.cancel()
                }
            }
            return take
        }
        lock.withLock {
            startTask = task
        }
    }

    deinit {
        cancel()
    }

    /// Stops the camera immediately on key-up and returns only compact `96 x 96`
    /// cuts (never raw frames). Idempotent; calling after cancel returns `.empty`.
    ///
    /// Stops `take` first so `take.cuts` closes cleanly and any in-flight
    /// live `feedCut` finishes without aborting the streamed visual front end.
    public func finish(audioEndTimestamp: Double) async -> LipCutTakeSnapshot {
        let (shouldFinish, task, feed): (Bool, Task<(any LipCameraTake)?, Never>?, Task<Void, Never>?) = lock.withLock {
            guard phase == .active else { return (false, nil, nil) }
            phase = .finished
            let f = feedTask
            feedTask = nil
            return (true, startTask, f)
        }
        guard shouldFinish else { return .empty }
        guard let take = await task?.value else {
            feed?.cancel()
            return .empty
        }
        return await take.finish(audioEndTimestamp: audioEndTimestamp)
    }

    /// Stops the camera immediately and discards buffered cuts (and front-end
    /// state only if `joiner` was actually touched during key-hold).
    public func cancel() {
        let (shouldCancel, task, feed, touchedJoiner): (Bool, Task<(any LipCameraTake)?, Never>?, Task<Void, Never>?, Bool) = lock.withLock {
            guard phase == .active else { return (false, nil, nil, false) }
            phase = .cancelled
            let f = feedTask
            feedTask = nil
            let touched = didTouchJoiner
            return (true, startTask, f, touched)
        }
        guard shouldCancel else { return }
        feed?.cancel()
        let joiner = source.joiner
        let session = sessionID
        Task.detached(priority: .userInitiated) {
            if let take = await task?.value {
                await take.cancel()
            }
            if touchedJoiner {
                await joiner.cancelTake(session: session)
            }
        }
    }
}

/// Runs the end-to-end lip-reading pipeline for one finished take:
/// `LipReadingPolicy` gate -> positive deadline -> Cyrillic / language check ->
/// `WhenToLook` (before `isReady` so quiet takes never load the reader) ->
/// take-number generation check -> `LipTakeChunker` (`<= 12 s` pause pieces) ->
/// `LipCropAligner` -> `LipVisibilityPlanner` (ear-alone for unseen opening/missing
/// words) -> `LipPieceJoining` -> nonsense check -> `LipReadingPolicy.resolve`.
///
/// The rule above all: in every skip, failure, timeout, cancellation, supersede,
/// or nonsense case, `todayText` comes out byte-for-byte unchanged within the
/// configured deadline (`<= 1.0 s` after today's text), and Take 2 never waits
/// behind Take 1.
///
/// Never writes pictures, crops, or scores to disk or to any log.
public enum LipReadingCoordinator {
    public static let defaultSampleRate = 16_000

    private struct PiecesOutcome: Sendable {
        let decision: LipReadingPolicy.ReadDecision
        let outcome: LipReadingPolicy.LipReadingOutcome
    }

    private enum FlightRaceOutcome: Sendable {
        case completed(PiecesOutcome)
        case timedOut
        case cancelled
        case failed
    }

    /// Exactly-once continuation gate racing piece joining against the per-take
    /// deadline, task cancellation, and immediate superseding by a newer take.
    private final class FlightGate: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<FlightRaceOutcome, Never>?
        private var pending: FlightRaceOutcome?
        private var resolved = false

        func install(_ continuation: CheckedContinuation<FlightRaceOutcome, Never>) {
            let immediate: FlightRaceOutcome? = lock.withLock {
                if let already = pending {
                    pending = nil
                    return already
                }
                self.continuation = continuation
                return nil
            }
            if let immediate {
                continuation.resume(returning: immediate)
            }
        }

        @discardableResult
        func resolve(_ outcome: FlightRaceOutcome) -> Bool {
            let (won, cont): (Bool, CheckedContinuation<FlightRaceOutcome, Never>?) = lock.withLock {
                guard !resolved else { return (false, nil) }
                resolved = true
                if let existing = continuation {
                    continuation = nil
                    return (true, existing)
                }
                pending = outcome
                return (true, nil)
            }
            cont?.resume(returning: outcome)
            return won
        }
    }

    public static func resolveTake(
        todayText: String,
        todayWords: [ASRResult.Word],
        samples: [Float],
        sampleRate: Int = defaultSampleRate,
        snapshot: LipCutTakeSnapshot,
        source: LipReadingSource,
        sessionID: DictationSessionID,
        takeNumber: UInt64? = nil,
        coordinator: LipTakeCoordinator? = nil
    ) async -> LipReadingPolicy.Resolution {
        let activeCoordinator = coordinator ?? source.coordinator
        // If caller did not allocate a take number at key-down, allocate one now
        // so a new direct resolveTake call immediately supersedes any earlier take.
        let effectiveTakeNumber = takeNumber ?? activeCoordinator?.beginTake(sessionID: sessionID) ?? 1

        func discardStreamedFrontEndIfNeeded() {
            guard source.feedCutsWhileRecording else { return }
            let joiner = source.joiner
            Task.detached(priority: .utility) { await joiner.cancelTake(session: sessionID) }
        }

        // 1. Capture gate (platform/Release, switch, screen recording camera, local path).
        if case let .skip(reason) = LipReadingPolicy.shouldCapture(source.config) {
            discardStreamedFrontEndIfNeeded()
            return .init(text: todayText, source: .today, skipReason: reason)
        }

        // 2. Positive deadline required (REVIEW-2).
        let deadline = source.config.deadline
        guard deadline > .zero else {
            discardStreamedFrontEndIfNeeded()
            return .init(text: todayText, source: .today, skipReason: .timedOut)
        }

        // 3. English-only check (no default value; any Cyrillic keeps today's text).
        let isLanguageSupported = LipReadingPolicy.isEnglishSupported(
            todayText: todayText,
            keyboardLanguage: source.keyboardLanguage,
            isEnglishDetector: source.isEnglishDetector
        )
        guard isLanguageSupported, !LipReadingPolicy.containsCyrillic(todayText) else {
            discardStreamedFrontEndIfNeeded()
            return .init(text: todayText, source: .today, skipReason: .languageUnsupported)
        }

        // 4. Need non-empty audio and at least one seen face cut before touching the reader.
        guard !samples.isEmpty, sampleRate > 0 else {
            discardStreamedFrontEndIfNeeded()
            return .init(text: todayText, source: .today, skipReason: .acousticsUnknown)
        }
        guard snapshot.seenCount > 0 else {
            discardStreamedFrontEndIfNeeded()
            return .init(text: todayText, source: .today, skipReason: .noValidCrops)
        }

        // 5. Sound-only gate (`WhenToLook`, 0.45 voicing): runs strictly BEFORE
        //    `source.joiner.isReady` so quiet or unknown takes NEVER load/open
        //    the lip reader or compile Metal pipelines (REVIEW-2 Doubts).
        let acoustics = source.acoustics.classify(samples: samples, sampleRate: sampleRate)
        if !acoustics.warrantsLips {
            discardStreamedFrontEndIfNeeded()
            let reason: LipReadingPolicy.SkipReason = acoustics == .quiet ? .quietRoom : .acousticsUnknown
            return .init(text: todayText, source: .today, skipReason: reason)
        }

        // 6. Generation / cancellation guard before touching the reader.
        if Task.isCancelled {
            discardStreamedFrontEndIfNeeded()
            return .init(text: todayText, source: .today, skipReason: .cancelled)
        }
        if let activeCoordinator, !activeCoordinator.isCurrent(takeNumber: effectiveTakeNumber) {
            discardStreamedFrontEndIfNeeded()
            return .init(text: todayText, source: .today, skipReason: .cancelled)
        }

        // 7. Run chunking, alignment, visibility planning, and piece-by-piece joining
        //    inside an unstructured race against BOTH `deadline` AND immediate
        //    supersede by a newer take (`activeCoordinator`), so:
        //    - even a cancellation-deaf reader never delays today's text past `deadline`,
        //    - Take 2 never waits behind Take 1 (Take 1 exits immediately with todayText).
        let gate = FlightGate()
        let workTask = Task.detached(priority: .userInitiated) {
            do {
                let result = try await runPieces(
                    todayText: todayText,
                    todayWords: todayWords,
                    samples: samples,
                    sampleRate: sampleRate,
                    snapshot: snapshot,
                    acoustics: acoustics,
                    isLanguageSupported: isLanguageSupported,
                    source: source,
                    sessionID: sessionID,
                    takeNumber: effectiveTakeNumber,
                    deadline: deadline,
                    coordinator: activeCoordinator
                )
                gate.resolve(.completed(result))
            } catch is TranscriptionTimeout {
                gate.resolve(.timedOut)
            } catch is CancellationError {
                gate.resolve(.cancelled)
            } catch {
                gate.resolve(.failed)
            }
        }

        let timerTask = Task.detached(priority: .userInitiated) {
            try? await Task.sleep(for: deadline)
            if !Task.isCancelled {
                gate.resolve(.timedOut)
            }
        }

        let cancelFlight: @Sendable () -> Void = {
            gate.resolve(.cancelled)
            workTask.cancel()
            timerTask.cancel()
        }

        if let activeCoordinator {
            let registered = activeCoordinator.registerFlight(
                takeNumber: effectiveTakeNumber,
                sessionID: sessionID,
                supersede: cancelFlight
            )
            if !registered {
                cancelFlight()
                let joiner = source.joiner
                Task.detached(priority: .utility) { await joiner.cancelTake(session: sessionID) }
                return .init(text: todayText, source: .today, skipReason: .cancelled)
            }
        }

        let raceOutcome = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                gate.install(continuation)
            }
        } onCancel: {
            cancelFlight()
        }

        activeCoordinator?.clearFlight(takeNumber: effectiveTakeNumber)
        timerTask.cancel()

        switch raceOutcome {
        case .timedOut:
            workTask.cancel()
            let joiner = source.joiner
            Task.detached(priority: .utility) { await joiner.cancelTake(session: sessionID) }
            return .init(text: todayText, source: .today, skipReason: .timedOut)
        case .cancelled:
            workTask.cancel()
            let joiner = source.joiner
            Task.detached(priority: .utility) { await joiner.cancelTake(session: sessionID) }
            return .init(text: todayText, source: .today, skipReason: .cancelled)
        case .failed:
            workTask.cancel()
            let joiner = source.joiner
            Task.detached(priority: .utility) { await joiner.cancelTake(session: sessionID) }
            return .init(text: todayText, source: .today, skipReason: .readerFailed)
        case let .completed(workResult):
            // Final generation fence: never commit a stale take's lip text after a newer take began.
            if let activeCoordinator, !activeCoordinator.isCurrent(takeNumber: effectiveTakeNumber) {
                let joiner = source.joiner
                Task.detached(priority: .utility) { await joiner.cancelTake(session: sessionID) }
                return .init(text: todayText, source: .today, skipReason: .cancelled)
            }
            return LipReadingPolicy.resolve(
                todayText: todayText,
                decision: workResult.decision,
                outcome: workResult.outcome
            )
        }
    }

    private static func runPieces(
        todayText: String,
        todayWords: [ASRResult.Word],
        samples: [Float],
        sampleRate: Int,
        snapshot: LipCutTakeSnapshot,
        acoustics: LipReadingPolicy.AcousticCondition,
        isLanguageSupported: Bool,
        source: LipReadingSource,
        sessionID: DictationSessionID,
        takeNumber: UInt64,
        deadline: Duration,
        coordinator: LipTakeCoordinator?
    ) async throws -> PiecesOutcome {
        try Task.checkCancellation()
        if let coordinator, !coordinator.isCurrent(takeNumber: takeNumber) {
            throw CancellationError()
        }

        let isReaderReady = await source.joiner.isReady
        try Task.checkCancellation()
        if let coordinator, !coordinator.isCurrent(takeNumber: takeNumber) {
            throw CancellationError()
        }

        let topDecision = LipReadingPolicy.shouldRead(
            config: source.config,
            acoustics: acoustics,
            isReaderReady: isReaderReady,
            hasValidCrops: true,
            isLanguageSupported: isLanguageSupported,
            todayText: todayText
        )
        guard case let .read(_, lipWeight, wordBonus, _, _) = topDecision else {
            return PiecesOutcome(decision: topDecision, outcome: .failed)
        }

        let chunks = LipTakeChunker.chunk(
            samples: samples,
            words: todayWords,
            todayText: todayText,
            sampleRate: sampleRate,
            maxPieceSeconds: LipTakeChunker.maxPieceSeconds
        )
        guard !chunks.isEmpty else {
            return PiecesOutcome(decision: .keepToday(.acousticsUnknown), outcome: .emptyJoin)
        }

        // Anchor the audio timeline onto the same monotonic clock as `snapshot.cuts`.
        // In real dictation, `audioEnd - audioDuration` corrects for microphone startup
        // lag between key-down and the first recorded sample.
        let audioDuration = Double(samples.count) / Double(sampleRate)
        let windowStart: Double
        if snapshot.audioEndTimestamp > snapshot.audioStartTimestamp {
            let wallSpan = snapshot.audioEndTimestamp - snapshot.audioStartTimestamp
            // If wall time matches audio duration (or exceeds it by mic startup),
            // anchor from the end; otherwise (fast synthetic clock), anchor from start.
            windowStart = wallSpan >= audioDuration * 0.5
                ? snapshot.audioEndTimestamp - audioDuration
                : snapshot.audioStartTimestamp
        } else {
            windowStart = snapshot.audioStartTimestamp
        }

        var pieceTexts: [String] = []
        pieceTexts.reserveCapacity(chunks.count)
        var lipsBestParts: [String] = []
        var anyVisualSpanJoined = false

        for piece in chunks {
            try Task.checkCancellation()
            if let coordinator, !coordinator.isCurrent(takeNumber: takeNumber) {
                throw CancellationError()
            }
            let pieceSamples = Array(samples[piece.sampleRange])
            let pieceStart = windowStart + piece.startSeconds
            let pieceEnd = windowStart + piece.endSeconds
            let pieceCrops = source.cropFinder.alignCrops(
                from: snapshot,
                windowStart: pieceStart,
                windowEnd: pieceEnd
            )
            let spans = LipVisibilityPlanner.plan(
                samples: pieceSamples,
                sampleRate: sampleRate,
                words: piece.words,
                todayText: piece.todayText,
                crops: pieceCrops
            )

            var spanTexts: [String] = []
            spanTexts.reserveCapacity(spans.count)

            for span in spans {
                try Task.checkCancellation()
                if let coordinator, !coordinator.isCurrent(takeNumber: takeNumber) {
                    throw CancellationError()
                }
                switch span {
                case let .earOnly(earText, _):
                    let trimmed = earText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        spanTexts.append(trimmed)
                    }

                case let .audioVisual(sampleRange, subCrops, avTodayText, _):
                    let spanDecision = LipReadingPolicy.shouldRead(
                        config: source.config,
                        acoustics: acoustics,
                        isReaderReady: isReaderReady,
                        hasValidCrops: subCrops.isValid,
                        isLanguageSupported: isLanguageSupported,
                        todayText: avTodayText
                    )
                    guard case .read = spanDecision else {
                        let trimmed = avTodayText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { spanTexts.append(trimmed) }
                        continue
                    }

                    let request = LipPieceJoinRequest(
                        samples: Array(pieceSamples[sampleRange]),
                        crops: subCrops,
                        todayText: avTodayText,
                        lipWeight: lipWeight,
                        wordBonus: wordBonus,
                        useVoiceLock: source.useVoiceLock,
                        sessionID: sessionID,
                        takeNumber: takeNumber,
                        deadline: deadline
                    )
                    guard let joined = try await source.joiner.joinPiece(request) else {
                        return PiecesOutcome(decision: topDecision, outcome: .failed)
                    }
                    let cleaned = joined.joinedText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !cleaned.isEmpty else {
                        return PiecesOutcome(decision: topDecision, outcome: .emptyJoin)
                    }
                    guard LipReadingPolicy.isPlausibleJoinedText(cleaned, forTodayText: avTodayText) else {
                        return PiecesOutcome(decision: topDecision, outcome: .nonsense)
                    }
                    spanTexts.append(cleaned)
                    if let best = joined.lipsBest?.trimmingCharacters(in: .whitespacesAndNewlines), !best.isEmpty {
                        lipsBestParts.append(best)
                    }
                    anyVisualSpanJoined = true
                }
            }

            let stitchedPiece = spanTexts.joined(separator: " ")
            if !stitchedPiece.isEmpty {
                pieceTexts.append(stitchedPiece)
            }
        }

        guard anyVisualSpanJoined else {
            return PiecesOutcome(decision: .keepToday(.noValidCrops), outcome: .emptyJoin)
        }

        let finalJoined = pieceTexts.joined(separator: " ")
        let lipsBest = lipsBestParts.isEmpty ? nil : lipsBestParts.joined(separator: " ")
        return PiecesOutcome(
            decision: topDecision,
            outcome: .joined(text: finalJoined, lipsBest: lipsBest)
        )
    }

    /// Realigns ear word timestamps onto the joined text so `ParagraphBreaks`
    /// and History word timings stay coherent after lip joining.
    public static func realignWords(
        _ todayWords: [ASRResult.Word],
        to joinedText: String
    ) -> [ASRResult.Word] {
        let tokens = joinedText.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !todayWords.isEmpty, !tokens.isEmpty else { return [] }
        if tokens.count == todayWords.count {
            return zip(tokens, todayWords).map { text, old in
                ASRResult.Word(text: text, start: old.start, end: old.end, confidence: old.confidence)
            }
        }
        let start = todayWords.first?.start ?? 0
        let end = max(start, todayWords.last?.end ?? start)
        let step = (end - start) / Double(tokens.count)
        return tokens.enumerated().map { idx, text in
            let wStart = start + step * Double(idx)
            let wEnd = idx + 1 == tokens.count ? end : start + step * Double(idx + 1)
            return ASRResult.Word(text: text, start: wStart, end: wEnd, confidence: nil)
        }
    }
}
