import Foundation

/// Tracks strictly monotonic take numbers (`1, 2, 3, ...`) and any active
/// lip-reading resolution across takes so:
/// - Every take carries an explicit `takeNumber` and `deadline`.
/// - When Take 2 begins (or enters lip reading), any in-flight Take 1 lip
///   resolution is superseded and cancelled immediately: Take 1 returns today's
///   text byte-for-byte without waiting for a slow or cancellation-deaf reader,
///   and Take 2 never queues behind Take 1. The lips of a whisper are the one
///   exception: they go on until Take 2 is spoken (`LipLook.decide`).
/// - A late result from an earlier `takeNumber` can never replace a later take.
public final class LipTakeCoordinator: @unchecked Sendable {
    /// What the takes so far say about whose mouth the camera sees.
    var mouth: KnownMouth { lock.withLock { nextMouth } }
    private var nextMouth: KnownMouth
    /// The one that was forgotten last, and the last take that filmed it.
    private var forgotten: (mouth: KnownMouth, upTo: UInt64)?

    private struct InFlight {
        let takeNumber: UInt64
        let sessionID: DictationSessionID
        /// The next press leaves it alone, only a cancel ends it.
        let outlastsPress: Bool
        let supersede: @Sendable () -> Void
    }

    private let lock = NSLock()
    private var nextNumber: UInt64 = 0
    private var latestNumber: UInt64 = 0
    /// One by one: a take that is dropped says nothing about the one before it.
    private var cancelled: Set<UInt64> = []
    private var inFlight: InFlight?
    private var practice: DictationSessionID?

    /// The replay pad is identified after the camera opens, before the take is read.
    public func setPractice(_ session: DictationSessionID, isForThePad: Bool) {
        lock.withLock {
            if isForThePad { practice = session }
            else if practice == session { practice = nil }
        }
    }

    private var nextPace = LipPace()
    var pace: LipPace { lock.withLock { nextPace } }
    func lipsTook(_ time: Duration, for film: Double, isDone: Bool) {
        lock.withLock { nextPace.took(time, for: film, isDone: isDone) }
    }

    /// The mouth that was filmed. One that was forgotten since counts for nothing any more,
    /// and the next one isn't it.
    func mouth(for session: DictationSessionID, take: UInt64) -> KnownMouth {
        lock.withLock {
            if let forgotten, take <= forgotten.upTo { return forgotten.mouth }
            return practice == session ? nextMouth.forPractice() : nextMouth
        }
    }

    /// - Parameters:
    ///   - knowsMouth: whether the person's mouth proved itself in an earlier run.
    ///   - remember: told when that changes. That one word is all that is ever kept of it.
    public init(knowsMouth: Bool = false, remember: @escaping @Sendable (Bool) -> Void = { _ in }) {
        nextMouth = KnownMouth(isKnownForGood: knowsMouth, remember: remember)
    }

    /// The next mouth has to prove itself anew. The takes until now keep the old one, which
    /// can't be known any more, also where nobody has looked at their film yet.
    public func forgetMouth() {
        lock.withLock {
            forgotten = (nextMouth, latestNumber)
            nextMouth = nextMouth.forgotten()
        }
    }

    /// The person read a line from the screen, and the lips said that line.
    public func meetMouth() { mouth.meet() }

    /// Whether the mouth is known for good.
    public var remembersMouth: Bool { mouth.isRemembered }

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
            if let old = inFlight, old.takeNumber < number, !old.outlastsPress {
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
            cancelled.insert(takeNumber)
            // Nobody holds a take that was over a hundred takes ago.
            if cancelled.count > 100, let oldest = cancelled.min() { cancelled.remove(oldest) }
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
                && takeNumber == latestNumber
                && !cancelled.contains(takeNumber)
        }
    }

    /// Whether the camera or the take itself was called off. A newer take isn't that.
    fileprivate func isCancelled(takeNumber: UInt64) -> Bool {
        lock.withLock { cancelled.contains(takeNumber) }
    }

    /// Registers an active resolution flight for `takeNumber`. Returns `false`
    /// without registering if `takeNumber` was already cancelled or superseded.
    fileprivate func registerFlight(
        takeNumber: UInt64,
        sessionID: DictationSessionID,
        outlastsPress: Bool = false,
        supersede: @escaping @Sendable () -> Void
    ) -> Bool {
        let (accepted, staleOlder): (Bool, InFlight?) = lock.withLock {
            guard takeNumber > 0, !cancelled.contains(takeNumber) else {
                return (false, nil)
            }
            if latestNumber > takeNumber, !outlastsPress {
                return (false, nil)
            }
            if takeNumber > latestNumber {
                latestNumber = takeNumber
                if nextNumber < takeNumber { nextNumber = takeNumber }
            }
            let old = inFlight
            inFlight = InFlight(
                takeNumber: takeNumber, sessionID: sessionID, outlastsPress: outlastsPress, supersede: supersede
            )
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

extension LipLook {
    /// The camera wasn't switched off, nor the take thrown away.
    var isWanted: Bool {
        guard let take else { return true }
        return !take.coordinator.isCancelled(takeNumber: take.number)
    }

    /// A camera that is switched off ends the wait for the film at once, even during scoring.
    /// The English reading is in hand and can still supply this take's words.
    ///
    /// The next press doesn't: whoever dictates quickly would lose the sentence that only
    /// the lips know. While the person speaks nobody waits for this take, and the wait ends
    /// when the next key comes up (`TakeScope.endOptionalWaits`), or as soon as the next take
    /// needs the reader for itself.
    /// - Parameter longest: how long it may take as long as the camera hasn't said that it
    ///   saw no mouth.
    func decide(
        in scope: TakeScope, upTo limit: Duration, orWhileSeen longest: Duration = .zero,
        _ work: @escaping @Sendable () async -> LipListeners.Said?
    ) async -> LipListeners.Said? {
        let inTime = { @Sendable () async -> LipListeners.Said? in
            guard longest > limit else { return await scope.inTime(upTo: limit, work) }
            let end = scope.clock.now + longest
            let work = Task { await work() }
            defer { work.cancel() }
            if let said = await scope.inTime(upTo: limit, { await work.value }) { return said }
            return sawNobody() ? nil : await scope.inTime(upTo: scope.clock.now.duration(to: end)) { await work.value }
        }
        guard let take else { return await inTime() }
        guard isWanted else { return nil }
        let task = Task { await inTime() }
        guard take.coordinator.registerFlight(
            takeNumber: take.number, sessionID: scope.id, outlastsPress: true, supersede: { task.cancel() }
        ) else {
            task.cancel()
            return nil
        }
        defer { take.coordinator.clearFlight(takeNumber: take.number) }
        let answer = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        return isWanted ? answer : nil
    }
}

/// One clock for the whole lip budget, including formatting and the final
/// paste check, and for a take's shared end time (`TakeScope`). Tests hold one
/// of their own in their hands. The camera's timestamps have a separate origin.
protocol LipDeadlineClock: Clock where Instant == ContinuousClock.Instant {}

extension ContinuousClock: LipDeadlineClock {}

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
    var deadlineClock: any LipDeadlineClock = ContinuousClock()
    /// Whether Voice Lock is on. Asked when today's text is ready, not at the
    /// key-down: the person may turn it on while they speak.
    public let isVoiceLockOn: @MainActor @Sendable () -> Bool
    /// Optional shared take coordinator for monotonic take numbers and immediate
    /// superseding of Take 1 when Take 2 begins.
    public let coordinator: LipTakeCoordinator?
    /// Optional mouth-movement + owner-voice matcher evaluated before touching
    /// the lip reader. `nil` until the matcher and 80 ms Voice Lock curves are
    /// plumbed from `LocalASR` / `LipCameraCapture`.
    public let voiceMatcher: (any LipVoiceMatching)?
    /// Pure decision gate paired with `voiceMatcher`.
    public let voiceMatchGate: LipVoiceMatchGate
    /// Frozen word-level stranger filter (`SeeingLockRule`: mark-anchored
    /// `M_Cam` with a visible face, `M_NoCam` without a face; letter-for-letter
    /// today's words when no enrollment mark is recorded).
    public let seeingLockRule: LipVoiceMatchGate.SeeingLockRule
    /// Optional Voice Lock owner-likeness provider invoked when the camera saw
    /// no face so mark-anchored `M_NoCam` can still filter strangers without a
    /// face. Defaults to `nil`.
    public let ownerVoiceProvider: (@Sendable (_ samples: [Float], _ sampleRate: Int) async -> LipVoiceMatchGate.VoiceLikeness?)?
    /// Who reads Russian words again that were spoken aloud, in one person's own trial.
    public var russian: RussianLipsSource?

    public init(
        config: LipReadingPolicy.Configuration,
        camera: any LipCameraCapturing,
        joiner: any LipPieceJoining,
        acoustics: any LipAcousticClassifying = WhenToLook(),
        cropFinder: any LipCropFinding = GridLipCropFinder(),
        keyboardLanguage: String? = "en",
        isEnglishDetector: (@Sendable (String) -> Bool)? = nil,
        nowSeconds: @escaping @Sendable () -> Double = { LipMonotonicClock.seconds() },
        isVoiceLockOn: @escaping @MainActor @Sendable () -> Bool = { false },
        coordinator: LipTakeCoordinator? = nil,
        voiceMatcher: (any LipVoiceMatching)? = nil,
        voiceMatchGate: LipVoiceMatchGate = .default,
        seeingLockRule: LipVoiceMatchGate.SeeingLockRule = .default,
        ownerVoiceProvider: (@Sendable (_ samples: [Float], _ sampleRate: Int) async -> LipVoiceMatchGate.VoiceLikeness?)? = nil
    ) {
        self.config = config
        self.camera = camera
        self.joiner = joiner
        self.acoustics = acoustics
        self.cropFinder = cropFinder
        self.keyboardLanguage = keyboardLanguage
        self.isEnglishDetector = isEnglishDetector
        self.nowSeconds = nowSeconds
        self.isVoiceLockOn = isVoiceLockOn
        self.coordinator = coordinator
        self.voiceMatcher = voiceMatcher
        self.voiceMatchGate = voiceMatchGate
        self.seeingLockRule = seeingLockRule
        self.ownerVoiceProvider = ownerVoiceProvider
    }
}

/// Something given once and waited for by one.
private final class Promised<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var answer: Value?
    private var waiting: CheckedContinuation<Value, Never>?

    var given: Value? { lock.withLock { answer } }

    var value: Value {
        get async {
            await withCheckedContinuation { continuation in
                let known = lock.withLock { () -> Value? in
                    if answer == nil { waiting = continuation }
                    return answer
                }
                if let known { continuation.resume(returning: known) }
            }
        }
    }

    /// Only the first counts.
    func give(_ value: Value) {
        let waiting = lock.withLock { () -> CheckedContinuation<Value, Never>? in
            guard answer == nil else { return nil }
            answer = value
            defer { self.waiting = nil }
            return self.waiting
        }
        waiting?.resume(returning: value)
    }
}

/// Listens, while the key is held, for whether the lips are worth reading: in a
/// loud room, or when somebody whispers. Until then the reader isn't touched, so
/// a quiet take loads nothing.
public final class LipLiveSound: @unchecked Sendable {
    private let acoustics: any LipAcousticClassifying
    private let sampleRate: Int
    private let verdict = Promised<Bool>()
    private let lock = NSLock()
    private var isBusy = false

    public init(
        acoustics: any LipAcousticClassifying, sampleRate: Int = LipReadingCoordinator.defaultSampleRate
    ) {
        self.acoustics = acoustics
        self.sampleRate = sampleRate
    }

    /// Returns at once. One stretch is weighed at a time, and one that comes
    /// meanwhile is left out: another one follows.
    public func submit(_ event: LiveSegmentEvent) {
        let samples: [Float]
        switch event {
        case let .startSpeculative(heard, _), let .look(heard, _), let .unbroken(heard, _): samples = heard
        case .commit, .commitOverlapped, .cancelSpeculative, .joined: return
        }
        guard verdict.given == nil, begin() else { return }
        Task.detached(priority: .utility) { [self] in
            if acoustics.classify(samples: samples, sampleRate: sampleRate).warrantsLips { verdict.give(true) }
            lock.withLock { isBusy = false }
        }
    }

    /// Whether the lips turned out to be worth reading while the key was held.
    public var isOpen: Bool { verdict.given == true }

    /// Waits until that is known. After `close()` it is.
    public func isWorthLooking() async -> Bool { await verdict.value }

    /// The key is up: what isn't known by now doesn't matter any more.
    public func close() { verdict.give(false) }

    private func begin() -> Bool {
        lock.withLock {
            guard !isBusy else { return false }
            isBusy = true
            return true
        }
    }
}

/// The camera of one take, from its key-down until its text is settled.
///
/// - `finish` stops the camera at the key-up and never waits for the ear.
/// - `cancel` stops the camera and the reader for this take, also after `finish`
///   and while the camera still answers it: it is how the controller says that
///   the take is over.
/// - Neither ever stops a later take.
/// - The pictures go to the reader while the key is held, once `sound` found the
///   take worth it. Until then they wait in the camera's stream.
public final class LipTakeCaptureHandle: @unchecked Sendable {
    private enum Phase {
        case active
        case finishing
        case finished
        case cancelled
    }

    public let sessionID: DictationSessionID
    public let takeNumber: UInt64
    public let audioStartTimestamp: Double

    private let source: LipReadingSource
    private let sound: LipLiveSound
    private let camera: Task<(any LipCameraTake)?, Never>
    private let forwarder: Task<Void, Never>
    private let lock = NSLock()
    private var phase: Phase = .active
    private var wasFilmRead = false
    private var seen = LipsReport.Sight(isKnown: false)

    var sight: LipsReport.Sight { lock.withLock { seen } }

    public init(
        sessionID: DictationSessionID,
        takeNumber: UInt64 = 0,
        source: LipReadingSource,
        sound: LipLiveSound
    ) {
        let startTimestamp = source.nowSeconds()
        let camera = Task(priority: .userInitiated) {
            await source.camera.startCapture(session: sessionID, audioStartTimestamp: startTimestamp)
        }
        self.sessionID = sessionID
        self.takeNumber = takeNumber
        self.audioStartTimestamp = startTimestamp
        self.source = source
        self.sound = sound
        self.camera = camera
        forwarder = Task(priority: .userInitiated) {
            await source.joiner.wake()
            guard let take = await camera.value, await sound.isWorthLooking(), !Task.isCancelled else { return }
            let joiner = source.joiner
            await joiner.beginTake(session: sessionID, gridStart: startTimestamp)
            for await cut in take.cuts {
                await joiner.feedCut(cut, session: sessionID)
            }
        }
    }

    deinit {
        cancel()
    }

    /// Stops the camera and returns only compact `96 x 96` cuts (never raw
    /// frames), once the reader has had those that were still on their way.
    /// Idempotent; calling after cancel returns `.empty`.
    public func finish(audioEndTimestamp: Double) async -> LipCutTakeSnapshot {
        let isFirst = lock.withLock {
            guard phase == .active else { return false }
            phase = .finishing
            return true
        }
        guard isFirst else { return .empty }
        sound.close()
        let take = await camera.value
        let isWanted = lock.withLock {
            guard phase == .finishing else { return false }
            // There is no camera to wait for.
            if take == nil { seen.isKnown = true }
            return true
        }
        guard isWanted, let take else { return .empty }
        let snapshot = await take.finish(audioEndTimestamp: audioEndTimestamp)
        let faces = snapshot.cuts.count { $0.faceSeen }
        let times = snapshot.cuts.map(\.timestampSeconds)
        let seconds = (times.max() ?? 0) - (times.min() ?? 0)
        lock.withLock {
            // The camera hands back a take before it tries to open the device.
            seen.isOpen = snapshot.cameraUID != nil || !snapshot.cuts.isEmpty
            // One that was stopped meanwhile has given its pictures away, and that says nothing about it.
            seen.isKnown = seen.isOpen || phase != .cancelled
            if seen.isKnown, !seen.isOpen { seen.problem = .noPictures }
            seen.face = snapshot.cuts.isEmpty ? nil : Double(faces) / Double(snapshot.cuts.count)
            seen.opened = times.min().map { $0 - snapshot.audioStartTimestamp }
            seen.pictures = seconds > 0 ? Int((Double(times.count - 1) / seconds).rounded()) : nil
            if phase == .finishing { phase = .finished }
        }
        await forwarder.value
        return snapshot
    }

    /// The reader is given the whole film now, after the key came up (`LipReadingCoordinator.look`).
    /// `false` when the take is over: nobody would free those pictures any more.
    func filmMayBeRead() -> Bool {
        lock.withLock {
            guard phase != .cancelled else { return false }
            wasFilmRead = true
            return true
        }
    }

    /// The reader was asked and had nothing to say, and this is why.
    func lipsGaveNothing(_ why: LipsReport.Outcome) { lock.withLock { seen.problem = why } }

    /// The take is over: stops the camera if it still runs, and frees what the reader has
    /// of it. It may be through with a film that nobody asks about any more: nothing else
    /// would take those pictures out of its memory then.
    public func cancel() {
        let before = lock.withLock {
            defer { phase = .cancelled }
            return phase
        }
        guard before != .cancelled else { return }
        sound.close()
        camera.cancel()
        forwarder.cancel()
        let session = sessionID
        let joiner = source.joiner
        let hasPictures = sound.isOpen || lock.withLock { wasFilmRead }
        // Neither waits for the other one.
        if hasPictures {
            Task.detached(priority: .userInitiated) { await joiner.cancelTake(session: session) }
        }
        if before != .finished {
            Task.detached(priority: .userInitiated) { [camera] in await camera.value?.cancel() }
        }
    }
}

/// Decides whether the lips of a finished take are read, reads them, and gives
/// the take's text within the deadline.
///
/// The clock starts when today's text is ready, and everything the camera needs
/// after that runs inside one race against it: the last pictures, the sound, the
/// plan, the reader and the join. When the race is lost, and in every other case
/// where the lips don't help, today's text comes out byte for byte. An answer is
/// late by the clock, not by which of the two tasks happened to run first.
///
/// Never writes pictures, crops, or scores to disk or to any log.
public enum LipReadingCoordinator {
    public static let defaultSampleRate = 16_000

    /// Text-independent camera preparation (snapshot drain, acoustics gate,
    /// 25 Hz crop alignment, and optional mouth-voice match) that can overlap
    /// with the second ear without ever touching the lip reader.
    enum PreparedTake: Sendable {
        case ready(
            acoustics: LipReadingPolicy.AcousticCondition,
            crops: LipCropSequence,
            syncSignal: LipVoiceMatchGate.Signal?
        )
        case skip(LipReadingPolicy.SkipReason, syncSignal: LipVoiceMatchGate.Signal? = nil)
    }

    /// Maximum camera lag magnitude (ms) corrected by `ore_sync` (`±12` frames @ 25 fps).
    public static let maxDelayCorrectionMs: Double = 480.0
    /// Minimum locked camera lag magnitude (ms) worth re-aligning crops for.
    public static let minDelayCorrectionMs: Double = 10.0

    /// Combines Job 0's sound-only classification with `ore_sync`'s mouth+audio
    /// condition (`silentMouthing`, `whisper`, `speech`, or `nil`).
    ///
    /// Guarantees:
    /// - A loud room stays `.loudRoom` unless silent mouthing overrides.
    /// - Silent mouthing or whisper detected from mouth+audio promotes `.quiet`
    ///   or `.unknown` so `LipReadingPolicy` knows the mouth is active without voice.
    /// - Clear voiced `.speech` never turns on lip reading in a quiet room.
    public static func mergeAcousticCondition(
        sound: LipReadingPolicy.AcousticCondition,
        sync: LipReadingPolicy.AcousticCondition?
    ) -> LipReadingPolicy.AcousticCondition {
        guard let sync else { return sound }
        switch sync {
        case .silentMouthing:
            return .silentMouthing
        case .whisper:
            return sound == .loudRoom ? .loudRoom : .whisper
        case .loudRoom:
            return .loudRoom
        case .speech:
            return sound == .unknown ? .speech : sound
        case .quiet, .unknown:
            return sound
        }
    }

    /// Shifts camera cut timestamps by `-delayMs` (clamped to `±480 ms`) so
    /// frames that lagged behind sound by `+delayMs` land on the matching audio
    /// slots in `LipCropAligner`.
    public static func applyCameraDelay(
        snapshot: LipCutTakeSnapshot,
        delayMs: Double
    ) -> LipCutTakeSnapshot {
        guard delayMs.isFinite else { return snapshot }
        let clampedMs = min(max(delayMs, -maxDelayCorrectionMs), maxDelayCorrectionMs)
        let shiftSeconds = clampedMs / 1_000.0
        let shiftedCuts = snapshot.cuts.map { cut in
            LipCutFrame(
                timestampSeconds: cut.timestampSeconds - shiftSeconds,
                lip: cut.lip,
                face: cut.face,
                faceSeen: cut.faceSeen,
                mouthPoints: cut.mouthPoints,
                faceObservation: cut.faceObservation
            )
        }
        return LipCutTakeSnapshot(
            cameraUID: snapshot.cameraUID,
            audioStartTimestamp: snapshot.audioStartTimestamp,
            audioEndTimestamp: snapshot.audioEndTimestamp,
            cuts: shiftedCuts
        )
    }

    static func prepare(
        samples: [Float],
        sampleRate: Int,
        usedVoiceLock: Bool,
        isWhisper: Bool = false,
        pictures: @Sendable () async -> LipCutTakeSnapshot,
        source: LipReadingSource
    ) async -> PreparedTake {
        let film = LipFilm(await pictures()), snapshot = film.snapshot
        guard film.problem == nil else { return .skip(.noValidCrops) }
        guard !Task.isCancelled else { return .skip(.cancelled) }
        let soundAcoustics = isWhisper ? .whisper : source.acoustics.classify(samples: samples, sampleRate: sampleRate)
        guard !Task.isCancelled else { return .skip(.cancelled) }

        // Nil or unavailable matcher (e.g. missing sync weights file): behave
        // letter-for-letter as today.
        guard let voiceMatcher = source.voiceMatcher, voiceMatcher.isAvailable else {
            guard soundAcoustics.warrantsLips else {
                return .skip(soundAcoustics == .quiet ? .quietRoom : .acousticsUnknown)
            }
            let seconds = Double(samples.count) / Double(sampleRate)
            let start = startOfSound(in: snapshot, lasting: seconds)
            guard let crops = source.cropFinder.alignCrops(
                from: snapshot, windowStart: start, windowEnd: start + seconds
            ) else {
                return .skip(.noValidCrops)
            }
            return .ready(acoustics: soundAcoustics, crops: crops, syncSignal: nil)
        }

        let seconds = Double(samples.count) / Double(sampleRate)
        let start = startOfSound(in: snapshot, lasting: seconds)
        guard let initialCrops = source.cropFinder.alignCrops(
            from: snapshot, windowStart: start, windowEnd: start + seconds
        ) else {
            if !soundAcoustics.warrantsLips {
                return .skip(soundAcoustics == .quiet || soundAcoustics == .speech ? .quietRoom : .acousticsUnknown)
            }
            return .skip(.noValidCrops)
        }

        let signal = await voiceMatcher.match(
            samples: samples, sampleRate: sampleRate, crops: initialCrops, snapshot: snapshot
        )
        guard !Task.isCancelled else { return .skip(.cancelled) }

        let acoustics = mergeAcousticCondition(sound: soundAcoustics, sync: signal?.acousticCondition)
        guard acoustics.warrantsLips else {
            return .skip(acoustics == .quiet || acoustics == .speech ? .quietRoom : .acousticsUnknown, syncSignal: signal)
        }

        guard let signal,
              source.voiceMatchGate.evaluate(signal, requireOwnerVoice: usedVoiceLock).allowsLips else {
            return .skip(.mouthVoiceMismatch, syncSignal: signal)
        }

        // Shift crops by measured camera lag when the sync engine is confident.
        let crops: LipCropSequence
        if signal.delayLocked,
           let delayMs = signal.cameraDelayMs,
           delayMs.isFinite,
           abs(delayMs) >= minDelayCorrectionMs {
            let shifted = applyCameraDelay(snapshot: snapshot, delayMs: delayMs)
            crops = source.cropFinder.alignCrops(
                from: shifted, windowStart: start, windowEnd: start + seconds
            ) ?? initialCrops
        } else {
            crops = initialCrops
        }

        return .ready(acoustics: acoustics, crops: crops, syncSignal: signal)
    }

    /// What the lips of a whisper say by themselves (`LipTeam`), or why they say nothing:
    /// the person wasn't seen for at least half of the take, or no word came before `end`.
    static func look(
        at pictures: @Sendable () async -> LipCutTakeSnapshot,
        whispered samples: [Float],
        usedVoiceLock: Bool,
        source: LipReadingSource,
        sessionID: DictationSessionID,
        until end: ContinuousClock.Instant,
        by coordinator: LipTakeCoordinator? = nil
    ) async -> Result<LipReading, LipsReport.Outcome> {
        await look(
            at: pictures, lasting: Double(samples.count) / Double(defaultSampleRate), seen: LipFilm.isEnough, source: source,
            sessionID: sessionID, until: end, by: coordinator, cutAt: { LipStretches.cuts(of: samples, sampleRate: defaultSampleRate) }
        ) { film in
            guard source.voiceMatcher?.isAvailable == true else { return true }
            guard case .ready = await prepare(
                samples: samples, sampleRate: defaultSampleRate, usedVoiceLock: usedVoiceLock, isWhisper: true,
                pictures: { film }, source: source
            ) else { return false }
            return true
        }
    }

    /// Whether the mouth is seen for that part of the sound.
    static func isSeen(in pictures: LipCutTakeSnapshot, lasting seconds: Double, for share: Double, fromOpening: Bool = false) -> Bool {
        let film = LipFilm(pictures), start = startOfSound(in: film.snapshot, lasting: seconds)
        guard case .success = film.crops(ofSoundFrom: start, lasting: seconds, enough: share, fromOpening: fromOpening) else { return false }
        return true
    }

    /// - Parameters:
    ///   - seen: how much of the take the mouth has to be seen for.
    ///   - fromOpening: whether that is asked only from the camera's first picture on (`LipFilm.crops`).
    ///   - cuts: where a film that is too long to be read at once is cut. Without them it isn't read.
    ///   - fits: whether that mouth made the sound, where there is one.
    ///   - coordinator: knows how fast this Mac reads. A long film that can't be in time isn't begun.
    static func look(
        at pictures: @Sendable () async -> LipCutTakeSnapshot,
        lasting seconds: Double,
        seen: Double,
        fromOpening: Bool = false,
        source: LipReadingSource,
        sessionID: DictationSessionID,
        until end: ContinuousClock.Instant,
        by coordinator: LipTakeCoordinator? = nil,
        cutAt cuts: (() -> [Double])? = nil,
        fits: (_ film: LipCutTakeSnapshot) async -> Bool = { _ in true }
    ) async -> Result<LipReading, LipsReport.Outcome> {
        guard LipReadingPolicy.shouldCapture(source.config) == .capture else { return .failure(.notAsked) }
        let isLong = seconds > LipReadingPolicy.longestTakeSeconds
        guard !isLong || cuts != nil && seconds <= LipReadingPolicy.longestWhisperSeconds else { return .failure(.tooLong) }
        let film = LipFilm(await pictures())
        let start = startOfSound(in: film.snapshot, lasting: seconds)
        let crops: LipCropSequence
        switch film.crops(ofSoundFrom: start, lasting: seconds, enough: seen, fromOpening: fromOpening) {
        case let .success(found): crops = found
        case let .failure(why): return .failure(why)
        }
        guard await fits(film.snapshot) else { return .failure(.noSay) }
        let stretches = isLong ? LipStretches.stretches(of: crops, soundFrom: start, lasting: seconds, cutAt: cuts?() ?? []) : []
        let left = source.deadlineClock.now.duration(to: end)
        guard left > .zero, !Task.isCancelled else { return .failure(.noAnswer) }
        if isLong, coordinator?.pace.isRead(seconds, within: left) == false { return .failure(.tooLate) }
        let request = LipLookRequest(crops: crops, stretches: stretches, sessionID: sessionID, deadline: left)
        let began = source.deadlineClock.now, seen = await source.joiner.look(request)
        coordinator?.lipsTook(began.duration(to: source.deadlineClock.now), for: seconds, isDone: seen != nil)
        if var reading = seen {
            reading.gap = LipFilm.gap(in: crops, from: start, lasting: seconds)
            if let sight = reading.sight {
                let late = crops.firstFrameTimestamp - start
                reading.sight = { await sight()?.beside(soundLasting: seconds, startingLate: late) }
            }
            var begins = 0.0
            for index in reading.parts.indices {
                let end = reading.parts[index].end
                reading.parts[index].gap = LipFilm.gap(in: crops, from: start + begins, lasting: end - begins)
                begins = end
            }
            return .success(reading)
        }
        return .failure(await source.joiner.isOpen || Task.isCancelled ? .noAnswer : .notOpen)
    }

    /// - Parameters:
    ///   - engineRun: the one run of the engine that `todayText` came from.
    ///   - usedVoiceLock: whether that run heard through Voice Lock.
    ///   - needsVoiceLock: whether Voice Lock is on.
    ///   - pictures: what the camera saw. Only waited for inside the race.
    ///   - due: when the lips have to be done, on the caller's clock. Without
    ///     one it is the source's deadline from now.
    public static func resolveTake(
        todayText: String,
        todayWords: [ASRResult.Word],
        samples: [Float],
        sampleRate: Int = defaultSampleRate,
        engineRun: UInt64?,
        usedVoiceLock: Bool,
        needsVoiceLock: Bool,
        pictures: @escaping @Sendable () async -> LipCutTakeSnapshot,
        source: LipReadingSource,
        sessionID: DictationSessionID,
        takeNumber: UInt64? = nil,
        coordinator: LipTakeCoordinator? = nil,
        until due: ContinuousClock.Instant? = nil
    ) async -> LipReadingPolicy.Resolution {
        await resolveTake(
            todayText: todayText,
            todayWords: todayWords,
            samples: samples,
            sampleRate: sampleRate,
            engineRun: engineRun,
            usedVoiceLock: usedVoiceLock,
            needsVoiceLock: needsVoiceLock,
            pictures: pictures,
            prepared: nil,
            source: source,
            sessionID: sessionID,
            takeNumber: takeNumber,
            coordinator: coordinator,
            until: due
        )
    }

    static func resolveTake(
        todayText: String,
        todayWords: [ASRResult.Word],
        samples: [Float],
        sampleRate: Int = defaultSampleRate,
        engineRun: UInt64?,
        usedVoiceLock: Bool,
        needsVoiceLock: Bool,
        pictures: @escaping @Sendable () async -> LipCutTakeSnapshot,
        prepared: (@Sendable () async -> PreparedTake)?,
        source: LipReadingSource,
        sessionID: DictationSessionID,
        takeNumber: UInt64? = nil,
        coordinator: LipTakeCoordinator? = nil,
        until due: ContinuousClock.Instant? = nil
    ) async -> LipReadingPolicy.Resolution {
        let clock = source.deadlineClock
        let end = due ?? clock.now.advanced(by: source.config.deadline)
        let today: @Sendable (LipReadingPolicy.SkipReason) -> LipReadingPolicy.Resolution = {
            .init(text: todayText, source: .today, skipReason: $0)
        }
        let coordinator = coordinator ?? source.coordinator
        // A caller that didn't number the take at its key-down is a new take now.
        let takeNumber = takeNumber ?? coordinator?.beginTake(sessionID: sessionID) ?? 1

        // What costs nothing to know.
        if case let .skip(reason) = LipReadingPolicy.shouldCapture(source.config) { return today(reason) }
        guard clock.now < end else { return today(.timedOut) }
        guard !samples.isEmpty, sampleRate > 0 else { return today(.acousticsUnknown) }
        guard Double(samples.count) <= LipReadingPolicy.longestTakeSeconds * Double(sampleRate) else {
            return today(.takeTooLong)
        }
        guard let engineRun else { return today(.heardInPieces) }
        guard usedVoiceLock || !needsVoiceLock else { return today(.heardWithoutVoiceLock) }
        guard LipVisibilityPlanner.hasTimeForEveryWord(
            of: todayText, in: todayWords, duration: Double(samples.count) / Double(sampleRate)
        ) else {
            return today(.wordsWithoutTimes)
        }

        let answer = Promised<LipReadingPolicy.Resolution>()
        let giveUp: @Sendable () -> Void = { answer.give(today(.cancelled)) }
        let mouth = coordinator?.mouth(for: sessionID, take: takeNumber) ?? KnownMouth()
        if let coordinator,
           !coordinator.registerFlight(takeNumber: takeNumber, sessionID: sessionID, supersede: giveUp) {
            return today(.cancelled)
        }
        let work = Task.detached(priority: .userInitiated) {
            answer.give(await read(
                todayText: todayText, todayWords: todayWords, samples: samples, sampleRate: sampleRate,
                engineRun: engineRun, usedVoiceLock: usedVoiceLock, needsVoiceLock: needsVoiceLock,
                pictures: pictures, prepared: prepared, source: source, sessionID: sessionID,
                mouth: mouth, until: end
            ))
        }
        let timer = Task.detached(priority: .userInitiated) {
            try? await clock.sleep(until: end, tolerance: nil)
            if !Task.isCancelled { answer.give(today(.timedOut)) }
        }
        let resolution = await withTaskCancellationHandler {
            await answer.value
        } onCancel: {
            giveUp()
        }
        timer.cancel()
        coordinator?.clearFlight(takeNumber: takeNumber)

        if resolution.skipReason == .timedOut || resolution.skipReason == .cancelled {
            // Nobody waits for it any more, so it stops where it is.
            work.cancel()
            Task.detached(priority: .userInitiated) { await source.joiner.cancelTake(session: sessionID) }
        }
        if resolution.source != .today, clock.now >= end { return today(.timedOut) }
        // A newer take may have begun while the answer was on its way.
        if resolution.source != .today, let coordinator, !coordinator.isCurrent(takeNumber: takeNumber) {
            return today(.cancelled)
        }
        return resolution
    }

    /// The whole of the camera's work after the key came up. It asks for the
    /// reader last, so a take that turns out quiet, without a face or not
    /// English never touches it.
    private static func read(
        todayText: String,
        todayWords: [ASRResult.Word],
        samples: [Float],
        sampleRate: Int,
        engineRun: UInt64,
        usedVoiceLock: Bool,
        needsVoiceLock: Bool,
        pictures: @Sendable () async -> LipCutTakeSnapshot,
        prepared: (@Sendable () async -> PreparedTake)?,
        source: LipReadingSource,
        sessionID: DictationSessionID,
        mouth: KnownMouth,
        until end: ContinuousClock.Instant
    ) async -> LipReadingPolicy.Resolution {
        func today(_ reason: LipReadingPolicy.SkipReason) -> LipReadingPolicy.Resolution {
            .init(text: todayText, source: .today, skipReason: reason)
        }
        let voiceLockOn = usedVoiceLock || needsVoiceLock
        let hasMatcher = source.voiceMatcher?.isAvailable == true
        // When no sync matcher is active (or Voice Lock is off), short-circuit
        // non-English before touching the camera snapshot, letter-for-letter as today.
        if !(hasMatcher && voiceLockOn) {
            guard LipReadingPolicy.isEnglishSupported(
                todayText: todayText,
                keyboardLanguage: source.keyboardLanguage,
                isEnglishDetector: source.isEnglishDetector
            ) else { return today(.languageUnsupported) }
        }

        let prep: PreparedTake
        if let prepared {
            prep = await prepared()
        } else {
            prep = await prepare(
                samples: samples,
                sampleRate: sampleRate,
                usedVoiceLock: usedVoiceLock,
                pictures: pictures,
                source: source
            )
        }
        guard !Task.isCancelled else { return today(.cancelled) }

        let syncSignal: LipVoiceMatchGate.Signal?
        switch prep {
        case let .ready(_, _, sig): syncSignal = sig
        case let .skip(_, sig): syncSignal = sig
        }

        // Frozen Round 5 SeeingLockRule:
        // - With recorded enrollment mark + visible face: M_Cam (with non-empty guard).
        // - With recorded enrollment mark + no face: M_NoCam (works without a face).
        // - Without recorded enrollment mark: letter-for-letter today's text.
        var workingText = todayText
        var workingWords = todayWords
        var didDropStrangerWords = false
        if voiceLockOn {
            let ownerVoice: LipVoiceMatchGate.VoiceLikeness?
            if let existing = syncSignal?.ownerVoice {
                ownerVoice = existing
            } else if hasMatcher, let provider = source.ownerVoiceProvider {
                ownerVoice = await provider(samples, sampleRate)
            } else {
                ownerVoice = nil
            }
            if let ownerVoice {
                let filtered = source.seeingLockRule.filterWords(
                    words: todayWords,
                    ownerVoice: ownerVoice,
                    signal: syncSignal
                )
                if filtered.didDropWords {
                    let keptWords = filtered.keptIndices.map { todayWords[$0] }
                    let rebuilt = keptWords
                        .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                        .joined(separator: " ")
                    if !rebuilt.isEmpty {
                        workingText = rebuilt
                        workingWords = keptWords
                        didDropStrangerWords = true
                    }
                }
            }
        }

        func fallback(_ reason: LipReadingPolicy.SkipReason) -> LipReadingPolicy.Resolution {
            if didDropStrangerWords {
                return .init(text: workingText, source: .joined, skipReason: nil)
            }
            return today(reason)
        }

        let acoustics: LipReadingPolicy.AcousticCondition
        let crops: LipCropSequence
        switch prep {
        case let .skip(reason, _):
            return fallback(reason)
        case let .ready(readyAcoustics, readyCrops, _):
            acoustics = readyAcoustics
            crops = readyCrops
        }

        guard LipReadingPolicy.isEnglishSupported(
            todayText: workingText,
            keyboardLanguage: source.keyboardLanguage,
            isEnglishDetector: source.isEnglishDetector
        ) else { return fallback(.languageUnsupported) }

        let spans = LipVisibilityPlanner.plan(
            samples: samples,
            sampleRate: sampleRate,
            words: workingWords,
            todayText: workingText,
            crops: crops
        )
        guard spans.contains(where: \.isAudioVisual) else { return fallback(.noValidCrops) }

        guard !Task.isCancelled else { return today(.cancelled) }
        let decision = LipReadingPolicy.shouldRead(
            config: source.config,
            acoustics: acoustics,
            isReaderReady: await source.joiner.isReady,
            hasValidCrops: true,
            isLanguageSupported: true,
            todayText: workingText
        )
        guard case let .read(_, lipWeight, wordBonus, _, _) = decision else {
            if didDropStrangerWords {
                return .init(text: workingText, source: .joined, skipReason: nil)
            }
            return LipReadingPolicy.resolve(todayText: todayText, decision: decision, outcome: nil)
        }
        let isTheirs = { mouth.mayCount(lips: $0, heard: $1, throughLock: usedVoiceLock) }
        let outcome = await join(spans, by: source, until: end, isTheirs: isTheirs) { range, crops, text, left in
            let from = Double(range.lowerBound) / Double(sampleRate)
            let to = Double(range.upperBound) / Double(sampleRate)
            return LipPieceJoinRequest(
                engineRun: engineRun,
                seconds: range == samples.indices ? nil : from..<to,
                crops: crops,
                todayText: text,
                lipWeight: lipWeight,
                wordBonus: wordBonus,
                useVoiceLock: usedVoiceLock,
                sessionID: sessionID,
                deadline: left
            )
        }
        // Nobody waits for the reader to put its things away.
        Task.detached(priority: .userInitiated) { await source.joiner.cancelTake(session: sessionID) }
        guard let outcome else { return fallback(.mouthVoiceMismatch) }
        let resolved = LipReadingPolicy.resolve(todayText: workingText, decision: decision, outcome: outcome)
        if resolved.source == .today, didDropStrangerWords {
            return .init(text: workingText, source: .joined, skipReason: nil)
        }
        return resolved
    }

    /// Words without a picture stay as the ear heard them, the others are joined
    /// with the lips. One stretch that fails keeps the whole of today's text.
    /// - Parameter isTheirs: whether these lips may have a say beside this text; see `KnownMouth`.
    /// - Returns: `nil` where the mouth in the picture isn't the person's.
    private static func join(
        _ spans: [LipVisibilityPlanner.Span],
        by source: LipReadingSource,
        until end: ContinuousClock.Instant,
        isTheirs: (String, String) -> Bool,
        request: (Range<Int>, LipCropSequence, String, Duration) -> LipPieceJoinRequest
    ) async -> LipReadingPolicy.LipReadingOutcome? {
        var texts: [String] = []
        var lipsBest: [String] = []
        for span in spans {
            guard !Task.isCancelled else { return .cancelled }
            switch span {
            case let .earOnly(text, _):
                texts.append(text.trimmingCharacters(in: .whitespacesAndNewlines))
            case let .audioVisual(range, crops, text, _):
                let left = source.deadlineClock.now.duration(to: end)
                guard left > .zero else { return .timedOut }
                guard let joined = try? await source.joiner.joinPiece(request(range, crops, text, left)) else {
                    return .failed
                }
                let written = joined.joinedText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !written.isEmpty else { return .emptyJoin }
                guard LipReadingPolicy.isPlausibleJoinedText(written, forTodayText: text) else { return .nonsense }
                texts.append(written)
                if let best = joined.lipsBest?.trimmingCharacters(in: .whitespacesAndNewlines), !best.isEmpty {
                    guard isTheirs(best, text) else { return nil }
                    lipsBest.append(best)
                }
            }
        }
        return .joined(
            text: texts.filter { !$0.isEmpty }.joined(separator: " "),
            lipsBest: lipsBest.isEmpty ? nil : lipsBest.joined(separator: " ")
        )
    }

    /// Where the sound starts on the clock of the pictures.
    ///
    /// The microphone opens a little after the key goes down, so the beginning is
    /// counted back from the key-up. A clock that ran for much less than the
    /// sound lasts is a made-up one, and its start is taken as it is.
    static func startOfSound(in snapshot: LipCutTakeSnapshot, lasting seconds: Double) -> Double {
        let held = snapshot.audioEndTimestamp - snapshot.audioStartTimestamp
        return held > 0 && held >= seconds * 0.5 ? snapshot.audioEndTimestamp - seconds : snapshot.audioStartTimestamp
    }

    /// Gives the words of the joined text their times. A word that the lips left
    /// alone keeps its own, because the spelling check listens there, and what is
    /// new shares the time between the ones around it.
    public static func realignWords(
        _ todayWords: [ASRResult.Word],
        to joinedText: String
    ) -> [ASRResult.Word] {
        let tokens = joinedText.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !todayWords.isEmpty, !tokens.isEmpty else { return [] }
        let shorter = min(tokens.count, todayWords.count)
        var head = 0
        while head < shorter, tokens[head] == todayWords[head].text { head += 1 }
        var tail = 0
        while tail < shorter - head,
              tokens[tokens.count - 1 - tail] == todayWords[todayWords.count - 1 - tail].text { tail += 1 }

        let after = todayWords.count - tail
        let heard = todayWords[head..<after]
        let new = tokens[head..<(tokens.count - tail)]
        let between: [ASRResult.Word]
        if heard.count == new.count {
            between = zip(new, heard).map { text, old in
                ASRResult.Word(text: text, start: old.start, end: old.end, confidence: old.confidence)
            }
        } else {
            let start = heard.first?.start ?? (head > 0 ? todayWords[head - 1].end : 0)
            let end = max(start, heard.last?.end ?? (tail > 0 ? todayWords[after].start : start))
            let step = (end - start) / Double(max(1, new.count))
            between = new.enumerated().map { index, text in
                ASRResult.Word(
                    text: text, start: start + step * Double(index), end: start + step * Double(index + 1),
                    confidence: nil
                )
            }
        }
        return Array(todayWords[..<head]) + between + Array(todayWords[after...])
    }
}
