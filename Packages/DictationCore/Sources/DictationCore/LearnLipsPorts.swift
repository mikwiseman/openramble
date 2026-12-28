import Foundation

/// Status of personal lip adaptation for one `(camera, speech mode)` pair.
public struct LearnLipsStatus: Sendable, Equatable {
    public let learnedSeconds: Double
    public let effectiveSeconds: Double
    public let isPersonalMapInUse: Bool
    public let takeCount: UInt64
    public let lastDateDays: Int32
    public let cameraKey: String?
    public let mode: LearnLipsPolicy.SpeechMode

    public static let empty = LearnLipsStatus(
        learnedSeconds: 0,
        effectiveSeconds: 0,
        isPersonalMapInUse: false,
        takeCount: 0,
        lastDateDays: 0,
        cameraKey: nil,
        mode: .normal
    )

    public init(
        learnedSeconds: Double,
        effectiveSeconds: Double,
        isPersonalMapInUse: Bool,
        takeCount: UInt64,
        lastDateDays: Int32,
        cameraKey: String?,
        mode: LearnLipsPolicy.SpeechMode
    ) {
        self.learnedSeconds = learnedSeconds
        self.effectiveSeconds = effectiveSeconds
        self.isPersonalMapInUse = isPersonalMapInUse
        self.takeCount = takeCount
        self.lastDateDays = lastDateDays
        self.cameraKey = cameraKey
        self.mode = mode
    }

    public var learnedMinutes: Int {
        LearnLipsPolicy.learnedMinutes(from: learnedSeconds)
    }
}

/// Summary displayed in Settings ("Learns your lips"): minutes learned,
/// whether the personal version is currently in use, and whether any sums exist
/// on disk for "Forget" / "Delete all".
public struct LearnLipsSummary: Sendable, Equatable {
    public let learnedSeconds: Double
    public let isPersonalMapInUse: Bool
    public let hasAnyStoredSums: Bool

    public static let empty = LearnLipsSummary(
        learnedSeconds: 0,
        isPersonalMapInUse: false,
        hasAnyStoredSums: false
    )

    public init(
        learnedSeconds: Double,
        isPersonalMapInUse: Bool,
        hasAnyStoredSums: Bool
    ) {
        self.learnedSeconds = learnedSeconds
        self.isPersonalMapInUse = isPersonalMapInUse
        self.hasAnyStoredSums = hasAnyStoredSums
    }

    public var learnedMinutes: Int {
        LearnLipsPolicy.learnedMinutes(from: learnedSeconds)
    }
}

/// In-memory raw Eyes vectors and compact 18x14 mouth frames captured during a
/// take ONLY when lip learning is active; discarded immediately on cancel,
/// failure, key-down, or lesson completion. Never written to disk.
public struct EyesLearningCapture: Sendable {
    /// One 25 Hz compact mouth frame for `ore_sync` (252 bytes when seen, 0 when unseen).
    public struct SyncFrame: Sendable {
        public let timestampSeconds: Double
        public let seen: Bool
        public let mouth18x14: [UInt8]
        public let opening: Float
        public let width: Float

        public init(
            timestampSeconds: Double,
            seen: Bool,
            mouth18x14: [UInt8],
            opening: Float,
            width: Float
        ) {
            self.timestampSeconds = timestampSeconds
            self.seen = seen
            self.mouth18x14 = seen ? mouth18x14 : []
            self.opening = opening
            self.width = width
        }
    }

    public let cameraUID: String?
    /// Feature vectors `h` (`[totalSteps * halfInputDimension]`, e.g. 512 floats/step)
    /// entering the final `"half"` linear layer of `mouth.eyes`, aligned with `baseStep`.
    public let halfInputs: [Float]
    public let halfInputDimension: Int
    public let totalSteps: Int
    public let baseStep: Int
    public let audioStepShift: Int
    /// Per-step seen flag (`count == totalSteps`, 1 if at least one picture in the 80 ms pair was seen).
    public let stepSeenMask: [UInt8]
    public let audioStartTime: Double
    /// Applied camera-to-mic clock offset (`t_mic = t_cam + cameraClockOffset`)
    /// active during this take (seconds). `syncFrames` retain raw camera
    /// timestamps so `ore_sync_offset` always estimates the true hardware offset
    /// while `OreLipSyncScorer` aligns at `timestampSeconds + cameraClockOffset`.
    public let cameraClockOffset: Double
    /// Compact 25 Hz 18x14 mouth frames for `ore_sync` alignment verification (never persisted).
    public let syncFrames: [SyncFrame]

    public init(
        cameraUID: String?,
        halfInputs: [Float],
        halfInputDimension: Int,
        totalSteps: Int,
        baseStep: Int,
        audioStepShift: Int,
        stepSeenMask: [UInt8],
        audioStartTime: Double,
        cameraClockOffset: Double = 0,
        syncFrames: [SyncFrame]
    ) {
        self.cameraUID = cameraUID
        self.halfInputs = halfInputs
        self.halfInputDimension = halfInputDimension
        self.totalSteps = totalSteps
        self.baseStep = baseStep
        self.audioStepShift = audioStepShift
        self.stepSeenMask = stepSeenMask
        self.audioStartTime = audioStartTime
        self.cameraClockOffset = cameraClockOffset.isFinite ? cameraClockOffset : 0
        self.syncFrames = syncFrames
    }

    public var seenStepCount: Int {
        stepSeenMask.reduce(0) { $0 + ($1 != 0 ? 1 : 0) }
    }
}

/// Completed take bundle handed from `DictationController` to the app layer ONLY
/// after text has landed and ONLY when lip learning is active.
public struct TakeLearningPayload: Sendable {
    public let sessionID: DictationSessionID
    public let engineRun: UInt64?
    public let isSingleSegment: Bool
    public let usedSpeakerConditioning: Bool
    public let samples: [Float]
    public let sampleRate: Int
    public let words: [ASRResult.Word]
    public let eyesCapture: EyesLearningCapture

    public init(
        sessionID: DictationSessionID,
        engineRun: UInt64?,
        isSingleSegment: Bool,
        usedSpeakerConditioning: Bool,
        samples: [Float],
        sampleRate: Int,
        words: [ASRResult.Word],
        eyesCapture: EyesLearningCapture
    ) {
        self.sessionID = sessionID
        self.engineRun = engineRun
        self.isSingleSegment = isSingleSegment
        self.usedSpeakerConditioning = usedSpeakerConditioning
        self.samples = samples
        self.sampleRate = sampleRate
        self.words = words
        self.eyesCapture = eyesCapture
    }
}

/// Snapshot of `[frameCount][dim]` float32 frames tapped from one chosen
/// encoder layer of the last single-segment recognition run (without running
/// the encoder a second time). Never produced when lip learning is off.
public struct EncoderTapFrames: Sendable, Equatable {
    public let frames: [Float]
    public let frameCount: Int
    public let dim: Int

    public init(frames: [Float], frameCount: Int, dim: Int) {
        self.frames = frames
        self.frameCount = frameCount
        self.dim = dim
    }
}

/// Inputs to one off-main-thread lip-learning lesson step.
public struct LearnLipsLessonInput: Sendable {
    public let sessionID: DictationSessionID
    public let engineRun: UInt64
    public let cameraKey: String
    public let mode: LearnLipsPolicy.SpeechMode
    /// Feature vectors `h` (`[stepCount * halfInputDimension]`) entering `"half"`.
    public let halfInputs: [Float]
    public let halfInputDimension: Int
    public let stepCount: Int
    public let seenMask: [UInt8]?
    /// 1 or 2 aligned encoder tap tensors matching the form file's `tapLayers`.
    public let encoderTaps: [EncoderTapFrames]
    public let dateDays: Int32

    public init(
        sessionID: DictationSessionID,
        engineRun: UInt64,
        cameraKey: String,
        mode: LearnLipsPolicy.SpeechMode,
        halfInputs: [Float],
        halfInputDimension: Int,
        stepCount: Int,
        seenMask: [UInt8]?,
        encoderTaps: [EncoderTapFrames],
        dateDays: Int32
    ) {
        self.sessionID = sessionID
        self.engineRun = engineRun
        self.cameraKey = cameraKey
        self.mode = mode
        self.halfInputs = halfInputs
        self.halfInputDimension = halfInputDimension
        self.stepCount = stepCount
        self.seenMask = seenMask
        self.encoderTaps = encoderTaps
        self.dateDays = dateDays
    }
}

public enum LearnLipsLessonOutcome: Sendable, Equatable {
    case skipped(LearnLipsPolicy.SkipReason)
    case interrupted
    case failed
    case learned(status: LearnLipsStatus, wentToHoldout: Bool)
}

/// Boundary protocol for the C `ore_mine` adapter in `LocalASR`.
public protocol LipMapAdapting: Sendable {
    var isFormLoaded: Bool { get }
    /// Input feature width `D` of `h` entering `"half"` (e.g. 512).
    var halfInputDimension: Int { get }
    /// Teacher target width `K` (`<= 256` from `ORMINE01`).
    var targetDimension: Int { get }
    /// 1 or 2 encoder layer indices read from `ORMINE01` (never hardcoded).
    var tapLayers: [Int] { get }
    var formCRC32: UInt32 { get }

    /// Returns the validated personal copy of `mouth.eyes` for `(cameraKey, mode)`
    /// when judged better than the shipped layer and not expired, or `nil` so the
    /// untouched shipped `mouth.eyes` is used.
    func personalEyesModelPath(
        cameraKey: String,
        mode: LearnLipsPolicy.SpeechMode
    ) -> LipReadingPolicy.LocalModelPath?

    /// Runs one lesson step (project 1 or 2 taps, fade, add to train or every-Nth
    /// holdout, solve via double Cholesky toward shipped `"half"`, judge on holdout
    /// sums, save sums atomically, and materialize or remove personal `mouth.eyes`).
    /// Periodically checks `isCancelled()` and aborts before mutating disk.
    func runLesson(
        _ input: LearnLipsLessonInput,
        isCancelled: @escaping @Sendable () -> Bool
    ) -> LearnLipsLessonOutcome

    func summary(forCameraKey cameraKey: String?) -> LearnLipsSummary
    func status(cameraKey: String, mode: LearnLipsPolicy.SpeechMode) -> LearnLipsStatus
    func forgetAll() throws
}

/// Runs personal lip-learning lessons strictly off the main thread on a single
/// utility queue, stopping immediately on key-down, superseding stale lessons
/// when two takes arrive back-to-back, and serializing `forgetAll()` so a
/// cancelled lesson can never write sums back after deletion.
public final class LearnLipsCoordinator: @unchecked Sendable {
    private let adapter: any LipMapAdapting
    private let queue = DispatchQueue(label: "is.waiwai.dictation.learn-lips", qos: .utility)
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var isShuttingDown = false

    public init(adapter: any LipMapAdapting) {
        self.adapter = adapter
    }

    /// Synchronously cancels any queued or running lesson in O(1) without
    /// blocking the dictation key-down path.
    public func interruptForKeyDown() {
        lock.withLock {
            generation &+= 1
        }
    }

    /// Marks shutdown and cancels any queued or running lesson immediately.
    public func shutdown() {
        lock.withLock {
            isShuttingDown = true
            generation &+= 1
        }
    }

    /// Schedules one background lesson iff the engine is idle and no key is down.
    /// Returns `true` if queued, `false` if skipped by timing policy.
    @discardableResult
    public func scheduleLesson(
        _ input: LearnLipsLessonInput,
        isEngineIdle: Bool,
        isKeyDown: Bool,
        isDictationActive: Bool,
        completion: (@Sendable (LearnLipsLessonOutcome) -> Void)? = nil
    ) -> Bool {
        let token: UInt64? = lock.withLock {
            guard LearnLipsPolicy.shouldStartLesson(
                isEngineIdle: isEngineIdle,
                isKeyDown: isKeyDown,
                isDictationActive: isDictationActive,
                isShuttingDown: isShuttingDown
            ) else {
                return nil
            }
            generation &+= 1
            return generation
        }
        guard let token else { return false }

        queue.async { [weak self] in
            guard let self else {
                completion?(.interrupted)
                return
            }
            let isCancelled: @Sendable () -> Bool = { [weak self] in
                guard let self else { return true }
                return self.lock.withLock { self.generation != token || self.isShuttingDown }
            }
            if isCancelled() {
                completion?(.interrupted)
                return
            }
            let outcome = self.adapter.runLesson(input, isCancelled: isCancelled)
            completion?(outcome)
        }
        return true
    }

    /// Synchronously interrupts any in-flight lesson and then deletes all saved
    /// sums on the same serial queue so no interrupted lesson can resurrect them.
    public func forgetAll() async throws {
        lock.withLock {
            generation &+= 1
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [adapter] in
                do {
                    try adapter.forgetAll()
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Synchronous counterpart of `forgetAll()` for callers (such as
    /// `AppState.clearHistory()`) that must leave disk and state empty before
    /// returning so `canClearHistory` has no race.
    public func forgetAllSynchronously() throws {
        lock.withLock {
            generation &+= 1
        }
        try queue.sync {
            try adapter.forgetAll()
        }
    }
}
