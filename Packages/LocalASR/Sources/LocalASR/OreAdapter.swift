import DictationCore
import Foundation
import ORE

/// A dictation's `FirstListen` on its way through the engine.
private final class FirstListenBox {
    let asked: FirstListen
    /// The words of the first listen, on the engine's thread.
    let result: () -> ASRResult
    init(_ asked: FirstListen, result: @escaping () -> ASRResult) { (self.asked, self.result) = (asked, result) }
}

/// The recognizer every platform ships with: OpenRamble's own engine in
/// `engine/`.
///
/// The only file in the project that talks to the recognition engine.
/// On Apple silicon Macs it runs the FastConformer encoder on Metal with
/// zero-copy memory-mapped weights (`~47 MB` RSS, `150x+` real time); on Intel
/// Macs it runs AVX2/SSE on the processor; on iPhone it runs Metal in the
/// foreground (with zero-copy windowed weights) and falls back seamlessly to
/// NEON CPU in the background where iOS forbids GPU work.
///
/// It follows the same Parakeet TDT arithmetic, long-audio cutting, and
/// Aho-Corasick taught-word boosting across every platform; the ledger in
/// `research/own-engine-2026-11/LEDGER.md` records the full parity and speed
/// measurements.
public actor OreAdapter: DirectedASREngineAdapting {
    public static var engineVersion: String { String(cString: ore_version()) }
    public static let requiredSampleRate = ParakeetInput.sampleRate
    /// Keep Voice 5.1 on the same greedy path as the released Apple apps.
    /// Beam search remains available for explicit model comparisons.
    public static let defaultBeamWidth = 1

    /// How much longer a dictation may take when the model was not sure of it
    /// and hears it again. The same as `LISTENING_AGAIN_MS` of ramble-engine.
    static let listeningAgainMilliseconds: Int32 = 300

    /// How much longer a run may take to hear an unsure piece again. Words
    /// that are still being said are heard once, and so is a file: half a
    /// minute of it takes about as long as the clock allows here, so a busy
    /// Mac would write other words from the same file.
    static func listeningAgain(marks: Bool, isDictation: Bool) -> Int32 {
        marks && isDictation ? listeningAgainMilliseconds : 0
    }

    /// Synchronizes immediate cross-thread control calls (GPU toggle for iOS
    /// background transitions and dynamic CPU thread capping) with the active
    /// C session's lifetime.
    fileprivate final class SessionControl: @unchecked Sendable {
        private let lock = NSLock()
        private var session: OpaquePointer?
        private weak var activeEngine: Engine?
        private var gpuEnabled: Bool
        private var activeCPUThreads: Int32 = 0
        private var beamWidth: Int32 = Int32(OreAdapter.defaultBeamWidth)
        private var blankBias: Float = 0
        private var tokenReward: Float = 0
        private var encoderTapLayers: [Int32] = []
        private var runs: UInt64 = 0
        private var inRecognition = false
        private var livePending: [[Float]] = []
        private var livePendingSamples = 0
        private var liveDraining = false
        private var liveStreamBroken = false
        private var hasFedLiveAudio = false

        init(gpuEnabled: Bool) {
            self.gpuEnabled = gpuEnabled
        }

        /// The number of the next run. It goes on counting when the model is
        /// loaded again, so an old number never fits a new run.
        func nextRun() -> UInt64 {
            lock.withLock {
                runs += 1
                return runs
            }
        }

        func attach(_ engine: Engine) {
            lock.withLock {
                self.session = engine.session
                self.activeEngine = engine
                self.inRecognition = false
                self.livePending.removeAll(keepingCapacity: false)
                self.livePendingSamples = 0
                self.liveDraining = false
                self.liveStreamBroken = false
                self.hasFedLiveAudio = false
                ore_session_set_gpu_enabled(engine.session, gpuEnabled ? 1 : 0)
                if activeCPUThreads > 0 {
                    ore_session_set_active_threads(engine.session, activeCPUThreads)
                }
                ore_session_set_beam_width(engine.session, beamWidth)
                ore_session_set_blank_bias(engine.session, blankBias)
                ore_session_set_token_reward(engine.session, tokenReward)
                if !encoderTapLayers.isEmpty {
                    let layers = encoderTapLayers
                    engine.learningTaps = layers
                    layers.withUnsafeBufferPointer { buf in
                        _ = ore_session_set_enc_taps(engine.session, buf.baseAddress, Int32(buf.count))
                    }
                }
            }
        }

        func detach(_ session: OpaquePointer) {
            lock.withLock {
                if self.session == session {
                    self.session = nil
                    self.activeEngine = nil
                    self.inRecognition = false
                    self.livePending.removeAll(keepingCapacity: false)
                    self.livePendingSamples = 0
                    self.liveDraining = false
                    self.liveStreamBroken = false
                    self.hasFedLiveAudio = false
                }
            }
        }

        func setInRecognition(_ running: Bool) {
            lock.withLock {
                inRecognition = running
                if running {
                    livePending.removeAll(keepingCapacity: false)
                    livePendingSamples = 0
                    liveStreamBroken = true
                } else {
                    liveStreamBroken = false
                }
            }
        }

        func feedLiveAudio(_ samples: [Float]) {
            guard !samples.isEmpty else { return }
            let engineToDrain: Engine? = lock.withLock {
                guard let engine = activeEngine, !inRecognition, !liveStreamBroken else { return nil }
                // Bound queued chunks (~2 s) so capture never backs up or grows RAM.
                // Once a chunk must be dropped, stop feeding further chunks for this
                // take so the incremental mel stream stays a contiguous prefix.
                guard livePendingSamples + samples.count <= 32_000 else {
                    liveStreamBroken = true
                    return nil
                }
                livePending.append(samples)
                livePendingSamples += samples.count
                hasFedLiveAudio = true
                guard !liveDraining else { return nil }
                liveDraining = true
                return engine
            }
            guard let engine = engineToDrain else { return }
            engine.queue.async { [weak self] in
                guard let self else { return }
                while true {
                    let next: [Float]? = self.lock.withLock {
                        guard !self.inRecognition, self.activeEngine === engine, !self.livePending.isEmpty else {
                            self.liveDraining = false
                            return nil
                        }
                        let chunk = self.livePending.removeFirst()
                        self.livePendingSamples = max(0, self.livePendingSamples - chunk.count)
                        return chunk
                    }
                    guard let chunk = next else { break }
                    _ = chunk.withUnsafeBufferPointer { buf in
                        ore_session_feed_chunk(engine.session, buf.baseAddress, Int32(clamping: buf.count))
                    }
                }
                withExtendedLifetime(engine) {}
            }
        }

        func resetLiveAudio() {
            OreTeamBridge.shared.cancelPreWork()
            let engineToReset: Engine? = lock.withLock {
                livePending.removeAll(keepingCapacity: false)
                livePendingSamples = 0
                liveStreamBroken = false
                guard hasFedLiveAudio, let engine = activeEngine else { return nil }
                hasFedLiveAudio = false
                return engine
            }
            guard let engine = engineToReset else { return }
            engine.queue.async {
                ore_session_reset_mel(engine.session)
                withExtendedLifetime(engine) {}
            }
        }

        func currentEngine() -> Engine? {
            lock.withLock { activeEngine }
        }

        #if os(macOS)
        func mayCompareIdleAudio(_ engine: Engine) -> Bool {
            lock.withLock {
                activeEngine === engine && gpuEnabled && activeCPUThreads != 1
                    && !inRecognition && !liveDraining && livePending.isEmpty
            }
        }
        #endif

        func hasSpeakerConditioning() -> Bool {
            lock.withLock { activeEngine?.hasSpeakerConditioning ?? false }
        }

        func hasEncoderHints() -> Bool {
            lock.withLock { activeEngine?.hasEncoderHints ?? false }
        }

        func encoderHintDimension() -> Int {
            lock.withLock { activeEngine?.encoderHintDimension ?? 0 }
        }

        func resolvedEyesModelPath() -> LipReadingPolicy.LocalModelPath? {
            lock.withLock { activeEngine?.resolvedEyesModelPath }
        }

        func setGPUEnabled(_ enabled: Bool) {
            lock.withLock {
                gpuEnabled = enabled
                if let session {
                    ore_session_set_gpu_enabled(session, enabled ? 1 : 0)
                }
            }
        }

        func setDecoderTuning(beamWidth: Int32, blankBias: Float, tokenReward: Float) {
            lock.withLock {
                self.beamWidth = max(1, min(8, beamWidth))
                self.blankBias = blankBias
                self.tokenReward = tokenReward
                if let session {
                    ore_session_set_beam_width(session, self.beamWidth)
                    ore_session_set_blank_bias(session, self.blankBias)
                    ore_session_set_token_reward(session, self.tokenReward)
                }
            }
        }

        func setActiveCPUThreads(_ count: Int32) {
            lock.withLock {
                activeCPUThreads = count
                if let session {
                    ore_session_set_active_threads(session, count)
                }
            }
        }

        func wakeGPU() {
            lock.withLock {
                if let session {
                    ore_session_wake_gpu(session)
                }
            }
        }

        func prewarmGPU() {
            lock.withLock {
                if let session {
                    ore_session_prewarm_gpu(session)
                }
            }
        }

        func setEncoderTapLayers(_ layers: [Int32]) {
            let targetEngine: Engine? = lock.withLock {
                guard encoderTapLayers != layers else { return nil }
                encoderTapLayers = layers
                return activeEngine
            }
            guard let targetEngine else { return }
            targetEngine.queue.async {
                targetEngine.learningTaps = layers
                targetEngine.extraTap = false
                if layers.isEmpty {
                    _ = ore_session_set_enc_taps(targetEngine.session, nil, 0)
                } else {
                    layers.withUnsafeBufferPointer { buf in
                        _ = ore_session_set_enc_taps(targetEngine.session, buf.baseAddress, Int32(buf.count))
                    }
                }
                withExtendedLifetime(targetEngine) {}
            }
        }
    }

    /// Diagnostic counters for proving incremental append, offset-only reuse,
    /// and zero hint work when Eyes is off or a model has no `.orhint` sidecar.
    struct HintCallStats: Sendable, Equatable {
        var setCalls: Int = 0
        var appendCalls: Int = 0
        var offsetCalls: Int = 0
        var clearCalls: Int = 0
        var lastStepOffset: Int = 0
        var lastHintSteps: Int = 0
    }

    fileprivate enum AppliedHintsState: Equatable {
        case none
        case cached(takeID: DictationSessionID, revision: UInt64, steps: Int, dimension: Int)
        case ephemeral
    }

    /// Owns the two C pointers and frees them in order: the session before
    /// the model it reads.
    fileprivate final class Engine: @unchecked Sendable {
        let model: OpaquePointer
        let session: OpaquePointer
        let control: SessionControl
        let hasSpeakerConditioning: Bool
        let hasEncoderHints: Bool
        let encoderHintDimension: Int
        let resolvedEyesModelPath: LipReadingPolicy.LocalModelPath?
        /// One run at a time, on a thread of this engine's own and never on
        /// Swift's cooperative pool, for the reasons `TranscribeCppAdapter`
        /// gives.
        let queue = DispatchQueue(label: "is.waiwai.dictation.ore-run", qos: .userInteractive)
        /// The terms the session was last given. Read and written only on
        /// `queue`.
        var appliedVocabulary: [String] = []
        var appliedTaught: [TaughtForm] = []
        var appliedLanguages: [String] = []
        /// Cached take hints currently resident on `session`. Read and written
        /// only on `queue`.
        var appliedHints: AppliedHintsState = .none
        /// Hint call telemetry, read and written only on `queue`.
        var hintStats = HintCallStats()
        /// The number of the last run on `queue`, when it decoded a single clip:
        /// only then do `ore_score_span` and the frames kept from that run speak
        /// of that clip. Nil otherwise.
        var lastRun: UInt64?
        // The guard only borrows a spare slot. A lesson never gets an extra tensor.
        var learningTaps: [Int32] = []
        var extraTap = false

        func guardTap(_ wanted: Bool) -> Int32? {
            let last = Int32(ORE_ENC_TAP_FINAL)
            let existing = learningTaps.firstIndex(of: last)
            let append = wanted && existing == nil && learningTaps.count < Int(ORE_ENC_TAP_MAX)
            if append != extraTap {
                let layers = append ? learningTaps + [last] : learningTaps
                guard ore_session_set_enc_taps(session, layers, Int32(layers.count)) == ORE_OK else { return nil }
                extraTap = append
            }
            guard wanted else { return nil }
            if let existing { return Int32(existing) }
            return append ? Int32(learningTaps.count) : nil
        }
        private let jointLock = NSLock()
        private var joint: JointMetadata?
        /// Optional mmap-backed CompactBPELM (`.orlm` v1) attached to `session`.
        /// Mutated only on `queue` and freed after detaching in `deinit`.
        var bpeLM: OpaquePointer?
        /// How often people type a spelling. The session reads it in place.
        private let spelling: UnsafeRawBufferPointer?

        init(
            model: OpaquePointer,
            session: OpaquePointer,
            control: SessionControl,
            resolvedEyesModelPath: LipReadingPolicy.LocalModelPath? = nil
        ) {
            self.model = model
            self.session = session
            self.control = control
            self.hasSpeakerConditioning = ore_model_has_speaker_cond(model) != 0
            self.hasEncoderHints = ore_model_has_hints(model) != 0
            self.encoderHintDimension = self.hasEncoderHints ? Int(ore_model_hint_dim(model)) : 0
            self.resolvedEyesModelPath = self.hasEncoderHints ? resolvedEyesModelPath : nil
            self.spelling = OreAdapter.usualSpelling()
            if let spelling { ore_session_set_spelling(session, spelling.baseAddress, spelling.count) }
            control.attach(self)
        }

        /// Built once per model, when lips are first joined, from the model
        /// alone: it neither needs `queue` nor holds it up.
        func jointMetadata() -> JointMetadata? {
            jointLock.withLock {
                if joint == nil { joint = JointMetadata(model: model) }
                return joint
            }
        }

        deinit {
            control.detach(session)
            ore_session_set_bpe_lm(session, nil, 0, 0)
            ore_session_close(session)
            ore_model_close(model)
            if let bpeLM {
                ore_bpe_lm_close(bpeLM)
            }
            if let spelling { munmap(UnsafeMutableRawPointer(mutating: spelling.baseAddress), spelling.count) }
        }
    }

    /// Maps `spelling.bin`. `nil` when it cannot be read: then English words in
    /// a Russian text stay as the model wrote them.
    static func usualSpelling() -> UnsafeRawBufferPointer? {
        guard let url = Bundle.module.url(forResource: "spelling", withExtension: "bin") else { return nil }
        let file = open(url.path, O_RDONLY)
        guard file >= 0 else { return nil }
        defer { close(file) }
        let size = Int(lseek(file, 0, SEEK_END))
        guard size > 0, let start = mmap(nil, size, PROT_READ, MAP_PRIVATE, file, 0), start != MAP_FAILED else { return nil }
        return UnsafeRawBufferPointer(start: start, count: size)
    }

    private var engine: Engine?
    private var loadedDirectory: URL?
    private let threadCount: Int32
    private let control: SessionControl
    private var vocabulary: [String] = []
    private var taught: [TaughtForm] = []
    private var languages: [String] = []

    /// An import can share the recognizer with a live dictation. Keep the
    /// choice local to each task, including every piece of a long file.
    @TaskLocal public static var usesPersonLanguages = true

    /// `threadCount` of zero lets the engine choose: up to four threads on Mac
    /// and desktop, or two performance-core threads on iPhone. The engine's
    /// threads never wait for one another, so a busy device slows recognition
    /// without stalling it.
    public init(threadCount: Int32 = 0, gpuEnabled: Bool = true) {
        self.threadCount = threadCount
        self.control = SessionControl(gpuEnabled: gpuEnabled)
    }

    /// Words the decoder leans toward, in priority order. The decoder
    /// completes one of these spellings once the model has begun it on its
    /// own; it never starts one. With no terms a run is what it was.
    public func setVocabulary(_ terms: [String]) {
        vocabulary = terms.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    public func setTaught(_ forms: [TaughtForm]) {
        taught = forms.filter { !$0.text.utf8.contains(0) }
    }

    /// The languages the person writes in. They settle close calls in takes of
    /// up to four words, where "девять" can come out as "Devite"; longer takes
    /// are what they were, and so is every take without languages.
    public func setLanguages(_ codes: [String]) {
        languages = codes
    }

    /// Immediately enables or disables Metal GPU execution without waiting on
    /// an in-flight run. Safe to call synchronously from any thread (including
    /// iOS `willResignActive` / `didEnterBackground`).
    public nonisolated func setGPUEnabledImmediately(_ enabled: Bool) {
        control.setGPUEnabled(enabled)
    }

    /// Fires a tiny non-blocking single-threadgroup Metal pulse while a take is
    /// actively listening so macOS IOGPU stays awake without idling down before
    /// key-up. Safe to call from any thread.
    public nonisolated func wakeGPUImmediately() {
        control.wakeGPU()
    }

    /// Fires a non-blocking Metal compute ramp on the engine's queue at key-up
    /// so the GPU lifts to peak P-state during microphone capture freeze before
    /// `ore_run` begins. Safe to call from any thread.
    public nonisolated func prewarmGPUImmediately() {
        control.prewarmGPU()
    }

    /// Feeds ordered 16 kHz mono audio chunks into the engine's incremental mel
    /// stream while the key is held so FFT/mel work finishes before key-up.
    /// Non-blocking; safely falls back to exact batch mel if quiet speech is
    /// later gain-scaled.
    public nonisolated func feedLiveAudioImmediately(_ samples: [Float]) {
        control.feedLiveAudio(samples)
    }

    /// Clears pending live audio chunks and resets incremental mel state for a
    /// new take without disturbing the previous take's `ore_score_span` frames.
    public nonisolated func resetLiveAudioImmediately() {
        control.resetLiveAudio()
    }

    public func setGPUEnabled(_ enabled: Bool) async {
        control.setGPUEnabled(enabled)
    }

    /// Caps active CPU threads for subsequent CPU stages (0 restores the
    /// session's default pool size).
    public func setActiveCPUThreads(_ count: Int) async {
        let clamped = Int32(clamping: max(0, count))
        control.setActiveCPUThreads(clamped)
    }

    /// Configures TDT beam width (`1` = greedy, `2...8` = beam search; default
    /// `OreAdapter.defaultBeamWidth`, which is `1` on macOS and iOS)
    /// and optional decoder bias/reward tuning (default `0.0`). Persists across
    /// model reloads on this adapter.
    public func setDecoderTuning(beamWidth: Int, blankBias: Float = 0, tokenReward: Float = 0) async {
        control.setDecoderTuning(
            beamWidth: Int32(clamping: beamWidth),
            blankBias: blankBias,
            tokenReward: tokenReward
        )
    }

    /// Loads and attaches an optional CompactBPELM (`.orlm` v1) language model
    /// for mass-preserving non-blank LM re-ranking in beam mode (`beamWidth >= 2`).
    /// Pass `nil` (or `weight <= 0`) to detach and close any loaded LM.
    public func setBpeLM(from url: URL?, weight: Float = 0.20, tokenBonus: Float = 0) async throws {
        guard let engine else { throw ASREngineError.modelsNotLoaded }
        let path = url?.path
        let outcome: Result<Void, ASREngineError> = await withCheckedContinuation { continuation in
            engine.queue.async {
                ore_session_set_bpe_lm(engine.session, nil, 0, 0)
                if let prev = engine.bpeLM {
                    ore_bpe_lm_close(prev)
                    engine.bpeLM = nil
                }
                guard let path, weight > 0 else {
                    withExtendedLifetime(engine) {}
                    continuation.resume(returning: .success(()))
                    return
                }
                var reason: UnsafePointer<CChar>?
                guard let loaded = path.withCString({ ore_bpe_lm_open($0, &reason) }) else {
                    let msg = reason.map { String(cString: $0) } ?? "the BPE language model could not be opened"
                    withExtendedLifetime(engine) {}
                    continuation.resume(returning: .failure(.modelsUnavailable(msg)))
                    return
                }
                engine.bpeLM = loaded
                ore_session_set_bpe_lm(engine.session, loaded, weight, tokenBonus)
                withExtendedLifetime(engine) {}
                continuation.resume(returning: .success(()))
            }
        }
        try outcome.get()
    }

    /// Loads (or unloads when `url == nil`) an `ORLORA01` (`.orlora`) encoder
    /// add-on onto the loaded Voice 5.1 model without reloading the base model.
    /// Refuses wrong-base or damaged files and leaves the base model untouched.
    public func loadAddon(from url: URL?) async -> Bool {
        guard let engine else { return false }
        let path = url?.path
        return await withCheckedContinuation { continuation in
            engine.queue.async {
                let ok: Bool
                if let path {
                    ok = path.withCString { ore_model_load_addon(engine.model, $0, nil) == ORE_OK }
                } else {
                    ok = ore_model_load_addon(engine.model, nil, nil) == ORE_OK
                }
                withExtendedLifetime(engine) {}
                continuation.resume(returning: ok)
            }
        }
    }

    /// Detaches any loaded `ORLORA01` add-on without reloading the base model.
    public func unloadAddon() async {
        _ = await loadAddon(from: nil)
    }

    /// Switches the loaded `ORLORA01` add-on on or off for subsequent takes.
    /// Defaults to `false` (off), leaving outputs bit-for-bit identical to today.
    public func setAddonEnabled(_ enabled: Bool) async {
        guard let engine else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            engine.queue.async {
                ore_session_set_addon(engine.session, enabled ? 1 : 0)
                withExtendedLifetime(engine) {}
                continuation.resume()
            }
        }
    }

    /// Whether an `ORLORA01` add-on is currently attached to the loaded model.
    public func hasAddon() async -> Bool {
        guard let engine else { return false }
        return await withCheckedContinuation { continuation in
            engine.queue.async {
                let has = ore_model_has_addon(engine.model) != 0
                withExtendedLifetime(engine) {}
                continuation.resume(returning: has)
            }
        }
    }

    /// Whether the `ORLORA01` add-on switch is currently enabled on the session.
    public func isAddonEnabled() async -> Bool {
        guard let engine else { return false }
        return await withCheckedContinuation { continuation in
            engine.queue.async {
                let on = ore_session_addon_enabled(engine.session) != 0
                withExtendedLifetime(engine) {}
                continuation.resume(returning: on)
            }
        }
    }

    /// Waits for any in-flight run on `engine.queue` to finish, then frees all
    /// temporary CPU/GPU scratch buffers and positional caches while keeping
    /// the mapped model, compiled Metal pipelines, and vocabulary open.
    public func trimMemory() async {
        control.resetLiveAudio()
        OreTeamBridge.shared.clearSharedMel()
        guard let engine else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            engine.queue.async {
                engine.lastRun = nil
                Self.clearHintsOnQueue(engine: engine)
                ore_session_trim(engine.session)
                withExtendedLifetime(engine) {}
                continuation.resume()
            }
        }
    }

    /// Clears any take-cached 80 ms encoder hints currently attached to the
    /// session, freeing hint scratch memory immediately.
    public func clearEncoderHints() async {
        guard let engine else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            engine.queue.async {
                Self.clearHintsOnQueue(engine: engine)
                withExtendedLifetime(engine) {}
                continuation.resume()
            }
        }
    }

    /// Snapshot of encoder-hint C call counts for the loaded engine (tests only).
    func encoderHintStats() async -> HintCallStats {
        guard let engine else { return HintCallStats() }
        return await withCheckedContinuation { continuation in
            engine.queue.async {
                var stats = engine.hintStats
                stats.lastHintSteps = Int(ore_session_hint_steps(engine.session))
                withExtendedLifetime(engine) {}
                continuation.resume(returning: stats)
            }
        }
    }

    // MARK: - Eyes + ORHINT01 file discovery and pair validation

    /// Validated header metadata from an `ORHINT01` file (`ore_hints_open`).
    public struct EyesOrhintInfo: Sendable, Equatable {
        public let dModel: Int
        public let hintDimension: Int
        public let layerCount: Int
        public let dtype: Int
        public let layerIndices: [Int]
    }

    /// Standard Eyes filenames placed beside the voice model or inside `Models/Eyes/`.
    public static let eyesModelFilename = "mouth.eyes"
    public static let eyesOrhintFilenames = ["mouth-i8.orhint", "mouth-f16.orhint"]

    static func hasEyesLayout(at file: URL) -> Bool {
        file.path.withCString { ore_eyes_has_layout($0) != 0 }
    }

    /// Validates an `ORHINT01` file (magic, flags, CRC32, dimensions, layer directory)
    /// without attaching it to a model. Returns `nil` quietly on any error.
    public static func inspectOrhint(at path: LipReadingPolicy.LocalModelPath) -> EyesOrhintInfo? {
        var err: UnsafePointer<CChar>?
        guard let h = path.path.withCString({ ore_hints_open($0, &err) }) else {
            return nil
        }
        defer { ore_hints_close(h) }
        let dModel = Int(ore_hints_d_model(h))
        let hintDim = Int(ore_hints_dim(h))
        let nLayers = Int(ore_hints_n_layers(h))
        let dtype = Int(ore_hints_dtype(h))
        guard dModel > 0, hintDim > 0, nLayers > 0 else { return nil }
        let layers = (0..<nLayers).map { Int(ore_hints_layer_index(h, Int32($0))) }
        return EyesOrhintInfo(
            dModel: dModel,
            hintDimension: hintDim,
            layerCount: nLayers,
            dtype: dtype,
            layerIndices: layers
        )
    }

    /// Reads the `EYES0001` header and returns its hint dimension `D` (`> 0`),
    /// or `nil` quietly if the file is missing, unreadable, or corrupt.
    /// Does not map or unpack model weights.
    public static func inspectEyesDimension(at path: LipReadingPolicy.LocalModelPath) -> Int? {
        guard let fh = FileHandle(forReadingAtPath: path.path) else { return nil }
        defer { try? fh.close() }
        guard let prefix = try? fh.read(upToCount: 12), prefix.count == 12 else { return nil }
        let magic = Data("EYES0001".utf8)
        guard prefix.prefix(8) == magic else { return nil }
        let headerLen = prefix.withUnsafeBytes { raw -> UInt32 in
            let b0 = UInt32(raw[8])
            let b1 = UInt32(raw[9]) << 8
            let b2 = UInt32(raw[10]) << 16
            let b3 = UInt32(raw[11]) << 24
            return b0 | b1 | b2 | b3
        }
        guard headerLen >= 8, headerLen <= 1_048_576 else { return nil }
        guard let jsonBytes = try? fh.read(upToCount: Int(headerLen)),
              jsonBytes.count == Int(headerLen),
              let obj = try? JSONSerialization.jsonObject(with: jsonBytes) as? [String: Any],
              let d = obj["D"] as? Int, d > 0 else {
            return nil
        }
        return d
    }

    /// Searches beside the voice model and inside the app's models folder
    /// (`Models/Eyes/` and `Models/`) for a compatible `(mouth.eyes, mouth-*.orhint)`
    /// pair, validating that the two files belong to each other (`eyes.D == orhint.hint_dim`)
    /// AND to `model` (`orhint.d_model == model.d_model` and all layer indices in range).
    /// Any missing, corrupt, or mismatched pair is refused quietly so the voice model
    /// stays untouched and dictation runs letter-for-letter as today.
    private static func attachCompatibleEyesPair(
        to model: OpaquePointer,
        modelDirectory: URL,
        modelsRoot: URL?,
        explicitEyesPath: String?
    ) -> LipReadingPolicy.LocalModelPath? {
        let fm = FileManager.default

        // Build candidate search folders in priority order:
        // 1. Beside the active voice model (`modelDirectory`)
        // 2. Verified installed lips manifest directory under `modelsRoot`
        // 3. App's models folder (`modelsRoot/Eyes`, `modelsRoot`)
        // 4. Ancestor `Eyes/` folder when `modelsRoot` wasn't passed explicitly
        var searchDirs: [URL] = [modelDirectory]
        let lipsManifest = try? ModelManifest.bundledLips()
        if let root = modelsRoot {
            if let lipsManifest,
               let managedDir = ModelInstallLayout.readyEngineDirectory(manifests: [lipsManifest], root: root) {
                searchDirs.append(managedDir)
            }
            searchDirs.append(root.appending(path: "Eyes", directoryHint: .isDirectory))
            searchDirs.append(root)
        } else {
            // `ModelInstallLayout.engineDirectory` sits 3 levels inside `Models/`
            // (`Models/<modelID>/<revision>/engine`). Check up to 3 ancestors for `Eyes/`.
            var cur = modelDirectory
            for _ in 0..<3 {
                cur = cur.deletingLastPathComponent()
                guard cur.path != "/" else { break }
                if let lipsManifest,
                   let managedDir = ModelInstallLayout.readyEngineDirectory(manifests: [lipsManifest], root: cur) {
                    searchDirs.append(managedDir)
                }
                let eyesDir = cur.appending(path: "Eyes", directoryHint: .isDirectory)
                if fm.fileExists(atPath: eyesDir.path) { searchDirs.append(eyesDir) }
                searchDirs.append(cur)
            }
        }

        // Deduplicate standardized paths while preserving priority order.
        var seenDirs: Set<String> = []
        let dirs = searchDirs.filter { seenDirs.insert($0.standardizedFileURL.path).inserted }

        func findEyesFile(in dir: URL) -> LipReadingPolicy.LocalModelPath? {
            if let explicit = explicitEyesPath,
               let validated = LipReadingPolicy.LocalModelPath(explicit),
               fm.fileExists(atPath: validated.path) {
                return validated
            }
            let canonical = dir.appending(path: eyesModelFilename)
            if fm.fileExists(atPath: canonical.path),
               let validated = LipReadingPolicy.LocalModelPath(canonical.path) {
                return validated
            }
            if let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                let eyesFiles = entries
                    .filter { $0.pathExtension.lowercased() == "eyes" }
                    .sorted { $0.lastPathComponent < $1.lastPathComponent }
                if eyesFiles.count == 1, let validated = LipReadingPolicy.LocalModelPath(eyesFiles[0].path) {
                    return validated
                }
            }
            return nil
        }

        // Case 1: `ore_model_open` already auto-loaded `<stem>.orhint` beside the GGUF.
        // Match it with a `.eyes` file whose dimension equals `ore_model_hint_dim(model)`.
        if ore_model_has_hints(model) != 0 {
            let expectedDim = Int(ore_model_hint_dim(model))
            for dir in dirs {
                if let eyesPath = findEyesFile(in: dir),
                   let eyesDim = inspectEyesDimension(at: eyesPath),
                   eyesDim == expectedDim {
                    return eyesPath
                }
            }
            return nil
        }

        // Case 2: Probe for a `(mouth.eyes, mouth-i8.orhint | mouth-f16.orhint)` pair
        // in each search folder, preferring `mouth-i8.orhint` over `mouth-f16.orhint`.
        for dir in dirs {
            guard let eyesPath = findEyesFile(in: dir),
                  let eyesDim = inspectEyesDimension(at: eyesPath) else {
                continue
            }
            for orhintName in eyesOrhintFilenames {
                let candidateURL = dir.appending(path: orhintName)
                guard fm.fileExists(atPath: candidateURL.path),
                      let orhintPath = LipReadingPolicy.LocalModelPath(candidateURL.path),
                      let info = inspectOrhint(at: orhintPath),
                      info.hintDimension == eyesDim else {
                    continue
                }
                var err: UnsafePointer<CChar>?
                let rc = orhintPath.path.withCString { ore_model_load_hints(model, $0, &err) }
                if rc == ORE_OK, ore_model_has_hints(model) != 0 {
                    return eyesPath
                }
                // Wrong model (d_model / layer mismatch) or corrupt file: refuse quietly.
                _ = ore_model_load_hints(model, nil, nil)
            }
        }
        return nil
    }

    // MARK: - Lifecycle

    /// Load the model from a prepared directory. Idempotent.
    public func loadModels(from directory: URL) async throws {
        try await loadModels(from: directory, modelsRoot: nil, explicitEyesPath: nil)
    }

    /// Loads the voice model and quietly attaches any compatible
    /// `(mouth.eyes, mouth-i8.orhint | mouth-f16.orhint)` pair found beside the
    /// voice model or in `modelsRoot/Eyes/`. Wrong or incomplete pairs are refused
    /// quietly so the model loads and transcribes letter-for-letter as today.
    public func loadModels(
        from directory: URL,
        modelsRoot: URL?,
        explicitEyesPath: String? = nil
    ) async throws {
        if engine != nil, loadedDirectory == directory { return }
        if engine != nil { await unload() }

        let weights = try ParakeetInput.modelFile(in: directory)
        var reason: UnsafePointer<CChar>?
        guard let model = weights.path.withCString({ ore_model_open($0, &reason) }) else {
            throw ASREngineError.modelsUnavailable(reason.map { String(cString: $0) } ?? "the model file could not be opened")
        }
        let validatedEyesPath = Self.attachCompatibleEyesPair(
            to: model,
            modelDirectory: directory,
            modelsRoot: modelsRoot,
            explicitEyesPath: explicitEyesPath
        )
        guard let session = ore_session_open(model, threadCount) else {
            ore_model_close(model)
            throw ASREngineError.modelsUnavailable("not enough memory to start the recognizer")
        }
        engine = Engine(
            model: model,
            session: session,
            control: control,
            resolvedEyesModelPath: validatedEyesPath
        )
        loadedDirectory = directory
    }

    /// Give the weights back. The handle's `deinit` does the freeing, in order.
    public func unload() async {
        // A queued run may still own the engine after its caller resumes.
        // Stop advertising the old session now, even if it is freed later.
        if let engine { control.detach(engine.session) }
        control.resetLiveAudio()
        OreTeamBridge.shared.clearSharedMel()
        engine = nil
        loadedDirectory = nil
    }

    public var isLoaded: Bool { engine != nil }

    /// Whether the loaded model carries native `TS-FastConformer` speaker
    /// conditioning weights (global 256-d owner FiLM and/or 80 ms FDDT).
    public var hasSpeakerConditioning: Bool { engine?.hasSpeakerConditioning ?? false }

    /// Lock-safe nonisolated check for whether the currently loaded model
    /// supports native `TS-FastConformer` conditioning.
    public nonisolated var hasSpeakerConditioningImmediately: Bool {
        control.hasSpeakerConditioning()
    }

    /// Whether the loaded model carries an `ORHINT01` encoder hints file.
    public var hasEncoderHints: Bool { engine?.hasEncoderHints ?? false }

    /// Width `D` expected by the loaded model's `ORHINT01` hints file (`0` when absent).
    public var encoderHintDimension: Int { engine?.encoderHintDimension ?? 0 }

    /// Lock-safe nonisolated check for whether the currently loaded model
    /// carries an `ORHINT01` hints file. When `false`, nothing changes — not
    /// even the camera opens for Eyes.
    public nonisolated var hasEncoderHintsImmediately: Bool {
        control.hasEncoderHints()
    }

    /// Lock-safe nonisolated hint width `D` of the currently loaded model (`0` when absent).
    public nonisolated var encoderHintDimensionImmediately: Int {
        control.encoderHintDimension()
    }

    /// Lock-safe nonisolated path to the validated `.eyes` file paired with the
    /// currently loaded model's `.orhint` file (`nil` when absent or mismatched).
    public nonisolated var resolvedEyesModelPathImmediately: LipReadingPolicy.LocalModelPath? {
        control.resolvedEyesModelPath()
    }

    // MARK: - Eyes mouth-picture encoder (`ore_eyes_*`)

    /// Swift wrapper around the agreed `ore_eyes_*` C ABI (`ore_eyes.h`).
    /// Lives inside `OreAdapter.swift` so no other file in `LocalASR` imports `ORE`.
    public final class EyesEngine: EyesEngineRunning, @unchecked Sendable {
        public let dimension: Int
        public let halfInputDimension: Int
        public let fileSHA256: Data?
        private let lock = NSLock()
        private var handle: UnsafeMutableRawPointer?

        public convenience init(modelPath: LipReadingPolicy.LocalModelPath) throws {
            try self.init(modelPath: modelPath, picturesOnly: false)
        }

        init(modelPath: LipReadingPolicy.LocalModelPath, picturesOnly: Bool) throws {
            var errBuf = [CChar](repeating: 0, count: 256)
            let opened = modelPath.path.withCString { cPath in
                errBuf.withUnsafeMutableBufferPointer { buf in
                    #if os(macOS)
                    // The camera queue already serializes feed and EnglishFilm
                    // snapshots. A second writer could still be appending rows
                    // between reading the length and copying those pictures.
                    picturesOnly
                        ? ore_eyes_open_pictures(cPath, buf.baseAddress, Int32(buf.count))
                        : ore_eyes_open_serial(cPath, buf.baseAddress, Int32(buf.count))
                    #else
                    ore_eyes_open(cPath, buf.baseAddress, Int32(buf.count))
                    #endif
                }
            }
            guard let opened else {
                let message = errBuf.withUnsafeBufferPointer { ptr -> String in
                    guard let base = ptr.baseAddress else { return "cannot open eyes model" }
                    let s = String(cString: base)
                    return s.isEmpty ? "cannot open eyes model" : s
                }
                throw ASREngineError.modelsUnavailable(message)
            }
            LocalFile.hardenPrivateFile(at: URL(fileURLWithPath: modelPath.path + ".e1"))
            let modelURL = URL(fileURLWithPath: modelPath.path)
            if Self.isPersonalEyesURL(modelURL) {
                LocalFile.hardenPrivateFile(at: modelURL)
            }
            let dim = Int(ore_eyes_dim(opened))
            let halfIn = Int(ore_eyes_half_in_dim(opened))
            guard dim > 0, halfIn > 0 else {
                ore_eyes_close(opened)
                throw ASREngineError.modelsUnavailable("invalid eyes model dimension")
            }
            var digest = [UInt8](repeating: 0, count: 32)
            let hasDigest = digest.withUnsafeMutableBufferPointer { buf in
                ore_eyes_sha256(opened, buf.baseAddress) != 0
            }
            self.dimension = dim
            self.halfInputDimension = halfIn
            self.fileSHA256 = hasDigest ? Data(digest) : nil
            self.handle = opened
        }

        private static func isPersonalEyesURL(_ url: URL) -> Bool {
            if url.deletingLastPathComponent().lastPathComponent == "LipSums" {
                return true
            }
            let name = url.lastPathComponent
            return name.hasSuffix(".eyes") && (name.hasPrefix("cam-") || name.hasPrefix("own-"))
        }

        deinit {
            let h: UnsafeMutableRawPointer? = lock.withLock {
                defer { handle = nil }
                return handle
            }
            if let h { ore_eyes_close(h) }
        }

        public func begin() -> Bool {
            lock.withLock {
                guard let handle else { return false }
                return ore_eyes_begin(handle) == 0
            }
        }

        public func feed(pixels: [UInt8], seen: [UInt8], count: Int) -> Bool {
            guard count >= 0,
                  pixels.count == count * EyesTakeTimeline.pixelsPerPicture,
                  seen.count == count else {
                return false
            }
            if count == 0 { return true }
            return lock.withLock {
                guard let handle else { return false }
                return pixels.withUnsafeBufferPointer { pxPtr in
                    seen.withUnsafeBufferPointer { seenPtr in
                        ore_eyes_feed(handle, pxPtr.baseAddress, seenPtr.baseAddress, Int32(count)) == 0
                    }
                }
            }
        }

        public func finish(maxSteps: Int) -> [Float]? {
            guard maxSteps >= 0 else { return nil }
            return lock.withLock {
                guard let handle else { return nil }
                if maxSteps == 0 {
                    return ore_eyes_finish(handle, nil, 0) >= 0 ? [] : nil
                }
                var out = [Float](repeating: 0, count: maxSteps * dimension)
                let produced = out.withUnsafeMutableBufferPointer { buf in
                    ore_eyes_finish(handle, buf.baseAddress, Int32(maxSteps))
                }
                guard produced >= 0 else { return nil }
                let clamped = min(Int(produced), maxSteps)
                if clamped == maxSteps { return out }
                return Array(out.prefix(clamped * dimension))
            }
        }

        public func setCaptureHalfInput(_ enabled: Bool) {
            lock.withLock {
                guard let handle else { return }
                ore_eyes_set_capture_half_in(handle, enabled ? 1 : 0)
            }
        }

        public func readHalfInput(maxSteps: Int) -> [Float]? {
            guard maxSteps >= 0 else { return nil }
            return lock.withLock {
                guard let handle else { return nil }
                if maxSteps == 0 {
                    return ore_eyes_half_in(handle, nil, 0) == 0 ? [] : nil
                }
                var out = [Float](repeating: 0, count: maxSteps * halfInputDimension)
                let produced = out.withUnsafeMutableBufferPointer { buf in
                    ore_eyes_half_in(handle, buf.baseAddress, Int32(maxSteps))
                }
                guard produced > 0 else { return nil }
                let clamped = min(Int(produced), maxSteps)
                if clamped == maxSteps { return out }
                return Array(out.prefix(clamped * halfInputDimension))
            }
        }

        public func setCapturePictures(_ enabled: Bool) {
            lock.withLock {
                guard let handle else { return }
                ore_eyes_set_capture_pictures(handle, enabled ? 1 : 0)
            }
        }

        public func readPictures() -> (pictures: [Float], seen: [UInt8], count: Int)? {
            lock.withLock {
                guard let handle else { return nil }
                let count = Int(ore_eyes_pictures_count(handle))
                guard count > 0 else { return nil }
                var pictures = [Float](repeating: 0, count: count * dimension)
                var seen = [UInt8](repeating: 0, count: count)
                let produced = pictures.withUnsafeMutableBufferPointer { fBuf in
                    seen.withUnsafeMutableBufferPointer { sBuf in
                        ore_eyes_pictures(handle, fBuf.baseAddress, sBuf.baseAddress, Int32(count))
                    }
                }
                guard produced == Int32(count) else { return nil }
                return (pictures, seen, count)
            }
        }
    }

    /// Opens an independent `ore_eyes_*` handle for `modelPath`.
    public static func openEyesEngine(at modelPath: LipReadingPolicy.LocalModelPath) throws -> EyesEngine {
        try EyesEngine(modelPath: modelPath)
    }

    /// Whether post-hoc Voice Lock filtering should run for the currently
    /// loaded model (`ore_speaker_use_post_filter`). Returns `false` when no
    /// model is loaded, Voice Lock is disabled, or the model supports native
    /// `TS-FastConformer` conditioning.
    public func usePostFilter(voiceLockEnabled: Bool) -> Bool {
        guard let engine else { return false }
        return ore_speaker_use_post_filter(engine.model, voiceLockEnabled ? 1 : 0) != 0
    }

    /// The kernel set the engine will use for the next run: "metal" on Apple
    /// silicon Macs and foreground iPhone, "avx2" or "sse" on Intel Macs,
    /// "neon" on background iPhone.
    public var kernels: String? {
        guard let engine else { return nil }
        return String(cString: ore_session_kernels(engine.session))
    }

    /// Active CPU thread limit of the open session.
    public var activeThreads: Int? {
        guard let engine else { return nil }
        return Int(ore_session_threads(engine.session))
    }

    /// Runs a short silent pass to compile pipelines and warm mapped weight
    /// pages and relative-position caches before the first real dictation.
    public func warmUpInference() async throws {
        guard engine != nil else { throw ASREngineError.modelsNotLoaded }
        _ = try await transcribe(samples: [Float](repeating: 0, count: Self.requiredSampleRate))
    }

    /// Result of running the model's lightweight neural speech-detection head.
    public struct SpeechProbabilities: Sendable, Equatable {
        /// Per-frame speech probabilities in `0...1`.
        public let probabilities: [Float]
        /// Samples per VAD output frame (1280 = 80 ms at 16 kHz).
        public let frameSamples: Int
        /// Model's calibrated per-frame speech probability threshold (0...1).
        public let threshold: Float

        public init(probabilities: [Float], frameSamples: Int, threshold: Float) {
            self.probabilities = probabilities
            self.frameSamples = frameSamples
            self.threshold = threshold
        }
    }

    /// Runs the model's lightweight neural speech-detection head on mono 16 kHz
    /// samples without waiting for long-form (> 30 s) mode. Returns `nil` when
    /// no model is loaded or the model carries no VAD head.
    public func speechProbabilities(samples: [Float]) async throws -> SpeechProbabilities? {
        try Task.checkCancellation()
        guard let engine else { return nil }
        guard ore_model_has_vad(engine.model) != 0 else { return nil }
        let frameSamples = Int(ore_model_vad_frame_samples(engine.model))
        let threshold = ore_model_vad_threshold(engine.model)
        guard !samples.isEmpty else {
            return SpeechProbabilities(probabilities: [], frameSamples: frameSamples, threshold: threshold)
        }
        guard samples.count <= Int(Int32.max) else {
            throw ASREngineError.unsupportedAudioFormat("buffer too long for VAD")
        }
        let cancellation = Cancellation()
        let outcome: Result<SpeechProbabilities, ASREngineError> = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                engine.queue.async {
                    let result = Self.computeVAD(
                        samples, on: engine, frameSamples: frameSamples, threshold: threshold,
                        cancellation: cancellation
                    )
                    withExtendedLifetime(engine) {}
                    continuation.resume(returning: result)
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
        try Task.checkCancellation()
        return try outcome.get()
    }

    /// Returns `true` when the model's neural VAD head hears speech at or after
    /// `cutSample` in `samples` (which should include preceding speech context
    /// so log-mel normalization has a speech reference). Returns `nil` when no
    /// model is loaded or the model has no VAD head.
    public func hasSpeechAfter(cutSample: Int, in samples: [Float]) async throws -> Bool? {
        guard let vad = try await speechProbabilities(samples: samples) else { return nil }
        guard vad.frameSamples > 0, !vad.probabilities.isEmpty else { return false }
        let firstFrame = max(0, cutSample / vad.frameSamples)
        guard firstFrame < vad.probabilities.count else { return false }
        return vad.probabilities[firstFrame...].contains { $0 >= vad.threshold }
    }

    private static func computeVAD(
        _ samples: [Float],
        on engine: Engine,
        frameSamples: Int,
        threshold: Float,
        cancellation: Cancellation
    ) -> Result<SpeechProbabilities, ASREngineError> {
        guard !cancellation.shouldAbort else { return .failure(.cancelled) }
        let session = engine.session
        ore_session_set_abort(session, { context in
            guard let context else { return 0 }
            return Unmanaged<Cancellation>.fromOpaque(context).takeUnretainedValue().shouldAbort ? 1 : 0
        }, Unmanaged.passUnretained(cancellation).toOpaque())
        defer {
            ore_session_set_abort(session, nil, nil)
            withExtendedLifetime(cancellation) {}
        }

        let step = max(frameSamples, 1)
        var capacity = max(1, (samples.count / step) + 4)
        var buffer = [Float](repeating: 0, count: capacity)
        var count: Int32 = 0
        var status = ore_session_vad_probs(
            session, samples, Int32(samples.count), &buffer, Int32(capacity), &count
        )
        if status == ORE_OK, Int(count) > capacity {
            capacity = Int(count)
            buffer = [Float](repeating: 0, count: capacity)
            status = ore_session_vad_probs(
                session, samples, Int32(samples.count), &buffer, Int32(capacity), &count
            )
        }
        switch status {
        case ORE_OK:
            return .success(SpeechProbabilities(
                probabilities: Array(buffer.prefix(max(0, Int(count)))),
                frameSamples: frameSamples,
                threshold: threshold
            ))
        case ORE_ERR_ABORTED:
            return .failure(.cancelled)
        case ORE_ERR_MEMORY:
            return .failure(.inferenceFailed("not enough memory for VAD", code: Int(status.rawValue)))
        default:
            return .failure(.inferenceFailed("VAD check failed", code: Int(status.rawValue)))
        }
    }

    /// Forced-aligns `text` against the encoder frames of the last
    /// single-clip recognition covering `[startMs, endMs]`, returning the
    /// average acoustic log-likelihood per frame (`<= 0`, higher is better),
    /// or `nil` when unavailable. Synchronous, for the text pipeline's
    /// callbacks off the main thread right after a single-clip decode.
    public nonisolated func scoreSpanSynchronously(
        _ text: String,
        startMs: Int64,
        endMs: Int64
    ) -> Float? {
        guard let engine = control.currentEngine() else { return nil }
        return engine.queue.sync {
            let score = Self.scoreSpanOnQueue(text, startMs: startMs, endMs: endMs, on: engine)
            withExtendedLifetime(engine) {}
            return score
        }
    }

    private static func scoreSpanOnQueue(
        _ text: String,
        startMs: Int64,
        endMs: Int64,
        on engine: Engine
    ) -> Float? {
        guard engine.lastRun != nil, !text.isEmpty, startMs >= 0, endMs >= startMs else { return nil }
        var score: Float = 0
        let status = text.withCString { cText in
            ore_score_span(engine.session, cText, startMs, endMs, &score)
        }
        guard status == ORE_OK, score.isFinite else { return nil }
        return score
    }

    // MARK: - Transducer inner steps for audiovisual lattice joining

    /// Immutable per-model transducer geometry and cached `LipJoin.AcousticIndex`
    /// built once per loaded model via `ore_model_joint_info` and `ore_model_piece_info`.
    fileprivate final class JointMetadata: Sendable {
        let stateCount: Int
        let jointHidden: Int
        let jointOut: Int
        let tokenCount: Int
        let blankToken: Int
        let durations: [Int]
        let pieces: [LipJoin.Piece]
        let pieceIndex: LipJoin.AcousticIndex

        private struct IndexSource: LipJoin.AcousticScoring {
            let pieces: [LipJoin.Piece]
            let blankToken: Int
            let durations: [Int]
            var tokenCount: Int { pieces.count }
            func piece(_ id: Int) -> LipJoin.Piece { pieces[id] }
            func step(state: Int?, lastToken: Int?) -> (state: Int, prediction: Int) { (0, 0) }
            func joint(frameIndex: Int, predictions: [Int]) -> [[Double]] { [] }
            func text(for tokenIDs: [Int]) -> String { "" }
        }

        init?(model: OpaquePointer) {
            var info = ore_joint_info()
            guard ore_model_joint_info(model, &info) == ORE_OK else { return nil }
            let layers = Int(info.pred_layers)
            let hidden = Int(info.pred_hidden)
            let jh = Int(info.joint_hidden)
            let jn = Int(info.joint_n)
            let nt = Int(info.n_tokens)
            let blank = Int(info.blank_id)
            let nd = Int(info.n_durations)
            guard layers > 0, hidden > 0, jh > 0, nt > 0, nd > 0, nd <= 16,
                  jn == nt + nd, blank >= 0, blank < nt else {
                return nil
            }
            let durs: [Int] = withUnsafePointer(to: info.durations) { ptr in
                ptr.withMemoryRebound(to: Int32.self, capacity: 16) { buf in
                    (0..<nd).map { Int(buf[$0]) }
                }
            }
            var loadedPieces: [LipJoin.Piece] = []
            loadedPieces.reserveCapacity(nt)
            for id in 0..<nt {
                var startsWord: Int32 = 0
                var isSpecial: Int32 = 0
                let len = Int(ore_model_piece_info(model, Int32(id), nil, 0, &startsWord, &isSpecial))
                guard len >= 0 else { return nil }
                var buf = [CChar](repeating: 0, count: len + 1)
                let written = buf.withUnsafeMutableBufferPointer { ptr in
                    ore_model_piece_info(model, Int32(id), ptr.baseAddress, ptr.count, &startsWord, &isSpecial)
                }
                guard Int(written) == len else { return nil }
                let raw = buf.withUnsafeBufferPointer { ptr -> String in
                    guard let base = ptr.baseAddress else { return "" }
                    return String(cString: base)
                }
                if isSpecial != 0 {
                    loadedPieces.append(LipJoin.Piece(
                        text: raw.contains("<") ? raw : "<special>",
                        startsWord: false
                    ))
                } else if startsWord != 0 {
                    let trimmed = raw.hasPrefix(" ") ? String(raw.dropFirst()) : raw
                    loadedPieces.append(LipJoin.Piece(text: trimmed, startsWord: true))
                } else {
                    loadedPieces.append(LipJoin.Piece(text: raw, startsWord: false))
                }
            }
            self.stateCount = 2 * layers * hidden
            self.jointHidden = jh
            self.jointOut = jn
            self.tokenCount = nt
            self.blankToken = blank
            self.durations = durs
            self.pieces = loadedPieces
            self.pieceIndex = LipJoin.AcousticIndex(
                ear: IndexSource(pieces: loadedPieces, blankToken: blank, durations: durs)
            )
        }
    }

    /// The frames of one run, copied out of the engine.
    fileprivate struct HeardFrames: Sendable {
        let projection: [Float]
        let seconds: Double
        let usedVoiceLock: Bool

        /// On `engine.queue`. Nil when another run came in between.
        init?(run: UInt64, on engine: Engine) {
            let session = engine.session
            var info = ore_joint_info()
            let count = Int(ore_session_joint_frames(session))
            guard engine.lastRun == run, count > 0, let frames = ore_session_joint_enc(session),
                  ore_model_joint_info(engine.model, &info) == ORE_OK else { return nil }
            projection = Array(UnsafeBufferPointer(start: frames, count: count * Int(info.joint_hidden)))
            seconds = ore_session_joint_frame_ms(session) / 1000
            usedVoiceLock = ore_session_joint_has_speaker_cond(session) != 0
        }
    }

    /// What the ear heard in one run, for the lips to be joined with.
    ///
    /// It has a copy of that run's frames and a small session of its own; the
    /// engine lets any number of sessions share a model. So joining never waits
    /// for a dictation, no dictation ever waits for joining, and what the
    /// recognizer remembers of its last run stays as it was. Used by one thread
    /// at a time.
    public final class LipJointContext: LipEarJointContext, @unchecked Sendable {
        public typealias State = [Float]
        public typealias Prediction = [Float]

        /// Keeps the model open until `session` is closed.
        private let engine: Engine
        private let session: OpaquePointer
        private let metadata: JointMetadata
        private let encProj: [Float]
        public let frameCount: Int
        public let usedVoiceLock: Bool
        private let shouldAbort: @Sendable () -> Bool

        /// `seconds` nil is the whole clip. A part goes from one edge of a frame
        /// to another, the nearest ones: the times of the words are such edges.
        fileprivate init?(
            engine: Engine, heard: HeardFrames, seconds: Range<Double>?, shouldAbort: @escaping @Sendable () -> Bool
        ) {
            guard !shouldAbort(), heard.seconds > 0, let metadata = engine.jointMetadata() else { return nil }
            let width = metadata.jointHidden
            let count = heard.projection.count / width
            var part = 0..<count
            if let seconds {
                let first = (seconds.lowerBound / heard.seconds).rounded()
                let end = (seconds.upperBound / heard.seconds).rounded()
                guard first >= 0, first < end, first < Double(count) else { return nil }
                part = Int(first)..<Int(min(end, Double(count)))
            }
            guard !part.isEmpty, !shouldAbort(), let session = ore_session_open(engine.model, 1) else { return nil }
            ore_session_set_gpu_enabled(session, 0)
            self.engine = engine
            self.session = session
            self.metadata = metadata
            self.encProj = Array(heard.projection[(part.lowerBound * width)..<(part.upperBound * width)])
            self.frameCount = part.count
            self.usedVoiceLock = heard.usedVoiceLock
            self.shouldAbort = shouldAbort
        }

        deinit { ore_session_close(session) }

        public var tokenCount: Int { metadata.tokenCount }
        public var blankToken: Int { metadata.blankToken }
        public var durations: [Int] { metadata.durations }
        public var pieceIndex: LipJoin.AcousticIndex { metadata.pieceIndex }

        public func piece(_ id: Int) -> LipJoin.Piece {
            guard id >= 0, id < metadata.pieces.count else {
                return LipJoin.Piece(text: "<invalid>", startsWord: false)
            }
            return metadata.pieces[id]
        }

        public func step(state: [Float]?, lastToken: Int?) -> (state: [Float], prediction: [Float]) {
            guard !shouldAbort() else { return ([], []) }
            let hcDim = metadata.stateCount
            let jh = metadata.jointHidden
            if let state, state.count != hcDim {
                return ([], [])
            }
            var nextState = [Float](repeating: 0, count: hcDim)
            var predOut = [Float](repeating: 0, count: jh)
            let token = Int32(lastToken ?? -1)
            let status = if let state {
                ore_session_pred_step(session, state, token, &nextState, &predOut)
            } else {
                ore_session_pred_step(session, nil, token, &nextState, &predOut)
            }
            return status == ORE_OK ? (nextState, predOut) : ([], [])
        }

        public func joint(frameIndex: Int, predictions: [[Float]]) -> [[Double]] {
            guard !shouldAbort(),
                  frameIndex >= 0,
                  frameIndex < frameCount,
                  !predictions.isEmpty else {
                return []
            }
            let jh = metadata.jointHidden
            let jn = metadata.jointOut
            let nPred = predictions.count
            var flatPred: [Float] = []
            flatPred.reserveCapacity(nPred * jh)
            for pred in predictions {
                guard pred.count == jh else { return [] }
                flatPred.append(contentsOf: pred)
            }
            var flatLogits = [Float](repeating: 0, count: nPred * jn)
            let status = encProj.withUnsafeBufferPointer { frames in
                ore_session_joint_eval(
                    session, frames.baseAddress! + frameIndex * jh, flatPred, Int32(nPred), &flatLogits
                )
            }
            guard status == ORE_OK else { return [] }
            var rows: [[Double]] = []
            rows.reserveCapacity(nPred)
            for p in 0..<nPred {
                let start = p * jn
                var row: [Double] = []
                row.reserveCapacity(jn)
                for i in 0..<jn {
                    row.append(Double(flatLogits[start + i]))
                }
                rows.append(row)
            }
            return rows
        }

        /// How likely each sentence is in these frames, as a natural logarithm: as it
        /// is written or in small letters without marks, whichever is likelier. Nil
        /// where the model has no letters for it.
        public func chances(of sentences: [String]) -> [Double?] {
            defer { withExtendedLifetime(engine) {} }
            return sentences.map { sentence in
                Set([sentence, SentenceTeam.plain(sentence)]).compactMap { text -> Double? in
                    var chance: Float = 0
                    guard !shouldAbort(), !text.isEmpty,
                          ore_score_frames(session, encProj, Int32(clamping: frameCount), text, &chance) == ORE_OK
                    else { return nil }
                    return Double(chance)
                }.max()
            }
        }

        public func text(for tokenIDs: [Int]) -> String {
            guard !tokenIDs.isEmpty else { return "" }
            let ids32 = tokenIDs.map { Int32(clamping: $0) }
            defer { withExtendedLifetime(engine) {} }
            let len = Int(ids32.withUnsafeBufferPointer { ptr in
                ore_model_decode_tokens(engine.model, ptr.baseAddress, Int32(ptr.count), nil, 0)
            })
            guard len > 0 else { return "" }
            var buf = [CChar](repeating: 0, count: len + 1)
            let written = ids32.withUnsafeBufferPointer { idPtr in
                buf.withUnsafeMutableBufferPointer { outPtr in
                    ore_model_decode_tokens(
                        engine.model,
                        idPtr.baseAddress,
                        Int32(idPtr.count),
                        outPtr.baseAddress,
                        outPtr.count
                    )
                }
            }
            guard Int(written) == len else { return "" }
            return buf.withUnsafeBufferPointer { ptr in
                guard let base = ptr.baseAddress else { return "" }
                return String(cString: base)
            }
        }
    }

    /// Enables or disables zero-cost-when-off encoder layer tapping (1 or 2 taps)
    /// for personal lip adaptation (`[]` disables with zero cost).
    public nonisolated func setEncoderTapLayersImmediately(_ layers: [Int]) {
        let clamped = Array(layers.prefix(Int(ORE_ENC_TAP_MAX))).map { Int32($0) }
        control.setEncoderTapLayers(clamped)
    }

    #if os(macOS)
    /// Compare two waveforms with no owner, transcript, hints or second model.
    /// A short-lived session leaves the original run's taps, joint projection,
    /// streamed input and shared mel untouched. A newer take gets priority.
    nonisolated func whisperSeparation(strict: Bool) -> WhisperSeparation? {
        guard let engine = control.currentEngine(), engine.hasEncoderHints, engine.hasSpeakerConditioning else { return nil }
        let current: @Sendable () -> Bool = { [weak engine] in
            guard let engine else { return false }
            return engine.control.currentEngine() === engine
        }
        return WhisperSeparation(strict: strict, isCurrent: current) { [weak engine] owner, residual in
            guard let engine, owner.count == residual.count,
                  let pair = await Self.compareAudio([owner, residual], engine: engine) else { return nil }
            return (pair[0], pair[1])
        }
    }

    /// Score the exact mix with a fresh Lock and no visual input. Never reuse
    /// the recognizer's session, decoder, cached projection or pending work.
    nonisolated func mixedMouthCheck(
        allowed: @escaping @MainActor @Sendable () -> Bool
    ) -> MixedMouthCheck? {
        guard let engine = control.currentEngine(), engine.hasEncoderHints, engine.hasSpeakerConditioning else { return nil }
        return MixedMouthCheck(isCurrent: { [weak engine] in
            guard let engine else { return false }
            return engine.control.currentEngine() === engine
        }, allowed: allowed) { [weak engine] mixed, owner in
            guard let engine, let features = await Self.compareAudio([mixed], voice: owner, engine: engine)
            else { return nil }
            return features.first
        }
    }

    private nonisolated static func compareAudio(
        _ inputs: [[Float]], voice: LeadingEarSource.Voice? = nil, engine: Engine
    ) async -> [EncoderTapFrames]? {
        guard !Task.isCancelled, inputs.allSatisfy({ !$0.isEmpty && $0.count <= 30 * 16_000 }),
              engine.control.mayCompareIdleAudio(engine),
              !ProcessInfo.processInfo.isLowPowerModeEnabled,
              [.nominal, .fair].contains(ProcessInfo.processInfo.thermalState) else { return nil }
        let stop = Cancellation { !engine.control.mayCompareIdleAudio(engine) }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { reply in
                engine.queue.async {
                    reply.resume(returning: encodeComparison(inputs, voice: voice, engine: engine, stop: stop))
                }
            }
        } onCancel: { stop.cancel() }
    }

    private nonisolated static func encodeComparison(
        _ inputs: [[Float]], voice: LeadingEarSource.Voice?, engine: Engine, stop: Cancellation
    ) -> [EncoderTapFrames]? {
        guard !stop.shouldAbort, let session = ore_session_open(engine.model, 2) else { return nil }
        defer {
            ore_session_set_abort(session, nil, nil)
            ore_session_close(session)
            withExtendedLifetime((engine, stop)) {}
        }
        ore_session_set_abort(session, { pointer in
            guard let pointer else { return 1 }
            return Unmanaged<Cancellation>.fromOpaque(pointer).takeUnretainedValue().shouldAbort ? 1 : 0
        }, Unmanaged.passUnretained(stop).toOpaque())
        if let voice {
            let n = voice.lock.count / 4
            guard inputs.count == 1, n > 0, n * 4 == voice.lock.count,
                  abs(n - (inputs[0].count + 639) / 1_280) <= 1,
                  voice.mark.count == 256, voice.mark.allSatisfy(\.isFinite),
                  voice.mark.reduce(0.0, { $0 + Double($1) * Double($1) }) > 1e-12,
                  voice.lock.allSatisfy(\.isFinite),
                  ore_session_set_speaker_cond(session, voice.mark, voice.lock, Int32(n)) == Int32(ORE_OK.rawValue)
            else { return nil }
        }
        var layer = Int32(ORE_ENC_TAP_FINAL)
        guard ore_session_set_enc_taps(session, &layer, 1) == ORE_OK else { return nil }
        func frames(_ samples: [Float]) -> EncoderTapFrames? {
            guard !stop.shouldAbort,
                  ore_session_encode_only(session, samples, Int32(samples.count)) == ORE_OK,
                  !stop.shouldAbort else { return nil }
            var count: Int32 = 0, dim: Int32 = 0
            guard let data = ore_session_enc_tap_at(session, 0, &count, &dim), count > 0, dim == 1024,
                  abs(Int(count) - (samples.count + 639) / 1_280) <= 1 else { return nil }
            let copy = Array(UnsafeBufferPointer(start: data, count: Int(count) * 1_024))
            return EncoderTapFrames(frames: copy, frameCount: Int(count), dim: 1_024)
        }
        var output: [EncoderTapFrames] = []
        for input in inputs {
            guard let result = frames(input), !stop.shouldAbort else { return nil }
            output.append(result)
        }
        return output
    }
    #endif

    /// Copies the 1 or 2 tapped `[frameCount][dim]` encoder tensors from `run`
    /// off the recognizer's session without running the encoder a second time.
    /// Returns `nil` if tapping is off, another run happened, or the run was
    /// stretched/multi-segment.
    public nonisolated func encoderTapFrames(run: UInt64) async -> [EncoderTapFrames]? {
        guard let engine = control.currentEngine() else { return nil }
        return await withCheckedContinuation { continuation in
            engine.queue.async {
                defer { withExtendedLifetime(engine) {} }
                guard engine.lastRun == run else {
                    continuation.resume(returning: nil)
                    return
                }
                let nTaps = Int(ore_session_enc_tap_count(engine.session)) - (engine.extraTap ? 1 : 0)
                guard nTaps > 0 else {
                    continuation.resume(returning: nil)
                    return
                }
                var results: [EncoderTapFrames] = []
                results.reserveCapacity(nTaps)
                for ti in 0..<nTaps {
                    var framesCount: Int32 = 0
                    var dim: Int32 = 0
                    guard let ptr = ore_session_enc_tap_at(engine.session, Int32(ti), &framesCount, &dim),
                          framesCount > 0, dim > 0 else {
                        continuation.resume(returning: nil)
                        return
                    }
                    let count = Int(framesCount) * Int(dim)
                    let copy = Array(UnsafeBufferPointer(start: ptr, count: count))
                    results.append(EncoderTapFrames(
                        frames: copy,
                        frameCount: Int(framesCount),
                        dim: Int(dim)
                    ))
                }
                continuation.resume(returning: results)
            }
        }
    }

    /// What the ear heard in run `run`, or in a part of it, `seconds` from the
    /// beginning of the clip. Nil when that wasn't the engine's last run.
    ///
    /// All it asks of the queue that dictation runs on is one copy of the
    /// frames, less than a megabyte for the longest take that lips are read in.
    public nonisolated func lipJointContext(
        run: UInt64,
        seconds: Range<Double>?,
        shouldAbort: @escaping @Sendable () -> Bool
    ) async -> LipJointContext? {
        guard let engine = control.currentEngine() else { return nil }
        return await withCheckedContinuation { continuation in
            engine.queue.async {
                let heard = shouldAbort() ? nil : HeardFrames(run: run, on: engine)
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: heard.flatMap {
                        LipJointContext(engine: engine, heard: $0, seconds: seconds, shouldAbort: shouldAbort)
                    })
                }
            }
        }
    }

    // MARK: - Recognition

    public func transcribe(samples: [Float]) async throws -> ASRResult {
        try await transcribe(samples: samples, timestamps: false)
    }

    public func transcribe(samples: [Float], timestamps: Bool) async throws -> ASRResult {
        try await transcribe(samples: samples, timestamps: timestamps, speakerConditioning: nil)
    }

    public func transcribe(
        samples: [Float],
        timestamps: Bool,
        speakerConditioning: SpeakerConditioning?
    ) async throws -> ASRResult {
        try await transcribe(
            samples: samples,
            timestamps: timestamps,
            speakerConditioning: speakerConditioning,
            encoderHints: nil
        )
    }

    public func transcribe(
        samples: [Float],
        timestamps: Bool,
        speakerConditioning: SpeakerConditioning?,
        encoderHints: EncoderHints?
    ) async throws -> ASRResult {
        try Task.checkCancellation()
        guard !samples.isEmpty else {
            throw ASREngineError.unsupportedAudioFormat("empty buffer")
        }
        let results = try await run(
            [samples],
            timestamps: timestamps,
            speakerConditioning: speakerConditioning,
            encoderHints: encoderHints,
            cancellation: Cancellation()
        )
        try Task.checkCancellation()
        return try results[0].get()
    }

    /// The clips of a batch are recognized one after another. On a processor
    /// that costs nothing: one clip already uses every thread.
    public func transcribe(
        batch: [[Float]],
        timestamps: Bool = false,
        shouldYield: @escaping @Sendable () -> Bool = { false }
    ) async throws -> [Result<ASRResult, ASREngineError>] {
        try await transcribe(
            batch: batch,
            timestamps: timestamps,
            speakerConditioning: nil,
            shouldYield: shouldYield
        )
    }

    /// `marks` false leaves out the pass that adds commas and full stops to
    /// spontaneous speech. It is told to the engine before every run, so a
    /// take never inherits what a look asked for. With `certainty` the timed
    /// words say how sure the engine was of them. `isDictation` false is for
    /// a file, see `listeningAgain`.
    public func transcribe(
        batch: [[Float]],
        timestamps: Bool = false,
        speakerConditioning: SpeakerConditioning?,
        marks: Bool = true,
        certainty: Bool = false,
        isDictation: Bool = true,
        shouldYield: @escaping @Sendable () -> Bool = { false }
    ) async throws -> [Result<ASRResult, ASREngineError>] {
        try await transcribe(
            batch: batch,
            timestamps: timestamps,
            speakerConditioning: speakerConditioning,
            marks: marks,
            certainty: certainty,
            isDictation: isDictation,
            encoderHints: nil,
            shouldYield: shouldYield
        )
    }

    public func transcribe(
        batch: [[Float]],
        timestamps: Bool = false,
        speakerConditioning: SpeakerConditioning?,
        marks: Bool = true,
        certainty: Bool = false,
        isDictation: Bool = true,
        encoderHints: EncoderHints?,
        shouldYield: @escaping @Sendable () -> Bool = { false }
    ) async throws -> [Result<ASRResult, ASREngineError>] {
        try Task.checkCancellation()
        guard !batch.isEmpty, batch.count <= 8,
              batch.allSatisfy({ !$0.isEmpty && $0.count <= Int(Int32.max) }) else {
            throw ASREngineError.unsupportedAudioFormat("expected 1–8 nonempty audio buffers")
        }
        let results = try await run(
            batch,
            timestamps: timestamps,
            speakerConditioning: speakerConditioning,
            marks: marks,
            certainty: certainty,
            isDictation: isDictation,
            encoderHints: encoderHints,
            cancellation: Cancellation(shouldYield: shouldYield)
        )
        try Task.checkCancellation()
        return results
    }

    private func run(
        _ clips: [[Float]],
        timestamps: Bool,
        speakerConditioning: SpeakerConditioning?,
        marks: Bool = true,
        certainty: Bool = false,
        isDictation: Bool = true,
        encoderHints: EncoderHints? = nil,
        cancellation: Cancellation
    ) async throws -> [Result<ASRResult, ASREngineError>] {
        guard let engine else { throw ASREngineError.modelsNotLoaded }
        let vocabulary = vocabulary
        let taught = taught
        let cut = RecognitionCut.current
        let effectiveHints = encoderHints ?? RecognitionHints.current
        let firstListen = isDictation ? FirstListen.current : nil
        let languages = Self.usesPersonLanguages ? languages : []
        let started = ContinuousClock.now
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                engine.queue.async {
                    let results = Self.recognize(
                        clips, on: engine, vocabulary: vocabulary, languages: languages, timestamps: timestamps,
                        taught: taught, cut: cut,
                        speakerConditioning: speakerConditioning, encoderHints: effectiveHints,
                        marks: marks, certainty: certainty,
                        isDictation: isDictation, firstListen: firstListen, cancellation: cancellation, queuedAt: started
                    )
                    // Held to here: the pointers carry no ownership, and
                    // `unload()` must not free the session under a run.
                    withExtendedLifetime(engine) {}
                    continuation.resume(returning: results)
                }
            }
        } onCancel: {
            cancellation.cancel()
            // Do not cancel the English/Russian helper's pre-encode when an
            // Eyes hinted second reading is aborted or dropped as late.
            if certainty && effectiveHints == nil { OreTeamBridge.shared.cancelPreWork() }
        }
    }

    private static func clearHintsOnQueue(engine: Engine) {
        if engine.appliedHints != .none {
            _ = ore_session_set_hints(engine.session, nil, 0, 0)
            engine.appliedHints = .none
            engine.hintStats.clearCalls += 1
            engine.hintStats.lastStepOffset = 0
        }
    }

    /// Applies `encoderHints` onto `engine.session` on `engine.queue`.
    /// - When the model has no `.orhint` sidecar or hints are absent/all-zero:
    ///   zero work and zero allocation (clears only if a previous run left hints).
    /// - When a contiguous take keeps the same `(takeID, revision)`: uses
    ///   `ore_session_append_hints` for newly added steps and
    ///   `ore_session_set_hints_offset` for zero-copy piece offsets.
    /// - Dimension mismatches or non-finite values fail closed to no-hints so
    ///   dictation never fails because of bad hints.
    private static func applyHintsOnQueue(_ hints: EncoderHints?, on engine: Engine) {
        guard engine.hasEncoderHints,
              let hints,
              hints.hasNonZeroValues,
              hints.dimension == engine.encoderHintDimension,
              hints.totalStepCount > 0,
              hints.values.count == hints.totalStepCount * hints.dimension else {
            clearHintsOnQueue(engine: engine)
            return
        }

        let session = engine.session
        let totalSteps = hints.totalStepCount
        let dim = hints.dimension

        if !hints.isEphemeral,
           let takeID = hints.takeID,
           case let .cached(cachedTake, cachedRev, cachedSteps, cachedDim) = engine.appliedHints,
           cachedTake == takeID,
           cachedRev == hints.revision,
           cachedDim == dim,
           totalSteps >= cachedSteps {
            if totalSteps > cachedSteps {
                let added = totalSteps - cachedSteps
                let startIndex = cachedSteps * dim
                let rc: ore_status = hints.values.withUnsafeBufferPointer { buf in
                    guard let base = buf.baseAddress else { return ORE_ERR_INVALID }
                    return ore_session_append_hints(session, base.advanced(by: startIndex), Int32(added), Int32(dim))
                }
                guard rc == ORE_OK else {
                    clearHintsOnQueue(engine: engine)
                    return
                }
                engine.hintStats.appendCalls += 1
                engine.appliedHints = .cached(
                    takeID: takeID,
                    revision: hints.revision,
                    steps: totalSteps,
                    dimension: dim
                )
            }
            ore_session_set_hints_offset(session, Int32(clamping: hints.stepOffset))
            engine.hintStats.offsetCalls += 1
            engine.hintStats.lastStepOffset = hints.stepOffset
            return
        }

        let rc: ore_status = hints.values.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return ORE_ERR_INVALID }
            return ore_session_set_hints(session, base, Int32(totalSteps), Int32(dim))
        }
        guard rc == ORE_OK else {
            clearHintsOnQueue(engine: engine)
            return
        }
        engine.hintStats.setCalls += 1
        ore_session_set_hints_offset(session, Int32(clamping: hints.stepOffset))
        engine.hintStats.offsetCalls += 1
        engine.hintStats.lastStepOffset = hints.stepOffset
        if !hints.isEphemeral, let takeID = hints.takeID {
            engine.appliedHints = .cached(
                takeID: takeID,
                revision: hints.revision,
                steps: totalSteps,
                dimension: dim
            )
        } else {
            engine.appliedHints = .ephemeral
        }
    }

    /// One whole run-and-read per clip, on the engine's thread. Results are
    /// copied before the next run, which clears them.
    private static func recognize(
        _ clips: [[Float]], on engine: Engine, vocabulary: [String], languages: [String], timestamps: Bool,
        taught: [TaughtForm], cut: RecognitionCut,
        speakerConditioning: SpeakerConditioning?, encoderHints: EncoderHints?,
        marks: Bool, certainty: Bool, isDictation: Bool, firstListen: FirstListen?,
        cancellation: Cancellation, queuedAt: ContinuousClock.Instant
    ) -> [Result<ASRResult, ASREngineError>] {
        // A look that was called off on its way here leaves the session as the
        // take left it: its last encoder frames may still be asked for.
        guard !cancellation.shouldAbort else {
            clearHintsOnQueue(engine: engine)
            return clips.map { _ in .failure(.cancelled) }
        }
        engine.control.setInRecognition(true)
        defer { engine.control.setInRecognition(false) }
        let session = engine.session
        engine.lastRun = nil
        ore_session_set_marks(session, marks ? 1 : 0)
        // Words that are still being said change with every look, so nothing is
        // crossed out of them and nothing is heard twice.
        ore_session_set_crossing_out(session, marks ? 1 : 0)
        ore_session_set_listening_again(session, Self.listeningAgain(marks: marks, isDictation: isDictation))
        // Always reset speaker conditioning on exit so an owner voiceprint
        // never leaks into a subsequent unconditioned dictation (even on
        // error or cancellation).
        _ = ore_session_set_speaker_cond(session, nil, nil, 0)
        var keepCachedHints = false
        defer {
            _ = ore_session_set_speaker_cond(session, nil, nil, 0)
            if !keepCachedHints {
                clearHintsOnQueue(engine: engine)
            }
        }

        // Apply optional 80 ms encoder hints independently of Voice Lock: both
        // work together (`apply_speaker_cond` runs before `apply_hints_*` in
        // every encoder layer), and a model without `.orhint` skips hints entirely.
        applyHintsOnQueue(encoderHints, on: engine)

        var appliedSpeakerCond = false
        if engine.hasSpeakerConditioning, let cond = speakerConditioning {
            let setRc: Int32 = cond.ownerEmbedding.withUnsafeBufferPointer { emb in
                guard let embBase = emb.baseAddress else { return Int32(ORE_ERR_INVALID.rawValue) }
                if cond.steps > 0, !cond.fddt.isEmpty {
                    return cond.fddt.withUnsafeBufferPointer { fddtBuf in
                        ore_session_set_speaker_cond(
                            session,
                            embBase,
                            fddtBuf.baseAddress,
                            Int32(cond.steps)
                        )
                    }
                } else {
                    return ore_session_set_speaker_cond(session, embBase, nil, 0)
                }
            }
            if setRc == Int32(ORE_OK.rawValue) {
                appliedSpeakerCond = true
            } else {
                _ = ore_session_set_speaker_cond(session, nil, nil, 0)
            }
        }

        if engine.appliedVocabulary != vocabulary {
            let copies = vocabulary.map { strdup($0) }
            defer { copies.forEach { free($0) } }
            let pointers: [UnsafePointer<CChar>?] = copies.map { UnsafePointer($0) }
            guard ore_session_set_vocabulary(session, pointers, Int32(pointers.count)) == ORE_OK else {
                return clips.map { _ in .failure(.inferenceFailed("not enough memory for the taught words")) }
            }
            engine.appliedVocabulary = vocabulary
        }

        if engine.appliedTaught != taught {
            let copies = taught.map { strdup($0.text) }
            defer { copies.forEach { free($0) } }
            let forms = zip(copies, taught).map { copy, form in
                ore_taught_form(text: UnsafePointer(copy), takes_endings: form.takesEndings ? 1 : 0)
            }
            guard !copies.contains(where: { $0 == nil }), let count = Int32(exactly: forms.count),
                  ore_session_set_taught(session, forms, count) == ORE_OK else {
                return clips.map { _ in .failure(.inferenceFailed("not enough memory for the taught forms")) }
            }
            engine.appliedTaught = taught
        }
        ore_session_set_cut(session, cut.before ? 1 : 0, cut.after ? 1 : 0)

        if engine.appliedLanguages != languages {
            let copies = languages.map { strdup($0) }
            defer { copies.forEach { free($0) } }
            let pointers: [UnsafePointer<CChar>?] = copies.map { UnsafePointer($0) }
            guard ore_session_set_languages(session, pointers, Int32(pointers.count)) == ORE_OK else {
                return clips.map { _ in .failure(.inferenceFailed("not enough memory for the languages")) }
            }
            engine.appliedLanguages = languages
        }

        ore_session_set_abort(session, { context in
            guard let context else { return 0 }
            return Unmanaged<Cancellation>.fromOpaque(context).takeUnretainedValue().shouldAbort ? 1 : 0
        }, Unmanaged.passUnretained(cancellation).toOpaque())
        defer {
            ore_session_set_abort(session, nil, nil)
            withExtendedLifetime(cancellation) {}
        }

        let outcomes: [Result<ASRResult, ASREngineError>] = clips.map { clip in
            guard !cancellation.shouldAbort else { return .failure(.cancelled) }
            // Pass the recorded audio directly without appending digital zeros:
            // `ore` already returns cleanly on clips shorter than three mel
            // frames, while synthetic 0.0 padding pulls per-clip mel
            // normalization down and suppresses short phrases.
            let duration = Double(clip.count) / Double(ParakeetInput.sampleRate)
            // Only split encode/decode and share normalized mel when a second
            // recognizer is actually open for this single-clip dictation. With
            // no second model, Voice 5.1 takes the plain `ore_run` path with
            // zero extra allocations or threads.
            let useTeamPipeline = clips.count == 1
                && marks
                && certainty
                && isDictation
                && encoderHints == nil
                && clip.count <= 30 * ParakeetInput.sampleRate
                && OreTeamBridge.shared.hasActiveSecond()
            let sharesMel = useTeamPipeline && firstListen?.isSameSound != false
            let tap = engine.guardTap(
                clips.count == 1 && appliedSpeakerCond && encoderHints == nil && firstListen?.lockedFrames != nil
            )
            func copyLockedFrames() {
                guard let tap, let keep = firstListen?.lockedFrames else { return }
                var count: Int32 = 0, dim: Int32 = 0
                guard let data = ore_session_enc_tap_at(session, tap, &count, &dim), count > 0, dim == 1024 else { return }
                keep(EncoderTapFrames(
                    frames: Array(UnsafeBufferPointer(start: data, count: Int(count) * Int(dim))),
                    frameCount: Int(count), dim: Int(dim)
                ))
            }
            if !sharesMel && encoderHints == nil {
                OreTeamBridge.shared.clearSharedMel()
            }

            let runStarted = ContinuousClock.now
            func result() -> ASRResult {
                let elapsed = runStarted.duration(to: .now).seconds
                var timings = ore_timings()
                ore_last_timings(session, &timings)
                return ASRResult(
                    text: String(cString: ore_text(session)).trimmingCharacters(in: .whitespacesAndNewlines),
                    words: timestamps ? words(of: session, duration: duration, certainty: certainty) : [],
                    audioDuration: duration,
                    processingDuration: elapsed,
                    engineDispatchDuration: max(0, queuedAt.duration(to: .now).seconds - elapsed),
                    melDuration: timings.mel_ms / 1000.0,
                    encodeDuration: timings.encode_ms / 1000.0,
                    decodeDuration: timings.decode_ms / 1000.0,
                    usedSpeakerConditioning: appliedSpeakerCond,
                    engineRun: engine.lastRun
                )
            }
            let box = clips.count == 1 ? firstListen.map { FirstListenBox($0, result: result) } : nil
            if let box {
                ore_session_set_enough(session, { text, user in
                    guard let user else { return 0 }
                    let box = Unmanaged<FirstListenBox>.fromOpaque(user).takeUnretainedValue()
                    if text != nil { box.asked.heard(box.result()) }
                    return box.asked.isEnough() ? 1 : 0
                }, Unmanaged.passUnretained(box).toOpaque())
            }
            defer {
                ore_session_set_enough(session, nil, nil)
                withExtendedLifetime(box) {}
            }
            let status: ore_status
            if useTeamPipeline {
                let encStatus = ore_session_encode_only(session, clip, Int32(clip.count))
                if encStatus == ORE_OK {
                    var nMels: Int32 = 0
                    var nFrames: Int32 = 0
                    var nMelSamples: Int32 = 0
                    let melPtr = sharesMel ? ore_session_last_mel(session, &nMels, &nFrames, &nMelSamples) : nil
                    if !sharesMel {
                        firstListen?.hasLooked()
                    } else if let melPtr, nMels == 128, nFrames >= 3, nMelSamples == Int32(clip.count) {
                        let melCopy = Array(UnsafeBufferPointer(start: melPtr, count: Int(nMels) * Int(nFrames)))
                        let fp = OreAudioFingerprint(samples: clip)
                        OreTeamBridge.shared.startPreWork(
                            mel: melCopy,
                            nMels: nMels,
                            nFrames: nFrames,
                            samples: clip,
                            fingerprint: fp,
                            speakerConditioning: speakerConditioning
                        )
                    } else {
                        OreTeamBridge.shared.clearSharedMel()
                    }
                    // Now, while they are of the whole clip: a decode that misses
                    // words may encode a part of it again.
                    copyLockedFrames()
                    let decStatus = ore_session_decode_loaded(session)
                    if decStatus == ORE_OK {
                        let firstMs = runStarted.duration(to: .now).seconds * 1000.0
                        let againStatus = ore_session_listen_again_loaded(session, clip, Int32(clip.count), firstMs)
                        if againStatus != ORE_OK { OreTeamBridge.shared.cancelPreWork() }
                        status = againStatus
                    } else {
                        OreTeamBridge.shared.cancelPreWork()
                        status = decStatus
                    }
                } else {
                    OreTeamBridge.shared.clearSharedMel()
                    status = encStatus
                }
            } else {
                status = ore_run(session, clip, Int32(clip.count))
            }
            switch status {
            case ORE_OK:
                break
            case ORE_ERR_ABORTED:
                return .failure(.cancelled)
            case ORE_ERR_MEMORY:
                return .failure(.inferenceFailed("not enough memory", code: Int(status.rawValue)))
            default:
                return .failure(.inferenceFailed("the model cannot take this clip", code: Int(status.rawValue)))
            }
            if !useTeamPipeline { copyLockedFrames() }
            engine.lastRun = clips.count == 1 ? engine.control.nextRun() : nil
            return .success(result())
        }
        // Keep take-scoped non-ephemeral hints cached on `session` only when the
        // run succeeded without cancellation so subsequent pieces of the same
        // take reuse or append via `ore_session_set_hints_offset` / `append`.
        if case .cached = engine.appliedHints,
           !cancellation.shouldAbort,
           outcomes.allSatisfy({ if case .success = $0 { return true } else { return false } }) {
            keepCachedHints = true
        }
        return outcomes
    }

    private static func words(of session: OpaquePointer, duration: Double, certainty: Bool) -> [ASRResult.Word] {
        let count = ore_word_count(session)
        let certainties = certainty ? certainties(of: session) : []
        let letters = certainty ? letters(of: session) : []
        return (0..<count).compactMap { index in
            var word = ore_word()
            guard ore_word_at(session, index, &word) != 0, let text = word.text else { return nil }
            let start = min(duration, max(0, Double(word.t0_ms) / 1000))
            var heard = ASRResult.Word(text: String(cString: text), start: start,
                                       end: min(duration, max(start, Double(word.t1_ms) / 1000)),
                                       confidence: certainties.count == count ? certainties[Int(index)] : nil)
            if letters.count == count { heard.letters = letters[Int(index)] }
            return heard
        }
    }

    /// For each word the certainty of its pieces with a letter or a number, 0 where it
    /// has none, and when its first and its last piece were written.
    private static func letters(of session: OpaquePointer) -> [ASRResult.Word.Letters] {
        var words: [ASRResult.Word.Letters] = [], least: Double?
        for index in 0..<ore_token_count(session) {
            var token = ore_token()
            guard ore_token_at(session, index, &token) != 0, let text = token.text else { return [] }
            let at = Double(token.t0_ms) / 1000, begins = words.isEmpty || text.pointee == 0x20
            if begins { least = nil }
            if String(cString: text).contains(where: { $0.isLetter || $0.isNumber }) {
                least = min(least ?? 1, Double(token.confidence))
            }
            let first = begins ? at : words.removeLast().first
            words.append(.init(certainty: least ?? 0, first: first, last: at))
        }
        return words
    }

    /// How sure the engine was of each word: as sure as of its least certain
    /// piece. As in the engine, the first piece begins a word, and so does
    /// every piece with a space in front.
    private static func certainties(of session: OpaquePointer) -> [Double] {
        var words: [Double] = []
        for index in 0..<ore_token_count(session) {
            var token = ore_token()
            guard ore_token_at(session, index, &token) != 0, let text = token.text else { return [] }
            // To 6 places, as the rule of `SecondEar` was measured.
            let certainty = (Double(token.confidence) * 1e6).rounded() / 1e6
            if words.isEmpty || text.pointee == 0x20 {
                words.append(certainty)
            } else {
                words[words.count - 1] = min(words[words.count - 1], certainty)
            }
        }
        return words
    }

    /// The engine's abort callback reads only this synchronized state.
    private final class Cancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private let shouldYield: @Sendable () -> Bool

        init(shouldYield: @escaping @Sendable () -> Bool = { false }) {
            self.shouldYield = shouldYield
        }

        var shouldAbort: Bool { lock.withLock { cancelled } || shouldYield() }
        func cancel() { lock.withLock { cancelled = true } }
    }
}

private extension Duration {
    var seconds: Double {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}

// MARK: - Unified LocalASR Team Coordination (internal)

/// Compact bitwise sample fingerprint used to guarantee exact audio identity
/// across incremental mel streaming, shared Voice-to-Scribe mel handoff, and
/// overlapped second-ear pre-encoding. Any gain scaling (such as `QuietTake`)
/// or buffer mismatch triggers a transparent exact fallback.
struct OreAudioFingerprint: Sendable, Equatable {
    struct Check: Sendable, Equatable {
        let index: Int
        let bits: UInt32
    }

    let count: Int
    let checks: [Check]
    private let signature: Int

    private static func signature(of samples: [Float]) -> Int {
        var hash = Hasher()
        samples.withUnsafeBytes { hash.combine(bytes: $0) }
        return hash.finalize()
    }

    init(samples: [Float]) {
        self.count = samples.count
        signature = Self.signature(of: samples)
        var checks: [Check] = []
        checks.reserveCapacity(18)
        guard !samples.isEmpty else {
            self.checks = []
            return
        }
        let fixed = [0, 1, 2, 3, 16, 64, 256, 1024, 4096, 8192, count / 4, count / 2, (3 * count) / 4, count - 1]
        var seen = Set<Int>()
        for idx in fixed where idx >= 0 && idx < count && seen.insert(idx).inserted {
            checks.append(Check(index: idx, bits: samples[idx].bitPattern))
        }
        // Stride-sampled peak and first non-zero sample detect gain scaling
        // even after leading silence in < 5 microseconds.
        var firstNZ = -1
        var peakIdx = -1
        var peakVal: Float = 0
        var i = 0
        while i < count {
            let a = abs(samples[i])
            if firstNZ < 0 && a > 1e-6 { firstNZ = i }
            if a > peakVal {
                peakVal = a
                peakIdx = i
            }
            i += 64
        }
        if firstNZ >= 0, seen.insert(firstNZ).inserted {
            checks.append(Check(index: firstNZ, bits: samples[firstNZ].bitPattern))
        }
        if peakIdx >= 0, seen.insert(peakIdx).inserted {
            checks.append(Check(index: peakIdx, bits: samples[peakIdx].bitPattern))
        }
        self.checks = checks
    }

    func matches(_ samples: [Float]) -> Bool {
        guard samples.count == count, !checks.isEmpty else { return false }
        for check in checks {
            guard samples[check.index].bitPattern == check.bits else { return false }
        }
        return Self.signature(of: samples) == signature
    }
}

/// Coordinates shared Voice-to-Scribe normalized mel and overlapped GPU
/// pre-encoding between `OreAdapter`, `CohereSecondEar` (`OreScribeReader`),
/// and `OreSecondEar` strictly inside `LocalASR`. Zero-cost when no second
/// model is open.
final class OreTeamBridge: @unchecked Sendable {
    enum Kind: Sendable {
        case none
        case scribe
        case ear
    }

    struct SharedMel: Sendable {
        let fingerprint: OreAudioFingerprint
        let nMels: Int32
        let nFrames: Int32
        let mel: [Float]
    }

    struct ScribeEntry: Sendable {
        let isOpen: @Sendable () -> Bool
        let preEncode: @Sendable ([Float], Int32, Int32, Int, OreAudioFingerprint, SpeakerConditioning?) -> Void
        let cancelPreWork: @Sendable () -> Void
    }

    struct EarEntry: Sendable {
        let isOpen: @Sendable () -> Bool
        let preRun: @Sendable ([Float], OreAudioFingerprint, SpeakerConditioning?) -> Void
        let cancelPreWork: @Sendable () -> Void
    }

    static let shared = OreTeamBridge()

    private let lock = NSLock()
    private var scribes: [ObjectIdentifier: ScribeEntry] = [:]
    private var ears: [ObjectIdentifier: EarEntry] = [:]
    private var preferred: Kind = .none
    private var sharedMel: SharedMel?

    private init() {}

    func registerScribe(id: ObjectIdentifier, entry: ScribeEntry) {
        lock.withLock { scribes[id] = entry }
    }

    func unregisterScribe(id: ObjectIdentifier) {
        lock.withLock { _ = scribes.removeValue(forKey: id) }
    }

    func registerEar(id: ObjectIdentifier, entry: EarEntry) {
        lock.withLock { ears[id] = entry }
    }

    func unregisterEar(id: ObjectIdentifier) {
        lock.withLock { _ = ears.removeValue(forKey: id) }
    }

    func notePreferred(_ kind: Kind) {
        lock.withLock { preferred = kind }
    }

    func hasActiveSecond() -> Bool {
        let (scribeEntries, earEntries) = lock.withLock { (Array(scribes.values), Array(ears.values)) }
        if scribeEntries.contains(where: { $0.isOpen() }) { return true }
        if earEntries.contains(where: { $0.isOpen() }) { return true }
        return false
    }

    func startPreWork(
        mel: [Float]?,
        nMels: Int32,
        nFrames: Int32,
        samples: [Float],
        fingerprint: OreAudioFingerprint,
        speakerConditioning: SpeakerConditioning? = nil
    ) {
        let snapshot: (preferred: Kind, scribes: [ScribeEntry], ears: [EarEntry]) = lock.withLock {
            if let mel {
                sharedMel = SharedMel(fingerprint: fingerprint, nMels: nMels, nFrames: nFrames, mel: mel)
            } else {
                sharedMel = nil
            }
            return (preferred, Array(scribes.values), Array(ears.values))
        }
        let openScribe = snapshot.scribes.first(where: { $0.isOpen() })
        let openEar = snapshot.ears.first(where: { $0.isOpen() })
        switch snapshot.preferred {
        case .ear:
            if let openEar {
                openEar.preRun(samples, fingerprint, speakerConditioning)
            } else if let openScribe, let mel {
                openScribe.preEncode(mel, nMels, nFrames, samples.count, fingerprint, speakerConditioning)
            }
        case .scribe, .none:
            if let openScribe, let mel {
                openScribe.preEncode(mel, nMels, nFrames, samples.count, fingerprint, speakerConditioning)
            } else if let openEar {
                openEar.preRun(samples, fingerprint, speakerConditioning)
            }
        }
    }

    func cancelPreWork() {
        let (scribeEntries, earEntries) = lock.withLock { (Array(scribes.values), Array(ears.values)) }
        scribeEntries.forEach { $0.cancelPreWork() }
        earEntries.forEach { $0.cancelPreWork() }
    }

    func clearSharedMel() {
        lock.withLock { sharedMel = nil }
    }

    func matchingSharedMel(for samples: [Float]) -> SharedMel? {
        lock.withLock {
            guard let mel = sharedMel, mel.fingerprint.matches(samples) else { return nil }
            return mel
        }
    }
}
