import DictationCore
import Foundation

/// Optional lifecycle hook implemented by `OreLipPieceJoiner` so the Mac app
/// can release mapped weights and Metal buffers on idle unload or app quit.
public protocol LipPieceJoinerResting: Sendable {
    func rest()
}

/// Visual lip-reader contract used by `OreLipPieceJoiner` (fulfilled by
/// `OreLipsReader` in production and by fast in-memory fakes in unit tests).
public protocol LipVisualReading: Sendable, LipJoin.LipDecoding, LipJoin.LipWordScoring {
    func isReady() async -> Bool
    func begin() async -> Bool
    func feed(lip: [UInt8], face: [UInt8], frameCount: Int) async -> Bool
    func finish(within deadline: Duration?) async -> Bool
    func encode(_ crops: LipCropSequence, within deadline: Duration?) async -> Bool
    var frameCount: Int { get }
    func cancelCurrentTake()
    func rest()
}

/// Acoustic ear inner-step provider used by `OreLipPieceJoiner` (fulfilled by
/// `LocalTranscriberLipEar` over `OreAdapter` in production and by made-up
/// ears in unit tests).
public protocol LipAcousticProviding: Sendable {
    associatedtype Context: LipEarJointContext & Sendable

    var isReady: Bool { get async }

    func prepareJointContext(
        samples: [Float],
        requireVoiceLock: Bool,
        shouldAbort: @escaping @Sendable () -> Bool
    ) async throws -> Context?
}

/// Concrete `LipPieceJoining` adapter connecting a visual lip reader
/// (`OreLipsReader`), the ear's transducer inner steps (`ore_session_joint_*`,
/// `ore_session_pred_step`, `ore_session_joint_eval`), and `LipJoin`
/// (`earSentences(nbest: 8)` + `say(beam: 10)` + `slots` + `choose`).
///
/// Guarantees:
/// 1. Voice Lock provenance: when `request.useVoiceLock` is `true`, refuses
///    any ear context whose `usedVoiceLock` is `false` (fails closed to `nil`
///    so today's text is kept).
/// 2. Pictures read while the key is held: `beginTake` + `feedCut` bin live
///    compact `96 x 96` cuts onto the 25 Hz clock grid starting at the first
///    seen face and stream them incrementally into `reader.begin`/`feed`,
///    reusing that work via `reader.finish(within:)` on key release when
///    aligned with `request.crops`, and falling back to `reader.encode` for
///    chunked `> 12 s` pieces or trimmed sub-spans.
/// 3. One take never waits for another: a newer take immediately aborts and
///    supersedes any older in-flight join (resolving the older take with `nil`
///    without queuing behind it).
/// 4. Strict deadline: aborts reader + ear and returns `nil` as soon as
///    `request.deadline` expires (default 1 s after today's text).
/// 5. Lazy / zero-disk: construction loads nothing; never writes pictures,
///    crops, or scores to disk or to logs.
public final class OreLipPieceJoiner<
    Reader: LipVisualReading,
    Ear: LipAcousticProviding
>: LipPieceJoining, LipPieceJoinerResting, @unchecked Sendable {
    private static let earNBest = 8
    private static let lipBeam = 10
    private static let maxStreamedFrames = Int(LipTakeChunker.maxPieceSeconds * LipCropSequence.targetFPS)
    private static let streamAnchorToleranceSeconds = 0.08
    private static let streamFrameCountTolerance = 2

    private let reader: Reader
    private let ear: Ear
    private let lock = NSLock()
    private var latestTakeNumber: UInt64 = 0
    private var streamSession: StreamSession?
    private var activeFlight: ActiveFlight?

    public init(reader: Reader, ear: Ear) {
        self.reader = reader
        self.ear = ear
    }

    deinit {
        rest()
    }

    public var isReady: Bool {
        get async {
            guard await reader.isReady() else { return false }
            return await ear.isReady
        }
    }

    public func beginTake(session: DictationSessionID) async {
        let (staleFlight, staleStreamBegan): (ActiveFlight?, Bool) = lock.withLock {
            let oldFlight = activeFlight
            activeFlight = nil
            let oldStream = streamSession
            let hadReaderStream = oldStream?.abort() ?? false
            streamSession = StreamSession(sessionID: session)
            return (oldFlight, hadReaderStream)
        }
        staleFlight?.supersede()
        if staleFlight == nil && staleStreamBegan {
            reader.cancelCurrentTake()
        }
    }

    public func feedCut(_ cut: LipCutFrame, session: DictationSessionID) async {
        guard cut.isValid else { return }
        guard let stream = lock.withLock({ () -> StreamSession? in
            guard let current = streamSession, current.sessionID == session else { return nil }
            return current
        }) else {
            return
        }

        let work = stream.ingest(cut, into: reader, maxFrames: Self.maxStreamedFrames)
        if let work {
            await work.value
        }
    }

    public func cancelTake(session: DictationSessionID) async {
        let (matchingFlight, cancelledStreamBegan): (ActiveFlight?, Bool) = lock.withLock {
            let flight: ActiveFlight?
            if activeFlight?.sessionID == session {
                flight = activeFlight
                activeFlight = nil
            } else {
                flight = nil
            }
            let streamBegan: Bool
            if let current = streamSession, current.sessionID == session {
                streamBegan = current.abort()
                streamSession = nil
            } else {
                streamBegan = false
            }
            return (flight, streamBegan)
        }
        matchingFlight?.supersede()
        if matchingFlight == nil && cancelledStreamBegan {
            reader.cancelCurrentTake()
        }
    }

    public func rest() {
        let flight: ActiveFlight? = lock.withLock {
            let oldFlight = activeFlight
            activeFlight = nil
            _ = streamSession?.abort()
            streamSession = nil
            return oldFlight
        }
        flight?.supersede()
        reader.rest()
    }

    public func joinPiece(_ request: LipPieceJoinRequest) async throws -> LipPieceJoinResult? {
        guard request.deadline > .zero,
              !request.samples.isEmpty,
              request.crops.isValid else {
            return nil
        }
        guard !Task.isCancelled else { return nil }

        let deadlineInstant = ContinuousClock.now.advanced(by: request.deadline)
        let abort = TakeAbort()
        let gate = FlightGate()
        let reader = self.reader
        let ear = self.ear
        abort.onAbort { reader.cancelCurrentTake() }

        let flightID = UUID()
        let registration: (accepted: Bool, staleFlight: ActiveFlight?, ownedStream: StreamSession?, staleStreamBegan: Bool) = lock.withLock {
            if request.takeNumber > 0 && request.takeNumber < latestTakeNumber {
                return (false, nil, nil, false)
            }
            if request.takeNumber > latestTakeNumber {
                latestTakeNumber = request.takeNumber
            }
            let oldFlight = activeFlight
            activeFlight = nil

            let ownedStream: StreamSession?
            let staleStreamBegan: Bool
            if let current = streamSession {
                if current.sessionID == request.sessionID {
                    ownedStream = current
                    streamSession = nil
                    staleStreamBegan = false
                } else {
                    ownedStream = nil
                    staleStreamBegan = current.abort()
                    streamSession = nil
                }
            } else {
                ownedStream = nil
                staleStreamBegan = false
            }
            return (true, oldFlight, ownedStream, staleStreamBegan)
        }

        registration.staleFlight?.supersede()
        if registration.staleFlight == nil && registration.staleStreamBegan {
            reader.cancelCurrentTake()
        }
        guard registration.accepted else { return nil }
        let ownedStream = registration.ownedStream
        let deadline = request.deadline

        let workTask = Task.detached(priority: .userInitiated) {
            let result = await Self.executePiece(
                request: request,
                reader: reader,
                ear: ear,
                stream: ownedStream,
                deadlineInstant: deadlineInstant,
                abort: abort
            )
            gate.resolve(.result(result))
        }

        let timerTask = Task.detached(priority: .userInitiated) {
            try? await Task.sleep(for: deadline)
            guard !Task.isCancelled else { return }
            abort.trigger()
            gate.resolve(.result(nil))
            workTask.cancel()
        }

        let supersede: @Sendable () -> Void = {
            abort.trigger()
            gate.resolve(.result(nil))
            workTask.cancel()
            timerTask.cancel()
        }

        let flight = ActiveFlight(
            id: flightID,
            sessionID: request.sessionID,
            takeNumber: request.takeNumber,
            supersede: supersede
        )

        let installed: Bool = lock.withLock {
            if request.takeNumber > 0 && request.takeNumber < latestTakeNumber {
                return false
            }
            activeFlight = flight
            return true
        }
        if !installed {
            supersede()
            return nil
        }

        let outcome = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                gate.install(continuation)
            }
        } onCancel: {
            supersede()
        }

        lock.withLock {
            if activeFlight?.id == flightID {
                activeFlight = nil
            }
        }
        timerTask.cancel()

        switch outcome {
        case let .result(value):
            if abort.isAborted || Task.isCancelled {
                return nil
            }
            return value
        }
    }

    // MARK: - Piece execution (`write(nbest: 8)` + `say(beam: 10)` + `slots` + `choose`)

    private static func executePiece(
        request: LipPieceJoinRequest,
        reader: Reader,
        ear: Ear,
        stream: StreamSession?,
        deadlineInstant: ContinuousClock.Instant,
        abort: TakeAbort
    ) async -> LipPieceJoinResult? {
        let remaining: @Sendable () -> Duration = {
            ContinuousClock.now.duration(to: deadlineInstant)
        }
        let stopped: @Sendable () -> Bool = {
            abort.isAborted || Task.isCancelled || remaining() <= .zero
        }

        guard !stopped() else { return nil }

        // Run visual encoding + lip beam search (`say`) concurrently with ear
        // context preparation + ear 8-best (`earSentences`).
        async let visualTask: [LipJoin.LipSentence]? = runVisual(
            request: request,
            reader: reader,
            stream: stream,
            remaining: remaining,
            stopped: stopped
        )
        async let earTask: (context: Ear.Context, sentences: [String])? = runEar(
            request: request,
            ear: ear,
            abort: abort,
            stopped: stopped
        )

        let (seen, acoustic) = await (visualTask, earTask)
        guard !stopped(), let seen, let acoustic else { return nil }

        let sentences = acoustic.sentences + seen.map(\.text)
        guard !sentences.isEmpty else { return nil }

        let lattice = LipJoin.slots(sentences)
        guard !lattice.isEmpty, !stopped() else { return nil }

        let candidates = LipJoin.choose(
            ear: acoustic.context,
            frameCount: acoustic.context.frameCount,
            lips: reader,
            slots: lattice,
            lipWeight: request.lipWeight,
            wordBonus: request.wordBonus,
            index: acoustic.context.pieceIndex
        )
        guard !stopped(), let best = candidates.first else { return nil }

        let joinedText = best.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !joinedText.isEmpty else { return nil }

        let rawLipsBest = seen.first?.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lipsBest = (rawLipsBest?.isEmpty == false) ? rawLipsBest : nil
        return LipPieceJoinResult(joinedText: joinedText, lipsBest: lipsBest)
    }

    private enum StreamFinishOutcome: Sendable {
        case finished
        case incompatible
        case failed
    }

    private static func runVisual(
        request: LipPieceJoinRequest,
        reader: Reader,
        stream: StreamSession?,
        remaining: @Sendable () -> Duration,
        stopped: @Sendable () -> Bool
    ) async -> [LipJoin.LipSentence]? {
        guard !stopped() else { return nil }
        let encoded: Bool
        if let stream {
            switch await finishStreamIfCompatible(
                stream: stream,
                request: request,
                reader: reader,
                remaining: remaining,
                stopped: stopped
            ) {
            case .finished:
                encoded = true
            case .failed:
                return nil
            case .incompatible:
                guard !stopped() else { return nil }
                let budget = remaining()
                guard budget > .zero else { return nil }
                encoded = await reader.encode(request.crops, within: budget)
            }
        } else {
            guard !stopped() else { return nil }
            let budget = remaining()
            guard budget > .zero else { return nil }
            encoded = await reader.encode(request.crops, within: budget)
        }
        guard encoded, !stopped() else { return nil }
        let frames = reader.frameCount
        guard frames > 0 else { return nil }
        let sentences = LipJoin.say(decoder: reader, frameCount: frames, beam: Self.lipBeam)
        guard !stopped() else { return nil }
        return sentences
    }

    private static func finishStreamIfCompatible(
        stream: StreamSession,
        request: LipPieceJoinRequest,
        reader: Reader,
        remaining: @Sendable () -> Duration,
        stopped: @Sendable () -> Bool
    ) async -> StreamFinishOutcome {
        if let tail = stream.currentTailTask() {
            await tail.value
        }
        guard !stopped() else { return .failed }
        guard let snap = stream.takeReadySnapshotForFinish() else { return .incompatible }

        let totalFrames: Int
        if let pending = snap.pending {
            totalFrames = pending.slot + 1
        } else {
            totalFrames = snap.nextFeedSlot
        }
        guard totalFrames > 0,
              totalFrames <= LipCropSequence.maxFrames,
              abs(snap.anchorTimestamp - request.crops.firstFrameTimestamp) <= Self.streamAnchorToleranceSeconds,
              abs(totalFrames - request.crops.frameCount) <= Self.streamFrameCountTolerance else {
            return .incompatible
        }

        if let pending = snap.pending {
            let batchCount = pending.slot - snap.nextFeedSlot + 1
            if batchCount > 0 {
                let (lip, face) = makePendingBatch(pending: pending, gapFramesBefore: pending.slot - snap.nextFeedSlot)
                let fed = await reader.feed(lip: lip, face: face, frameCount: batchCount)
                guard fed, !stopped() else { return .failed }
            }
        }
        let budget = remaining()
        guard budget > .zero else { return .failed }
        return await reader.finish(within: budget) ? .finished : .failed
    }

    private static func makePendingBatch(
        pending: StreamSession.PendingSlot,
        gapFramesBefore: Int
    ) -> (lip: [UInt8], face: [UInt8]) {
        let pixels = LipCropSequence.pixelsPerFrame
        let totalFrames = max(0, gapFramesBefore) + 1
        var lip = [UInt8](repeating: 0, count: totalFrames * pixels)
        var face = [UInt8](repeating: 0, count: totalFrames * pixels)
        if pending.faceSeen {
            let offset = max(0, gapFramesBefore) * pixels
            lip.replaceSubrange(offset..<(offset + pixels), with: pending.lip)
            face.replaceSubrange(offset..<(offset + pixels), with: pending.face)
        }
        return (lip, face)
    }

    private static func runEar(
        request: LipPieceJoinRequest,
        ear: Ear,
        abort: TakeAbort,
        stopped: @Sendable () -> Bool
    ) async -> (context: Ear.Context, sentences: [String])? {
        guard !stopped() else { return nil }
        let context: Ear.Context?
        do {
            context = try await ear.prepareJointContext(
                samples: request.samples,
                requireVoiceLock: request.useVoiceLock,
                shouldAbort: { abort.isAborted }
            )
        } catch {
            return nil
        }
        guard !stopped(), let context else { return nil }
        // Hard invariant: when Voice Lock is on, ear steps MUST come from the
        // Voice Lock conditioned pass; otherwise fail closed to today's text.
        if request.useVoiceLock && !context.usedVoiceLock {
            return nil
        }
        guard context.frameCount > 0 else { return nil }
        let heard = LipJoin.earSentences(ear: context, frameCount: context.frameCount, nbest: Self.earNBest)
        guard !stopped() else { return nil }
        return (context, heard)
    }

    // MARK: - Internal concurrency helpers

    private struct ActiveFlight: Sendable {
        let id: UUID
        let sessionID: DictationSessionID
        let takeNumber: UInt64
        let supersede: @Sendable () -> Void
    }

    private enum FlightResult: Sendable {
        case result(LipPieceJoinResult?)
    }

    private final class TakeAbort: @unchecked Sendable {
        private let lock = NSLock()
        private var aborted = false
        private var handlers: [@Sendable () -> Void] = []

        var isAborted: Bool { lock.withLock { aborted } }

        func onAbort(_ handler: @escaping @Sendable () -> Void) {
            let runNow: Bool = lock.withLock {
                if aborted { return true }
                handlers.append(handler)
                return false
            }
            if runNow { handler() }
        }

        func trigger() {
            let toRun: [@Sendable () -> Void] = lock.withLock {
                guard !aborted else { return [] }
                aborted = true
                let current = handlers
                handlers.removeAll()
                return current
            }
            for fn in toRun { fn() }
        }
    }

    private final class FlightGate: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<FlightResult, Never>?
        private var pending: FlightResult?
        private var resolved = false

        func install(_ continuation: CheckedContinuation<FlightResult, Never>) {
            let immediate: FlightResult? = lock.withLock {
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
        func resolve(_ outcome: FlightResult) -> Bool {
            let (won, cont): (Bool, CheckedContinuation<FlightResult, Never>?) = lock.withLock {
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

    /// Online 25 Hz clock-grid binner for incremental `begin` -> `feed` while
    /// the dictation key is held. Anchors slot 0 on the first seen face cut so
    /// leading unseen warm-up frames are never fed (matching `LipVisibilityPlanner`
    /// and keeping covered-camera takes completely unloaded).
    private final class StreamSession: @unchecked Sendable {
        struct PendingSlot: Sendable {
            let slot: Int
            let distance: Double
            let lip: [UInt8]
            let face: [UInt8]
            let faceSeen: Bool
        }

        struct ReadySnapshot: Sendable {
            let anchorTimestamp: Double
            let nextFeedSlot: Int
            let pending: PendingSlot?
        }

        let sessionID: DictationSessionID
        private let lock = NSLock()
        private var aborted = false
        private var failed = false
        private var overflowed = false
        private var beganReader = false
        private var anchorTimestamp: Double = 0
        private var nextFeedSlot = 0
        private var seenCount = 0
        private var pending: PendingSlot?
        private var tailTask: Task<Void, Never>?

        init(sessionID: DictationSessionID) {
            self.sessionID = sessionID
        }

        /// Marks the stream aborted and returns whether `reader.begin()` was started.
        func abort() -> Bool {
            lock.withLock {
                aborted = true
                pending = nil
                return beganReader
            }
        }

        func markFailed() {
            lock.withLock { failed = true }
        }

        var isStopped: Bool {
            lock.withLock { aborted || failed }
        }

        func currentTailTask() -> Task<Void, Never>? {
            lock.withLock { tailTask }
        }

        func takeReadySnapshotForFinish() -> ReadySnapshot? {
            lock.withLock {
                guard beganReader, !aborted, !failed, !overflowed, seenCount > 0 else {
                    return nil
                }
                let snap = ReadySnapshot(
                    anchorTimestamp: anchorTimestamp,
                    nextFeedSlot: nextFeedSlot,
                    pending: pending
                )
                pending = nil
                return snap
            }
        }

        func ingest(
            _ cut: LipCutFrame,
            into reader: Reader,
            maxFrames: Int
        ) -> Task<Void, Never>? {
            let fps = LipCropSequence.targetFPS
            let halfPeriod = 0.5 / fps
            let pixels = LipCropSequence.pixelsPerFrame

            return lock.withLock { () -> Task<Void, Never>? in
                guard !aborted, !failed, !overflowed else { return nil }
                if !beganReader {
                    guard cut.faceSeen else { return nil }
                    beganReader = true
                    anchorTimestamp = cut.timestampSeconds
                    nextFeedSlot = 0
                    seenCount = 1
                    pending = PendingSlot(
                        slot: 0,
                        distance: 0,
                        lip: cut.lip,
                        face: cut.face,
                        faceSeen: true
                    )
                    let prev = tailTask
                    let task = Task.detached(priority: .userInitiated) { [weak self] in
                        await prev?.value
                        guard let self, !self.isStopped else { return }
                        let ok = await reader.begin()
                        if !ok { self.markFailed() }
                    }
                    tailTask = task
                    return task
                }

                let rel = (cut.timestampSeconds - anchorTimestamp) * fps
                let slot = Int(floor(rel + 0.5))
                guard slot >= nextFeedSlot else { return nil }
                if slot >= maxFrames {
                    overflowed = true
                    pending = nil
                    return nil
                }

                let slotTime = anchorTimestamp + Double(slot) / fps
                let distance = abs(cut.timestampSeconds - slotTime)
                guard distance < halfPeriod + 1e-12 else { return nil }

                if let existing = pending {
                    if slot < existing.slot {
                        return nil
                    }
                    if slot == existing.slot {
                        if distance < existing.distance {
                            if existing.faceSeen && !cut.faceSeen { seenCount = max(0, seenCount - 1) }
                            if !existing.faceSeen && cut.faceSeen { seenCount += 1 }
                            pending = PendingSlot(
                                slot: slot,
                                distance: distance,
                                lip: cut.lip,
                                face: cut.face,
                                faceSeen: cut.faceSeen
                            )
                        }
                        return nil
                    }

                    // Advance past `existing.slot`: flush `[nextFeedSlot ..< slot)` into ConvNeXt.
                    let batchCount = slot - nextFeedSlot
                    var batchLip = [UInt8](repeating: 0, count: batchCount * pixels)
                    var batchFace = [UInt8](repeating: 0, count: batchCount * pixels)
                    if existing.faceSeen {
                        let offset = (existing.slot - nextFeedSlot) * pixels
                        batchLip.replaceSubrange(offset..<(offset + pixels), with: existing.lip)
                        batchFace.replaceSubrange(offset..<(offset + pixels), with: existing.face)
                    }
                    nextFeedSlot = slot
                    if cut.faceSeen { seenCount += 1 }
                    pending = PendingSlot(
                        slot: slot,
                        distance: distance,
                        lip: cut.lip,
                        face: cut.face,
                        faceSeen: cut.faceSeen
                    )
                    let prev = tailTask
                    let lipPayload = batchLip
                    let facePayload = batchFace
                    let task = Task.detached(priority: .userInitiated) { [weak self] in
                        await prev?.value
                        guard let self, !self.isStopped else { return }
                        let ok = await reader.feed(lip: lipPayload, face: facePayload, frameCount: batchCount)
                        if !ok { self.markFailed() }
                    }
                    tailTask = task
                    return task
                }

                if cut.faceSeen { seenCount += 1 }
                pending = PendingSlot(
                    slot: slot,
                    distance: distance,
                    lip: cut.lip,
                    face: cut.face,
                    faceSeen: cut.faceSeen
                )
                return nil
            }
        }
    }
}

#if os(macOS)
extension OreLipsReader: LipVisualReading {}

/// Acoustic provider bridging `LocalTranscriber` / `OreAdapter`'s official
/// `ore_session_joint_*` inner steps into `OreLipPieceJoiner`.
public struct LocalTranscriberLipEar: LipAcousticProviding {
    public typealias Context = OreAdapter.LipJointContext

    private let transcriber: LocalTranscriber
    private let speakerConditioning: (@Sendable ([Float]) async -> SpeakerConditioning?)?

    public init(
        transcriber: LocalTranscriber,
        speakerConditioning: (@Sendable ([Float]) async -> SpeakerConditioning?)? = nil
    ) {
        self.transcriber = transcriber
        self.speakerConditioning = speakerConditioning
    }

    public var isReady: Bool {
        get async {
            guard transcriber.isLipJointAvailable else { return false }
            return await transcriber.isPrepared
        }
    }

    public func prepareJointContext(
        samples: [Float],
        requireVoiceLock: Bool,
        shouldAbort: @escaping @Sendable () -> Bool
    ) async throws -> OreAdapter.LipJointContext? {
        guard !Task.isCancelled, !shouldAbort(), !samples.isEmpty else { return nil }
        if requireVoiceLock && !transcriber.hasSpeakerConditioning {
            return nil
        }

        // Reuse the take's cached single-segment projection when samples and
        // Voice Lock state match exactly (zero redundant WeSpeaker or `ore_run`).
        if let cached = await transcriber.prepareLipJointContext(
            samples: samples,
            speakerConditioning: nil,
            requireVoiceLock: requireVoiceLock,
            cacheOnly: true,
            shouldAbort: shouldAbort
        ) {
            return cached
        }

        guard !Task.isCancelled, !shouldAbort() else { return nil }

        let conditioning: SpeakerConditioning?
        if requireVoiceLock {
            conditioning = await speakerConditioning?(samples)
            guard conditioning != nil, !Task.isCancelled, !shouldAbort() else {
                return nil
            }
        } else {
            conditioning = nil
        }

        return await transcriber.prepareLipJointContext(
            samples: samples,
            speakerConditioning: conditioning,
            requireVoiceLock: requireVoiceLock,
            cacheOnly: false,
            shouldAbort: shouldAbort
        )
    }
}

/// Builds the Mac app's concrete `LipPieceJoining` adapter backed by
/// `OreLipsReader`, `LocalTranscriber`/`OreAdapter`, and `LipJoin`.
/// Cheap to construct: opens no GGUF and compiles no Metal pipelines until a
/// take actually streams or encodes frames.
public func makeOreLipPieceJoiner(
    modelPath: LipReadingPolicy.LocalModelPath,
    transcriber: LocalTranscriber,
    speakerConditioning: (@Sendable ([Float]) async -> SpeakerConditioning?)? = nil
) -> any LipPieceJoining {
    OreLipPieceJoiner(
        reader: OreLipsReader(modelPath: modelPath),
        ear: LocalTranscriberLipEar(
            transcriber: transcriber,
            speakerConditioning: speakerConditioning
        )
    )
}
#endif
