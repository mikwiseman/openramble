import DictationCore
import Foundation
import ORE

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

        init(gpuEnabled: Bool) {
            self.gpuEnabled = gpuEnabled
        }

        func attach(_ engine: Engine) {
            lock.withLock {
                self.session = engine.session
                self.activeEngine = engine
                ore_session_set_gpu_enabled(engine.session, gpuEnabled ? 1 : 0)
                if activeCPUThreads > 0 {
                    ore_session_set_active_threads(engine.session, activeCPUThreads)
                }
                ore_session_set_beam_width(engine.session, beamWidth)
                ore_session_set_blank_bias(engine.session, blankBias)
                ore_session_set_token_reward(engine.session, tokenReward)
            }
        }

        func detach(_ session: OpaquePointer) {
            lock.withLock {
                if self.session == session {
                    self.session = nil
                    self.activeEngine = nil
                }
            }
        }

        func currentEngine() -> Engine? {
            lock.withLock { activeEngine }
        }

        func hasSpeakerConditioning() -> Bool {
            lock.withLock { activeEngine?.hasSpeakerConditioning ?? false }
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
    }

    /// Owns the two C pointers and frees them in order: the session before
    /// the model it reads.
    fileprivate final class Engine: @unchecked Sendable {
        let model: OpaquePointer
        let session: OpaquePointer
        let control: SessionControl
        let hasSpeakerConditioning: Bool
        /// One run at a time, on a thread of this engine's own and never on
        /// Swift's cooperative pool, for the reasons `TranscribeCppAdapter`
        /// gives.
        let queue = DispatchQueue(label: "is.waiwai.dictation.ore-run", qos: .userInteractive)
        /// The terms the session was last given. Read and written only on
        /// `queue`.
        var appliedVocabulary: [String] = []
        var appliedLanguages: [String] = []
        /// True only when the last run on `queue` decoded a single clip so
        /// `ore_score_span` and lip-joining cache reuse target that exact clip.
        var lastSingleClip = false
        var lastSingleClipSampleCount = 0
        var lastSingleClipFingerprint: UInt64 = 0
        /// Lazily built once per loaded model for audiovisual lattice joining
        /// (`LipJoin.AcousticIndex`). Read and written only on `queue`.
        var jointMetadata: JointMetadata?
        /// Optional mmap-backed CompactBPELM (`.orlm` v1) attached to `session`.
        /// Mutated only on `queue` and freed after detaching in `deinit`.
        var bpeLM: OpaquePointer?
        /// How often people type a spelling. The session reads it in place.
        private let spelling: UnsafeRawBufferPointer?

        init(model: OpaquePointer, session: OpaquePointer, control: SessionControl) {
            self.model = model
            self.session = session
            self.control = control
            self.hasSpeakerConditioning = ore_model_has_speaker_cond(model) != 0
            self.spelling = OreAdapter.usualSpelling()
            if let spelling { ore_session_set_spelling(session, spelling.baseAddress, spelling.count) }
            control.attach(self)
        }

        func resolvedJointMetadata() -> JointMetadata? {
            if let jointMetadata { return jointMetadata }
            guard let built = JointMetadata(model: model) else { return nil }
            jointMetadata = built
            return built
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
    private var languages: [String] = []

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

    /// Waits for any in-flight run on `engine.queue` to finish, then frees all
    /// temporary CPU/GPU scratch buffers and positional caches while keeping
    /// the mapped model, compiled Metal pipelines, and vocabulary open.
    public func trimMemory() async {
        guard let engine else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            engine.queue.async {
                engine.lastSingleClip = false
                engine.lastSingleClipSampleCount = 0
                engine.lastSingleClipFingerprint = 0
                ore_session_trim(engine.session)
                withExtendedLifetime(engine) {}
                continuation.resume()
            }
        }
    }

    // MARK: - Lifecycle

    /// Load the model from a prepared directory. Idempotent.
    public func loadModels(from directory: URL) async throws {
        if engine != nil, loadedDirectory == directory { return }
        if engine != nil { await unload() }

        let weights = try ParakeetInput.modelFile(in: directory)
        var reason: UnsafePointer<CChar>?
        guard let model = weights.path.withCString({ ore_model_open($0, &reason) }) else {
            throw ASREngineError.modelsUnavailable(reason.map { String(cString: $0) } ?? "the model file could not be opened")
        }
        guard let session = ore_session_open(model, threadCount) else {
            ore_model_close(model)
            throw ASREngineError.modelsUnavailable("not enough memory to start the recognizer")
        }
        engine = Engine(model: model, session: session, control: control)
        loadedDirectory = directory
    }

    /// Give the weights back. The handle's `deinit` does the freeing, in order.
    public func unload() async {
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
        guard engine.lastSingleClip, !text.isEmpty, startMs >= 0, endMs >= startMs else { return nil }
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

    /// Read-only handle over one single-segment encoder projection copied from
    /// `ore_session_joint_enc`, exposing `ore_session_pred_step`,
    /// `ore_session_joint_eval`, and `ore_model_decode_tokens` as `LipEarJointContext`.
    ///
    /// Owns an immutable `[frameCount * jointHidden]` copy of the encoder
    /// projection so a later `ore_run` or `ore_session_trim` never invalidates
    /// memory under an active join, while keeping each predictor/joint step
    /// serialized on `engine.queue` and abortable on timeout or newer take.
    public final class LipJointContext: LipEarJointContext, @unchecked Sendable {
        public typealias State = [Float]
        public typealias Prediction = [Float]

        private let engine: Engine
        private let metadata: JointMetadata
        private let encProj: [Float]
        public let frameCount: Int
        public let usedVoiceLock: Bool
        private let shouldAbort: @Sendable () -> Bool

        fileprivate init(
            engine: Engine,
            metadata: JointMetadata,
            encProj: [Float],
            frameCount: Int,
            usedVoiceLock: Bool,
            shouldAbort: @escaping @Sendable () -> Bool
        ) {
            self.engine = engine
            self.metadata = metadata
            self.encProj = encProj
            self.frameCount = frameCount
            self.usedVoiceLock = usedVoiceLock
            self.shouldAbort = shouldAbort
        }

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
            let tok = Int32(lastToken ?? -1)
            let result: ([Float], [Float])? = engine.queue.sync {
                guard !shouldAbort() else { return nil }
                defer { withExtendedLifetime(engine) {} }
                var nextState = [Float](repeating: 0, count: hcDim)
                var predOut = [Float](repeating: 0, count: jh)
                let status: ore_status = nextState.withUnsafeMutableBufferPointer { nextBuf in
                    predOut.withUnsafeMutableBufferPointer { predBuf in
                        if let state {
                            return state.withUnsafeBufferPointer { prevBuf in
                                ore_session_pred_step(
                                    engine.session,
                                    prevBuf.baseAddress,
                                    tok,
                                    nextBuf.baseAddress,
                                    predBuf.baseAddress
                                )
                            }
                        }
                        return ore_session_pred_step(
                            engine.session,
                            nil,
                            tok,
                            nextBuf.baseAddress,
                            predBuf.baseAddress
                        )
                    }
                }
                guard status == ORE_OK else { return nil }
                return (nextState, predOut)
            }
            return result ?? ([], [])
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
            let predPayload = flatPred
            let frameOffset = frameIndex * jh
            let flatLogits: [Float]? = engine.queue.sync {
                guard !shouldAbort() else { return nil }
                defer { withExtendedLifetime(engine) {} }
                var outLogits = [Float](repeating: 0, count: nPred * jn)
                let status: ore_status = encProj.withUnsafeBufferPointer { encBuf in
                    guard let encBase = encBuf.baseAddress else { return ORE_ERR_INVALID }
                    return predPayload.withUnsafeBufferPointer { predBuf in
                        outLogits.withUnsafeMutableBufferPointer { outBuf in
                            ore_session_joint_eval(
                                engine.session,
                                encBase + frameOffset,
                                predBuf.baseAddress,
                                Int32(nPred),
                                outBuf.baseAddress
                            )
                        }
                    }
                }
                guard status == ORE_OK else { return nil }
                return outLogits
            }
            guard let flatLogits else { return [] }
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

    /// Prepares a `LipJointContext` for one `<= 12 s` audio piece.
    ///
    /// Reuses the cached `ore_session_joint_enc` from the just-completed
    /// single-clip `ore_run` when the samples and Voice Lock state match
    /// exactly (`cacheOnly == true` checks only that fast path without
    /// running `ore_run`). Otherwise runs a fresh single-segment `ore_run`
    /// with `speakerConditioning` when `requireVoiceLock == true`, failing
    /// closed (`nil`) if Voice Lock is requested and cannot be verified via
    /// `ore_session_joint_has_speaker_cond`.
    public func prepareLipJointContext(
        samples: [Float],
        speakerConditioning: SpeakerConditioning?,
        requireVoiceLock: Bool,
        cacheOnly: Bool = false,
        shouldAbort: @escaping @Sendable () -> Bool = { false }
    ) async -> LipJointContext? {
        guard !Task.isCancelled,
              !shouldAbort(),
              let engine,
              !samples.isEmpty,
              samples.count <= Int(Int32.max) else {
            return nil
        }
        if requireVoiceLock && !engine.hasSpeakerConditioning {
            return nil
        }
        let cancellation = Cancellation(shouldYield: shouldAbort)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                engine.queue.async {
                    let context = Self.prepareLipJointOnQueue(
                        samples: samples,
                        on: engine,
                        speakerConditioning: speakerConditioning,
                        requireVoiceLock: requireVoiceLock,
                        cacheOnly: cacheOnly,
                        cancellation: cancellation
                    )
                    withExtendedLifetime(engine) {}
                    continuation.resume(returning: context)
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    private static func prepareLipJointOnQueue(
        samples: [Float],
        on engine: Engine,
        speakerConditioning: SpeakerConditioning?,
        requireVoiceLock: Bool,
        cacheOnly: Bool,
        cancellation: Cancellation
    ) -> LipJointContext? {
        guard !cancellation.shouldAbort else { return nil }
        guard let metadata = engine.resolvedJointMetadata() else { return nil }
        let session = engine.session
        let fingerprint = clipFingerprint(samples)

        // Fast path: reuse the projection already computed by the take's `ore_run`
        // when the exact clip and Voice Lock state match.
        let cachedFrames = Int(ore_session_joint_frames(session))
        let cachedHasCond = ore_session_joint_has_speaker_cond(session) != 0
        if engine.lastSingleClip,
           engine.lastSingleClipSampleCount == samples.count,
           engine.lastSingleClipFingerprint == fingerprint,
           cachedFrames > 0,
           cachedHasCond == requireVoiceLock,
           let projPtr = ore_session_joint_enc(session) {
            let copy = Array(UnsafeBufferPointer(start: projPtr, count: cachedFrames * metadata.jointHidden))
            return LipJointContext(
                engine: engine,
                metadata: metadata,
                encProj: copy,
                frameCount: cachedFrames,
                usedVoiceLock: cachedHasCond,
                shouldAbort: { cancellation.shouldAbort }
            )
        }
        if cacheOnly { return nil }

        // Sub-piece or uncached clip: fail closed if Voice Lock is required without conditioning.
        if requireVoiceLock && speakerConditioning == nil {
            return nil
        }
        guard !cancellation.shouldAbort else { return nil }

        engine.lastSingleClip = false
        engine.lastSingleClipSampleCount = 0
        engine.lastSingleClipFingerprint = 0
        ore_session_set_marks(session, 0)
        ore_session_set_crossing_out(session, 0)
        ore_session_set_listening_again(session, 0)
        _ = ore_session_set_speaker_cond(session, nil, nil, 0)
        defer {
            _ = ore_session_set_speaker_cond(session, nil, nil, 0)
        }

        if requireVoiceLock {
            guard engine.hasSpeakerConditioning, let cond = speakerConditioning else { return nil }
            let setRc: Int32 = cond.ownerEmbedding.withUnsafeBufferPointer { emb in
                guard let embBase = emb.baseAddress else { return Int32(ORE_ERR_INVALID.rawValue) }
                if cond.steps > 0, !cond.fddt.isEmpty {
                    return cond.fddt.withUnsafeBufferPointer { fddtBuf in
                        ore_session_set_speaker_cond(session, embBase, fddtBuf.baseAddress, Int32(cond.steps))
                    }
                }
                return ore_session_set_speaker_cond(session, embBase, nil, 0)
            }
            guard setRc == Int32(ORE_OK.rawValue) else { return nil }
        }

        ore_session_set_abort(session, { context in
            guard let context else { return 0 }
            return Unmanaged<Cancellation>.fromOpaque(context).takeUnretainedValue().shouldAbort ? 1 : 0
        }, Unmanaged.passUnretained(cancellation).toOpaque())
        defer {
            ore_session_set_abort(session, nil, nil)
            withExtendedLifetime(cancellation) {}
        }

        let status = ore_run(session, samples, Int32(samples.count))
        guard status == ORE_OK, !cancellation.shouldAbort else { return nil }

        let frames = Int(ore_session_joint_frames(session))
        let hasCond = ore_session_joint_has_speaker_cond(session) != 0
        guard frames > 0,
              hasCond == requireVoiceLock,
              let projPtr = ore_session_joint_enc(session) else {
            return nil
        }
        let copy = Array(UnsafeBufferPointer(start: projPtr, count: frames * metadata.jointHidden))
        return LipJointContext(
            engine: engine,
            metadata: metadata,
            encProj: copy,
            frameCount: frames,
            usedVoiceLock: hasCond,
            shouldAbort: { cancellation.shouldAbort }
        )
    }

    private static func clipFingerprint(_ samples: [Float]) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        hash ^= UInt64(samples.count)
        hash &*= 1_099_511_628_211
        samples.withUnsafeBufferPointer { buf in
            for sample in buf {
                hash ^= UInt64(sample.bitPattern)
                hash &*= 1_099_511_628_211
            }
        }
        return hash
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
        try Task.checkCancellation()
        guard !samples.isEmpty else {
            throw ASREngineError.unsupportedAudioFormat("empty buffer")
        }
        let results = try await run(
            [samples],
            timestamps: timestamps,
            speakerConditioning: speakerConditioning,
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
    /// words say how sure the engine was of them.
    public func transcribe(
        batch: [[Float]],
        timestamps: Bool = false,
        speakerConditioning: SpeakerConditioning?,
        marks: Bool = true,
        certainty: Bool = false,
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
        cancellation: Cancellation
    ) async throws -> [Result<ASRResult, ASREngineError>] {
        guard let engine else { throw ASREngineError.modelsNotLoaded }
        let vocabulary = vocabulary
        let languages = languages
        let started = ContinuousClock.now
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                engine.queue.async {
                    let results = Self.recognize(
                        clips, on: engine, vocabulary: vocabulary, languages: languages, timestamps: timestamps,
                        speakerConditioning: speakerConditioning, marks: marks,
                        certainty: certainty, cancellation: cancellation, queuedAt: started
                    )
                    // Held to here: the pointers carry no ownership, and
                    // `unload()` must not free the session under a run.
                    withExtendedLifetime(engine) {}
                    continuation.resume(returning: results)
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    /// One whole run-and-read per clip, on the engine's thread. Results are
    /// copied before the next run, which clears them.
    private static func recognize(
        _ clips: [[Float]], on engine: Engine, vocabulary: [String], languages: [String], timestamps: Bool,
        speakerConditioning: SpeakerConditioning?, marks: Bool, certainty: Bool,
        cancellation: Cancellation, queuedAt: ContinuousClock.Instant
    ) -> [Result<ASRResult, ASREngineError>] {
        // A look that was called off on its way here leaves the session as the
        // take left it: its last encoder frames may still be asked for.
        guard !cancellation.shouldAbort else { return clips.map { _ in .failure(.cancelled) } }
        let session = engine.session
        engine.lastSingleClip = false
        engine.lastSingleClipSampleCount = 0
        engine.lastSingleClipFingerprint = 0
        ore_session_set_marks(session, marks ? 1 : 0)
        // Words that are still being said change with every look, so nothing is
        // crossed out of them and nothing is heard twice.
        ore_session_set_crossing_out(session, marks ? 1 : 0)
        ore_session_set_listening_again(session, marks ? Self.listeningAgainMilliseconds : 0)
        // Always reset speaker conditioning on exit so an owner voiceprint
        // never leaks into a subsequent unconditioned dictation (even on
        // error or cancellation).
        _ = ore_session_set_speaker_cond(session, nil, nil, 0)
        defer {
            _ = ore_session_set_speaker_cond(session, nil, nil, 0)
        }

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

        return clips.map { clip in
            guard !cancellation.shouldAbort else { return .failure(.cancelled) }
            // Pass the recorded audio directly without appending digital zeros:
            // `ore` already returns cleanly on clips shorter than three mel
            // frames, while synthetic 0.0 padding pulls per-clip mel
            // normalization down and suppresses short phrases.
            let duration = Double(clip.count) / Double(ParakeetInput.sampleRate)

            let runStarted = ContinuousClock.now
            let status = ore_run(session, clip, Int32(clip.count))
            let elapsed = runStarted.duration(to: .now).seconds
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
            var timings = ore_timings()
            ore_last_timings(session, &timings)
            if clips.count == 1 {
                engine.lastSingleClip = true
                engine.lastSingleClipSampleCount = clip.count
                engine.lastSingleClipFingerprint = clipFingerprint(clip)
            } else {
                engine.lastSingleClip = false
                engine.lastSingleClipSampleCount = 0
                engine.lastSingleClipFingerprint = 0
            }
            return .success(ASRResult(
                text: String(cString: ore_text(session)).trimmingCharacters(in: .whitespacesAndNewlines),
                words: timestamps ? words(of: session, duration: duration, certainty: certainty) : [],
                audioDuration: duration,
                processingDuration: elapsed,
                engineDispatchDuration: max(0, queuedAt.duration(to: .now).seconds - elapsed),
                melDuration: timings.mel_ms / 1000.0,
                encodeDuration: timings.encode_ms / 1000.0,
                decodeDuration: timings.decode_ms / 1000.0,
                usedSpeakerConditioning: appliedSpeakerCond
            ))
        }
    }

    private static func words(of session: OpaquePointer, duration: Double, certainty: Bool) -> [ASRResult.Word] {
        let count = ore_word_count(session)
        let certainties = certainty ? certainties(of: session) : []
        return (0..<count).compactMap { index in
            var word = ore_word()
            guard ore_word_at(session, index, &word) != 0, let text = word.text else { return nil }
            let start = min(duration, max(0, Double(word.t0_ms) / 1000))
            return ASRResult.Word(text: String(cString: text), start: start,
                                  end: min(duration, max(start, Double(word.t1_ms) / 1000)),
                                  confidence: certainties.count == count ? certainties[Int(index)] : nil)
        }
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
