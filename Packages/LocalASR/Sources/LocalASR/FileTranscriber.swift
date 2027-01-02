import DictationCore
import Foundation

public struct FileTranscriptionProgress: Sendable, Equatable {
    /// Progress through the audio file, 0...1.
    public let fraction: Double
    /// Total duration of the audio file, in seconds.
    public let audioDuration: Double
    /// Words recognized so far, joined by spaces (unpolished engine output).
    public let text: String
    /// Timed words recognized so far.
    public let words: [ASRResult.Word]

    public init(fraction: Double, audioDuration: Double, text: String, words: [ASRResult.Word]) {
        self.fraction = fraction
        self.audioDuration = audioDuration
        self.text = text
        self.words = words
    }
}

public struct FileTranscript: Sendable {
    public let text: String
    public let words: [ASRResult.Word]
    public let duration: Double
    public let recognitionSeconds: Double
    let decodingSeconds: Double
    let dispatchSeconds: Double
    let usedSpeakerConditioning: Bool

    init(text: String, words: [ASRResult.Word], duration: Double, recognitionSeconds: Double,
         decodingSeconds: Double = 0, dispatchSeconds: Double = 0,
         usedSpeakerConditioning: Bool = false) {
        self.text = text
        self.words = words
        self.duration = duration
        self.recognitionSeconds = recognitionSeconds
        self.decodingSeconds = decodingSeconds
        self.dispatchSeconds = dispatchSeconds
        self.usedSpeakerConditioning = usedSpeakerConditioning
    }
}

/// One model, one inference at a time, and one fragment prepared ahead.
/// Long files never become one PCM array. Failed inputs do not stop other files.
public struct FileTranscriber: Sendable {
    private let transcriber: LocalTranscriber
    private let priority: DictationPriority?
    private let segmentSeconds: Int

    // Keep each planned import piece within the recognizer's window.
    // A 37 s cap could place a pause just after 30 s, forcing another
    // split inside the engine and losing context around mixed-language terms.
    #if os(macOS)
    static let importSeconds = Int(FilePiecePlanner.wholeSeconds)
    #else
    static let importSeconds = FileAudioChunks.defaultSeconds
    #endif

    public init(transcriber: LocalTranscriber, priority: DictationPriority? = nil,
                segmentSeconds: Int? = nil) {
        let segmentSeconds = segmentSeconds ?? Self.importSeconds
        precondition((15...60).contains(segmentSeconds))
        self.transcriber = transcriber
        self.priority = priority
        self.segmentSeconds = segmentSeconds
    }

    public func transcribe(
        files: [URL],
        progress: @escaping @Sendable (_ file: Int, _ seconds: Double, _ total: Double) -> Void = { _, _, _ in },
        completed: @escaping @Sendable (Int, Result<FileTranscript, Error>) async -> Void
    ) async throws {
        for (index, file) in files.enumerated() {
            try Task.checkCancellation()
            do {
                let result = try await transcribe(file: file) { seconds, total in
                    progress(index, seconds, total)
                }
                try Task.checkCancellation()
                await completed(index, .success(result))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                await completed(index, .failure(error))
            }
        }
    }

    private func transcribe(
        file: URL, progress: @Sendable (Double, Double) -> Void
    ) async throws -> FileTranscript {
        try await transcriber.withPreparedModel { generation in
            let chunks = try await FileAudioChunks(url: file, seconds: segmentSeconds)
            return try await transcribe(
                chunks: chunks, generation: generation, isDictation: false, progress: progress
            )
        }
    }

    /// `isDictation` says whether somebody waits for the words. A file reads
    /// the same however busy the Mac is (`OreAdapter.listeningAgain`).
    func transcribe(chunks: FileAudioChunks, generation: Int, isDictation: Bool,
                    speakerConditioning: SpeakerConditioning? = nil,
                    quiet: QuietTake? = nil,
                    progress: @Sendable (Double, Double) -> Void = { _, _ in },
                    onUpdate: (@Sendable (FileTranscriptionProgress) -> Void)? = nil) async throws -> FileTranscript {
        var joiner = TimedTranscriptJoiner()
        var runningText = ""
        var recognitionSeconds = 0.0
        var dispatchSeconds = 0.0
        var allConditioned = true
        var decodedChunks = 0
        var previous: EmptyPiece.Previous?
        // File transcription never receives Eyes encoder hints (`en75/FOR-APP.md`).
        // A >30 s live dictation (`isDictation == true`) running the Eyes second
        // reading may still carry take-scoped hints sliced per chunk.
        let takeHints = isDictation ? RecognitionHints.current : nil
        onUpdate?(FileTranscriptionProgress(fraction: 0, audioDuration: chunks.duration, text: "", words: []))
        var next = try await chunks.next()
        while let chunk = next {
            try Task.checkCancellation()
            // The CPU prepares only the next fragment while the GPU runs.
            async let following = chunks.next()
            let chunkCond = speakerConditioning?.sliced(startSample: chunk.startFrame, endSample: chunk.endFrame)
            let samples = quiet?.raised(chunk.samples) ?? chunk.samples
            let chunkHints = isDictation
                ? EyesCoverageRule.filter(
                    takeHints?.sliced(startSample: chunk.startFrame, endSample: chunk.endFrame),
                    samples: samples
                )
                : nil
            let cut = RecognitionCut.piece(
                before: chunk.startFrame > 0, after: Double(chunk.endFrame) < chunks.duration * 16_000 - 0.5
            )
            let first = try await RecognitionCut.$current.withValue(cut) {
                try await RecognitionHints.$current.withValue(chunkHints) {
                    try await decode(
                        samples, generation: generation, isDictation: isDictation, speakerConditioning: chunkCond
                    )
                }
            }
            let result = try await EmptyPiece.checked(
                first, samples: samples, at: chunk.startFrame, after: cut.after,
                previous: speakerConditioning == nil ? previous : nil,
                hasSpeechAfter: { try await transcriber.hasSpeechAfter(cutSample: $0, in: $1) }
            ) { audio in
                try await RecognitionHints.$current.withValue(nil) {
                    try await decode(audio, generation: generation, isDictation: isDictation)
                }
            }
            previous = EmptyPiece.Previous(samples, result)
            decodedChunks += 1
            allConditioned = allConditioned && result.usedSpeakerConditioning
            let beforeCount = joiner.words.count
            try joiner.append(result, chunk: chunk, duration: chunks.duration)
            if joiner.words.count > beforeCount {
                let added = joiner.words[beforeCount...].map(\.text).joined(separator: " ")
                if !added.isEmpty {
                    runningText = runningText.isEmpty ? added : runningText + " " + added
                }
            }
            recognitionSeconds += result.processingDuration
            dispatchSeconds += result.engineDispatchDuration
            let position = min(chunks.duration, Double(chunk.endFrame) / 16_000)
            progress(position, chunks.duration)
            let fraction = chunks.duration > 0 ? min(1, position / chunks.duration) : 1
            onUpdate?(FileTranscriptionProgress(
                fraction: fraction,
                audioDuration: chunks.duration,
                text: runningText,
                words: joiner.words
            ))
            next = try await following
        }
        return FileTranscript(text: runningText,
                              words: joiner.words, duration: chunks.duration,
                              recognitionSeconds: recognitionSeconds,
                              decodingSeconds: await chunks.readSeconds,
                              dispatchSeconds: dispatchSeconds,
                              usedSpeakerConditioning: decodedChunks > 0 && allConditioned)
    }

    private func decode(
        _ samples: [Float],
        generation: Int,
        isDictation: Bool,
        speakerConditioning: SpeakerConditioning? = nil
    ) async throws -> ASRResult {
        while true {
            try await priority?.waitForTurn()
            try Task.checkCancellation()
            let results = try await transcriber.transcribeChunk(
                samples,
                generation: generation,
                speakerConditioning: speakerConditioning,
                isDictation: isDictation,
                shouldYield: { (try? priority?.isActive()) ?? false }
            )
            guard results.count == 1, let result = results.first else {
                throw ASREngineError.inferenceFailed("the engine returned an incomplete result")
            }
            switch result {
            case let .success(value): return value
            case .failure(.cancelled): continue // Dictation yielded this fragment; keep its completed prefix.
            case let .failure(error): throw error
            }
        }
    }
}
