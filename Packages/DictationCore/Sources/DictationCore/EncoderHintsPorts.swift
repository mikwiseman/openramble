import Foundation

/// Frame-aligned 80 ms encoder hint vectors (`[totalStepCount][dimension]`) for
/// Voice 5.1 (`ore_hints.h`).
///
/// Immutable value type handed across the `DictationCore` / `LocalASR` boundary
/// without importing any C engine header outside `OreAdapter.swift`.
public struct EncoderHints: Sendable, Equatable {
    /// Owning take identity so `OreAdapter` can reuse/append hints already
    /// loaded on the session instead of re-uploading the whole take per piece.
    public let takeID: DictationSessionID?
    /// Monotonic revision within `takeID`. Matching `(takeID, revision)` with
    /// growing `totalStepCount` enables incremental `ore_session_append_hints`.
    public let revision: UInt64
    /// Width `D` of each 80 ms hint vector (read from `.eyes` / `.orhint`).
    public let dimension: Int
    /// Flat row-major floats `[totalStepCount * dimension]`.
    public let values: [Float]
    /// Starting 80 ms step index into `values` for encoder frame 0 of this run
    /// (`ore_session_set_hints_offset`). May be negative when camera started
    /// after audio (which `ore_hints.c` treats as leading zero steps).
    public let stepOffset: Int
    /// Number of 80 ms steps covered by the requested stretch.
    public let stepCount: Int
    /// Whether these hints are final for the requested stretch.
    public let isFinal: Bool
    /// Whether at least one step inside `[stepOffset ..< stepOffset + stepCount)`
    /// contains a non-zero float. When `false`, the engine runs the exact
    /// unmodified no-hints path with zero allocation.
    public let hasNonZeroValues: Bool
    /// True for one-off gathered buffers (e.g. shortened-pause second listens)
    /// that must not replace the take's cached contiguous hint table.
    public let isEphemeral: Bool

    public var totalStepCount: Int {
        guard dimension > 0 else { return 0 }
        return values.count / dimension
    }

    public init(
        takeID: DictationSessionID? = nil,
        revision: UInt64 = 0,
        dimension: Int,
        values: [Float],
        stepOffset: Int = 0,
        stepCount: Int? = nil,
        isFinal: Bool = true,
        hasNonZeroValues: Bool? = nil,
        isEphemeral: Bool = false
    ) {
        let validDim = max(0, dimension)
        let total = validDim > 0 && values.count.isMultiple(of: validDim) ? values.count / validDim : 0
        let count = stepCount ?? max(0, total - max(0, stepOffset))
        let nonZero: Bool
        if let explicit = hasNonZeroValues {
            nonZero = explicit && total > 0 && validDim > 0
        } else {
            nonZero = EyesHintGather.hasNonZero(
                in: values,
                totalSteps: total,
                dimension: validDim,
                stepOffset: stepOffset,
                stepCount: count
            )
        }
        self.takeID = takeID
        self.revision = revision
        self.dimension = validDim
        self.values = nonZero ? values : []
        self.stepOffset = stepOffset
        self.stepCount = max(0, count)
        self.isFinal = isFinal
        self.hasNonZeroValues = nonZero
        self.isEphemeral = isEphemeral
    }

    /// O(1) zero-copy view shifted to cover sample range `[startSample ..< endSample)`
    /// within the stretch represented by `self` (used when `FileTranscriber` splits
    /// a >30 s take into chunks). Returns `nil` if the chunk has no non-zero hints.
    public func sliced(
        startSample: Int,
        endSample: Int,
        sampleRate: Int = EyesTakeTimeline.defaultSampleRate
    ) -> EncoderHints? {
        guard hasNonZeroValues, dimension > 0, endSample > startSample, startSample >= 0 else {
            return nil
        }
        let stepSamples = max(1, (sampleRate * 2) / 25)
        let deltaStep = (startSample + stepSamples / 2) / stepSamples
        let chunkStepCount = (endSample - startSample + stepSamples - 1) / stepSamples
        let newOffset = stepOffset + deltaStep
        guard EyesHintGather.hasNonZero(
            in: values,
            totalSteps: totalStepCount,
            dimension: dimension,
            stepOffset: newOffset,
            stepCount: chunkStepCount
        ) else {
            return nil
        }
        return EncoderHints(
            takeID: takeID,
            revision: revision,
            dimension: dimension,
            values: values,
            stepOffset: newOffset,
            stepCount: chunkStepCount,
            isFinal: isFinal,
            hasNonZeroValues: true,
            isEphemeral: isEphemeral
        )
    }
}

/// Scopes 80 ms encoder hints to a single recognition task so unrelated files,
/// previews, retries, or concurrent takes never inherit them.
public enum RecognitionHints {
    @TaskLocal public static var current: EncoderHints?
}

/// One stretch of a take for which Voice 5.1 asks for 80 ms encoder hints.
public struct TakeHintsStretch: Sendable, Equatable {
    public let map: EyesStretchMap
    /// Maximum wait for hints before reading without them.
    public let waitLimit: Duration
    /// Optional mono audio samples of this stretch so `EyesCoverageRule` can
    /// enforce that at least `1/3` of the voiced 80 ms steps were seen.
    public let samples: [Float]?

    public init(
        map: EyesStretchMap,
        waitLimit: Duration = EyesHintsPolicy.defaultKeyUpWaitLimit,
        samples: [Float]? = nil
    ) {
        self.map = map
        self.waitLimit = waitLimit
        self.samples = samples
    }
}

/// Pure gating policy for opening the camera and running Eyes for Voice 5.1.
///
/// Reuses the hidden camera switch and rules from `LipReadingPolicy` (off by
/// default, off in Release, off while screen recording uses the camera, local
/// validated path only, nothing stored, no picture leaves memory) AND adds the
/// hard invariant that a voice model without a hints sidecar (`.orhint`) never
/// even opens the camera.
public enum EyesHintsPolicy {
    /// Post-key-release hint wait ceiling: at most 2 ms. If Eyes is later than
    /// this limit, the take is read immediately without hints.
    public static let defaultKeyUpWaitLimit: Duration = .milliseconds(2)
    /// Live streaming epoch length in 25 Hz pictures (`2,048` = `81.92 s` =
    /// `1,024` steps, staying well under `ore_eyes`'s `4,096`-step preallocation
    /// so 20-minute takes never trigger `realloc` and keep memory flat).
    public static let liveRolloverPictures: Int = 2_048
    /// Completed-step safety margin (`18` steps = `36` pictures >= Eyes-M halo `34`)
    /// discarded at each rollover seam and seamlessly overlapped into the next epoch.
    public static let liveRolloverMarginSteps: Int = 18
    /// Flat upper bound on retained completed 80 ms hint steps across rollovers
    /// (`2,048` steps = `163.84 s` = ~2.1 MB at D = 256).
    public static let liveRetainedFinalSteps: Int = 2_048

    public struct Configuration: Sendable, Equatable {
        public let isSwitchOn: Bool
        public let isPlatformSupported: Bool
        public let isCameraBusyWithScreenRecording: Bool
        /// Whether the currently loaded Voice 5.1 model has an `.orhint` file.
        /// When `false`, nothing changes — not even the camera opens.
        public let modelHasEncoderHints: Bool
        /// Width `D` expected by the voice model's `.orhint` file (`0` if none).
        public let modelHintDimension: Int
        public let eyesModelPath: String?
        public let isEyesModelFilePresent: Bool
        public let keyUpWaitLimit: Duration

        public init(
            isSwitchOn: Bool = false,
            isPlatformSupported: Bool = false,
            isCameraBusyWithScreenRecording: Bool = false,
            modelHasEncoderHints: Bool = false,
            modelHintDimension: Int = 0,
            eyesModelPath: String? = nil,
            isEyesModelFilePresent: Bool = false,
            keyUpWaitLimit: Duration = EyesHintsPolicy.defaultKeyUpWaitLimit
        ) {
            self.isSwitchOn = isSwitchOn
            self.isPlatformSupported = isPlatformSupported
            self.isCameraBusyWithScreenRecording = isCameraBusyWithScreenRecording
            self.modelHasEncoderHints = modelHasEncoderHints
            self.modelHintDimension = modelHintDimension
            self.eyesModelPath = eyesModelPath
            self.isEyesModelFilePresent = isEyesModelFilePresent
            self.keyUpWaitLimit = keyUpWaitLimit
        }

        public static let off = Configuration()
    }

    public enum SkipReason: String, Sendable, Equatable {
        case platformUnsupported
        case switchOff
        case cameraInUseByScreenRecording
        case modelHasNoHints
        case noEyesModelPath
        case invalidEyesModelPath
        case eyesModelUnavailable
    }

    public enum CaptureDecision: Sendable, Equatable {
        case capture
        case skip(SkipReason)
    }

    /// Decides at key-down whether the camera may open for Eyes.
    public static func shouldOpenCamera(_ config: Configuration) -> CaptureDecision {
        guard config.isPlatformSupported else { return .skip(.platformUnsupported) }
        guard config.isSwitchOn else { return .skip(.switchOff) }
        guard !config.isCameraBusyWithScreenRecording else {
            return .skip(.cameraInUseByScreenRecording)
        }
        guard config.modelHasEncoderHints, config.modelHintDimension > 0 else {
            return .skip(.modelHasNoHints)
        }
        guard let rawPath = config.eyesModelPath,
              !rawPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .skip(.noEyesModelPath)
        }
        guard LipReadingPolicy.LocalModelPath(rawPath) != nil else {
            return .skip(.invalidEyesModelPath)
        }
        guard config.isEyesModelFilePresent else {
            return .skip(.eyesModelUnavailable)
        }
        return .capture
    }
}

/// What the camera saw of the mouth, for a stretch of the take. It is asked for
/// after the key, once, for the reading of the cleaned take.
public protocol TakeEncoderHintsProviding: AnyObject, Sendable {
    var sessionID: DictationSessionID { get }

    /// Records the exact microphone-clock time of audio sample 0 once the first
    /// audio frame arrives.
    func noteAudioStart(at monotonicSeconds: Double)

    /// Records a hands-free pause left out of the audio stream.
    func noteHandsFreePause(
        atSample pauseSample: Int,
        seamSamples: Int,
        pauseStartSeconds: Double,
        resumeSeconds: Double
    )

    /// Called at key release: stops the camera immediately (green light off)
    /// and flushes the eyes tail concurrently with microphone freeze.
    func keyUp(at monotonicSeconds: Double)

    /// Feeds live 16 kHz mono PCM chunks off the microphone thread during
    /// key-hold (e.g. into a live streaming `ore_sync` runner and incremental
    /// voiced-step RMS accumulator).
    func hearAudio(_ samples: [Float])

    /// Begins preparing the full-take `EncoderHints` (including coverage filter)
    /// and `EyesLearningCapture` immediately after capture freeze so post-words
    /// `hints(for:)` and `learningCapture()` resolve as an O(1) lookup without
    /// consuming `keyUpWaitLimit`.
    func prepareAfterFreeze(samples: [Float])

    /// Returns 80 ms encoder hints for `stretch` within `stretch.waitLimit`, or
    /// `nil` if no usable pictures exist, eyes are unavailable, or eyes are late.
    func hints(for stretch: TakeHintsStretch) async -> EncoderHints?

    /// Returns raw, unadapted Eyes vectors and compact 18x14 mouth frames for
    /// post-take lip learning ONLY when `captureForLearning` was enabled.
    /// Returns `nil` with zero cost when off.
    func learningCapture() async -> EyesLearningCapture?
    /// A snapshot on the same timeline, without running a second camera.
    func englishMouth(final: Bool) async -> EnglishMouth?

    /// Detaches the live `ore_sync` runner (if active) before `end()` tears
    /// down camera/eyes state so D's guard can finish it without replaying the take.
    func takeLiveMouthSync() -> (any LiveMouthSyncRunning)?

    /// Immediately turns off the camera and discards all in-memory pictures and
    /// hint buffers for this take.
    func end()
}

public extension TakeEncoderHintsProviding {
    func noteAudioStart(at monotonicSeconds: Double) {}
    func noteHandsFreePause(
        atSample pauseSample: Int,
        seamSamples: Int,
        pauseStartSeconds: Double,
        resumeSeconds: Double
    ) {}
    func keyUp(at monotonicSeconds: Double) {}
    func hearAudio(_ samples: [Float]) {}
    func prepareAfterFreeze(samples: [Float]) {}
    func learningCapture() async -> EyesLearningCapture? { nil }
    func englishMouth(final: Bool) async -> EnglishMouth? { nil }
    func takeLiveMouthSync() -> (any LiveMouthSyncRunning)? { nil }
    func end() {}
}

/// Per-take live 25 Hz audio-visual mouth-sync runner (`ore_sync`) fed during
/// key-hold so D's guard against emptied takes finishes in < 1 ms at key-up
/// with bit-identical `mouthMatchScore` to batch `OreLipSyncScorer.score`.
public protocol LiveMouthSyncRunning: AnyObject, Sendable {
    /// Anchors audio sample 0 on the monotonic clock (`AVAudioTime.hostTime`).
    func noteAudioStart(at monotonicSeconds: Double)
    /// Streams committed 16 kHz mono PCM chunks off the microphone thread.
    func hearAudio(_ samples: [Float])
    /// Streams each compact 18x14 mouth sync frame in arrival order.
    func hearSyncFrame(_ frame: EyesLearningCapture.SyncFrame)
    /// Flushes remaining unsettled slots at `.userInitiated` QoS and returns
    /// the exact mouth-match score (or falls back to batch if final `samples`
    /// differ from live chunks).
    func finish(samples: [Float], capture: EyesLearningCapture) async -> Double?
    /// Immediately cancels queued work and releases the streaming arena.
    func cancel()
}

/// Pure Swift protocol matching the agreed `ore_eyes_*` C ABI (`ore_eyes.h`).
/// Implemented in `OreAdapter.swift` (the only file importing `ORE`) and by
/// deterministic test doubles in `DictationCoreTests` / `LocalASRTests`.
public protocol EyesEngineRunning: Sendable {
    /// Output hint width `D` read from the `.eyes` file (`ore_eyes_dim`).
    var dimension: Int { get }
    /// Input width of the final `"half"` linear layer (`ore_eyes_half_in_dim`, typically `2 * dimension = 512`).
    var halfInputDimension: Int { get }
    /// Starts a new take (`ore_eyes_begin`).
    func begin() -> Bool
    /// Feeds `count` 88 x 88 pictures + per-picture `seen` flags (`ore_eyes_feed`).
    func feed(pixels: [UInt8], seen: [UInt8], count: Int) -> Bool
    /// Flushes tail and returns `[nSteps * dimension]` float32 hints (`ore_eyes_finish`).
    func finish(maxSteps: Int) -> [Float]?
    /// Enables or disables zero-cost-when-off capture of `"half"` inputs (`ore_eyes_set_capture_half_in`).
    func setCaptureHalfInput(_ enabled: Bool)
    /// Reads captured `[nSteps * halfInputDimension]` float32 `"half"` inputs (`ore_eyes_half_in`).
    func readHalfInput(maxSteps: Int) -> [Float]?
    /// Enables or disables zero-cost-when-off capture of pre-temporal `[P * dimension]`
    /// picture rows and per-frame `seen` flags (`ore_eyes_set_capture_pictures`).
    func setCapturePictures(_ enabled: Bool)
    /// Reads captured pre-temporal picture rows and per-frame `seen` flags (`ore_eyes_pictures`).
    func readPictures() -> (pictures: [Float], seen: [UInt8], count: Int)?
    /// 32-byte SHA-256 digest of the opened `.eyes` file (`ore_eyes_sha256`), if available.
    var fileSHA256: Data? { get }
    /// Spatial model that made the helper's pictures. The guard stays on fileSHA256.
    var pictureSHA256: Data? { get }
}

public extension EyesEngineRunning {
    var halfInputDimension: Int { dimension * 2 }
    func setCaptureHalfInput(_ enabled: Bool) {}
    func readHalfInput(maxSteps: Int) -> [Float]? { nil }
    func setCapturePictures(_ enabled: Bool) {}
    func readPictures() -> (pictures: [Float], seen: [UInt8], count: Int)? { nil }
    var fileSHA256: Data? { nil }
    var pictureSHA256: Data? { fileSHA256 }
}

/// Per-take bundle supplied by the host app to `DictationController` when Eyes
/// is eligible (switch on, platform supported, camera free, model has `.orhint`,
/// and `.eyes` file exists).
public struct EyesTakeSource: Sendable {
    public let config: EyesHintsPolicy.Configuration
    public let camera: any LipCameraCapturing
    public let makeLiveEngine: @Sendable () -> (any EyesEngineRunning)?
    public let nowSeconds: @Sendable () -> Double
    public let cameraClockOffset: Double
    public let sampleRate: Int
    /// Optional custom take provider factory for deterministic tests.
    public let customTake: (@Sendable (DictationSessionID) -> any TakeEncoderHintsProviding)?
    /// Live epoch rollover threshold in 25 Hz pictures (defaults to 2,048 = 81.92 s).
    public let liveRolloverPictures: Int
    /// Maximum retained completed steps across rollovers (defaults to 2,048 = 163.84 s).
    public let liveRetainedFinalSteps: Int
    /// Freshness guard parameters (`nil` disables; `.default` catches frozen cameras in 0.40 s).
    public let freshnessParameters: EyesFreshnessGuard.Parameters?
    /// Single-steady-face guard parameters (`nil` disables; `.default` filters crowds/jumps/absences).
    public let steadyFaceParameters: EyesSteadyFaceGuard.Parameters?
    /// Voiced-step coverage rule (`< 1/3` voiced steps seen -> read without hints).
    public let coverageParameters: EyesCoverageRule.Parameters
    /// When `true`, keeps raw Eyes vectors and compact 18x14 sync frames in RAM
    /// until take end for post-landing lip learning. `false` (default): zero cost.
    public let captureForLearning: Bool
    public let englishHelper: EnglishEyesSource?
    /// When `true` (even without lip learning), keeps only compact 18x14 sync
    /// frames in RAM (<= 189 KB, no Eyes half-input capture) until take end for
    /// post-landing `ore_sync_offset` calibration. `false` (default): zero cost.
    public let captureSyncFramesForOffset: Bool
    /// Optional personal lip-map applier (`z -> z + P (M - M0) z` in place).
    /// `nil` (default): not one byte or call differs.
    public let personalMapApplier: (@Sendable (inout [Float], Int, Int, String, LearnLipsPolicy.SpeechMode) -> Bool)?
    /// Whether the system takes a text for English.
    public let isEnglish: @Sendable (_ text: String) -> Bool
    /// How well the mouth in the pictures goes with the sound, or nothing where
    /// nobody can say.
    public let mouthMatch: @Sendable (_ samples: [Float], _ pictures: EyesLearningCapture) async -> Double?
    /// Optional factory for a per-take live `ore_sync` runner (`LiveMouthSyncRunning`).
    /// `nil` (default): falls back to batch `mouthMatch` with zero extra work or memory.
    public let makeLiveSync: (@Sendable (_ cameraClockOffset: Double, _ sampleRate: Int) -> (any LiveMouthSyncRunning)?)?

    public init(
        config: EyesHintsPolicy.Configuration,
        camera: any LipCameraCapturing,
        makeLiveEngine: @escaping @Sendable () -> (any EyesEngineRunning)?,
        nowSeconds: @escaping @Sendable () -> Double = { LipMonotonicClock.seconds() },
        cameraClockOffset: Double = 0,
        sampleRate: Int = EyesTakeTimeline.defaultSampleRate,
        customTake: (@Sendable (DictationSessionID) -> any TakeEncoderHintsProviding)? = nil,
        liveRolloverPictures: Int = EyesHintsPolicy.liveRolloverPictures,
        liveRetainedFinalSteps: Int = EyesHintsPolicy.liveRetainedFinalSteps,
        freshnessParameters: EyesFreshnessGuard.Parameters? = .default,
        steadyFaceParameters: EyesSteadyFaceGuard.Parameters? = .asCounted,
        coverageParameters: EyesCoverageRule.Parameters = .default,
        captureForLearning: Bool = false,
        englishHelper: EnglishEyesSource? = nil,
        captureSyncFramesForOffset: Bool = false,
        personalMapApplier: (@Sendable (inout [Float], Int, Int, String, LearnLipsPolicy.SpeechMode) -> Bool)? = nil,
        isEnglish: @escaping @Sendable (_ text: String) -> Bool = { _ in true },
        mouthMatch: @escaping @Sendable (_ samples: [Float], _ pictures: EyesLearningCapture) async -> Double? = { _, _ in nil },
        makeLiveSync: (@Sendable (_ cameraClockOffset: Double, _ sampleRate: Int) -> (any LiveMouthSyncRunning)?)? = nil
    ) {
        self.config = config
        self.camera = camera
        self.makeLiveEngine = makeLiveEngine
        self.nowSeconds = nowSeconds
        self.cameraClockOffset = cameraClockOffset
        self.sampleRate = sampleRate
        self.customTake = customTake
        self.liveRolloverPictures = max(EyesHintsPolicy.liveRolloverMarginSteps * 4 + 8, liveRolloverPictures)
        self.liveRetainedFinalSteps = max(EyesHintsPolicy.liveRolloverMarginSteps * 2, liveRetainedFinalSteps)
        self.freshnessParameters = freshnessParameters
        self.steadyFaceParameters = steadyFaceParameters
        self.coverageParameters = coverageParameters
        self.captureForLearning = captureForLearning
        self.englishHelper = englishHelper
        self.captureSyncFramesForOffset = captureSyncFramesForOffset || englishHelper != nil
        self.personalMapApplier = personalMapApplier
        self.isEnglish = isEnglish
        self.mouthMatch = mouthMatch
        self.makeLiveSync = makeLiveSync
    }

    /// Whether the lips can read a take with this text: they know English alone.
    /// The common words let German and Dutch sentences through that have a few of
    /// them, and the system knows those.
    func reads(_ text: String) -> Bool { EyesDoor.isEnglish(text) && isEnglish(text) }

    public func startTake(session: DictationSessionID) -> any TakeEncoderHintsProviding {
        if let customTake {
            return customTake(session)
        }
        return LiveEyesTakeHints(sessionID: session, source: self)
    }
}

private let eyesDeadlineTimerQueue = DispatchQueue(
    label: "is.waiwai.dictation.eyes-deadline",
    qos: .userInteractive
)

/// One-shot synchronous-checkable latch with strict bounded wait and zero Task
/// allocation on the fast path (when final hints are already ready after freeze).
final class ReadyLatch<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var resolved: Value?
    private var waiters: [UUID: CheckedContinuation<Value?, Never>] = [:]

    /// Lock-only fast path (< 1 us) when already finished.
    var currentValue: Value? { lock.withLock { resolved } }

    func resolve(_ value: Value, replacing: Bool = false) {
        let pending: [CheckedContinuation<Value?, Never>] = lock.withLock {
            guard replacing || resolved == nil else { return [] }
            resolved = value
            let all = Array(waiters.values)
            waiters.removeAll(keepingCapacity: false)
            return all
        }
        for cont in pending { cont.resume(returning: value) }
    }

    func waitUntilResolved() async -> Value? {
        if let ready = currentValue { return ready }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let already: Value? = lock.withLock {
                    if let resolved { return resolved }
                    waiters[id] = continuation
                    return nil
                }
                if let already {
                    continuation.resume(returning: already)
                }
            }
        } onCancel: {
            self.cancelWaiter(id)
        }
    }

    func wait(upTo limit: Duration) async -> Value? {
        guard !Task.isCancelled else { return nil }
        if let ready = currentValue { return ready }
        guard limit > .zero else { return nil }
        let id = UUID()
        // `.strict` disables macOS 10 ms timer coalescing so a 2 ms budget stays ~2 ms.
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: eyesDeadlineTimerQueue)
        timer.setEventHandler { [weak self] in
            self?.cancelWaiter(id)
        }
        // The value may come before there is anything to wait for, and a timer that
        // was never activated brings the app down when it is let go of.
        timer.activate()
        let result: Value? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let registered = lock.withLock {
                    guard !Task.isCancelled, resolved == nil else { return false }
                    waiters[id] = continuation
                    return true
                }
                guard registered else {
                    continuation.resume(returning: currentValue)
                    return
                }
                let nanos = max(1, Self.nanoseconds(limit))
                timer.schedule(deadline: .now() + .nanoseconds(nanos), leeway: .nanoseconds(0))
            }
        } onCancel: {
            self.cancelWaiter(id)
        }
        timer.cancel()
        return Task.isCancelled ? nil : result
    }

    private func cancelWaiter(_ id: UUID) {
        let cont: CheckedContinuation<Value?, Never>? = lock.withLock {
            waiters.removeValue(forKey: id)
        }
        cont?.resume(returning: nil)
    }

    private static func nanoseconds(_ duration: Duration) -> Int {
        let secs = duration.components.seconds
        let attos = duration.components.attoseconds
        if secs > Int64(Int.max / 1_000_000_000) { return Int.max }
        return Int(secs) * 1_000_000_000 + Int(attos / 1_000_000_000)
    }
}

/// Streaming implementation of `TakeEncoderHintsProviding`:
/// - `liveEngine` streams settled 25 Hz mouth pictures continuously while the
///   key is held, so at key release `finish` completes in < 1 ms (overlapping
///   microphone freeze).
/// - Strictly bounded key-up wait (`config.keyUpWaitLimit`, default 2 ms): if
///   Eyes is late, returns `nil` immediately and the take is read without eyes.
/// - Reuses `LipCameraCapturing` with zero raw frames retained and zero disk I/O.
public final class LiveEyesTakeHints: TakeEncoderHintsProviding, @unchecked Sendable {
    private struct FinalHints: Sendable {
        let dimension: Int
        let values: [Float]
        let stepNonZero: [Bool]
        let halfInputs: [Float]
        let halfInputDimension: Int
        let totalSteps: Int
        let baseStep: Int
        let hasAnyNonZero: Bool
        let audioStepShift: Int
        let cameraUID: String?
    }

    private struct PreparedPostFreeze: Sendable {
        let sampleCount: Int
        let signature1: UInt64
        let signature2: UInt64
        let hints: EncoderHints?
        var learningCapture: EyesLearningCapture?
        var learningCaptureTaken: Bool
    }

    private struct HistorySlot: Sendable {
        let pixels: [UInt8]  // empty when unseen (0 bytes)
        let seen: UInt8

        static let unseen = HistorySlot(pixels: [], seen: 0)
    }

    /// Fixed-capacity sliding window of recent 25 Hz slots so epoch rollover
    /// halo replays stay O(1) memory across 20-minute takes.
    private struct BoundedSlotHistory: Sendable {
        let capacity: Int
        private var ring: [HistorySlot] = []
        /// Index in `ring` holding `baseSlot`.
        private var startIndex: Int = 0
        /// Global 25 Hz slot index of the oldest retained slot.
        private(set) var baseSlot: Int = 0
        /// One past the highest global 25 Hz slot index recorded.
        private(set) var endSlot: Int = 0
        private(set) var seenCount: Int = 0

        init(capacity: Int) {
            self.capacity = max(1, capacity)
        }

        var isEmpty: Bool { endSlot <= baseSlot }

        mutating func append(batch: EyesLiveSlotBuffer.Batch) {
            let pxPerPic = EyesTakeTimeline.pixelsPerPicture
            // If a compact jump skipped far ahead, reset the sliding window cleanly.
            if endSlot == 0 && batch.firstSlot > 0 {
                baseSlot = batch.firstSlot
                endSlot = batch.firstSlot
            } else if batch.firstSlot > endSlot {
                let gap = batch.firstSlot - endSlot
                if gap >= capacity {
                    clear()
                    baseSlot = batch.firstSlot
                    endSlot = batch.firstSlot
                } else {
                    for _ in 0..<gap {
                        appendOne(.unseen)
                    }
                }
            }
            if batch.count == 1 {
                if batch.seen[0] != 0 {
                    // Zero-copy CoW share of the single 88 x 88 frame buffer.
                    appendOne(HistorySlot(pixels: batch.pixels, seen: 1))
                } else {
                    appendOne(.unseen)
                }
                return
            }
            for i in 0..<batch.count {
                if batch.seen[i] != 0 {
                    let start = i * pxPerPic
                    let slice = Array(batch.pixels[start..<(start + pxPerPic)])
                    appendOne(HistorySlot(pixels: slice, seen: 1))
                } else {
                    appendOne(.unseen)
                }
            }
        }

        private mutating func appendOne(_ slot: HistorySlot) {
            if ring.count < capacity {
                if ring.isEmpty { ring.reserveCapacity(min(capacity, 256)) }
                ring.append(slot)
            } else {
                if ring[startIndex].seen != 0 { seenCount -= 1 }
                ring[startIndex] = slot
                startIndex = (startIndex + 1) % capacity
                baseSlot += 1
            }
            if slot.seen != 0 { seenCount += 1 }
            endSlot += 1
        }

        func slot(at globalSlot: Int) -> HistorySlot {
            guard globalSlot >= baseSlot, globalSlot < endSlot, !ring.isEmpty else { return .unseen }
            let offset = globalSlot - baseSlot
            guard offset >= 0, offset < ring.count else { return .unseen }
            return ring[(startIndex + offset) % ring.count]
        }

        func snapshot(globalRange: Range<Int>) -> [HistorySlot] {
            guard !globalRange.isEmpty else { return [] }
            var out: [HistorySlot] = []
            out.reserveCapacity(globalRange.count)
            for s in globalRange {
                out.append(slot(at: s))
            }
            return out
        }

        /// Retroactively clears `[range.lowerBound ..< range.upperBound)` to
        /// `.unseen` when `EyesFreshnessGuard` detects a frozen camera stream.
        mutating func markUnseen(globalRange: Range<Int>) {
            guard !ring.isEmpty, !globalRange.isEmpty else { return }
            let lo = max(baseSlot, globalRange.lowerBound)
            let hi = min(endSlot, globalRange.upperBound)
            guard lo < hi else { return }
            for globalSlot in lo..<hi {
                let offset = globalSlot - baseSlot
                let idx = (startIndex + offset) % ring.count
                if ring[idx].seen != 0 {
                    ring[idx] = .unseen
                    seenCount = max(0, seenCount - 1)
                }
            }
        }

        mutating func clear() {
            ring.removeAll(keepingCapacity: false)
            startIndex = 0
            baseSlot = 0
            endSlot = 0
            seenCount = 0
        }
    }

    /// Separate owner for C engine handles so `end()` can release them on
    /// `liveQueue` even from `LiveEyesTakeHints.deinit` without
    /// capturing `self` strongly during deallocation.
    private final class EngineState: @unchecked Sendable {
        // Accessed exclusively on `liveQueue`:
        var liveEngine: (any EyesEngineRunning)?
        var liveEngineBegun = false
        var liveEngineFailed = false
        var film = EnglishFilm()
        var opening: Task<Void, Never>?
        /// Even-aligned global 25 Hz slot where the current `liveEngine` epoch began.
        var liveEpochStartSlot: Int = 0
        /// Number of 25 Hz pictures fed into the current `liveEngine` epoch.
        var liveEpochFedPictures: Int = 0
        /// Leading local 80 ms steps in the current epoch already covered by
        /// `retainedFloats` (0 for the first epoch, `liveRolloverMarginSteps` after rollover).
        var liveEpochSkipLeadingSteps: Int = 0
        /// Flat sliding window of completed 80 ms hint vectors from earlier epochs
        /// (empty for takes <= ~82 s, bounded to `liveRetainedFinalSteps` for 20-minute takes).
        var retainedBaseStep: Int = 0
        var retainedFloats: [Float] = []
        var retainedSteps: Int = 0
        var retainedDimension: Int = 0
        /// Strictly `liveQueue`-owned 128-slot (`5.12 s`, <= 991 KB) halo ring so
        /// epoch rollover and retroactive frozen-stream rewind never race with producer bursts.
        var liveHaloRing = BoundedSlotHistory(capacity: 128)
        /// Strictly `liveQueue`-owned freshness guard catching frozen cameras in 0.40 s.
        var freshnessGuard: EyesFreshnessGuard?

        init(freshnessParameters: EyesFreshnessGuard.Parameters?) {
            self.freshnessGuard = freshnessParameters.map { EyesFreshnessGuard(parameters: $0) }
        }

        func clearLive(helper: Bool) {
            opening?.cancel()
            opening = nil
            film = EnglishFilm()
            // Reset drops queued frames and waits for the worker before either buffer is freed.
            if helper, let liveEngine, liveEngine.begin() {
                liveEngine.setCapturePictures(false)
                liveEngine.setCaptureHalfInput(false)
            }
            liveEngine = nil
            liveEngineBegun = false
            liveEpochFedPictures = 0
            liveEpochSkipLeadingSteps = 0
            retainedFloats = []
            retainedSteps = 0
            retainedBaseStep = 0
            retainedDimension = 0
            liveHaloRing.clear()
            freshnessGuard?.reset()
        }
    }

    private enum Phase {
        case active
        case finishing
        case finished
        case ended
    }

    public let sessionID: DictationSessionID
    private let source: EyesTakeSource
    private let keyDownTimestamp: Double
    /// Default QoS stays below Reading 1's `.userInitiated`/`.userInteractive`
    /// queue (`ore-run`) while avoiding macOS E-core starvation on 25 fps camera
    /// streaming so key-up flush completes under 2 ms.
    private let liveQueue = DispatchQueue(label: "is.waiwai.dictation.eyes-live", qos: .default)

    private let lock = NSLock()
    private var phase: Phase = .active
    private var slotBuffer: EyesLiveSlotBuffer
    /// Shift in 80 ms steps between the grid `liveEngine` streamed on and the
    /// final microphone sample-0 anchor (0 when anchored before first feed).
    private var liveStepShift: Int = 0
    private var hasAnchoredAudioStart = false
    /// Exact microphone-clock timestamp of audio sample 0 (from `AVAudioTime.hostTime`),
    /// preserved separately even if `slotBuffer` already emitted pictures on the
    /// key-down grid, so `ore_sync_offset` and `OreLipSyncScorer` always align
    /// to true hardware audio sample 0.
    private var exactAudioStartTime: Double?
    /// Single-steady-face guard filtering multi-face crowds, jumps, size changes, and absences.
    private var steadyFaceGuard: EyesSteadyFaceGuard?
    /// Compact 18x14 mouth frames (<= 750 frames = 189 KB) for learning or sync within a take.
    private var learningSyncFrames: [EyesLearningCapture.SyncFrame] = []
    private var learningSeenSteps: Set<Int> = []
    private var learningCameraUID: String?
    private var learningCaptureTaken = false
    private static let maxLearningSyncFrames = 750
    /// Optional per-take live `ore_sync` runner fed during key-hold.
    private var liveSync: (any LiveMouthSyncRunning)?
    /// Incremental per-80ms RMS accumulator fed during key-hold for O(tail) coverage filtering.
    private var voicedRMS: EyesVoicedRMSAccumulator
    /// Background preparation started right after capture freeze (overlaps plain words).
    private var prepareTask: Task<Void, Never>?
    private var prepared: PreparedPostFreeze?

    private let engines: EngineState
    /// Shared deadline anchored on the first post-key-up hint wait so repeated
    /// queries never stack waits.
    private var keyUpWaitDeadline: ContinuousClock.Instant?

    private let cameraTask: Task<(any LipCameraTake)?, Never>
    private var forwarderTask: Task<Void, Never>?
    private var finishTask: Task<Void, Never>?
    private let finalLatch = ReadyLatch<FinalHints>()

    public init(sessionID: DictationSessionID, source: EyesTakeSource) {
        let startTimestamp = source.nowSeconds()
        self.sessionID = sessionID
        self.source = source
        self.keyDownTimestamp = startTimestamp
        let timeline = EyesTakeTimeline(
            audioStartTime: startTimestamp,
            sampleRate: source.sampleRate,
            cameraClockOffset: source.cameraClockOffset
        )
        self.slotBuffer = EyesLiveSlotBuffer(timeline: timeline, compactLeadingUnseen: true)
        self.steadyFaceGuard = source.steadyFaceParameters.map { EyesSteadyFaceGuard(parameters: $0) }
        self.engines = EngineState(freshnessParameters: source.freshnessParameters)
        self.voicedRMS = EyesVoicedRMSAccumulator(sampleRate: source.sampleRate)
        if source.captureForLearning || source.captureSyncFramesForOffset {
            self.liveSync = source.makeLiveSync?(source.cameraClockOffset, source.sampleRate)
        }
        let camTask = Task(priority: .userInitiated) {
            await source.camera.startCapture(session: sessionID, audioStartTimestamp: startTimestamp)
        }
        self.cameraTask = camTask
        self.forwarderTask = Task(priority: .userInitiated) { [weak self, camTask] in
            guard let take = await camTask.value else { return }
            guard let self, !self.isEnded, !Task.isCancelled else {
                // Camera arrived after the take was cancelled/ended/deallocated:
                // stop it immediately so the hardware green light never stays on.
                await take.cancel()
                return
            }
            for await cut in take.cuts {
                if Task.isCancelled || self.isEnded { break }
                self.ingestLiveCut(cut)
            }
        }
    }

    deinit {
        end()
    }

    private var isEnded: Bool { lock.withLock { phase == .ended } }

    public func noteAudioStart(at monotonicSeconds: Double) {
        guard monotonicSeconds.isFinite else { return }
        let sync: (any LiveMouthSyncRunning)? = lock.withLock {
            guard phase == .active, !hasAnchoredAudioStart else { return nil }
            hasAnchoredAudioStart = true
            exactAudioStartTime = monotonicSeconds
            if slotBuffer.emittedSlotCount == 0 {
                // No picture has been fed into `ore_eyes_feed` yet: re-anchor
                // the live grid directly to true audio sample 0 with 0 ms error.
                slotBuffer.updateTimeline { $0.reanchorAudioStart(to: monotonicSeconds) }
                liveStepShift = 0
            } else {
                // Pictures already streamed on the key-down grid: record the
                // O(1) integer 80 ms step shift without re-running Eyes.
                let delta = monotonicSeconds - slotBuffer.timeline.audioStartTime
                liveStepShift = EyesTakeTimeline.nearestStepDelta(seconds: delta)
            }
            return liveSync
        }
        sync?.noteAudioStart(at: monotonicSeconds)
    }

    public func hearAudio(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        let sync: (any LiveMouthSyncRunning)? = lock.withLock {
            guard phase == .active else { return nil }
            voicedRMS.append(samples)
            return liveSync
        }
        sync?.hearAudio(samples)
    }

    public func prepareAfterFreeze(samples: [Float]) {
        guard !samples.isEmpty else { return }
        let alreadyScheduled: Bool = lock.withLock {
            guard phase != .ended, prepareTask == nil else { return true }
            return false
        }
        guard !alreadyScheduled else { return }
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            guard let final = await self.finalLatch.waitUntilResolved(),
                  !Task.isCancelled, !self.isEnded else { return }
            let stretch = TakeHintsStretch(
                map: .contiguous(0..<samples.count),
                waitLimit: self.source.config.keyUpWaitLimit,
                samples: samples
            )
            let computedHints: EncoderHints?
            if final.hasAnyNonZero, final.dimension > 0 {
                let raw = self.buildHints(from: final, stretch: stretch)
                computedHints = self.applyCoverageIfNeeded(
                    raw, samples: samples, precomputedStepNonZero: final.stepNonZero
                )
            } else {
                computedHints = nil
            }
            guard !Task.isCancelled, !self.isEnded else { return }
            let captured: EyesLearningCapture? = (self.source.captureForLearning || self.source.captureSyncFramesForOffset)
                ? self.buildLearningCapture(from: final, clearBuffers: false)
                : nil
            guard !Task.isCancelled, !self.isEnded else { return }
            let sig = EyesVoicedRMSAccumulator.sampleSignature(samples)
            self.lock.withLock {
                guard self.phase != .ended else { return }
                let alreadyTaken = self.learningCaptureTaken
                if !alreadyTaken {
                    self.learningSyncFrames.removeAll(keepingCapacity: false)
                    self.learningSeenSteps.removeAll(keepingCapacity: false)
                }
                self.prepared = PreparedPostFreeze(
                    sampleCount: samples.count,
                    signature1: sig.0,
                    signature2: sig.1,
                    hints: computedHints,
                    learningCapture: alreadyTaken ? nil : captured,
                    learningCaptureTaken: alreadyTaken
                )
            }
        }
        lock.withLock {
            if phase == .ended {
                task.cancel()
            } else {
                prepareTask = task
            }
        }
    }

    public func takeLiveMouthSync() -> (any LiveMouthSyncRunning)? {
        lock.withLock {
            let s = liveSync
            liveSync = nil
            return s
        }
    }

    public func noteHandsFreePause(
        atSample pauseSample: Int,
        seamSamples: Int,
        pauseStartSeconds: Double,
        resumeSeconds: Double
    ) {
        lock.withLock {
            guard phase == .active else { return }
            slotBuffer.updateTimeline {
                $0.recordOmittedPause(
                    atSample: pauseSample,
                    seamSamples: seamSamples,
                    pauseStartTime: pauseStartSeconds,
                    resumeTime: resumeSeconds
                )
            }
        }
    }

    public func keyUp(at monotonicSeconds: Double) {
        let shouldStartFinish: Bool = lock.withLock {
            guard phase == .active else { return false }
            phase = .finishing
            return true
        }
        guard shouldStartFinish else { return }

        let endTimestamp = monotonicSeconds.isFinite ? monotonicSeconds : source.nowSeconds()
        let camTask = cameraTask
        let fwdTask = forwarderTask
        let finish = Task.detached(priority: .userInitiated) { [weak self, camTask, fwdTask] in
            // Always stop the camera even if `self` ended or deallocated before
            // a slow camera open returned (green light off with key-up).
            let take = await camTask.value
            guard self?.isEnded == false else {
                await take?.cancel()
                return
            }
            let snapshot = await take?.finish(audioEndTimestamp: endTimestamp) ?? .empty
            // Wait for already-yielded stream items to finish enqueuing onto liveQueue.
            await fwdTask?.value

            // If snapshot carries any cut not delivered through `cuts` (e.g. test doubles),
            // ingest remaining valid cuts strictly in order before flushing.
            guard !Task.isCancelled, let self, !self.isEnded else { return }
            self.finishLiveEngine(snapshot: snapshot)
        }
        let ended = lock.withLock {
            finishTask = finish
            return phase == .ended
        }
        if ended { finish.cancel() }
    }

    public func hints(for stretch: TakeHintsStretch) async -> EncoderHints? {
        guard stretch.map.sampleCount > 0 else { return nil }
        guard lock.withLock({ phase }) != .ended else { return nil }
        if case let .contiguous(range) = stretch.map, range.lowerBound == 0,
           let samples = stretch.samples,
           let cached = lock.withLock({ prepared }),
           range.upperBound == cached.sampleCount,
           samples.count == cached.sampleCount {
            let sig = EyesVoicedRMSAccumulator.sampleSignature(samples)
            if sig.0 == cached.signature1 && sig.1 == cached.signature2 {
                return cached.hints
            }
        }
        guard let final = await waitForFinalHints(limit: stretch.waitLimit),
              final.hasAnyNonZero, final.dimension > 0 else { return nil }
        return applyCoverageIfNeeded(
            buildHints(from: final, stretch: stretch),
            samples: stretch.samples,
            precomputedStepNonZero: final.stepNonZero
        )
    }

    private func applyCoverageIfNeeded(
        _ hints: EncoderHints?,
        samples: [Float]?,
        precomputedStepNonZero: [Bool]? = nil
    ) -> EncoderHints? {
        guard let samples, !samples.isEmpty else { return hints }
        let acc = lock.withLock { voicedRMS }
        let voiced = acc.voicedStepMask(samples: samples, parameters: source.coverageParameters).mask
        return EyesCoverageRule.filter(
            hints,
            samples: samples,
            sampleRate: source.sampleRate,
            parameters: source.coverageParameters,
            precomputedVoicedSteps: voiced,
            precomputedStepNonZero: precomputedStepNonZero
        )
    }

    public func englishMouth(final: Bool) async -> EnglishMouth? {
        guard source.englishHelper != nil, !isEnded else { return nil }
        if final {
            guard await waitForFinalHints(limit: source.config.keyUpWaitLimit)?.hasAnyNonZero == true else { return nil }
        }
        return await withCheckedContinuation { continuation in
            liveQueue.async { [self] in
                guard !isEnded, !engines.liveEngineFailed, let engine = engines.liveEngine else {
                    continuation.resume(returning: nil)
                    return
                }
                var film = engines.film
                if engines.liveEngineBegun {
                    film.append(
                        engine: engine, epochStart: engines.liveEpochStartSlot / 2,
                        skip: engines.liveEpochSkipLeadingSteps, through: (engines.liveEpochFedPictures + 1) / 2,
                        capacity: source.liveRetainedFinalSteps, live: true
                    )
                }
                let shift = lock.withLock { liveStepShift }
                let picture = film.snapshot(session: sessionID, digest: engine.fileSHA256, shift: shift)
                continuation.resume(returning: isEnded ? nil : picture)
            }
        }
    }

    public func learningCapture() async -> EyesLearningCapture? {
        guard source.captureForLearning || source.captureSyncFramesForOffset else { return nil }
        let cachedResult: (hit: Bool, capture: EyesLearningCapture?) = lock.withLock {
            if learningCaptureTaken { return (true, nil) }
            guard var p = prepared else { return (false, nil) }
            let cap = p.learningCapture
            p.learningCapture = nil
            p.learningCaptureTaken = true
            learningCaptureTaken = true
            prepared = p
            return (true, cap)
        }
        if cachedResult.hit { return cachedResult.capture }
        let final = await waitForFinalHints(limit: source.config.keyUpWaitLimit)
        return buildLearningCapture(from: final, clearBuffers: true)
    }

    private func buildLearningCapture(from final: FinalHints?, clearBuffers: Bool) -> EyesLearningCapture? {
        enum Snapshot {
            case alreadyReturned(EyesLearningCapture?)
            case build([EyesLearningCapture.SyncFrame], Set<Int>, Double, Double, String?)
        }
        let snapshot: Snapshot = lock.withLock {
            if learningCaptureTaken { return .alreadyReturned(nil) }
            if clearBuffers, var p = prepared {
                let cap = p.learningCapture
                p.learningCapture = nil
                p.learningCaptureTaken = true
                learningCaptureTaken = true
                prepared = p
                return .alreadyReturned(cap)
            }
            let frames = learningSyncFrames
            let steps = learningSeenSteps
            let start = exactAudioStartTime ?? slotBuffer.timeline.audioStartTime
            let offset = slotBuffer.timeline.cameraClockOffset
            let cam = final?.cameraUID ?? learningCameraUID
            if clearBuffers {
                learningCaptureTaken = true
                learningSyncFrames.removeAll(keepingCapacity: false)
                learningSeenSteps.removeAll(keepingCapacity: false)
            }
            return .build(frames, steps, start, offset, cam)
        }
        let syncFrames: [EyesLearningCapture.SyncFrame]
        let seenSteps: Set<Int>
        let audioStart: Double
        let clockOffset: Double
        let camUID: String?
        switch snapshot {
        case let .alreadyReturned(cap):
            return cap
        case let .build(f, s, st, off, c):
            (syncFrames, seenSteps, audioStart, clockOffset, camUID) = (f, s, st, off, c)
        }
        if let final, source.captureForLearning,
           final.hasAnyNonZero, final.totalSteps > 0,
           final.halfInputDimension > 0,
           final.halfInputs.count == final.totalSteps * final.halfInputDimension {
            var mask = [UInt8](repeating: 0, count: final.totalSteps)
            for i in 0..<final.totalSteps {
                if seenSteps.contains(final.baseStep + i) {
                    mask[i] = 1
                }
            }
            return EyesLearningCapture(
                cameraUID: camUID,
                halfInputs: final.halfInputs,
                halfInputDimension: final.halfInputDimension,
                totalSteps: final.totalSteps,
                baseStep: final.baseStep,
                audioStepShift: final.audioStepShift,
                stepSeenMask: mask,
                audioStartTime: audioStart,
                cameraClockOffset: clockOffset,
                syncFrames: syncFrames
            )
        }
        guard source.captureSyncFramesForOffset, !syncFrames.isEmpty else {
            return nil
        }
        return EyesLearningCapture(
            cameraUID: camUID,
            halfInputs: [],
            halfInputDimension: 0,
            totalSteps: 0,
            baseStep: 0,
            audioStepShift: final?.audioStepShift ?? 0,
            stepSeenMask: [],
            audioStartTime: audioStart,
            cameraClockOffset: clockOffset,
            syncFrames: syncFrames
        )
    }

    public func end() {
        let (previous, sync, prep): (Phase, (any LiveMouthSyncRunning)?, Task<Void, Never>?) = lock.withLock {
            let old = phase
            phase = .ended
            slotBuffer = EyesLiveSlotBuffer(timeline: slotBuffer.timeline, compactLeadingUnseen: true)
            steadyFaceGuard = nil
            learningSyncFrames.removeAll(keepingCapacity: false)
            learningSeenSteps.removeAll(keepingCapacity: false)
            learningCameraUID = nil
            voicedRMS.reset()
            prepared = nil
            let s = liveSync
            liveSync = nil
            let p = prepareTask
            prepareTask = nil
            return (old, s, p)
        }
        prep?.cancel()
        sync?.cancel()
        guard previous != .ended else { return }
        cameraTask.cancel()
        forwarderTask?.cancel()
        lock.withLock { finishTask }?.cancel()
        let empty = FinalHints(
            dimension: 0, values: [], stepNonZero: [], halfInputs: [], halfInputDimension: 0,
            totalSteps: 0, baseStep: 0, hasAnyNonZero: false, audioStepShift: 0, cameraUID: nil
        )
        // A completed latch can still hold a whole take's hints and half inputs.
        finalLatch.resolve(empty, replacing: true)
        if previous == .active || previous == .finishing {
            let camTask = cameraTask
            Task.detached(priority: .userInitiated) {
                await camTask.value?.cancel()
            }
        }
        let engines = engines, helper = source.englishHelper != nil
        liveQueue.async {
            engines.clearLive(helper: helper)
        }
    }

    // MARK: - Live streaming path (unbroken feed + flat-memory epoch rollover)

    private func waitForFinalHints(limit: Duration) async -> FinalHints? {
        guard !Task.isCancelled else { return nil }
        if let ready = finalLatch.currentValue { return ready }
        let remaining: Duration = lock.withLock {
            let now = ContinuousClock.now
            let deadline: ContinuousClock.Instant
            if let existing = keyUpWaitDeadline {
                deadline = existing
            } else {
                deadline = now.advanced(by: limit)
                keyUpWaitDeadline = deadline
            }
            let left = now.duration(to: deadline)
            return left > .zero ? min(left, limit) : .zero
        }
        guard remaining > .zero else { return finalLatch.currentValue }
        return await finalLatch.wait(upTo: remaining)
    }

    private func ingestLiveCut(_ cut: LipCutFrame) {
        let (batch, syncFrame, sync): (EyesLiveSlotBuffer.Batch?, EyesLearningCapture.SyncFrame?, (any LiveMouthSyncRunning)?) = lock.withLock {
            guard phase == .active else { return (nil, nil, nil) }
            let gatedCut: LipCutFrame
            if var guardState = steadyFaceGuard {
                let isSteady = guardState.ingest(
                    timestamp: cut.timestampSeconds,
                    faceSeen: cut.faceSeen,
                    observation: cut.faceObservation
                )
                steadyFaceGuard = guardState
                gatedCut = isSteady ? cut : .unseen(at: cut.timestampSeconds)
            } else {
                gatedCut = cut
            }
            let emitted = slotBuffer.ingest(gatedCut)
            var frame: EyesLearningCapture.SyncFrame?
            if source.captureForLearning || source.captureSyncFramesForOffset {
                frame = recordLearningCutLocked(gatedCut, emitted: emitted)
            }
            return (emitted, frame, liveSync)
        }
        if let syncFrame, let sync {
            sync.hearSyncFrame(syncFrame)
        }
        guard let batch else { return }
        liveQueue.async { [weak self] in
            self?.feedLiveBatchOnQueue(batch, allowRollover: true)
        }
    }

    private func feedLiveBatchOnQueue(_ batch: EyesLiveSlotBuffer.Batch, allowRollover: Bool) {
        guard !engines.liveEngineFailed, !isEnded else { return }
        guard batch.count > 0 else { return }

        // Apply freshness guard slot-by-slot on liveQueue (zero added key-up latency
        // when live; retroactive rewind from the first frozen picture on freeze onset).
        var effectiveBatch = batch
        if engines.freshnessGuard != nil {
            let pxPerPic = EyesTakeTimeline.pixelsPerPicture
            var filteredPx = batch.pixels
            var filteredSeen = batch.seen
            var changed = false
            var retroClear: Range<Int>?
            var singlePx: [UInt8] = batch.count > 1 ? [UInt8](repeating: 0, count: pxPerPic) : []

            for i in 0..<batch.count {
                let gSlot = batch.firstSlot + i
                let isSeen = filteredSeen[i] != 0
                let slotPx: [UInt8]
                if isSeen {
                    if batch.count == 1 {
                        slotPx = filteredPx
                    } else {
                        let start = i * pxPerPic
                        singlePx.replaceSubrange(0..<pxPerPic, with: filteredPx[start..<(start + pxPerPic)])
                        slotPx = singlePx
                    }
                } else {
                    slotPx = []
                }
                let res = engines.freshnessGuard!.ingest(slot: gSlot, pixels: slotPx, seen: isSeen)
                if let retro = res.retroactivelyClearRange {
                    // Clear any slots inside this same batch immediately.
                    for k in max(batch.firstSlot, retro.lowerBound)..<min(batch.firstSlot + batch.count, retro.upperBound) {
                        let local = k - batch.firstSlot
                        if filteredSeen[local] != 0 {
                            filteredSeen[local] = 0
                            filteredPx.replaceSubrange((local * pxPerPic)..<((local + 1) * pxPerPic), with: repeatElement(UInt8(0), count: pxPerPic))
                            changed = true
                        }
                    }
                    // Record any earlier already-fed slots to erase retroactively.
                    if retro.lowerBound < batch.firstSlot {
                        let earlierEnd = min(batch.firstSlot, retro.upperBound)
                        if let existing = retroClear {
                            retroClear = min(existing.lowerBound, retro.lowerBound)..<max(existing.upperBound, earlierEnd)
                        } else {
                            retroClear = retro.lowerBound..<earlierEnd
                        }
                    }
                }
                if isSeen && !res.isSeen {
                    filteredSeen[i] = 0
                    filteredPx.replaceSubrange((i * pxPerPic)..<((i + 1) * pxPerPic), with: repeatElement(UInt8(0), count: pxPerPic))
                    changed = true
                }
            }
            if let retroClear {
                rewindLiveEngineForFrozenRangeOnQueue(retroClear)
                guard !engines.liveEngineFailed, !isEnded else { return }
            }
            if changed {
                effectiveBatch = EyesLiveSlotBuffer.Batch(
                    firstSlot: batch.firstSlot,
                    count: batch.count,
                    pixels: filteredPx,
                    seen: filteredSeen
                )
            }
        }

        // Handle a compact jump across a multi-minute unseen gap cleanly.
        if engines.liveEngineBegun {
            let expectedSlot = engines.liveEpochStartSlot + engines.liveEpochFedPictures
            if effectiveBatch.firstSlot > expectedSlot {
                // Flush the completed pre-gap epoch into retained floats and start a fresh epoch.
                flushCurrentEpochOnQueue(keepTrailingMargin: false)
                engines.liveEngineBegun = false
                engines.liveEpochFedPictures = 0
                engines.liveEpochSkipLeadingSteps = 0
            }
        }

        if !engines.liveEngineBegun {
            guard let engine = ensureLiveEngineOnQueue(), engine.begin() else {
                engines.liveEngineFailed = true
                return
            }
            engines.liveEngineBegun = true
            engines.liveEpochStartSlot = effectiveBatch.firstSlot & ~1
            engines.liveEpochFedPictures = 0
            engines.liveEpochSkipLeadingSteps = 0
            // If `firstSlot` is odd, prepend one zero slot so epoch stays even-aligned.
            if (effectiveBatch.firstSlot & 1) == 1 {
                let zeroPx = [UInt8](repeating: 0, count: EyesTakeTimeline.pixelsPerPicture)
                let zeroSeen: [UInt8] = [0]
                if !engine.feed(pixels: zeroPx, seen: zeroSeen, count: 1) {
                    engines.liveEngineFailed = true
                    return
                }
                engines.liveEpochFedPictures = 1
            }
        }

        guard let engine = engines.liveEngine else {
            engines.liveEngineFailed = true
            return
        }
        if !engine.feed(pixels: effectiveBatch.pixels, seen: effectiveBatch.seen, count: effectiveBatch.count) {
            engines.liveEngineFailed = true
            return
        }
        engines.liveHaloRing.append(batch: effectiveBatch)
        engines.liveEpochFedPictures += effectiveBatch.count

        if allowRollover, engines.liveEpochFedPictures >= source.liveRolloverPictures {
            rolloverLiveEngineOnQueue()
        }
    }

    /// Retroactively clears frozen slots `[frozenRange.lowerBound ..< frozenRange.upperBound)`
    /// in both the sliding ring and `liveEngine`, rewinding only across the small
    /// FIR halo so frozen pictures never pollute unused steps.
    private func rewindLiveEngineForFrozenRangeOnQueue(_ frozenRange: Range<Int>) {
        engines.liveHaloRing.markUnseen(globalRange: frozenRange)
        guard engines.liveEngineBegun, let engine = engines.liveEngine else { return }

        let currentEndSlot = engines.liveEpochStartSlot + engines.liveEpochFedPictures
        guard frozenRange.lowerBound < currentEndSlot else { return }

        let margin = EyesHintsPolicy.liveRolloverMarginSteps
        let epochBaseStep = engines.liveEpochStartSlot / 2
        let frozenStep = max(0, frozenRange.lowerBound / 2)
        // Steps strictly `>= 36` frames before `frozenRange.lowerBound` are 100%
        // unaffected by the frozen pictures and may be checkpointed directly.
        let safeCutStep = max(epochBaseStep, frozenStep - margin)

        let newStartSlot: Int
        let newSkip: Int
        if safeCutStep > epochBaseStep + engines.liveEpochSkipLeadingSteps {
            let dim = engine.dimension
            let maxSteps = max(1, (engines.liveEpochFedPictures + 1) / 2)
            if dim > 0, let floats = engine.finish(maxSteps: maxSteps), floats.count.isMultiple(of: dim) {
                let produced = floats.count / dim
                let localEnd = min(produced, safeCutStep - epochBaseStep)
                let skip = engines.liveEpochSkipLeadingSteps
                if localEnd > skip {
                    appendRetainedStepsOnQueue(
                        floats: floats,
                        fromLocalStep: skip,
                        count: localEnd - skip,
                        globalStartStep: epochBaseStep + skip,
                        dimension: dim
                    )
                }
            }
            let newStartStep = max(epochBaseStep, safeCutStep - margin)
            newStartSlot = newStartStep * 2
            newSkip = safeCutStep - newStartStep
        } else {
            newStartSlot = engines.liveEpochStartSlot
            newSkip = engines.liveEpochSkipLeadingSteps
        }

        let replayRange = newStartSlot..<currentEndSlot
        guard !replayRange.isEmpty else {
            engines.liveEngineBegun = false
            engines.liveEpochFedPictures = 0
            engines.liveEpochSkipLeadingSteps = 0
            return
        }
        let replaySlots = engines.liveHaloRing.snapshot(globalRange: replayRange)
        guard engine.begin() else {
            engines.liveEngineFailed = true
            return
        }
        let pxPerPic = EyesTakeTimeline.pixelsPerPicture
        let n = replaySlots.count
        var pixels = [UInt8](repeating: 0, count: n * pxPerPic)
        var seen = [UInt8](repeating: 0, count: n)
        for i in 0..<n {
            if replaySlots[i].seen != 0, replaySlots[i].pixels.count == pxPerPic {
                pixels.replaceSubrange((i * pxPerPic)..<((i + 1) * pxPerPic), with: replaySlots[i].pixels)
                seen[i] = 1
            }
        }
        guard engine.feed(pixels: pixels, seen: seen, count: n) else {
            engines.liveEngineFailed = true
            return
        }
        engines.liveEpochStartSlot = newStartSlot
        engines.liveEpochFedPictures = n
        engines.liveEpochSkipLeadingSteps = newSkip
    }

    private func ensureLiveEngineOnQueue() -> (any EyesEngineRunning)? {
        if let existing = engines.liveEngine { return existing }
        guard let created = source.makeLiveEngine() else { return nil }
        guard created.dimension > 0, created.dimension == source.config.modelHintDimension else {
            return nil
        }
        if source.captureForLearning || source.englishHelper != nil {
            created.setCaptureHalfInput(true)
        }
        if let helper = source.englishHelper, created.dimension == 256, let digest = created.fileSHA256 {
            created.setCapturePictures(true)
            // Open on the helper queue in parallel with the camera's spatial work.
            engines.opening = Task { if !Task.isCancelled { _ = await helper.open(digest) } }
        }
        engines.liveEngine = created
        return created
    }

    /// Finishes the current `liveEngine` epoch and appends its fully-resolved steps
    /// into the flat-bounded `engines.retainedFloats` buffer.
    @discardableResult
    private func flushCurrentEpochOnQueue(keepTrailingMargin: Bool) -> Int {
        guard engines.liveEngineBegun, let engine = engines.liveEngine else { return 0 }
        let dim = engine.dimension
        let maxSteps = (engines.liveEpochFedPictures + 1) / 2
        guard dim > 0, maxSteps > 0,
              let floats = engine.finish(maxSteps: maxSteps),
              floats.count.isMultiple(of: dim) else {
            return 0
        }
        let producedSteps = floats.count / dim
        let margin = keepTrailingMargin ? EyesHintsPolicy.liveRolloverMarginSteps : 0
        let validEnd = producedSteps - margin
        let skip = engines.liveEpochSkipLeadingSteps
        guard validEnd > skip else { return 0 }

        let epochBaseStep = engines.liveEpochStartSlot / 2
        let firstGlobalStep = epochBaseStep + skip
        let addedSteps = validEnd - skip
        appendRetainedStepsOnQueue(
            floats: floats,
            fromLocalStep: skip,
            count: addedSteps,
            globalStartStep: firstGlobalStep,
            dimension: dim
        )
        return epochBaseStep + validEnd
    }

    private func appendRetainedStepsOnQueue(
        floats: [Float],
        fromLocalStep: Int,
        count: Int,
        globalStartStep: Int,
        dimension: Int
    ) {
        guard count > 0, dimension > 0 else { return }
        if source.englishHelper != nil, let engine = engines.liveEngine {
            engines.film.append(
                engine: engine, epochStart: globalStartStep - fromLocalStep, skip: fromLocalStep,
                through: fromLocalStep + count, capacity: source.liveRetainedFinalSteps
            )
        }
        if engines.retainedSteps == 0 {
            engines.retainedBaseStep = globalStartStep
            engines.retainedDimension = dimension
        } else if globalStartStep > engines.retainedBaseStep + engines.retainedSteps {
            let gapSteps = globalStartStep - (engines.retainedBaseStep + engines.retainedSteps)
            if gapSteps >= source.liveRetainedFinalSteps {
                engines.retainedFloats.removeAll(keepingCapacity: true)
                engines.retainedBaseStep = globalStartStep
                engines.retainedSteps = 0
            } else {
                engines.retainedFloats.append(contentsOf: repeatElement(Float(0), count: gapSteps * dimension))
                engines.retainedSteps += gapSteps
            }
        }
        let lo = fromLocalStep * dimension
        let hi = (fromLocalStep + count) * dimension
        engines.retainedFloats.append(contentsOf: floats[lo..<hi])
        engines.retainedSteps += count

        // Trim from the front so memory stays strictly flat across 20-minute takes.
        let cap = source.liveRetainedFinalSteps
        if engines.retainedSteps > cap {
            let drop = engines.retainedSteps - cap
            engines.retainedFloats.removeFirst(drop * dimension)
            engines.retainedBaseStep += drop
            engines.retainedSteps = cap
        }
    }

    /// Checkpoints completed steps into `retainedFloats`, resets `liveEngine`
    /// (`ore_eyes_begin`, zero `realloc`), and replays the exact FIR overlap halo
    /// (`2 * liveRolloverMarginSteps` = 72 frames) so the seam is mathematically
    /// seamless and physical memory stays flat across arbitrarily long takes.
    private func rolloverLiveEngineOnQueue() {
        let margin = EyesHintsPolicy.liveRolloverMarginSteps
        let currentEndSlot = engines.liveEpochStartSlot + engines.liveEpochFedPictures
        let nextCutStep = flushCurrentEpochOnQueue(keepTrailingMargin: true)
        guard nextCutStep > 0, let engine = engines.liveEngine else { return }

        let newStartStep = max(0, nextCutStep - margin)
        let newStartSlot = newStartStep * 2
        let overlapRange = newStartSlot..<currentEndSlot
        guard !overlapRange.isEmpty else {
            engines.liveEngineBegun = false
            engines.liveEpochFedPictures = 0
            engines.liveEpochSkipLeadingSteps = 0
            return
        }

        let overlapSlots = engines.liveHaloRing.snapshot(globalRange: overlapRange)
        guard engine.begin() else {
            engines.liveEngineFailed = true
            return
        }
        let pxPerPic = EyesTakeTimeline.pixelsPerPicture
        let n = overlapSlots.count
        var pixels = [UInt8](repeating: 0, count: n * pxPerPic)
        var seen = [UInt8](repeating: 0, count: n)
        for i in 0..<n {
            if overlapSlots[i].seen != 0, overlapSlots[i].pixels.count == pxPerPic {
                pixels.replaceSubrange((i * pxPerPic)..<((i + 1) * pxPerPic), with: overlapSlots[i].pixels)
                seen[i] = 1
            }
        }
        guard engine.feed(pixels: pixels, seen: seen, count: n) else {
            engines.liveEngineFailed = true
            return
        }
        engines.liveEpochStartSlot = newStartSlot
        engines.liveEpochFedPictures = n
        engines.liveEpochSkipLeadingSteps = nextCutStep - newStartStep
    }

    private func finishLiveEngine(snapshot: LipCutTakeSnapshot) {
        let (tailBatches, tailSyncFrames, sync, stepShift, hasSeen, camUID): (
            [EyesLiveSlotBuffer.Batch], [EyesLearningCapture.SyncFrame], (any LiveMouthSyncRunning)?, Int, Bool, String?
        ) = lock.withLock {
            guard phase == .finishing else { return ([], [], nil, 0, false, nil) }
            if (source.captureForLearning || source.captureSyncFramesForOffset), let uid = snapshot.cameraUID {
                learningCameraUID = uid
            }
            var batches: [EyesLiveSlotBuffer.Batch] = []
            var extraSyncFrames: [EyesLearningCapture.SyncFrame] = []
            // Ingest any cuts present in snapshot that were not already ingested via `cuts`.
            for cut in snapshot.cuts {
                let gatedCut: LipCutFrame
                if var guardState = steadyFaceGuard {
                    let isSteady = guardState.ingest(
                        timestamp: cut.timestampSeconds,
                        faceSeen: cut.faceSeen,
                        observation: cut.faceObservation
                    )
                    steadyFaceGuard = guardState
                    gatedCut = isSteady ? cut : .unseen(at: cut.timestampSeconds)
                } else {
                    gatedCut = cut
                }
                if let b = slotBuffer.ingest(gatedCut) {
                    if source.captureForLearning || source.captureSyncFramesForOffset {
                        if let frame = recordLearningCutLocked(gatedCut, emitted: b) {
                            extraSyncFrames.append(frame)
                        }
                    }
                    batches.append(b)
                }
            }
            if let flushed = slotBuffer.flush() {
                if source.captureForLearning || source.captureSyncFramesForOffset {
                    recordLearningBatchSeenLocked(flushed)
                }
                batches.append(flushed)
            }
            let seen = slotBuffer.hasAnySeenPicture
            return (batches, extraSyncFrames, liveSync, liveStepShift, seen, snapshot.cameraUID)
        }
        if let sync, !tailSyncFrames.isEmpty {
            for frame in tailSyncFrames {
                sync.hearSyncFrame(frame)
            }
        }

        guard hasSeen else {
            let empty = FinalHints(
                dimension: source.config.modelHintDimension,
                values: [],
                stepNonZero: [],
                halfInputs: [],
                halfInputDimension: 0,
                totalSteps: 0,
                baseStep: 0,
                hasAnyNonZero: false,
                audioStepShift: stepShift,
                cameraUID: camUID
            )
            lock.withLock { if phase == .finishing { phase = .finished } }
            finalLatch.resolve(empty)
            return
        }

        // Promote key-up flush (and any queued live feeds ahead of it) to
        // `.userInitiated` via GCD QoS override so `ore_eyes_finish` never
        // stalls behind background work on E-cores at key release.
        let flush = DispatchWorkItem(qos: .userInitiated, flags: .enforceQoS) { [weak self] in
            guard let self else { return }
            for batch in tailBatches {
                self.feedLiveBatchOnQueue(batch, allowRollover: false)
            }
            self.engines.liveHaloRing.clear()
            let result: FinalHints
            if !self.engines.liveEngineFailed,
               !self.isEnded,
               self.engines.liveEngineBegun,
               let engine = self.engines.liveEngine {
                let maxSteps = max(1, (self.engines.liveEpochFedPictures + 1) / 2)
                if let floats = engine.finish(maxSteps: maxSteps),
                   engine.dimension > 0,
                   floats.count.isMultiple(of: engine.dimension) {
                    let dim = engine.dimension
                    let epochSteps = floats.count / dim
                    let finalFloats: [Float]
                    let finalSteps: Int
                    let finalBaseStep: Int
                    if self.engines.retainedSteps == 0 && self.engines.liveEpochSkipLeadingSteps == 0 {
                        // Fast zero-copy path for all takes <= ~82 s (no rollovers).
                        finalFloats = floats
                        finalSteps = epochSteps
                        finalBaseStep = self.engines.liveEpochStartSlot / 2
                        if self.source.englishHelper != nil {
                            self.engines.film.append(
                                engine: engine, epochStart: finalBaseStep, skip: 0,
                                through: epochSteps, capacity: self.source.liveRetainedFinalSteps
                            )
                        }
                    } else {
                        let skip = min(self.engines.liveEpochSkipLeadingSteps, epochSteps)
                        let epochBaseStep = self.engines.liveEpochStartSlot / 2
                        self.appendRetainedStepsOnQueue(
                            floats: floats,
                            fromLocalStep: skip,
                            count: epochSteps - skip,
                            globalStartStep: epochBaseStep + skip,
                            dimension: dim
                        )
                        finalFloats = self.engines.retainedFloats
                        finalSteps = self.engines.retainedSteps
                        finalBaseStep = self.engines.retainedBaseStep
                        self.engines.retainedFloats = []
                        self.engines.retainedSteps = 0
                    }
                    let (stepNonZero, nonZero) = Self.computeStepNonZero(
                        values: finalFloats, totalSteps: finalSteps, dimension: dim
                    )
                    let capturedHalfIn: [Float]
                    let capturedHalfDim: Int
                    if self.source.captureForLearning,
                       nonZero,
                       self.engines.retainedSteps == 0,
                       self.engines.liveEpochSkipLeadingSteps == 0,
                       let hVals = engine.readHalfInput(maxSteps: epochSteps),
                       engine.halfInputDimension > 0,
                       hVals.count == epochSteps * engine.halfInputDimension {
                        capturedHalfIn = hVals
                        capturedHalfDim = engine.halfInputDimension
                    } else {
                        capturedHalfIn = []
                        capturedHalfDim = 0
                    }
                    result = FinalHints(
                        dimension: dim,
                        values: nonZero ? finalFloats : [],
                        stepNonZero: nonZero ? stepNonZero : [],
                        halfInputs: capturedHalfIn,
                        halfInputDimension: capturedHalfDim,
                        totalSteps: nonZero ? finalSteps : 0,
                        baseStep: finalBaseStep,
                        hasAnyNonZero: nonZero,
                        audioStepShift: stepShift,
                        cameraUID: camUID
                    )
                } else {
                    result = FinalHints(
                        dimension: engine.dimension, values: [], stepNonZero: [],
                        halfInputs: [], halfInputDimension: 0,
                        totalSteps: 0, baseStep: 0, hasAnyNonZero: false, audioStepShift: stepShift,
                        cameraUID: camUID
                    )
                }
            } else {
                result = FinalHints(
                    dimension: self.source.config.modelHintDimension, values: [], stepNonZero: [],
                    halfInputs: [], halfInputDimension: 0,
                    totalSteps: 0, baseStep: 0, hasAnyNonZero: false, audioStepShift: stepShift,
                    cameraUID: camUID
                )
            }
            self.engines.liveEngineBegun = false
            self.engines.liveEpochFedPictures = 0
            self.engines.liveEpochSkipLeadingSteps = 0
            self.lock.withLock { if self.phase == .finishing { self.phase = .finished } }
            self.finalLatch.resolve(result)
        }
        liveQueue.async(execute: flush)
    }

    private func recordLearningBatchSeenLocked(_ batch: EyesLiveSlotBuffer.Batch) {
        for i in 0..<batch.count where batch.seen[i] != 0 {
            learningSeenSteps.insert((batch.firstSlot + i) / 2)
        }
    }

    @discardableResult
    private func recordLearningCutLocked(
        _ cut: LipCutFrame,
        emitted: EyesLiveSlotBuffer.Batch?
    ) -> EyesLearningCapture.SyncFrame? {
        if let emitted {
            recordLearningBatchSeenLocked(emitted)
        }
        guard learningSyncFrames.count < Self.maxLearningSyncFrames else { return nil }
        if !cut.faceSeen {
            let frame = EyesLearningCapture.SyncFrame(
                timestampSeconds: cut.timestampSeconds,
                seen: false,
                mouth18x14: [],
                opening: 0,
                width: 0
            )
            learningSyncFrames.append(frame)
            return frame
        }
        let mouth18x14: [UInt8]
        if let existing = cut.mouthPoints?.mouth18x14, existing.count == LipMouthPoints.mouthPixels {
            mouth18x14 = existing
        } else if let crop88 = cut.eyesPixels(), crop88.count == LipCutFrame.eyesPixelsPerCrop {
            mouth18x14 = Self.downsample88To18x14(crop88)
        } else {
            mouth18x14 = []
        }
        let frame = EyesLearningCapture.SyncFrame(
            timestampSeconds: cut.timestampSeconds,
            seen: !mouth18x14.isEmpty,
            mouth18x14: mouth18x14,
            opening: cut.mouthPoints?.opening ?? 0,
            width: cut.mouthPoints?.width ?? 0
        )
        learningSyncFrames.append(frame)
        return frame
    }

    /// Area-downsamples an 88 x 88 inner mouth crop (`[20..76) x [8..80)`) into
    /// 18 x 14 (252 bytes), matching `ore_sync_crop88_to_18x14` bit-for-bit.
    private static func computeStepNonZero(
        values: [Float], totalSteps: Int, dimension: Int
    ) -> (stepNonZero: [Bool], hasAnyNonZero: Bool) {
        guard totalSteps > 0, dimension > 0, values.count == totalSteps * dimension else {
            return ([], false)
        }
        var mask = [Bool](repeating: false, count: totalSteps)
        var any = false
        values.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            for s in 0..<totalSteps {
                let start = s * dimension
                let end = start + dimension
                var k = start
                while k < end {
                    if base[k] != 0 {
                        mask[s] = true
                        any = true
                        break
                    }
                    k += 1
                }
            }
        }
        return (mask, any)
    }

    private static func downsample88To18x14(_ crop88: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: LipMouthPoints.mouthPixels)
        for oy in 0..<14 {
            let y0 = 20 + oy * 4
            for ox in 0..<18 {
                let x0 = 8 + ox * 4
                var sum = 0
                for dy in 0..<4 {
                    let row = (y0 + dy) * 88 + x0
                    sum += Int(crop88[row]) + Int(crop88[row + 1]) + Int(crop88[row + 2]) + Int(crop88[row + 3])
                }
                out[oy * 18 + ox] = UInt8((sum + 8) >> 4)
            }
        }
        return out
    }

    private func buildHints(from final: FinalHints, stretch: TakeHintsStretch) -> EncoderHints? {
        let (values, totalSteps, dimension) = (final.values, final.totalSteps, final.dimension)
        let audioStepShift = final.audioStepShift - final.baseStep
        guard totalSteps > 0, dimension > 0, values.count == totalSteps * dimension else {
            return nil
        }
        let effectiveValues: [Float]
        if let applier = source.personalMapApplier,
           let camKey = LearnLipsPolicy.cameraKey(for: final.cameraUID) {
            let mode: LearnLipsPolicy.SpeechMode
            if let samples = stretch.samples, !samples.isEmpty,
               WhenToLook.evaluate(samples: samples, sampleRate: source.sampleRate).acousticCondition == .whisper {
                mode = .whisper
            } else {
                mode = .normal
            }
            var adapted = values
            if applier(&adapted, totalSteps, dimension, camKey, mode) {
                effectiveValues = adapted
            } else {
                effectiveValues = values
            }
        } else {
            effectiveValues = values
        }
        switch lock.withLock({ slotBuffer.timeline }).stepMapping(for: stretch.map) {
        case let .offset(baseStep, stepCount):
            let effectiveOffset = baseStep + audioStepShift
            guard EyesHintGather.hasNonZero(
                in: effectiveValues,
                totalSteps: totalSteps,
                dimension: dimension,
                stepOffset: effectiveOffset,
                stepCount: stepCount
            ) else {
                return nil
            }
            return EncoderHints(
                takeID: sessionID,
                revision: 1,
                dimension: dimension,
                values: effectiveValues,
                stepOffset: effectiveOffset,
                stepCount: stepCount,
                hasNonZeroValues: true
            )

        case let .gathered(sourceSteps):
            let shifted = sourceSteps.map { $0.map { $0 + audioStepShift } }
            let gathered = EyesHintGather.gather(
                from: effectiveValues,
                totalSteps: totalSteps,
                dimension: dimension,
                sourceSteps: shifted
            )
            guard gathered.hasNonZero else { return nil }
            return EncoderHints(
                takeID: sessionID,
                revision: 1,
                dimension: dimension,
                values: gathered.values,
                stepOffset: 0,
                stepCount: shifted.count,
                hasNonZeroValues: true,
                isEphemeral: true
            )
        }
    }
}
