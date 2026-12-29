import DictationCore
import Foundation
import LocalASR

/// The recognition lifecycle `AppState` drives.
///
/// Recognition used to run in a separate worker process, reached over a pipe,
/// with generations, exact-PID kills, respawn backoff and a soak suite around
/// it — about 4,300 lines. The isolation it bought was never the problem; the
/// policy attached to it was. A take that ran slowly for an ordinary reason had
/// its worker killed and its loaded model discarded, which made the next take
/// cold and the next failure likelier, and that loop was the instability.
///
/// It now runs in this process, the way the app it is modelled on does. The
/// engine is a 740 MB GGUF on Metal rather than 2.4 GB of Core ML that the OS
/// kept reclaiming, so the process boundary is no longer buying isolation from
/// a memory problem that no longer exists.
///
/// The protocol stays because it is the seam every test drives.
public protocol DictationRecognizing: Sendable {
    var isPrepared: Bool { get async }
    var isBusy: Bool { get async }
    /// How long since the engine last ran inference: `nil` if it never has,
    /// zero while it runs.
    var idleDuration: Duration? { get async }
    /// Causal changes to inference readiness, for owners that can lose it
    /// without being asked. An in-process recognizer never does.
    func readinessChanges() async -> AsyncStream<Bool>
    func prepare(modelDirectory: URL) async throws
    func transcribe(fileURL: URL) async throws -> ASRResult
    func transcribe(samples: [Float]) async throws -> ASRResult
    func transcribe(samples: [Float], shouldYield: @escaping @Sendable () -> Bool) async throws -> ASRResult
    func transcribeTimed(samples: [Float], shouldYield: @escaping @Sendable () -> Bool) async throws -> ASRResult
    func warmUpInference() async throws
    func unload() async
    func unloadIfIdle() async -> Bool
    /// Words the person taught, for a recognizer that can lean toward them.
    func setVocabulary(_ terms: [String]) async
    func setTaught(_ forms: [TaughtForm]) async
    /// Whether timed words say how sure the recognizer was of them.
    func setReportsCertainty(_ reports: Bool) async
    /// The languages the person writes in, for a recognizer that can use them.
    func setLanguages(_ codes: [String]) async
    /// Fires a tiny non-blocking GPU pulse while listening so IOGPU stays awake
    /// during active speech without background activity at rest.
    nonisolated func wakeGPUImmediately()
    /// Fires a non-blocking GPU compute ramp at key-up so peak P-state overlaps
    /// microphone freeze before recognition begins.
    nonisolated func prewarmGPUImmediately()
    /// Brings the model's file back from the disk where the system dropped it.
    nonisolated func readAheadImmediately()
    /// Feeds ordered 16 kHz mono audio chunks into the engine's incremental mel
    /// stream while the key is held so FFT/mel work finishes before key-up.
    nonisolated func feedLiveAudioImmediately(_ samples: [Float])
    /// Resets incremental mel state for a new take without disturbing the
    /// previous take's span scorer.
    nonisolated func resetLiveAudioImmediately()
    /// Lightweight neural VAD check for verifying whether low-energy post-cut
    /// audio after a speculative snapshot contains speech.
    func hasSpeechAfter(cutSample: Int, in samples: [Float]) async throws -> Bool?
    /// Synchronous acoustic span scoring against the last single-clip decode.
    nonisolated func scoreSpanSynchronously(_ text: String, startMs: Int64, endMs: Int64) -> Float?
    /// Whether the currently loaded model carries native `TS-FastConformer`
    /// speaker conditioning weights (FiLM and/or 80 ms FDDT).
    nonisolated var hasSpeakerConditioning: Bool { get }
    /// Whether the currently loaded model carries an `ORHINT01` encoder hints file.
    nonisolated var hasEncoderHints: Bool { get }
    /// Width `D` expected by the model's `ORHINT01` hints file (`0` when absent).
    nonisolated var encoderHintDimension: Int { get }
    /// Validated `.eyes` file paired with the loaded model's `.orhint`, if any.
    nonisolated var resolvedEyesModelPath: LipReadingPolicy.LocalModelPath? { get }
    /// Opens an independent Eyes encoder handle when the loaded model carries
    /// compatible `ORHINT01` hints. Returns `nil` when the model has no hints.
    nonisolated func openEyesEngine(at modelPath: LipReadingPolicy.LocalModelPath) -> (any EyesEngineRunning)?
    /// Configures which 1 or 2 encoder layers are retained after a single-segment
    /// run for personal lip learning (`[]` disables with zero cost).
    nonisolated func setEncoderTapLayers(_ layers: [Int])
    /// Copies retained 1 or 2 encoder tap tensors for `run` without a second run.
    func encoderTapFrames(run: UInt64) async -> [EncoderTapFrames]?
    func transcribe(fileURL: URL, speakerConditioning: SpeakerConditioning?) async throws -> ASRResult
    /// The same for a dictation's own recording, whose quiet voice is raised.
    func transcribe(dictationURL: URL, speakerConditioning: SpeakerConditioning?) async throws -> ASRResult
    func transcribeTimed(
        samples: [Float],
        speakerConditioning: SpeakerConditioning?,
        marks: Bool,
        shouldYield: @escaping @Sendable () -> Bool
    ) async throws -> ASRResult
}

extension DictationRecognizing {
    public func readinessChanges() async -> AsyncStream<Bool> {
        AsyncStream { $0.finish() }
    }

    public var idleDuration: Duration? { get async { nil } }

    public func setVocabulary(_ terms: [String]) async {}
    public func setTaught(_ forms: [TaughtForm]) async {}

    public func setReportsCertainty(_ reports: Bool) async {}
    public func setLanguages(_ codes: [String]) async {}

    public nonisolated func wakeGPUImmediately() {}

    public nonisolated func prewarmGPUImmediately() {}

    public nonisolated func readAheadImmediately() {}

    public nonisolated func feedLiveAudioImmediately(_ samples: [Float]) {}

    public nonisolated func resetLiveAudioImmediately() {}

    public func hasSpeechAfter(cutSample _: Int, in _: [Float]) async throws -> Bool? { nil }

    public nonisolated func scoreSpanSynchronously(
        _ _: String,
        startMs _: Int64,
        endMs _: Int64
    ) -> Float? {
        nil
    }

    public func transcribe(
        samples: [Float],
        shouldYield _: @escaping @Sendable () -> Bool
    ) async throws -> ASRResult {
        try await transcribe(samples: samples)
    }

    public func transcribeTimed(
        samples: [Float],
        shouldYield: @escaping @Sendable () -> Bool
    ) async throws -> ASRResult {
        try await transcribe(samples: samples, shouldYield: shouldYield)
    }

    public func transcribeTimed(samples: [Float]) async throws -> ASRResult {
        try await transcribeTimed(samples: samples, shouldYield: { false })
    }

    public nonisolated var hasSpeakerConditioning: Bool { false }
    public nonisolated var hasEncoderHints: Bool { false }
    public nonisolated var encoderHintDimension: Int { 0 }
    public nonisolated var resolvedEyesModelPath: LipReadingPolicy.LocalModelPath? { nil }
    public nonisolated func openEyesEngine(at _: LipReadingPolicy.LocalModelPath) -> (any EyesEngineRunning)? { nil }
    public nonisolated func setEncoderTapLayers(_ _: [Int]) {}
    public func encoderTapFrames(run _: UInt64) async -> [EncoderTapFrames]? { nil }

    public func transcribe(
        fileURL: URL,
        speakerConditioning _: SpeakerConditioning?
    ) async throws -> ASRResult {
        try await transcribe(fileURL: fileURL)
    }

    public func transcribe(
        dictationURL: URL,
        speakerConditioning: SpeakerConditioning?
    ) async throws -> ASRResult {
        try await transcribe(fileURL: dictationURL, speakerConditioning: speakerConditioning)
    }

    public func transcribeTimed(
        samples: [Float],
        speakerConditioning _: SpeakerConditioning?,
        marks _: Bool,
        shouldYield: @escaping @Sendable () -> Bool
    ) async throws -> ASRResult {
        try await transcribeTimed(samples: samples, shouldYield: shouldYield)
    }
}

extension LocalTranscriber: DictationRecognizing {}
