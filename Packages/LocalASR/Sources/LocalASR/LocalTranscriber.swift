import DictationCore
import Foundation

/// Local speech recognition.
///
/// Keeps the model loaded, recognizes files and knows how to release memory.
///
/// The actor here protects the state, but **not** the order: actors are reentrant,
/// and on each `await` the next call is launched inside. The “one dictation” rule
/// at a time" is held by the state machine `DictationController` at a higher level - it
/// simply doesn't start the second one until the first one is finished. Here's to it
/// can't be relied upon: if someone calls `transcribe` twice, both are parsed
/// will go alternately, and it will be correct, but twice as slow.
public actor LocalTranscriber {
    private let engine: any ASREngineAdapting
    private let reader: AudioFileReader
    private var loadedDirectory: URL?
    /// The in-flight load, if any. Loads are single-flight: the press-time
    /// warm-up and the transcribe path both ask for the engine, and without
    /// coalescing they would start two multi-second model loads — doubling
    /// the memory spike on exactly the machine whose memory pressure caused
    /// the unload in the first place.
    private var loadTask: Task<Void, Error>?
    /// Bumped by every unload. A load that finishes into an older generation
    /// has been overtaken — its weights are released and its caller sees
    /// cancellation instead of a resurrected engine.
    private var generation = 0
    /// Recognition calls in flight. Residency's polite unload refuses while
    /// this is non-zero; only the forced unload (wedge recovery) ignores it.
    private var activeOperations = 0
    private var reportsCertainty = false
    /// A silence inference that materializes Core ML/ANE execution state. It is
    /// single-flight, and a real dictation waits for it instead of competing for
    /// the same compute resources after the key is released.
    private var inferenceWarmupTask: Task<Void, Error>?
    /// Distinguishes successive warm-ups. A cancelled Core ML prediction may
    /// ignore cancellation and finish after unload plus a new prepare; its
    /// owner's defer must not clear the newer task's single-flight marker.
    private var inferenceWarmupEpoch = 0
    /// When the engine last finished running inference.
    private var lastRunEnded: ContinuousClock.Instant?

    /// The recognizer every platform ships with: OpenRamble's own engine in
    /// `engine/` — Metal on Apple silicon Macs and foreground iPhone, AVX2/SSE
    /// on Intel Macs, and NEON CPU on background iPhone (where iOS forbids GPU
    /// work).
    public static func shippingEngine() -> any ASREngineAdapting {
        OreAdapter()
    }

    public init(
        engine: any ASREngineAdapting = LocalTranscriber.shippingEngine(),
        reader: AudioFileReader = AudioFileReader()
    ) {
        self.engine = engine
        self.reader = reader
    }

    public var isPrepared: Bool { loadedDirectory != nil }

    /// Is a recognition or load running right now?
    public var isBusy: Bool { activeOperations > 0 || loadTask != nil }

    /// How long the engine has gone without running inference: `nil` before
    /// its first run, zero while one is running or waiting to.
    ///
    /// The weights are mapped read-only from the model file (`mmap`, zero-copy
    /// Metal buffers on Apple silicon), so macOS never swaps anonymous weight
    /// copies. Under memory pressure macOS can still evict clean file pages
    /// from the page cache, so warming under the voice keeps pages and Metal
    /// pipelines hot before key release.
    public var idleDuration: Duration? {
        guard activeOperations == 0 else { return .zero }
        return lastRunEnded?.duration(to: .now)
    }

    /// Idle longer than this, and a take pages the weights back in while the
    /// person is still speaking. Real logs showed macOS compressing weights and
    /// stalling takes from 41 s idle onward, well before Metal's 3-minute timer.
    public static let idleWarmupThreshold: Duration = .seconds(35)

    /// Whether a take starting now should run the warm-up under the voice.
    public static func shouldWarmUnderVoice(afterIdle idle: Duration?) -> Bool {
        guard let idle else { return false }
        return idle > idleWarmupThreshold
    }

    /// A whole recording owns one residency, including the gaps between chunks.
    /// Forced unload invalidates the generation; no later chunk may use its replacement.
    func withPreparedModel<T: Sendable>(_ operation: @Sendable (Int) async throws -> T) async throws -> T {
        guard loadedDirectory != nil else { throw ASREngineError.modelsNotLoaded }
        activeOperations += 1
        defer { activeOperations -= 1 }
        let expected = generation
        try Task.checkCancellation()
        if let inferenceWarmupTask { try await inferenceWarmupTask.value }
        try Task.checkCancellation()
        guard expected == generation, loadedDirectory != nil else { throw CancellationError() }
        let result = try await operation(expected)
        try Task.checkCancellation()
        guard expected == generation, loadedDirectory != nil else { throw CancellationError() }
        return result
    }

    func transcribeChunk(_ samples: [Float], generation expected: Int,
                         speakerConditioning: SpeakerConditioning? = nil,
                         isDictation: Bool = true,
                         shouldYield: @escaping @Sendable () -> Bool) async throws -> [Result<ASRResult, ASREngineError>] {
        guard generation == expected else { throw CancellationError() }
        return try await transcribe(
            batch: [Self.levelledForFile(samples)],
            timestamps: true,
            speakerConditioning: speakerConditioning,
            isDictation: isDictation,
            shouldYield: shouldYield
        )
    }

    /// What the engine hears of a live dictation take: quiet speech raised;
    /// ordinary speech passes through untouched. Stretches between pauses are
    /// intentionally not levelled — raising a quieter stretch amplifies
    /// background talkers in pauses.
    public static func levelled(_ samples: [Float]) -> [Float] {
        QuietSpeech.raised(samples)
    }

    /// What the engine hears of a long imported file chunk: brings stretches
    /// more than 10 dB apart to one level (multi-speaker recordings / alternating
    /// loudness), then raises quiet speech.
    static func levelledForFile(_ samples: [Float]) -> [Float] {
        QuietSpeech.raised(StretchLevels.levelled(samples))
    }

    public func transcribe(
        batch: [[Float]], timestamps: Bool = false,
        shouldYield: @escaping @Sendable () -> Bool = { false }
    ) async throws -> [Result<ASRResult, ASREngineError>] {
        try await transcribe(
            batch: batch,
            timestamps: timestamps,
            speakerConditioning: nil,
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
        shouldYield: @escaping @Sendable () -> Bool = { false }
    ) async throws -> [Result<ASRResult, ASREngineError>] {
        guard loadedDirectory != nil else { throw ASREngineError.modelsNotLoaded }
        guard let batchEngine = engine as? any BatchASREngineAdapting else {
            throw ASREngineError.inferenceFailed("this engine does not support native batches")
        }
        activeOperations += 1
        defer { activeOperations -= 1 }
        let expectedGeneration = generation
        try Task.checkCancellation()
        if let inferenceWarmupTask { try await inferenceWarmupTask.value }
        try Task.checkCancellation()
        guard generation == expectedGeneration, loadedDirectory != nil else { throw CancellationError() }
        defer { lastRunEnded = .now }
        let result: [Result<ASRResult, ASREngineError>]
        if let directed = engine as? any DirectedASREngineAdapting {
            result = try await directed.transcribe(
                batch: batch,
                timestamps: timestamps,
                speakerConditioning: speakerConditioning,
                marks: marks,
                certainty: certainty,
                isDictation: isDictation,
                shouldYield: shouldYield
            )
        } else {
            result = try await batchEngine.transcribe(batch: batch, timestamps: timestamps, shouldYield: shouldYield)
        }
        try Task.checkCancellation()
        guard generation == expectedGeneration, loadedDirectory != nil else { throw CancellationError() }
        return result
    }

    /// Load the model in advance. Single-flight: concurrent calls ride one
    /// load. The first call after installation compiles the model for the
    /// neuromodule and is noticeably longer than subsequent ones — this
    /// should not happen at the moment the user is waiting for text.
    public func prepare(modelDirectory: URL) async throws {
        if loadedDirectory == modelDirectory { return }

        if let inFlight = loadTask {
            try await inFlight.value
            // The shared task marks completion before finishing, so by the
            // time any rider resumes, the mark is already visible.
            if loadedDirectory == modelDirectory { return }
        }

        let expectedGeneration = generation
        let engine = engine
        // The completion mark is set INSIDE the shared task (which inherits
        // this actor's isolation): riders may resume before the creator, and
        // marking outside the task would let a rider observe "not loaded"
        // and start a second multi-second load.
        let task = Task {
            try await engine.loadModels(from: modelDirectory)
            guard self.generation == expectedGeneration else {
                // Unloaded while loading: the owner has discarded this
                // generation. Release the orphaned weights and report the
                // load as overtaken, not successful.
                await engine.unload()
                throw CancellationError()
            }
            self.loadedDirectory = modelDirectory
        }
        loadTask = task
        defer { loadTask = nil }
        try await task.value
    }

    /// The one thread allowed to wait on a recording file.
    ///
    /// Same rule as the audio teardown and the `fsync`: work that blocks on a
    /// disk gets a thread of its own, never a cooperative-pool one.
    private static let diskQueue = DispatchQueue(
        label: "is.waiwai.dictation.transcriber-disk",
        qos: .userInitiated
    )

    static func onDisk<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            diskQueue.async { continuation.resume(with: Result { try work() }) }
        }
    }

    /// Recognize the recorded file.
    public func transcribe(fileURL: URL) async throws -> ASRResult {
        try await transcribe(fileURL: fileURL, timed: false, speakerConditioning: nil, onProgress: nil)
    }

    /// Recognize the recorded file with optional native `TS-FastConformer`
    /// speaker conditioning.
    public func transcribe(
        fileURL: URL,
        speakerConditioning: SpeakerConditioning?
    ) async throws -> ASRResult {
        try await transcribe(
            fileURL: fileURL,
            timed: false,
            speakerConditioning: speakerConditioning,
            onProgress: nil
        )
    }

    /// Recognize a dictation from its recording: one too long to hold in
    /// memory, or one from History once more. A quiet voice is raised as it
    /// is while a dictation is spoken (`QuietTake`).
    public func transcribe(
        dictationURL: URL,
        speakerConditioning: SpeakerConditioning?
    ) async throws -> ASRResult {
        try await transcribe(
            fileURL: dictationURL,
            timed: false,
            isDictation: true,
            speakerConditioning: speakerConditioning,
            onProgress: nil
        )
    }

    /// Recognize the recorded file and say when each word was spoken. A file
    /// longer than 30 seconds always comes back with its word times; this asks
    /// for them at every length. `speakerConditioning` is the optional native
    /// `TS-FastConformer` conditioning on one voice, and `isDictation` raises
    /// a quiet voice as `transcribe(dictationURL:)` does.
    public func transcribeTimed(
        fileURL: URL,
        isDictation: Bool = false,
        speakerConditioning: SpeakerConditioning? = nil,
        onProgress: (@Sendable (FileTranscriptionProgress) -> Void)? = nil
    ) async throws -> ASRResult {
        try await transcribe(
            fileURL: fileURL,
            timed: true,
            isDictation: isDictation,
            speakerConditioning: speakerConditioning,
            onProgress: onProgress
        )
    }

    private func transcribe(
        fileURL: URL,
        timed: Bool,
        isDictation: Bool = false,
        speakerConditioning: SpeakerConditioning?,
        onProgress: (@Sendable (FileTranscriptionProgress) -> Void)?
    ) async throws -> ASRResult {
        let arrived = ContinuousClock.now
        let supportsTimedChunks = engine is any BatchASREngineAdapting
        let reader = reader
        let quiet = isDictation ? QuietTake() : nil
        do {
            return try await withPreparedModel { generation in
                let decodeStarted = ContinuousClock.now
                let chunks = supportsTimedChunks ? try await FileAudioChunks(url: fileURL) : nil
                if let chunks, chunks.duration > 30 {
                    let transcript = try await FileTranscriber(transcriber: self)
                        .transcribe(
                            chunks: chunks,
                            generation: generation,
                            isDictation: isDictation,
                            speakerConditioning: speakerConditioning,
                            quiet: quiet,
                            onUpdate: onProgress
                        )
                    return Self.result(transcript, since: arrived)
                }
                if let chunks {
                    onProgress?(FileTranscriptionProgress(
                        fraction: 0, audioDuration: chunks.duration, text: "", words: []
                    ))
                }
                var samples: [Float]
                if let chunks {
                    samples = try await chunks.next()?.samples ?? []
                } else {
                    samples = try await reader.samplesOnDiskQueue(from: fileURL)
                }
                if let quiet { samples = quiet.raised(samples) }
                let decoded = Self.seconds(decodeStarted.duration(to: .now))
                let result: ASRResult
                if timed {
                    result = try await self.transcribeTimed(
                        samples: samples,
                        speakerConditioning: speakerConditioning,
                        certainty: false
                    )
                } else if let speakerConditioning {
                    result = try await self.transcribe(
                        samples: samples,
                        speakerConditioning: speakerConditioning
                    )
                } else {
                    result = try await self.transcribe(samples: samples)
                }
                return ASRResult(text: result.text, words: result.words,
                    audioDuration: result.audioDuration, processingDuration: result.processingDuration,
                    engineDispatchDuration: result.engineDispatchDuration,
                    queueingDuration: max(0, Self.seconds(arrived.duration(to: .now))
                        - result.processingDuration - result.engineDispatchDuration),
                    decodingDuration: decoded,
                    melDuration: result.melDuration,
                    encodeDuration: result.encodeDuration,
                    decodeDuration: result.decodeDuration,
                    usedSpeakerConditioning: result.usedSpeakerConditioning)
            }
        } catch let failure as AudioFileReader.Failure {
            throw ASREngineError.unsupportedAudioFormat(String(describing: failure))
        }
    }

    private static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    private static func result(_ transcript: FileTranscript, since start: ContinuousClock.Instant) -> ASRResult {
        ASRResult(text: transcript.text, words: transcript.words, audioDuration: transcript.duration,
            processingDuration: transcript.recognitionSeconds,
            engineDispatchDuration: transcript.dispatchSeconds,
            queueingDuration: max(0, seconds(start.duration(to: .now))
                - transcript.recognitionSeconds - transcript.dispatchSeconds),
            decodingDuration: transcript.decodingSeconds,
            usedSpeakerConditioning: transcript.usedSpeakerConditioning)
    }

    /// Recognize a ready buffer.
    ///
    /// Parakeet does not split long inputs internally. Reuse the file pipeline's
    /// bounded windows and timestamp seams; ordinary short dictations stay direct.
    public func transcribe(samples: [Float]) async throws -> ASRResult {
        try await transcribe(samples: samples, speakerConditioning: nil)
    }

    /// Recognize a ready buffer with optional native `TS-FastConformer`
    /// speaker conditioning.
    public func transcribe(
        samples: [Float],
        speakerConditioning: SpeakerConditioning?
    ) async throws -> ASRResult {
        guard loadedDirectory != nil else { throw ASREngineError.modelsNotLoaded }
        guard !samples.isEmpty else {
            throw ASREngineError.unsupportedAudioFormat("empty recording")
        }
        // Stamped at the door, before any waiting. Everything between here and
        // the engine actor — a queued continuation, a thread the cooperative
        // pool has not handed out, another dictation holding the actor — used
        // to be reported nowhere at all, and that interval is where every
        // stall this app has had actually lived.
        let arrived = ContinuousClock.now

        // Base-only adapters may omit word timestamps entirely. Preserve their
        // original direct contract; the shipping adapter supports timed chunks.
        if samples.count > 30 * 16_000, engine is any BatchASREngineAdapting {
            return try await withPreparedModel { generation in
                let transcript = try await FileTranscriber(transcriber: self)
                    .transcribe(
                        chunks: FileAudioChunks(samples: samples),
                        generation: generation,
                        isDictation: true,
                        speakerConditioning: speakerConditioning
                    )
                return Self.result(transcript, since: arrived)
            }
        }

        // Claim residency before waiting on the shared warm-up. Otherwise the
        // warm-up owner can drop its busy count just before this continuation
        // resumes, leaving a narrow window where polite unload sees an idle
        // engine even though a real dictation is queued for it.
        activeOperations += 1
        defer { activeOperations -= 1 }
        let expectedGeneration = generation
        try Task.checkCancellation()
        if let inferenceWarmupTask {
            try await inferenceWarmupTask.value
            // Waiting on an unstructured task does not consume the waiter's
            // cancellation. Escape/deadline may have abandoned this dictation
            // while the shared warm-up was finishing; never start inference for it.
            try Task.checkCancellation()
        }
        guard generation == expectedGeneration, loadedDirectory != nil else {
            throw CancellationError()
        }
        let queued = arrived.duration(to: .now)
        defer { lastRunEnded = .now }
        let result: ASRResult
        if let speakerConditioning, let ore = engine as? OreAdapter {
            result = try await ore.transcribe(
                samples: Self.levelled(samples),
                timestamps: false,
                speakerConditioning: speakerConditioning
            )
        } else {
            result = try await engine.transcribe(samples: Self.levelled(samples))
        }
        try Task.checkCancellation()
        guard generation == expectedGeneration, loadedDirectory != nil else {
            throw CancellationError()
        }
        return ASRResult(
            text: result.text,
            words: result.words,
            audioDuration: result.audioDuration,
            processingDuration: result.processingDuration,
            engineDispatchDuration: result.engineDispatchDuration,
            queueingDuration: Double(queued.components.seconds)
                + Double(queued.components.attoseconds) / 1e18,
            melDuration: result.melDuration,
            encodeDuration: result.encodeDuration,
            decodeDuration: result.decodeDuration,
            usedSpeakerConditioning: result.usedSpeakerConditioning
        )
    }

    /// Recognize a ready buffer while allowing a higher-priority caller (such as
    /// live dictation preempting a background meeting segment) to interrupt
    /// cooperatively between encoder/decoder steps.
    public func transcribe(
        samples: [Float],
        shouldYield: @escaping @Sendable () -> Bool
    ) async throws -> ASRResult {
        guard loadedDirectory != nil else { throw ASREngineError.modelsNotLoaded }
        guard !samples.isEmpty else {
            throw ASREngineError.unsupportedAudioFormat("empty recording")
        }
        guard samples.count <= 30 * 16_000, engine is any BatchASREngineAdapting else {
            return try await transcribe(samples: samples)
        }
        let arrived = ContinuousClock.now
        let results = try await transcribe(
            batch: [Self.levelled(samples)], timestamps: false, shouldYield: shouldYield
        )
        guard results.count == 1, let result = results.first else {
            throw ASREngineError.inferenceFailed("the engine returned an incomplete result")
        }
        let heard = try result.get()
        let isRoom = try await isRoom(heard, samples: samples, shouldYield: shouldYield)
        return ASRResult(
            text: isRoom ? "" : heard.text,
            words: isRoom ? [] : heard.words,
            audioDuration: heard.audioDuration,
            processingDuration: heard.processingDuration,
            engineDispatchDuration: heard.engineDispatchDuration,
            queueingDuration: max(0, Self.seconds(arrived.duration(to: .now))
                - heard.processingDuration - heard.engineDispatchDuration),
            melDuration: heard.melDuration,
            encodeDuration: heard.encodeDuration,
            decodeDuration: heard.decodeDuration
        )
    }

    /// Whether a quiet room was taken for a sentence. Only a stretch that is
    /// quiet nearly throughout is read once more, for the certainty; asking for
    /// it every time would wake the second recognizer of a dictation.
    private func isRoom(
        _ heard: ASRResult, samples: [Float], shouldYield: @escaping @Sendable () -> Bool
    ) async throws -> Bool {
        guard RoomWords.mayBe(heard.text, of: samples) else { return false }
        let again = try await transcribe(
            batch: [Self.levelled(samples)], timestamps: true, speakerConditioning: nil,
            certainty: true, isDictation: false, shouldYield: shouldYield
        )
        return RoomWords.made(try again.first?.get().words ?? [])
    }

    /// Recognize a ready buffer and say when each word was spoken.
    ///
    /// For a caller that shows words while the person is still speaking and
    /// lets them hear any word again afterwards. `shouldYield` is asked while
    /// the engine works: when it answers true the decode stops and
    /// `ASREngineError.cancelled` is thrown, so a preview never keeps the
    /// take's last decode waiting. An engine without native batches, or a
    /// buffer long enough to be cut into pieces, takes the ordinary path.
    public func transcribeTimed(
        samples: [Float],
        shouldYield: @escaping @Sendable () -> Bool = { false }
    ) async throws -> ASRResult {
        try await transcribeTimed(samples: samples, speakerConditioning: nil, shouldYield: shouldYield)
    }

    /// `marks` false is for a look at a take that is still being spoken: the
    /// commas and full stops the engine adds afterwards would come and go.
    public func transcribeTimed(
        samples: [Float],
        speakerConditioning: SpeakerConditioning?,
        marks: Bool = true,
        shouldYield: @escaping @Sendable () -> Bool = { false }
    ) async throws -> ASRResult {
        try await transcribeTimed(
            samples: samples,
            speakerConditioning: speakerConditioning,
            marks: marks,
            certainty: marks && reportsCertainty,
            shouldYield: shouldYield
        )
    }

    private func transcribeTimed(
        samples: [Float],
        speakerConditioning: SpeakerConditioning?,
        marks: Bool = true,
        certainty: Bool,
        shouldYield: @escaping @Sendable () -> Bool = { false }
    ) async throws -> ASRResult {
        guard loadedDirectory != nil else { throw ASREngineError.modelsNotLoaded }
        guard !samples.isEmpty else {
            throw ASREngineError.unsupportedAudioFormat("empty recording")
        }
        guard samples.count <= 30 * 16_000, engine is any BatchASREngineAdapting else {
            return try await transcribe(samples: samples, speakerConditioning: speakerConditioning)
        }
        let arrived = ContinuousClock.now
        let results = try await transcribe(
            batch: [Self.levelled(samples)],
            timestamps: true,
            speakerConditioning: speakerConditioning,
            marks: marks,
            certainty: certainty,
            shouldYield: shouldYield
        )
        guard results.count == 1, let result = results.first else {
            throw ASREngineError.inferenceFailed("the engine returned an incomplete result")
        }
        let heard = try result.get()
        return ASRResult(
            text: heard.text,
            words: heard.words,
            audioDuration: heard.audioDuration,
            processingDuration: heard.processingDuration,
            engineDispatchDuration: heard.engineDispatchDuration,
            queueingDuration: max(0, Self.seconds(arrived.duration(to: .now))
                - heard.processingDuration - heard.engineDispatchDuration),
            melDuration: heard.melDuration,
            encodeDuration: heard.encodeDuration,
            decodeDuration: heard.decodeDuration,
            usedSpeakerConditioning: heard.usedSpeakerConditioning,
            engineRun: heard.engineRun
        )
    }

    /// Execute representative inference after all optional models have loaded.
    /// Loading Core ML weights alone does not compile/materialize every
    /// prediction path; without this, the first short dictation (or the first
    /// one containing a custom-term candidate) can be seconds slower than the
    /// steady state.
    public func warmUpInference() async throws {
        guard loadedDirectory != nil else { throw ASREngineError.modelsNotLoaded }
        let expectedGeneration = generation
        if let inferenceWarmupTask {
            try await inferenceWarmupTask.value
            guard generation == expectedGeneration, loadedDirectory != nil else {
                throw CancellationError()
            }
            return
        }

        inferenceWarmupEpoch &+= 1
        let warmupEpoch = inferenceWarmupEpoch
        let engine = engine
        let task = Task {
            _ = try await engine.transcribe(samples: [Float](repeating: 0, count: 16_000))
        }
        inferenceWarmupTask = task
        activeOperations += 1
        defer {
            activeOperations -= 1
            lastRunEnded = .now
            if inferenceWarmupEpoch == warmupEpoch {
                inferenceWarmupTask = nil
            }
        }
        try await task.value
        guard generation == expectedGeneration, loadedDirectory != nil else {
            throw CancellationError()
        }
    }

    /// Free up memory under the model — forced.
    ///
    /// Used by wedge recovery and model deletion: it must work even when a
    /// zombie inference will never return. A load in flight is fenced out by
    /// the generation bump; its caller sees cancellation.
    /// Hand the person's taught words to the engine; see `ASREngineAdapting`.
    public func setVocabulary(_ terms: [String]) async {
        await engine.setVocabulary(terms)
    }

    /// Replaces the forms protected during spelling, also on an open model.
    public func setTaught(_ forms: [TaughtForm]) async {
        await engine.setTaught(forms)
    }

    /// Whether the timed words of a finished short take say how sure the
    /// engine was of them, which `SecondEar` needs. A look at a running one,
    /// a file and a take over 30 seconds never do.
    public func setReportsCertainty(_ reports: Bool) {
        reportsCertainty = reports
    }

    /// Tell the engine which languages the person writes in; see `PersonLanguages`.
    public func setLanguages(_ codes: [String]) async {
        await engine.setLanguages(codes)
    }

    /// Lock-safe nonisolated check for whether the currently loaded model
    /// supports native `TS-FastConformer` speaker conditioning.
    public nonisolated var hasSpeakerConditioning: Bool {
        (engine as? OreAdapter)?.hasSpeakerConditioningImmediately ?? false
    }

    /// Lock-safe nonisolated check for whether the currently loaded model
    /// carries an `ORHINT01` encoder hints file. When `false`, Eyes never even
    /// opens the camera.
    public nonisolated var hasEncoderHints: Bool {
        (engine as? OreAdapter)?.hasEncoderHintsImmediately ?? false
    }

    /// Width `D` expected by the loaded model's `ORHINT01` hints file (`0` when absent).
    public nonisolated var encoderHintDimension: Int {
        (engine as? OreAdapter)?.encoderHintDimensionImmediately ?? 0
    }

    /// Validated `.eyes` model file paired with the loaded voice model's `.orhint`
    /// (`nil` when no valid pair exists beside the voice model or in `Models/Eyes`).
    public nonisolated var resolvedEyesModelPath: LipReadingPolicy.LocalModelPath? {
        (engine as? OreAdapter)?.resolvedEyesModelPathImmediately
    }

    /// Opens an independent Eyes encoder handle when the loaded voice model
    /// carries compatible `ORHINT01` hints (`dimension == encoderHintDimension`).
    /// Returns `nil` without opening anything when the voice model has no hints.
    public nonisolated func openEyesEngine(
        at modelPath: LipReadingPolicy.LocalModelPath
    ) -> (any EyesEngineRunning)? {
        guard hasEncoderHints else { return nil }
        let expectedDim = encoderHintDimension
        guard expectedDim > 0,
              let eyes = try? OreAdapter.openEyesEngine(at: modelPath),
              eyes.dimension == expectedDim else {
            return nil
        }
        return eyes
    }

    /// Whether the underlying engine exposes transducer inner steps for
    /// audiovisual lattice joining (`OreAdapter`).
    public nonisolated var isLipJointAvailable: Bool {
        engine is OreAdapter
    }

    /// Configures which 1 or 2 encoder layers the engine retains after a
    /// single-segment run for personal lip learning (`[]` disables with zero cost).
    public nonisolated func setEncoderTapLayers(_ layers: [Int]) {
        (engine as? OreAdapter)?.setEncoderTapLayersImmediately(layers)
    }

    /// Snapshots retained 1 or 2 encoder tap tensors for `run` without a second run.
    public nonisolated func encoderTapFrames(run: UInt64) async -> [EncoderTapFrames]? {
        await (engine as? OreAdapter)?.encoderTapFrames(run: run)
    }

    #if os(macOS)
    /// No loading or warmup. Only an already open voice can participate.
    public nonisolated func whisperSeparation(strict: Bool) -> WhisperSeparation? {
        (engine as? OreAdapter)?.whisperSeparation(strict: strict)
    }

    /// A spoken comparison on the currently active recognizer only.
    public nonisolated func mixedMouthCheck(
        allowed: @escaping @MainActor @Sendable () -> Bool
    ) -> MixedMouthCheck? {
        (engine as? OreAdapter)?.mixedMouthCheck(allowed: allowed)
    }
    #endif

    /// What the engine heard in run `run`, for the lips to be joined with; see
    /// `OreAdapter.lipJointContext`.
    public nonisolated func lipJointContext(
        run: UInt64,
        seconds: Range<Double>?,
        shouldAbort: @escaping @Sendable () -> Bool
    ) async -> OreAdapter.LipJointContext? {
        await (engine as? OreAdapter)?.lipJointContext(run: run, seconds: seconds, shouldAbort: shouldAbort)
    }

    /// Immediately enables or disables GPU acceleration on `OreAdapter`
    /// without waiting for actor admission (used by iOS `willResignActive` /
    /// `didEnterBackground`), or falls back asynchronously for custom engines.
    public nonisolated func setGPUEnabledImmediately(_ enabled: Bool) {
        if let ore = engine as? OreAdapter {
            ore.setGPUEnabledImmediately(enabled)
        } else {
            let engine = engine
            Task { await engine.setGPUEnabled(enabled) }
        }
    }

    /// Fires a tiny non-blocking Metal pulse while a take is listening so the
    /// IOGPU power domain stays awake before key-up.
    public nonisolated func wakeGPUImmediately() {
        if let ore = engine as? OreAdapter {
            ore.wakeGPUImmediately()
        }
    }

    /// Fires a non-blocking Metal compute ramp at key-up so the GPU lifts to
    /// peak P-state concurrently with microphone capture freeze.
    public nonisolated func prewarmGPUImmediately() {
        if let ore = engine as? OreAdapter {
            ore.prewarmGPUImmediately()
        }
    }

    /// For a take that comes too soon after the last one for a warm-up: a Mac that is short
    /// of memory drops the pages of the model's file within seconds, and the take would read
    /// them back after key-up. Returns at once, and costs nothing where they are all there.
    public nonisolated func readAheadImmediately() {
        (engine as? OreAdapter)?.readAheadImmediately()
    }

    /// Feeds ordered 16 kHz mono audio chunks into the engine's incremental mel
    /// stream while the key is held so FFT/mel work finishes before key-up.
    public nonisolated func feedLiveAudioImmediately(_ samples: [Float]) {
        if let ore = engine as? OreAdapter {
            ore.feedLiveAudioImmediately(samples)
        }
    }

    /// Clears pending live audio chunks and resets incremental mel state for a
    /// new take without disturbing the previous take's span scorer.
    public nonisolated func resetLiveAudioImmediately() {
        if let ore = engine as? OreAdapter {
            ore.resetLiveAudioImmediately()
        }
    }

    public func setGPUEnabled(_ enabled: Bool) async {
        await engine.setGPUEnabled(enabled)
    }

    public func setActiveCPUThreads(_ count: Int) async {
        await engine.setActiveCPUThreads(count)
    }

    /// Drains any in-flight GPU work and frees temporary working buffers while
    /// keeping the mapped model open.
    public func trimMemory() async {
        await engine.trimMemory()
    }

    /// Queries the engine's lightweight neural speech-detection head to verify
    /// whether speech occurred at or after `cutSample` in `samples`.
    public func hasSpeechAfter(cutSample: Int, in samples: [Float]) async throws -> Bool? {
        guard loadedDirectory != nil else { return nil }
        return try await engine.hasSpeechAfter(cutSample: cutSample, in: samples)
    }

    /// Synchronous acoustic span scoring for off-main text pipeline callbacks.
    public nonisolated func scoreSpanSynchronously(
        _ text: String,
        startMs: Int64,
        endMs: Int64
    ) -> Float? {
        engine.scoreSpanSynchronously(text, startMs: startMs, endMs: endMs)
    }

    public func unload() async {
        generation += 1
        inferenceWarmupEpoch &+= 1
        inferenceWarmupTask?.cancel()
        inferenceWarmupTask = nil
        resetLiveAudioImmediately()
        await engine.unload()
        loadedDirectory = nil
    }

    /// Free up memory under the model — polite, for residency management.
    ///
    /// Refuses while a load or recognition is in flight: interleaving an
    /// unload with live work on the reentrant engine actor would end in a
    /// nondeterministic state. The owner re-evaluates on completion events.
    @discardableResult
    public func unloadIfIdle() async -> Bool {
        guard !isBusy else { return false }
        await unload()
        return true
    }
}
