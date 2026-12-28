import Foundation
@testable import DictationCore

/// Ultra-fast, zero-sleep driver that feeds a `TakeSpec` through the real `DictationController`
/// and captures both inserted text and History callback output.
public enum TakeRunner {
    private static let noOpDisposer = RecordingFileDisposer(
        remove: { _ in },
        exists: { _ in false },
        intentPersistence: { $0 }
    )

    private static let sharedFakeURL = URL(fileURLWithPath: "/tmp/take-fuzzer.wav")

    // MARK: - Lightweight Non-Actor Test Doubles

    private final class FuzzCapture: AudioCapturing, @unchecked Sendable {
        let samples: [Float]
        let duration: TimeInterval
        let segments: [SegmentSpec]
        let consumedSamples: Int

        private let lock = NSLock()
        private var liveSegmentSink: (@Sendable (LiveSegmentEvent) -> Void)?
        private var liveAudioSink: (@Sendable ([Float]) -> Void)?

        init(samples: [Float], duration: TimeInterval, segments: [SegmentSpec]) {
            self.samples = samples
            self.duration = duration
            self.segments = segments
            self.consumedSamples = segments.reduce(0) { $0 + $1.sampleRange.count }
        }

        func setLiveSegmentSink(_ sink: (@Sendable (LiveSegmentEvent) -> Void)?) async {
            lock.withLock { liveSegmentSink = sink }
        }

        func setLiveAudioSink(_ sink: (@Sendable ([Float]) -> Void)?) async {
            lock.withLock { liveAudioSink = sink }
        }

        func startRecording() async throws -> URL {
            let (segSink, audioSink) = lock.withLock { (liveSegmentSink, liveAudioSink) }
            if !segments.isEmpty {
                for seg in segments {
                    let lo = max(0, min(samples.count, seg.sampleRange.lowerBound))
                    let hi = max(lo, min(samples.count, seg.sampleRange.upperBound))
                    if seg.isOverlapped {
                        let decodeStart = max(0, lo - seg.overlapSamples)
                        let slice = Array(samples[decodeStart..<hi])
                        segSink?(.commitOverlapped(
                            samples: slice,
                            baseOffset: lo,
                            coreCount: hi - lo,
                            overlap: lo - decodeStart,
                            endedUnbroken: seg.endedUnbroken
                        ))
                    } else {
                        segSink?(.commit(Array(samples[lo..<hi])))
                    }
                }
            }
            if let audioSink, !segments.isEmpty, !samples.isEmpty {
                audioSink(samples)
            }
            return TakeRunner.sharedFakeURL
        }

        func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
            (TakeRunner.sharedFakeURL, duration)
        }

        func freezeRecording() async throws -> CapturedRecording {
            CapturedRecording(
                url: TakeRunner.sharedFakeURL,
                duration: duration,
                samples: samples,
                consumedSampleCount: consumedSamples
            )
        }

        func takeBufferedSamples() async -> [Float]? { samples }
        func abortRecording() async {}
    }

    private final class FuzzInserter: TextInserting, @unchecked Sendable {
        private let lock = NSLock()
        private var texts: [String] = []

        var insertedTexts: [String] { lock.withLock { texts } }

        func insert(_ text: String, into target: TargetApplication?) async throws {
            lock.withLock { texts.append(text) }
        }

        func pressReturn() async throws {}
        func frontmostApplication() -> TargetApplication? { nil }
    }

    private final class FuzzOverlay: OverlayPresenting, @unchecked Sendable {
        func present(_ state: DictationState, elapsed: TimeInterval) async {}
        func dismiss() async {}
        func presentNotice(_ notice: DictationNotice) async {}
    }

    private final class FuzzSounds: Sounding, @unchecked Sendable {
        func playAttention() async {}
    }

    private final class TraceBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value = TakeTrace()

        func update(_ body: (inout TakeTrace) -> Void) {
            lock.withLock { body(&value) }
        }

        var snapshot: TakeTrace { lock.withLock { value } }
    }

    private final class CounterBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func next() -> Int {
            lock.withLock {
                defer { value += 1 }
                return value
            }
        }
    }

    private final class FuzzCleaner: VoiceCleanerTakeRunning, @unchecked Sendable {
        let script: CleanerScript
        let trace: TraceBox
        let duration: Double
        let hasRefusedRanges: Bool
        let ownerPrefixText: String

        init(script: CleanerScript, duration: Double, hasRefusedRanges: Bool, ownerPrefixText: String, trace: TraceBox) {
            self.script = script
            self.duration = duration
            self.hasRefusedRanges = hasRefusedRanges
            self.ownerPrefixText = ownerPrefixText
            self.trace = trace
        }

        var readsWordlessTakes: Bool { script.readsWordlessTakes }
        var isOwnerValid: Bool { script.isOwnerValid }
        var touchedRecognizer: Bool { script.finishResult != nil || script.lipsResult != nil }

        func hear(_: [Float]) {}
        func cancel() {}

        func hearsOthers(_: [Float]) async -> Bool { script.hearsOthers }

        func mix(_ samples: [Float]) async -> [Float]? {
            script.hearsOthers ? samples : nil
        }

        func finish(plainSamples: [Float], plainResult: ASRResult) async -> CleanedTakeReading? {
            trace.update { $0.cleanerFinishCalls += 1 }
            if RecognitionHints.current != nil, let lips = script.lipsResult {
                return CleanedTakeReading(
                    result: lips.makeResult(duration: duration),
                    cleanedSamples: plainSamples,
                    lips: .init(door: 0.1)
                )
            }
            guard let reply = script.finishResult else { return nil }
            let result: ASRResult
            if hasRefusedRanges && !plainSamples.contains(0.42) {
                // Allowed-prefix reread: cleaner cannot hear the refused stretch that was stripped from plainSamples.
                if reply.timingCoverage == .empty {
                    let text = ownerPrefixText.isEmpty ? "" : reply.text
                    result = ASRResult(
                        text: text, words: [],
                        audioDuration: Double(plainSamples.count) / 16_000.0,
                        processingDuration: 0.001, usedSpeakerConditioning: true
                    )
                } else {
                    let allowedWords = reply.words.filter { $0.end <= Double(plainSamples.count) / 16_000.0 + 0.05 }
                    result = ASRResult(
                        text: allowedWords.map(\.text).joined(separator: " "),
                        words: allowedWords.map(\.asrWord),
                        audioDuration: Double(plainSamples.count) / 16_000.0,
                        processingDuration: 0.001, usedSpeakerConditioning: true
                    )
                }
            } else {
                result = reply.makeResult(duration: duration)
            }
            if !plainResult.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard VoiceCleaning.shouldUseCleaned(
                    summary: .init(voicedSteps: script.voicedSteps, otherVoiceSteps: script.otherVoiceSteps),
                    plainText: plainResult.text,
                    cleanedText: result.text,
                    plainLikeness: script.plainLikeness,
                    cleanedLikeness: script.cleanedLikeness
                ) else { return nil }
            }
            trace.update { $0.cleanerUsed = true }
            return CleanedTakeReading(result: result, cleanedSamples: plainSamples)
        }

        func halfCleaned(_ samples: [Float]) async -> HalfCleanedTake? {
            guard let likeness = script.halfCleanedLikeness, !script.halfCleanedLockRows.isEmpty else { return nil }
            return HalfCleanedTake(
                sound: .init(samples: samples, voice: .init(mark: [1], lock: script.halfCleanedLockRows)),
                likeness: likeness
            )
        }

        func mixVoice(of _: [Float]) async -> LeadingEarSource.Voice? {
            guard !script.mixVoiceLockRows.isEmpty else { return nil }
            return LeadingEarSource.Voice(mark: [1], lock: script.mixVoiceLockRows)
        }

        func likeness(of _: [Float]) async -> Float? {
            script.otherVoiceLikeness
        }
    }

    private struct FuzzMouthGuard: EnglishMouthGuard {
        let border: Float = 0.95
        let answer: Float
        func score(sound: EncoderTapFrames, mouth: [Float], face: [UInt8]) -> Float? {
            sound.frames.first == 5 && mouth.first == 3 && face.count == 25 ? answer : nil
        }
    }

    private struct NoOpCamera: LipCameraCapturing {
        func startCapture(session: DictationSessionID, audioStartTimestamp: Double) async -> (any LipCameraTake)? { nil }
        func cancelAll() {}
    }

    private final class FuzzHintsProvider: TakeEncoderHintsProviding, @unchecked Sendable {
        let sessionID: DictationSessionID
        let faces: Int
        let hasLips: Bool

        init(sessionID: DictationSessionID, faces: Int, hasLips: Bool) {
            self.sessionID = sessionID
            self.faces = faces
            self.hasLips = hasLips
        }

        func hints(for stretch: TakeHintsStretch) async -> EncoderHints? {
            hasLips ? .init(dimension: 1, values: Array(repeating: 1, count: 25), stepCount: 25) : nil
        }

        func learningCapture() async -> EyesLearningCapture? {
            .init(
                cameraUID: nil, halfInputs: [], halfInputDimension: 512, totalSteps: 0, baseStep: 0,
                audioStepShift: 0, stepSeenMask: [], audioStartTime: 0, syncFrames: []
            )
        }

        func englishMouth(final: Bool) async -> EnglishMouth? {
            EnglishMouth(
                session: sessionID,
                eyesSHA256: Data(repeating: 7, count: 32),
                pictures: Array(repeating: 2, count: 50 * 256),
                seen: (0..<50).map { $0 < 2 * faces ? 1 : 0 },
                halfInput: Array(repeating: 3, count: 25 * 512),
                firstStep: 0
            )
        }
    }

    // MARK: - Execute One Take

    @MainActor
    public static func run(
        _ spec: TakeSpec,
        timeoutSeconds: Double = 3.0
    ) async -> TakeExecutionResult {
        let started = ContinuousClock.now
        let truth = spec.truth
        let script = spec.script
        let trace = TraceBox()

        // Build audio buffer from CoW pool (zero large allocations!)
        let samples: [Float]
        if truth.segments.isEmpty {
            if let q = truth.quietPauseRange, q.lowerBound > 0, q.upperBound < truth.totalSamples {
                samples = AudioBufferPool.shared.segmented([
                    (q.lowerBound, script.audioAmplitude),
                    (q.count, 0.0),
                    (truth.totalSamples - q.upperBound, script.audioAmplitude),
                ])
            } else {
                samples = AudioBufferPool.shared.constant(script.audioAmplitude, count: truth.totalSamples)
            }
        } else {
            var pieces: [(count: Int, value: Float)] = []
            var cursor = 0
            for seg in truth.segments {
                if seg.sampleRange.lowerBound > cursor {
                    pieces.append((seg.sampleRange.lowerBound - cursor, script.audioAmplitude))
                }
                pieces.append((seg.sampleRange.count, seg.tagValue))
                cursor = seg.sampleRange.upperBound
            }
            if cursor < truth.totalSamples {
                pieces.append((truth.totalSamples - cursor, 0.12))
            }
            samples = AudioBufferPool.shared.segmented(pieces)
        }

        let capture = FuzzCapture(samples: samples, duration: truth.durationSeconds, segments: truth.segments)
        let inserter = FuzzInserter()
        let v51CallIndex = CounterBox()
        let totalSamples = samples.count
        let segments = truth.segments
        let hasCamera = script.camera != nil

        let controller = DictationController(
            capture: capture,
            transcribe: { _ in throw CancellationError() },
            transcribeSamples: { chunk in
                let call = v51CallIndex.next()
                trace.update { $0.voice51Calls += 1 }

                if hasCamera {
                    FirstListen.current?.lockedFrames?(.init(
                        frames: Array(repeating: 5, count: 25 * 1024), frameCount: 25, dim: 1024
                    ))
                }
                if let prelim = script.preliminaryFirstListen, call == 0 {
                    FirstListen.current?.heard(prelim.makeResult(duration: Double(chunk.count) / 16_000.0))
                }

                let dur = Double(chunk.count) / 16_000.0
                if !segments.isEmpty {
                    // Match committed segment by RecognitionCut.sampleOffset + length, or slice dynamically for overlapped/tail reads!
                    let cut = RecognitionCut.current
                    if cut.after {
                        for (idx, seg) in segments.enumerated() where idx < script.voice51Segments.count {
                            let expectedStart = seg.isOverlapped ? max(0, seg.sampleRange.lowerBound - seg.overlapSamples) : seg.sampleRange.lowerBound
                            if cut.sampleOffset == expectedStart && chunk.count == (seg.sampleRange.upperBound - expectedStart) {
                                return script.voice51Segments[idx].makeResult(duration: dur)
                            }
                        }
                    }
                    // Overlapped unbroken stream tail or couldTear reread: slice take-clock voice51Whole words to [decodeStart..decodeEnd]!
                    if segments.contains(where: \.isOverlapped), !script.voice51Whole.words.isEmpty {
                        let decodeStart = Double(cut.sampleOffset) / 16_000.0
                        let decodeEnd = decodeStart + dur
                        let sliced = script.voice51Whole.words.compactMap { w -> ASRResult.Word? in
                            let mid = (w.start + w.end) / 2
                            guard mid >= decodeStart && mid <= decodeEnd + 0.05 else { return nil }
                            let s = max(0, w.start - decodeStart)
                            let e = max(s + 0.06, w.end - decodeStart)
                            return ASRResult.Word(text: w.text, start: s, end: e, confidence: w.confidence)
                        }
                        return ASRResult(
                            text: sliced.map(\.text).joined(separator: " "),
                            words: sliced,
                            audioDuration: dur,
                            processingDuration: 0.001,
                            usedSpeakerConditioning: script.voice51Whole.usedSpeakerConditioning
                        )
                    }
                    if let tail = script.voice51Tail {
                        return tail.makeResult(duration: dur)
                    }
                }
                if chunk.count < totalSamples, let pause = script.pauseRelisten {
                    trace.update { $0.pauseRelistenCalls += 1 }
                    return pause.makeResult(duration: dur)
                }
                return script.voice51Whole.makeResult(duration: dur)
            },
            readSamples: { _ in samples },
            inserter: inserter,
            overlay: FuzzOverlay(),
            sounds: FuzzSounds(),
            disposer: noOpDisposer,
            pipeline: { _ in
                TextPipeline(
                    replacements: script.taughtDictionary,
                    allowPressReturnCommand: script.allowPressReturn,
                    mode: script.pipelineMode
                )
            }
        )

        controller.streamsUnbrokenTakes = script.streamsUnbroken
        if script.otherVoiceWaits {
            controller.otherVoiceWaits = { true }
        }

        // Voice Lock filter / gate
        switch script.voiceLockFilter {
        case .none:
            break
        case .passThrough:
            controller.filterVoiceLockWords = { _, _ in
                trace.update { $0.voiceLockFilterCalls += 1 }
                return .passThrough(.speakerMatched)
            }
        case .suppressAll:
            controller.filterVoiceLockWords = { words, _ in
                trace.update {
                    $0.voiceLockFilterCalls += 1
                    $0.voiceLockFilterRefusedText = words.map(\.text).joined(separator: " ")
                }
                return .suppressAll(score: 0)
            }
        case let .keepIndices(indices):
            controller.filterVoiceLockWords = { _, _ in
                trace.update { $0.voiceLockFilterCalls += 1 }
                return .keepSubset(keptIndices: indices)
            }
        case .suppressRefusedSegment:
            controller.filterVoiceLockWords = { words, _ in
                trace.update {
                    $0.voiceLockFilterCalls += 1
                    $0.voiceLockFilterRefusedText = words.map(\.text).joined(separator: " ")
                }
                return .suppressAll(score: 0)
            }
        }

        switch script.voiceLockGate {
        case .none: break
        case .keep: controller.evaluateVoiceLock = { _ in .keep(.speakerMatched) }
        case .suppressStranger: controller.evaluateVoiceLock = { _ in .suppressStranger(score: 0) }
        }

        // Whisper direct hook + ordinary retry (sample-aware so SecondReadingDoor's allowedAudio stripping is faithfully tested!)
        let refusedSampleRanges = truth.refusedSampleRanges
        var whisperVoiceListener: LeadingEarSource.Listener? = nil
        if let wh = script.whisper {
            let steps = wh.steps
            let wholeSim = wh.spokenWholeSimilarity
            let refusedStep: WhisperMode.Step? = steps.enumerated().first(where: { pair in
                refusedSampleRanges.contains { $0.contains(pair.offset * 1_280) }
            })?.element
            let allowedStep: WhisperMode.Step? = steps.enumerated().first(where: { pair in
                !refusedSampleRanges.contains { $0.contains(pair.offset * 1_280) }
            })?.element
            let listener: LeadingEarSource.Listener = { sampleChunk in
                trace.update { $0.whisperVoiceCalls += 1 }
                let rows: [WhisperMode.Step]
                if !refusedSampleRanges.isEmpty && !sampleChunk.isEmpty {
                    let stepCount = max(1, (sampleChunk.count + 1_279) / 1_280)
                    var computed: [WhisperMode.Step] = []
                    computed.reserveCapacity(stepCount)
                    for i in 0..<stepCount {
                        let s = sampleChunk[min(i * 1_280, sampleChunk.count - 1)]
                        if s == 0.42 {
                            computed.append(refusedStep ?? steps[min(i, max(0, steps.count - 1))])
                        } else if let a = allowedStep {
                            if a.whisperedLong > 0.3 {
                                computed.append(WhisperMode.Step(
                                    spokenLong: a.spokenLong,
                                    whisperedLong: a.whisperedLong,
                                    loudness: Float(i) / Float(max(1, stepCount)),
                                    isVoiced: a.isVoiced
                                ))
                            } else {
                                computed.append(a)
                            }
                        } else {
                            computed.append(WhisperMode.Step(spokenLong: 0.02, whisperedLong: 0.02, loudness: 0, isVoiced: true))
                        }
                    }
                    rows = computed
                } else {
                    rows = steps
                }
                return LeadingEarSource.Voice(
                    mark: [1],
                    lock: [],
                    whisperSteps: rows,
                    spokenWholeSimilarity: wholeSim
                )
            }
            whisperVoiceListener = listener
            if wh.onControllerDirectly {
                controller.whisperVoice = listener
            }
            if let ord = wh.ordinaryRetry {
                controller.transcribeOrdinarySamples = { chunk in
                    trace.update { $0.ordinaryRetryCalls += 1 }
                    return ord.makeResult(duration: Double(chunk.count) / 16_000.0)
                }
            }
        }

        // Cleaner
        if let cl = script.cleaner {
            let ownerPrefixText = truth.ownerWords.map(\.text).joined(separator: " ")
            let cleanerObj = FuzzCleaner(
                script: cl,
                duration: truth.durationSeconds,
                hasRefusedRanges: !truth.refusedSampleRanges.isEmpty,
                ownerPrefixText: ownerPrefixText,
                trace: trace
            )
            controller.voiceCleaner = { VoiceCleanerSource { cleanerObj } }
        }

        // Camera / Eyes
        if let cam = script.camera {
            controller.encoderHints = {
                var helper = EnglishEyesSource(
                    open: { digest in
                        digest == Data(repeating: 7, count: 32) ? FuzzMouthGuard(answer: cam.guardScore) : nil
                    },
                    read: { _, _, _, _, _ in
                        trace.update { $0.cameraEyesCalls += 1 }
                        return cam.eyesText
                    }
                )
                helper.patience = .seconds(5)
                return EyesTakeSource(
                    config: .init(
                        isSwitchOn: true,
                        isPlatformSupported: true,
                        modelHasEncoderHints: true,
                        modelHintDimension: 256,
                        eyesModelPath: "/test/mouth.eyes",
                        isEyesModelFilePresent: true,
                        keyUpWaitLimit: .seconds(1)
                    ),
                    camera: NoOpCamera(),
                    makeLiveEngine: { nil },
                    customTake: { FuzzHintsProvider(sessionID: $0, faces: cam.faces, hasLips: cam.lipsText != nil) },
                    englishHelper: helper,
                    mouthMatch: { _, _ in cam.mouthMatch }
                )
            }
        }

        // SecondEar (English writer, Russian leading, plain readers, whisperVoice)
        let needsSecondEar = script.englishWriter != nil || script.englishPlain != nil
            || script.russianLeading != nil || script.russianPlain != nil
            || (script.whisper != nil && !(script.whisper?.onControllerDirectly ?? false))
            || script.camera != nil

        if needsSecondEar {
            let ewCallCounter = CounterBox()
            let limitMs = script.secondEarLimitMs ?? 5_000
            controller.secondEar = {
                var readers: [SecondEar.Language: SecondEarSource.Reader] = [:]
                if let ep = script.englishPlain {
                    readers[.english] = { chunk, _ in
                        trace.update { $0.englishPlainCalls += 1 }
                        if ep.isLate { return nil }
                        if chunk.count < totalSamples, ep.hasPrefixOverride {
                            return ep.prefixText
                        }
                        return ep.text
                    }
                } else if script.englishWriter != nil || script.camera != nil {
                    readers[.english] = { _, _ in nil }
                }

                if let rp = script.russianPlain {
                    readers[.russian] = { chunk, _ in
                        trace.update { $0.russianPlainCalls += 1 }
                        if rp.isLate { return nil }
                        if chunk.count < totalSamples, rp.hasPrefixOverride {
                            return rp.prefixText
                        }
                        return rp.text
                    }
                } else if script.russianLeading != nil {
                    readers[.russian] = { _, _ in nil }
                }

                var source = SecondEarSource(
                    taught: script.taughtDictionary,
                    readers: readers,
                    isEnglish: { _ in script.isEnglishPredicate }
                )
                source.limit = { _ in .milliseconds(limitMs) }

                if let cam = script.camera {
                    var leading = LeadingEnglishSource(
                        voice: { _ in LeadingEarSource.Voice(mark: [1], lock: cam.lockRows) },
                        hearAhead: { _, _ in }
                    ) { _, _, person in
                        trace.update { $0.englishWriterCalls += 1 }
                        let reply = person == nil ? cam.everybodyText : cam.hisText
                        trace.update { $0.englishWriterReplies.append(reply) }
                        return reply
                    }
                    leading.patience = .seconds(5)
                    source.leadingEnglish = leading
                } else if let ew = script.englishWriter {
                    let ewLockRows = ew.lockRows
                    let voiceListener: LeadingEarSource.Listener?
                    if ew.isTaught {
                        voiceListener = { @Sendable _ in LeadingEarSource.Voice(mark: [1], lock: ewLockRows) }
                    } else {
                        voiceListener = nil
                    }
                    var leading = LeadingEnglishSource(
                        voice: voiceListener,
                        hearAhead: { _, _ in }
                    ) { _, firstPiece, person in
                        let idx = ewCallCounter.next()
                        let reply: String?
                        if ew.isLate {
                            reply = nil
                        } else if person != nil, let taught = ew.taughtReply {
                            reply = taught
                        } else if idx < ew.pieceReplies.count {
                            reply = ew.pieceReplies[idx]
                        } else {
                            reply = firstPiece.isEmpty ? nil : firstPiece
                        }
                        trace.update {
                            $0.englishWriterCalls += 1
                            $0.englishWriterReplies.append(reply)
                        }
                        return reply
                    }
                    leading.door = ew.door
                    leading.patience = ew.isLate ? .zero : .milliseconds(limitMs)
                    source.leadingEnglish = leading
                }

                if let rl = script.russianLeading {
                    var leading = LeadingEarSource(
                        voice: { _ in
                            rl.voiceReturnsNil ? nil : LeadingEarSource.Voice(mark: [1], lock: rl.lockRows)
                        },
                        read: { _, pieces, _ in
                            trace.update { $0.russianLeadingCalls += 1 }
                            if rl.returnsNil || rl.isLate { return nil }
                            return pieces.map { piece in
                                rl.words
                                    .filter { piece.contains(Int(($0.start + $0.end) * 8_000)) }
                                    .map(\.asrWord)
                            }
                        }
                    )
                    leading.patience = rl.isLate ? .zero : .milliseconds(limitMs)
                    source.leading = leading
                }

                if let wh = script.whisper, !wh.onControllerDirectly, let fn = whisperVoiceListener {
                    source.whisperVoice = fn
                }
                return source
            }
        }

        // Capture History, notices, reports
        var finishedTakes: [FinishedTakeSnapshot] = []
        var notices: [String] = []
        var reports: [SecondEarReport] = []

        controller.onFinishedTake = { finished in
            finishedTakes.append(FinishedTakeSnapshot(
                text: finished.text,
                leftOutByLock: finished.leftOutByLock,
                lockCouldNotCheck: finished.lockCouldNotCheck,
                isOtherVoice: finished.isOtherVoice,
                words: finished.words
            ))
            return true
        }
        controller.onNotice = { notices.append($0.message) }
        controller.onSecondEar = { reports.append($0) }

        // Event-driven zero-sleep execution with bounded timeout (Law 9)
        final class CompletionState: @unchecked Sendable {
            var didLeaveIdle = false
            var stopped = false
            var resumed = false
            var continuation: CheckedContinuation<Bool, Never>?
        }
        let completion = CompletionState()

        let finishedInTime: Bool = await withCheckedContinuation { continuation in
            completion.continuation = continuation

            let watchdog = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(Int(timeoutSeconds * 1_000)))
                guard !completion.resumed else { return }
                completion.resumed = true
                controller.cancel()
                completion.continuation?.resume(returning: false)
                completion.continuation = nil
            }

            controller.onStateChange = { newState in
                if newState != .idle {
                    completion.didLeaveIdle = true
                }
                if newState == .listening && !completion.stopped {
                    completion.stopped = true
                    controller.stop()
                } else if newState == .idle && completion.didLeaveIdle && !completion.resumed {
                    completion.resumed = true
                    watchdog.cancel()
                    completion.continuation?.resume(returning: true)
                    completion.continuation = nil
                }
            }

            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        }

        let elapsed = started.duration(to: .now)
        let elapsedMs = Double(elapsed.components.seconds) * 1_000.0
            + Double(elapsed.components.attoseconds) / 1e15

        return TakeExecutionResult(
            insertedTexts: inserter.insertedTexts,
            finishedTakes: finishedTakes,
            lastTakeWords: controller.lastTakeWords,
            notices: notices,
            reports: reports,
            trace: trace.snapshot,
            timedOut: !finishedInTime,
            elapsedMs: elapsedMs
        )
    }
}
