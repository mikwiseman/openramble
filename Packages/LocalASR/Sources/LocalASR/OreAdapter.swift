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
        private var runs: UInt64 = 0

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
        var appliedTaught: [TaughtForm] = []
        var appliedLanguages: [String] = []
        /// The number of the last run on `queue`, when it decoded a single clip:
        /// only then do `ore_score_span` and the frames kept from that run speak
        /// of that clip. Nil otherwise.
        var lastRun: UInt64?
        private let jointLock = NSLock()
        private var joint: JointMetadata?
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
                engine.lastRun = nil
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
        cancellation: Cancellation
    ) async throws -> [Result<ASRResult, ASREngineError>] {
        guard let engine else { throw ASREngineError.modelsNotLoaded }
        let vocabulary = vocabulary
        let taught = taught
        let cut = RecognitionCut.current
        let languages = Self.usesPersonLanguages ? languages : []
        let started = ContinuousClock.now
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                engine.queue.async {
                    let results = Self.recognize(
                        clips, on: engine, vocabulary: vocabulary, languages: languages, timestamps: timestamps,
                        taught: taught, cut: cut,
                        speakerConditioning: speakerConditioning, marks: marks, certainty: certainty,
                        isDictation: isDictation, cancellation: cancellation, queuedAt: started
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
        taught: [TaughtForm], cut: RecognitionCut,
        speakerConditioning: SpeakerConditioning?, marks: Bool, certainty: Bool, isDictation: Bool,
        cancellation: Cancellation, queuedAt: ContinuousClock.Instant
    ) -> [Result<ASRResult, ASREngineError>] {
        // A look that was called off on its way here leaves the session as the
        // take left it: its last encoder frames may still be asked for.
        guard !cancellation.shouldAbort else { return clips.map { _ in .failure(.cancelled) } }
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
            engine.lastRun = clips.count == 1 ? engine.control.nextRun() : nil
            return .success(ASRResult(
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
