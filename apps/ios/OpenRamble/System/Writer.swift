import DictationCore
import Foundation
import LocalASR
import os

/// Pure iPhone compute policy for `ore` on Apple mobile silicon (2P + 4E cores).
///
/// Metal runs in the foreground (where iOS permits GPU work) and falls back
/// automatically to NEON CPU in the background. When CPU stages run under Low
/// Power Mode or serious/critical thermal pressure, active CPU threads step
/// down to 1 to avoid throttling or battery spikes during long imports.
enum MobileComputePolicy {
    static func cpuThreadLimit(
        lowPowerMode: Bool,
        thermalState: ProcessInfo.ThermalState
    ) -> Int {
        if lowPowerMode { return 1 }
        switch thermalState {
        case .serious, .critical:
            return 1
        case .nominal, .fair:
            return 0
        @unknown default:
            return 0
        }
    }
}

/// The Mac's cleanup, with the person's own words, as one value any task can use.
///
/// The words pass through the same `TextPipeline` the Mac applies before it
/// types: the dictionary, hesitations and stutters removed, spoken corrections
/// honoured, a spoken address written as one, punctuation and capitals
/// settled, a long pause after a sentence made a paragraph. Prose mode, because
/// the words are going into notes and messages, where a paragraph is welcome.
/// "New line" said at the end becomes one; "send it" stays words, because
/// there is nothing here to press Return in.
///
/// Names come out as on the Mac: the built-in Russian spellings of technical
/// words ("сентри" is Sentry), and the built-in list of products and tools,
/// which changes a word only when the words around it are about the same thing.
struct Polish: Sendable, Equatable {
    /// What the person taught, and nothing else.
    let replacements: [DictionaryReplacement]
    let snippets: [VoiceSnippet]
    /// Deterministic zero-LLM tone/casing profile (`.prose` in the app; switchable on the keyboard).
    let toneProfile: ToneProfile
    /// Names the person says, found in the dictations by `OwnNames`.
    var ownNames: [String] = []
    /// The built-in spellings with the person's own after them, which win.
    private let corrections: [DictionaryReplacement]

    init(
        replacements: [DictionaryReplacement] = [],
        snippets: [VoiceSnippet] = [],
        toneProfile: ToneProfile = .prose
    ) {
        self.replacements = replacements
        self.snippets = snippets
        self.toneProfile = toneProfile
        let own = Set(replacements.map { $0.spoken.lowercased() })
        corrections = Self.builtIn.filter { !own.contains($0.spoken.lowercased()) } + replacements
    }

    /// One copy, so two books with the same words are equal.
    private static let builtIn = StarterDictionary.developer

    func callAsFunction(_ heard: String, words: [ASRResult.Word] = []) -> String {
        if toneProfile == .literal {
            return heard
        }
        return TextPipeline(
            replacements: corrections,
            snippets: snippets,
            mode: toneProfile.promptMode,
            context: DictationContext(useBuiltInPack: true, ownNames: ownNames),
            toneProfile: toneProfile
        )
            .run(ParagraphBreaks.mark(heard, words: words))
            .output.text
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The written forms the engine is told about: what the person taught,
    /// each once, without the entries marked as text-only. The Mac's rule.
    var vocabulary: [String] {
        var seen = Set<String>()
        return replacements
            .filter { !$0.noAcousticBoost }
            .map(\.written)
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

/// Turns audio into the words the engine heard.
///
/// The recognizer is the same `LocalTranscriber` the Mac uses, which on the
/// iPhone runs our own engine (`OreAdapter`): Metal GPU in the foreground and
/// NEON CPU in the background where iOS forbids GPU work. Every answer comes
/// with the time of each word, so the page can show which word is being played.
/// Recordings longer than 30 seconds are cut at pauses by the planner the Mac
/// and the server share.
actor Writer {
    struct Words: Sendable, Equatable {
        /// What the person reads.
        let text: String
        /// What the engine heard, word by word, with times.
        let heard: [TimedWord]
        /// Seconds of audio, as the recognizer counted them.
        let audioDuration: TimeInterval
        /// True only when native `TS-FastConformer` in-encoder speaker
        /// conditioning ran across every segment of this recognition.
        let usedSpeakerConditioning: Bool

        init(
            text: String,
            heard: [TimedWord],
            audioDuration: TimeInterval,
            usedSpeakerConditioning: Bool = false
        ) {
            self.text = text
            self.heard = heard
            self.audioDuration = audioDuration
            self.usedSpeakerConditioning = usedSpeakerConditioning
        }
    }

    enum Failure: Error, Equatable {
        case notReady
    }

    private nonisolated let transcriber: LocalTranscriber
    private(set) var isReady = false

    init(transcriber: LocalTranscriber = LocalTranscriber()) {
        self.transcriber = transcriber
    }

    /// Opens the model. The engine maps the file rather than copying it, so
    /// this takes milliseconds once the file is in the system's cache.
    func prepare(modelDirectory: URL) async throws {
        try await transcriber.prepare(modelDirectory: modelDirectory)
        isReady = true
    }

    /// A ready marker can outlive native support for its model. The keyboard
    /// opens the first usable voice without changing the app's files.
    func prepareFirstAvailable(_ directories: [URL]) async throws {
        for directory in directories {
            try Task.checkCancellation()
            do {
                try await prepare(modelDirectory: directory)
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                await unload()
            }
        }
        throw Failure.notReady
    }

    /// Runs one second of silence through the engine so its pages are in
    /// memory before the person stops speaking. Called when a take starts.
    func warmUp() async {
        guard isReady else { return }
        try? await transcriber.warmUpInference()
    }

    func unload() async {
        isReady = false
        await transcriber.unload()
    }

    /// Immediately toggles GPU execution without waiting on an in-flight take,
    /// so iOS `willResignActive` / `didEnterBackground` cuts off Metal before
    /// the next command buffer is submitted.
    nonisolated func setGPUEnabledImmediately(_ enabled: Bool) {
        transcriber.setGPUEnabledImmediately(enabled)
    }

    func setActiveCPUThreads(_ count: Int) async {
        await transcriber.setActiveCPUThreads(count)
    }

    /// Drains any in-flight GPU work and frees temporary CPU/GPU scratch and
    /// positional caches while keeping the mapped model open.
    func trimMemory() async {
        await transcriber.trimMemory()
    }

    /// Only written forms are hints. Spelling also needs the forms that the
    /// dictionary and snippets will look for after recognition.
    func know(_ polish: Polish) async {
        await transcriber.setTaught(TaughtForm.forms(
            for: polish.replacements, snippets: polish.snippets, ownNames: polish.ownNames
        ))
        await transcriber.setVocabulary(polish.vocabulary)
    }

    /// The languages the person writes in. See `PersonLanguages`.
    func expect(_ languages: [String]) async {
        await transcriber.setLanguages(languages)
    }

    /// Opened and shared files can hold anyone's voice. The keyboard retries
    /// a long dictation as a file, still in the person's own languages.
    static func usesPersonLanguages(isDictation: Bool, fromKeyboard: Bool) -> Bool {
        isDictation || fromKeyboard
    }

    /// Lock-safe check for whether the currently loaded model supports native
    /// `TS-FastConformer` speaker conditioning.
    nonisolated var hasSpeakerConditioning: Bool {
        transcriber.hasSpeakerConditioning
    }

    /// One stretch of a take that is still being spoken. Gives way, with
    /// `ASREngineError.cancelled`, as soon as `shouldYield` answers true.
    func hear(
        _ samples: [Float],
        speakerConditioning: SpeakerConditioning? = nil,
        marks: Bool = true,
        shouldYield: @escaping @Sendable () -> Bool
    ) async throws -> ASRResult {
        guard isReady else { throw Failure.notReady }
        return try await transcriber.transcribeTimed(
            samples: samples,
            speakerConditioning: speakerConditioning,
            marks: marks,
            shouldYield: shouldYield
        )
    }

    /// Whether anything is said in `samples` from the sample `after` on, as the
    /// model's own speech detector hears it. `nil` when it has none.
    func hasSpeech(after: Int, in samples: [Float]) async throws -> Bool? {
        guard isReady else { return nil }
        return try await transcriber.hasSpeechAfter(cutSample: after, in: samples)
    }

    /// A whole recording: a file the person opened, a take whose writing was
    /// interrupted, or a take written again. Passing `maxSegmentSeconds` caps
    /// every piece the engine is given, cut at pauses as the file is read
    /// (used by the Share Extension under tight memory headroom).
    /// `isDictation` raises a quiet voice as while a take is spoken.
    func write(
        fileURL: URL,
        isDictation: Bool = false,
        fromKeyboard: Bool = false,
        polish: Polish,
        speakerConditioning: SpeakerConditioning? = nil,
        maxSegmentSeconds: Int? = nil,
        onProgress: (@Sendable (FileTranscriptionProgress) -> Void)? = nil
    ) async throws -> Words {
        guard isReady else { throw Failure.notReady }
        let useLanguages = Self.usesPersonLanguages(isDictation: isDictation, fromKeyboard: fromKeyboard)
        return try await OreAdapter.$usesPersonLanguages.withValue(useLanguages) {
            if let maxSegmentSeconds {
                return try await writeSegmented(
                    fileURL: fileURL,
                    polish: polish,
                    speakerConditioning: speakerConditioning,
                    maxSegmentSeconds: maxSegmentSeconds,
                    onProgress: onProgress
                )
            }
            let heard = try await transcriber.transcribeTimed(
                fileURL: fileURL,
                isDictation: isDictation,
                speakerConditioning: speakerConditioning,
                onProgress: onProgress
            )
            return Words(
                text: polish(heard.text, words: heard.words),
                heard: heard.words.map(TimedWord.init),
                audioDuration: heard.audioDuration,
                usedSpeakerConditioning: heard.usedSpeakerConditioning
            )
        }
    }

    private func writeSegmented(
        fileURL: URL,
        polish: Polish,
        speakerConditioning: SpeakerConditioning?,
        maxSegmentSeconds: Int,
        onProgress: (@Sendable (FileTranscriptionProgress) -> Void)?
    ) async throws -> Words {
        let cappedSeconds = max(8, min(30, maxSegmentSeconds))
        let stream: AudioFileStream
        do {
            stream = try await AudioFileStream(url: fileURL)
        } catch let failure as AudioFileReader.Failure {
            throw ASREngineError.unsupportedAudioFormat(String(describing: failure))
        }
        let totalDuration = stream.duration
        onProgress?(FileTranscriptionProgress(fraction: 0, audioDuration: totalDuration, text: "", words: []))

        var combinedText = ""
        var combinedWords: [ASRResult.Word] = []
        var cutter = PauseCutter(seconds: cappedSeconds)
        var processedFrames = 0
        var allConditioned = true
        var decodedSegments = 0
        var previous: EmptyPiece.Previous?
        var ended = false

        while !ended {
            while cutter.room > 0, !ended {
                try Task.checkCancellation()
                let chunk: [Float]
                do {
                    chunk = try await stream.read(frames: min(16_384, cutter.room))
                } catch let failure as AudioFileReader.Failure {
                    throw ASREngineError.unsupportedAudioFormat(String(describing: failure))
                }
                ended = chunk.isEmpty
                cutter.push(chunk)
                processedFrames += chunk.count
            }

            for piece in cutter.cut(atEnd: ended) {
                try Task.checkCancellation()
                let segmentOffset = Double(piece.start) / AudioFileReader.targetSampleRate
                let segmentConditioning = speakerConditioning?.sliced(
                    startSample: piece.start,
                    endSample: piece.end
                )
                let cancelled = OSAllocatedUnfairLock(initialState: false)
                let cut = RecognitionCut.piece(before: piece.start > 0, after: !ended || piece.end < processedFrames)
                let first = try await withTaskCancellationHandler {
                    try await RecognitionCut.$current.withValue(cut) {
                        try await transcriber.transcribeTimed(
                            samples: piece.samples,
                            speakerConditioning: segmentConditioning,
                            shouldYield: { cancelled.withLock { $0 } }
                        )
                    }
                } onCancel: {
                    cancelled.withLock { $0 = true }
                }
                let result = try await EmptyPiece.checked(
                    first, samples: piece.samples, at: piece.start, after: cut.after,
                    previous: speakerConditioning == nil ? previous : nil, limit: cappedSeconds * 16_000,
                    hasSpeechAfter: { [transcriber] in try await transcriber.hasSpeechAfter(cutSample: $0, in: $1) }
                ) { [transcriber] audio in
                    try await transcriber.transcribeTimed(samples: audio, shouldYield: { Task.isCancelled })
                }
                previous = EmptyPiece.Previous(piece.samples, result)
                decodedSegments += 1
                allConditioned = allConditioned && result.usedSpeakerConditioning

                let trimmed = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    combinedText = combinedText.isEmpty ? trimmed : combinedText + " " + trimmed
                }
                var previousStart = combinedWords.last?.start ?? 0
                for word in result.words {
                    let rawStart = segmentOffset + word.start
                    let clampedStart = totalDuration > 0 ? min(totalDuration, rawStart) : rawStart
                    let start = max(previousStart, clampedStart)
                    let rawEnd = segmentOffset + word.end
                    let clampedEnd = totalDuration > 0 ? min(totalDuration, rawEnd) : rawEnd
                    combinedWords.append(ASRResult.Word(
                        text: word.text,
                        start: start,
                        end: max(start, clampedEnd),
                        confidence: word.confidence
                    ))
                    previousStart = start
                }

                let position = Double(piece.end) / AudioFileReader.targetSampleRate
                let fraction = totalDuration > 0 ? min(1, position / totalDuration) : 1
                onProgress?(FileTranscriptionProgress(
                    fraction: fraction,
                    audioDuration: totalDuration,
                    text: combinedText,
                    words: combinedWords
                ))

                if cappedSeconds <= 8 {
                    await transcriber.trimMemory()
                }
            }
        }

        guard processedFrames > 0 else {
            throw ASREngineError.unsupportedAudioFormat("emptyFile")
        }

        return Words(
            text: polish(combinedText, words: combinedWords),
            heard: combinedWords.map(TimedWord.init),
            audioDuration: max(totalDuration, Double(processedFrames) / AudioFileReader.targetSampleRate),
            usedSpeakerConditioning: decodedSegments > 0 && allConditioned
        )
    }
}

extension TimedWord {
    init(_ word: ASRResult.Word) {
        self.init(text: word.text, start: word.start, end: word.end)
    }
}

/// Cuts a file into pieces the engine has room for, as it is read.
///
/// The share sheet may hold neither a long note nor a long piece of one, so
/// it cannot plan its cuts over the whole file as the app does. It reads a
/// few pieces' worth, lets the same planner (`FilePiecePlanner`) cut that at
/// its quietest moments, and holds the last piece back until it has heard
/// what follows: the end of what was read is not a pause.
struct PauseCutter {
    struct Piece {
        /// The piece's first sample, counted from the start of the file.
        let start: Int
        let samples: [Float]
        var end: Int { start + samples.count }
    }

    /// How many samples it wants before the next cut.
    var room: Int { max(0, window - buffer.count) }

    private let seconds: Int
    private let window: Int
    private var buffer: [Float] = []
    /// Where the buffer begins in the file.
    private var start = 0

    init(seconds: Int) {
        self.seconds = seconds
        window = 3 * seconds * FilePiecePlanner.sampleRate
    }

    mutating func push(_ samples: [Float]) {
        buffer += samples
    }

    /// The pieces that are finished, in order. `atEnd` says no more is coming.
    mutating func cut(atEnd: Bool) -> [Piece] {
        var pieces = FilePiecePlanner.pieces(of: buffer, atMost: seconds)
        let kept: Int
        if atEnd {
            kept = buffer.count
        } else if let last = pieces.last {
            // A piece that ends before the buffer does ends in a pause.
            // One that reaches the end may be in the middle of a word.
            kept = last.upperBound < buffer.count ? last.upperBound : last.lowerBound
            if last.upperBound == buffer.count { pieces.removeLast() }
        } else {
            // Nothing but quiet. A word may be starting at its very end.
            kept = max(0, buffer.count - FilePiecePlanner.sampleRate)
        }
        defer {
            buffer.removeFirst(kept)
            start += kept
        }
        return pieces.map { Piece(start: start + $0.lowerBound, samples: Array(buffer[$0])) }
    }
}
