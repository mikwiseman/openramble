import XCTest
@testable import DictationCore

/// Exercises `DictationController` with `VoiceCleanerSource` and `VoiceCleanerOwnerStore`:
/// off-by-default parity, empty plain stop, cleaned replacement + SecondEar handoff,
/// 1.5 s post-key-up fallback, Escape cancellation, concurrent NextTake isolation,
/// and plain-only recording persistence.
@MainActor
final class VoiceCleanerControllerTests: XCTestCase {
    private actor Capture: AudioCapturing {
        private var samples: [Float]?
        private var durationOverride: TimeInterval?
        private var audioSink: (@Sendable ([Float]) -> Void)?
        private var segmentSink: (@Sendable (LiveSegmentEvent) -> Void)?
        private var consumed = 0
        private let file: URL

        init(samples: [Float]?, file: URL, duration: TimeInterval? = nil) {
            self.samples = samples
            self.file = file
            self.durationOverride = duration
        }

        func setSamples(_ next: [Float]?) { samples = next }
        private(set) var audioSinkChanges: [Bool] = []
        private(set) var session: DictationSessionID?
        func startRecording(session: DictationSessionID) async throws -> URL {
            self.session = session
            return file
        }
        func setLiveAudioSink(_ sink: (@Sendable ([Float]) -> Void)?) {
            audioSinkChanges.append(sink != nil)
            audioSink = sink
        }
        func speculate(_ samples: [Float]) {
            segmentSink?(.startSpeculative(samples: samples, baseOffset: 0))
        }
        func setLiveSegmentSink(_ sink: (@Sendable (LiveSegmentEvent) -> Void)?) { segmentSink = sink }
        func emit(_ chunk: [Float]) { audioSink?(chunk) }
        func commit(_ piece: [Float]) {
            consumed += piece.count
            segmentSink?(.commit(piece))
        }

        func startRecording() async throws -> URL { file }
        func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
            (file, durationOverride ?? Double(samples?.count ?? 0) / 16_000)
        }
        func takeBufferedSamples() async -> [Float]? { samples }
        func freezeRecording() async throws -> CapturedRecording {
            CapturedRecording(
                url: file,
                duration: durationOverride ?? Double(samples?.count ?? 0) / 16_000,
                samples: samples,
                consumedSampleCount: consumed
            )
        }
        func abortRecording() async {}
    }

    private final class ScriptedTake: VoiceCleanerTakeRunning, @unchecked Sendable {
        private let lock = NSLock()
        private var chunks: [[Float]] = []
        private var finishCount = 0
        private var stopLiveCount = 0
        private var cancelCount = 0
        private let didTouchRecognizer: Bool
        private let ownerValid: @Sendable () -> Bool
        var isOwnerValid: Bool { ownerValid() }
        private let onStopLiveChecks: (@Sendable () -> Void)?
        private let onFinish: @Sendable ([Float], ASRResult) async -> CleanedTakeReading?
        /// Half cleaned samples for the second one, where the test has any.
        var onHalfCleaned: (@Sendable ([Float]) async -> HalfCleanedTake?)?
        private var halfCleanedCount = 0
        var halfCleanings: Int { lock.withLock { halfCleanedCount } }

        var heardSamples: [Float] { lock.withLock { chunks.flatMap { $0 } } }
        var finishes: Int { lock.withLock { finishCount } }
        var stopLiveChecksCalls: Int { lock.withLock { stopLiveCount } }
        var cancellations: Int { lock.withLock { cancelCount } }
        var touchedRecognizer: Bool { didTouchRecognizer }

        init(
            touchedRecognizer: Bool = true,
            ownerValid: @escaping @Sendable () -> Bool = { true },
            onStopLiveChecks: (@Sendable () -> Void)? = nil,
            onFinish: @escaping @Sendable ([Float], ASRResult) async -> CleanedTakeReading?
        ) {
            self.didTouchRecognizer = touchedRecognizer
            self.ownerValid = ownerValid
            self.onStopLiveChecks = onStopLiveChecks
            self.onFinish = onFinish
        }

        func hear(_ samples: [Float]) {
            lock.withLock { chunks.append(samples) }
        }

        func finish(plainSamples: [Float], plainResult: ASRResult) async -> CleanedTakeReading? {
            lock.withLock { finishCount += 1 }
            return await onFinish(plainSamples, plainResult)
        }

        func halfCleaned(_ samples: [Float]) async -> HalfCleanedTake? {
            lock.withLock { halfCleanedCount += 1 }
            return await onHalfCleaned?(samples)
        }

        func stopLiveChecks() {
            lock.withLock { stopLiveCount += 1 }
            onStopLiveChecks?()
        }

        /// The samples of the whole take, and whether all of them were still to be read.
        var over: (count: Int, isReadWhole: Bool)? { lock.withLock { ended } }
        private var ended: (count: Int, isReadWhole: Bool)?

        func takeIsOver(_ samples: [Float], isReadWhole: Bool) {
            lock.withLock { ended = (samples.count, isReadWhole) }
            stopLiveChecks()
        }

        func cancel() {
            lock.withLock { cancelCount += 1 }
        }
    }

    private final class RecordedSamples: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [[Float]] = []
        func record(_ s: [Float]) { lock.withLock { list.append(s) } }
        var all: [[Float]] { lock.withLock { list } }
    }

    private func until(_ condition: @MainActor () async -> Bool) async {
        for _ in 0..<12_000 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("timed out waiting for controller")
    }

    private var voiceCleanerReports: [VoiceCleanerReport] = []

    // MARK: - A cleaner on the 0.70 capture and release paths

    private func makeController(
        _ capture: Capture, _ inserter: FakeInserter,
        read: @escaping @Sendable ([Float]) async throws -> ASRResult = { _ in
            ASRResult(text: "plain text", audioDuration: 2, processingDuration: 0)
        }
    ) -> DictationController {
        DictationController(
            capture: capture, transcribe: { _ in throw AudioCaptureError.notRecording },
            transcribeSamples: read, inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds()
        )
    }

    func testPreviewAndLateSecondEarUseSeparateReadingsDuringCleaning() async {
        let audio = [Float](repeating: 0.2, count: 48_000)
        let capture = Capture(samples: audio, file: URL(fileURLWithPath: "/tmp/vc-live.wav"))
        let inserter = FakeInserter()
        let calls = TakeCounter()
        let controller = makeController(capture, inserter) { _ in
            let first = calls.next() == 1
            return ASRResult(
                text: first ? "early" : "final",
                words: [.init(text: first ? "early" : "final", start: 0, end: 0.5, confidence: first ? nil : 0.5)],
                audioDuration: 3, processingDuration: 0
            )
        }
        let take = ScriptedTake { samples, result in
            XCTAssertEqual(result.text, "final")
            XCTAssertEqual(result.words.first?.confidence, 0.5)
            return CleanedTakeReading(
                result: ASRResult(text: Self.russian, words: Self.russianWords, audioDuration: 3, processingDuration: 0),
                cleanedSamples: Array(repeating: 0.7, count: samples.count)
            )
        }
        controller.voiceCleaner = { VoiceCleanerSource { take } }
        var shown: [String?] = []
        controller.liveWordsSource = { .init(looks: nil, look: { _ in throw AudioCaptureError.notRecording }) }
        controller.onLiveWordsChange = { shown.append($0) }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await until { controller.state == .listening }
        await capture.speculate(audio)
        await until { shown.contains("early") }
        let helper = RecordedSamples()
        controller.secondEar = {
            SecondEarSource(taught: [], readers: [.russian: { samples, _ in helper.record(samples); return nil }])
        }
        controller.secondEarEnabled()
        controller.stop()
        await until { controller.state == .idle }
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(helper.all.map { $0.first }, [0.7])
        XCTAssertEqual(shown.compactMap { $0 }, ["early"])
        XCTAssertEqual(shown.last, .some(nil))
        let words = await inserter.insertedTexts
        XCTAssertEqual(words, ["Мы идём в школу"])
    }

    /// An expired wait or a changed voice may pick the already prepared plain
    /// run. Timings still protect uncertain names after the engine moved on.
    func testPlainFallbackKeepsUnverifiedNamesAfterAPauseOrCleanedDecode() async {
        let loud = [Float](repeating: 0.5, count: 32_000)
        let samples = loud + [Float](repeating: 0.001, count: 24_000) + loud
        let pipeline = TextPipeline(replacements: [.init(spoken: "Raycast", written: "Raycast")])
        for pause in [false, true] {
            let reads = TakeCounter()
            let questions = TakeCounter()
            let capture = Capture(samples: samples, file: URL(fileURLWithPath: "/tmp/vc-pause.wav"))
            let inserter = FakeInserter()
            let controller = DictationController(
                capture: capture, transcribe: { _ in throw AudioCaptureError.notRecording },
                transcribeSamples: { _ in
                    let words: [ASRResult.Word] = reads.next() == 1 ? [
                        .init(text: "Мы", start: 0.1, end: 0.4),
                        .init(text: pause ? "хотели." : "хотели", start: 1.0, end: 1.6),
                        .init(text: pause ? "Открыть" : "открыть", start: 3.6, end: 4.0),
                        .init(text: "рейкост.", start: 4.2, end: 4.9)
                    ] : [
                        .init(text: "хотели", start: 1.0, end: 1.6),
                        .init(text: "открыть", start: 2.6, end: 3.0)
                    ]
                    return ASRResult(
                        text: words.map(\.text).joined(separator: " "), words: words,
                        audioDuration: 5.5, processingDuration: 0
                    )
                },
                inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(), pipeline: { _ in pipeline },
                scoreSpan: { _, _, _ in _ = questions.next(); return -0.5 }
            )
            let take = ScriptedTake(touchedRecognizer: !pause) { _, _ in nil }
            controller.voiceCleaner = { VoiceCleanerSource { take } }
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            await until { controller.state == .listening }
            controller.stop(releasedAt: pause ? .now - .seconds(2) : .now)
            await until { controller.state == .idle }
            let inserted = await inserter.insertedTexts
            XCTAssertEqual(inserted, ["Мы хотели открыть рейкост."])
            XCTAssertEqual(reads.count, pause ? 2 : 1)
            XCTAssertEqual(take.finishes, pause ? 0 : 1)
            XCTAssertEqual(questions.count, 0)
        }
    }

    /// The streamed words never had a whole recording to score. A fresh
    /// cleaned reading does, even if a pause was checked on the plain one.
    /// The sound says it was the ordinary word. The answer must not turn into
    /// the dictionary name only because it came too late.
    func testACleanedWordStaysAsHeardWhenItsSoundIsCheckedTooLate() async {
        let pipeline = TextPipeline(replacements: [.init(spoken: "Raycast", written: "Raycast")])
        for wait in [0, 1.5] {
            let questions = TakeCounter()
            let take = ScriptedTake { samples, _ in
                CleanedTakeReading(
                    result: ASRResult(
                        text: "Открыть рейкост.",
                        words: [
                            .init(text: "Открыть", start: 0.1, end: 0.6),
                            .init(text: "рейкост.", start: 0.8, end: 1.6)
                        ],
                        audioDuration: 2, processingDuration: 0
                    ),
                    cleanedSamples: samples
                )
            }
            let landed = await landing(of: take, secondEar: nil, pipeline: pipeline, scoreSpan: { text, _, _ in
                if questions.next() == 1 { Thread.sleep(forTimeInterval: wait) }
                return text == "Raycast" ? -9 : 0
            })
            XCTAssertGreaterThan(questions.count, 0)
            XCTAssertEqual(landed.texts, ["Открыть рейкост."], "the sound was asked and waited \(wait) s")
        }
    }

    func testScoringAfterAPauseInAStreamedTakeWithTheCleaner() async {
        let samples = [Float](repeating: 0.2, count: 16_000) + [Float](repeating: 0, count: 32_000)
            + [Float](repeating: 0.2, count: 14 * 16_000)
        let pipeline = TextPipeline(replacements: [.init(spoken: "Raycast", written: "Raycast")])
        for (cleaned, helper) in [(false, false), (false, true), (true, true)] {
            let file = URL.temporaryDirectory.appending(path: "streamed-\(UUID().uuidString).wav")
            let capture = Capture(samples: samples, file: file)
            let inserter = FakeInserter()
            let reads = TakeCounter()
            let scores = TakeCounter()
            let controller = DictationController(
                capture: capture, transcribe: { _ in throw AudioCaptureError.notRecording },
                transcribeSamples: { sound in
                    let (text, starts) = reads.next() == 1
                        ? ("План готов. Мы открыли рейкост и магозин вместе.", [0.1, 0.5, 3.1, 3.9, 5, 5.5, 6.1, 6.9])
                        : ("готов. Мы", [0.5, 1.6])
                    let words = zip(text.split(separator: " "), starts).map {
                        ASRResult.Word(text: String($0), start: $1, end: $1 + 0.3, confidence: 0.5)
                    }
                    return ASRResult(text: text, words: words, audioDuration: Double(sound.count) / 16_000, processingDuration: 0)
                },
                inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(), pipeline: { _ in pipeline },
                scoreSpan: { _, _, _ in _ = scores.next(); return -1 }
            )
            let take = ScriptedTake { audio, _ in
                guard cleaned else { return nil }
                return CleanedTakeReading(
                    result: ASRResult(
                        text: Self.russian, words: Self.russianWords, audioDuration: 17,
                        processingDuration: 0, usedSpeakerConditioning: true
                    ),
                    cleanedSamples: audio
                )
            }
            controller.voiceCleaner = { VoiceCleanerSource { take } }
            if helper {
                controller.secondEar = {
                    SecondEarSource(taught: [], asksTheVoice: [.russian], readers: [.russian: { _, _ in
                        cleaned ? "мы идем в магазин" : "План готов. Мы открыли рейкост и магазин вместе."
                    }])
                }
            }
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            await until { controller.state == .listening }
            await capture.commit(samples)
            await until { reads.count == 2 }
            controller.stop()
            await until { controller.state == .idle }
            XCTAssertEqual(reads.count, 2)
            XCTAssertEqual(take.finishes, 1)
            let inserted = await inserter.insertedTexts
            if cleaned {
                XCTAssertGreaterThan(scores.count, 0)
                XCTAssertEqual(inserted, ["Мы идём в магазин"])
            } else {
                XCTAssertEqual(scores.count, 0)
                let word = helper ? "магазин" : "магозин"
                XCTAssertEqual(inserted, ["План готов. Мы открыли Raycast и \(word) вместе."])
            }
        }
    }

    // MARK: - VoiceCleanerOwnerStore

    func testOwnerStoreSavesValidVectorExcludesFromBackupAndClears() throws {
        let dir = URL.temporaryDirectory.appending(path: "cleaner-owner-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "voice-cleaner-owner.json", directoryHint: .notDirectory)
        let store = VoiceCleanerOwnerStore(fileURL: file)

        XCTAssertNil(store.load())
        let profile = VoiceLockProfile(
            embedding: (0..<VoiceLockGate.embeddingDimension).map { sinf(Float($0)) / 7 },
            enrolledSeconds: 12, sampleCount: 4, enrolledDeviceUID: "Mic A"
        )
        XCTAssertNil(VoiceCleanerOwner(embedding: [Float](repeating: 0.1, count: 191), of: profile))
        var nanVec = [Float](repeating: 0.1, count: VoiceCleanerOwner.dimension)
        nanVec[5] = .nan
        XCTAssertNil(VoiceCleanerOwner(embedding: nanVec, of: profile))

        let vec = (0..<VoiceCleanerOwner.dimension).map { Float($0) * 0.01 }
        let owner = try XCTUnwrap(VoiceCleanerOwner(embedding: vec, of: profile, updatedAt: Date(timeIntervalSince1970: 1_700_000_000)))
        try store.save(owner)
        XCTAssertEqual(store.load(), owner)
        XCTAssertEqual(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)

        try store.clear()
        XCTAssertNil(store.load())
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertNoThrow(try store.clear())
    }

    /// The numbers clean for nobody but the voice print and the microphone they
    /// were made with, also after a restart. Those of an earlier build name
    /// neither and count for nobody.
    func testOwnerBelongsOnlyToItsVoicePrintAndMicrophone() throws {
        let dir = URL.temporaryDirectory.appending(path: "cleaner-owner-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        func profile(_ seed: Float, _ device: String?) -> VoiceLockProfile {
            VoiceLockProfile(
                embedding: (0..<VoiceLockGate.embeddingDimension).map { sinf(Float($0) + seed) / 7 },
                enrolledSeconds: 12, sampleCount: 4, enrolledDeviceUID: device
            )
        }
        let profiles = VoiceLockProfileStore(fileURL: dir.appending(path: "voice-lock-profile.json"))
        try profiles.save(profile(0, "Mic A"))
        let store = VoiceCleanerOwnerStore(fileURL: dir.appending(path: "voice-cleaner-owner.json"))
        let numbers = [Float](repeating: 0.1, count: VoiceCleanerOwner.dimension)
        try store.save(XCTUnwrap(VoiceCleanerOwner(embedding: numbers, of: profile(0, "Mic A"))))

        let owner = try XCTUnwrap(store.load())
        XCTAssertTrue(owner.belongs(to: try XCTUnwrap(profiles.load())))
        XCTAssertFalse(owner.belongs(to: profile(0, "Mic B")))
        XCTAssertFalse(owner.belongs(to: profile(0, nil)))
        XCTAssertFalse(owner.belongs(to: profile(1, "Mic A")))
        XCTAssertEqual(owner.profile(in: profiles.loadAll()), profiles.load())
        XCTAssertNil(owner.profile(in: ["Mic B": profile(0, "Mic B")]))
        XCTAssertNil(owner.profile(in: ["Mic A": profile(1, "Mic A")]))

        let earlier = numbers.map(\.description).joined(separator: ",")
        try Data("{\"embedding\":[\(earlier)],\"updatedAt\":\"2026-12-24T12:00:00Z\"}".utf8).write(to: store.fileURL)
        XCTAssertNil(store.load())
    }

    // MARK: - Controller wiring

    func testEscapeCancelsActiveCleanerAndInsertsNothing() async {
        let plainAudio = [Float](repeating: 0.2, count: 32_000)
        let capture = Capture(samples: plainAudio, file: URL(fileURLWithPath: "/tmp/vc-cancel.wav"))
        let inserter = FakeInserter()
        let enteredFinish = ExpectationFlag()
        let take = ScriptedTake { _, _ in
            enteredFinish.mark()
            try? await Task.sleep(for: .seconds(2))
            return CleanedTakeReading(
                result: ASRResult(text: "should not land", audioDuration: 2, processingDuration: 0.01),
                cleanedSamples: plainAudio
            )
        }

        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
            transcribeSamples: { _ in
                ASRResult(text: "plain", audioDuration: 2, processingDuration: 0.01, usedSpeakerConditioning: true)
            },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() }
        )
        controller.voiceCleaner = { VoiceCleanerSource { take } }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await until { controller.state == .listening }
        controller.stop()
        await until { enteredFinish.isSet }
        controller.cancel()
        await until { controller.state == .idle }

        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, [])
        XCTAssertGreaterThanOrEqual(take.cancellations, 1)
    }

    // MARK: - A cleaned text of which nothing is left

    func testCleanedTextOfOnlyFillersAndSignsLeavesThePlainWords() async {
        let cleanedAudio = [Float](repeating: 0.7, count: 32_000)
        for nothing in ["Uh.", "Э.", "Um", "Э-э, ммм.", "...", "Scratch that."] {
            let heard = RecordedSamples()
            let ear = SecondEarSource(taught: [], readers: [.russian: { samples, _ in heard.record(samples); return nil }])
            let result = await landing(of: ScriptedTake(touchedRecognizer: false) { _, _ in
                CleanedTakeReading(
                    result: ASRResult(text: nothing, audioDuration: 2, processingDuration: 0.01, usedSpeakerConditioning: true),
                    cleanedSamples: cleanedAudio
                )
            }, secondEar: ear)
            XCTAssertEqual(result.texts, ["Мы идём в школу"], nothing)
            XCTAssertEqual(heard.all.map { $0.first }, [0.2], "the second one hears the plain sound")
        }
    }

    func testDictionarySignSurvivesCleanup() async {
        for sign in ["👍", "@"] {
            let pipeline = TextPipeline(replacements: [.init(spoken: "thumbs up", written: sign)])
            let result = await landing(of: ScriptedTake { samples, _ in
                CleanedTakeReading(
                    result: ASRResult(text: "Thumbs up.", audioDuration: 2, processingDuration: 0.01, usedSpeakerConditioning: true),
                    cleanedSamples: samples
                )
            }, secondEar: nil, pipeline: pipeline)
            XCTAssertEqual(result.texts, [sign + "."])
        }
    }

    // MARK: - A long take

    func testPlainPiecesKeepTheirOwnHelpersWhenCleanerDeclines() async {
        let russian = [Float](repeating: 0.2, count: 16 * 16_000)
        let english = [Float](repeating: 0.4, count: russian.count)
        let capture = Capture(samples: russian + english, file: URL(fileURLWithPath: "/tmp/vc-mixed.wav"))
        let calls = EventOrder()
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
            transcribeSamples: { samples in
                ASRResult(text: samples.first == 0.2 ? Self.russian : "we go to school", audioDuration: 16, processingDuration: 0.01)
            },
            inserter: FakeInserter(), overlay: FakeOverlay(), sounds: FakeSounds()
        )
        controller.voiceCleaner = { VoiceCleanerSource { ScriptedTake { _, _ in nil } } }
        controller.secondEar = {
            SecondEarSource(taught: [], hearsLongTakes: true, readers: [
                .russian: { samples, _ in calls.record(samples == russian ? "ru" : "wrong"); return Self.russian },
                .english: { samples, _ in calls.record(samples == english ? "en" : "wrong"); return "we go to school" }
            ], isEnglish: { $0.contains("school") })
        }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await until { controller.state == .listening }
        await capture.commit(russian)
        await capture.commit(english)
        await until { calls.all.count == 2 }
        XCTAssertEqual(calls.all, ["ru", "en"])
        controller.stop()
        await until { controller.state == .idle }
        XCTAssertEqual(calls.all, ["ru", "en"])
    }

    /// Over 30 seconds the second one hears pieces, and of a cleaned take the
    /// cleaned ones. What it hears in them is spelled into the text.
    func testSecondEarHearsALongCleanedTakeInPieces() async {
        let piece = 16 * 16_000
        let plain = [Float](repeating: 0.2, count: 2 * piece)
        let cleaned = [Float](repeating: 0.7, count: 2 * piece)
        let capture = Capture(samples: plain, file: URL(fileURLWithPath: "/tmp/vc-long.wav"))
        let inserter = FakeInserter()
        let heard = RecordedSamples()
        let guesses = EventOrder()
        func words(from start: Double) -> [ASRResult.Word] {
            Self.russianWords.map {
                .init(text: $0.text == "школу" ? "магозин" : $0.text, start: $0.start + start, end: $0.end + start, confidence: $0.confidence)
            }
        }
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
            transcribeSamples: { samples in
                ASRResult(
                    text: Self.russian, words: Self.russianWords, audioDuration: Double(samples.count) / 16_000,
                    processingDuration: 0.01, usedSpeakerConditioning: true
                )
            },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() }
        )
        let said = words(from: 0) + words(from: 20)
        let take = ScriptedTake { _, _ in
            CleanedTakeReading(
                result: ASRResult(
                    text: said.map(\.text).joined(separator: " "), words: said, audioDuration: 32, processingDuration: 0.02,
                    usedSpeakerConditioning: true
                ),
                cleanedSamples: cleaned
            )
        }
        controller.voiceCleaner = { VoiceCleanerSource { take } }
        controller.secondEar = {
            SecondEarSource(taught: [], hearsLongTakes: true, readers: [.russian: { samples, first in
                heard.record(samples)
                if samples.first == 0.7 { guesses.record(first) }
                return samples.first == 0.7 ? "мы идем в магазин" : Self.russian
            }])
        }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await until { controller.state == .listening }
        await capture.commit(Array(plain.prefix(piece)))
        await capture.commit(Array(plain.suffix(piece)))
        await until { heard.all.count == 2 }
        XCTAssertEqual(heard.all.map { $0.first }, [0.2, 0.2])
        controller.stop()
        await until { controller.state == .idle }

        XCTAssertEqual(heard.all.map(\.count), [piece, piece, piece, piece])
        XCTAssertEqual(heard.all.map { $0.first }, [0.2, 0.2, 0.7, 0.7])
        XCTAssertEqual(guesses.all, [Self.russian, Self.russian])
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, ["Мы идём в магазин мы идём в магазин"])
    }

    // MARK: - One and a half seconds, once for the whole way

    private nonisolated static let russian = "мы идем в школу"
    private nonisolated static let russianWords = [
        ASRResult.Word(text: "мы", start: 0, end: 0.2, confidence: 0.99),
        ASRResult.Word(text: "идем", start: 0.2, end: 0.5, confidence: 0.99),
        ASRResult.Word(text: "в", start: 0.5, end: 0.6, confidence: 0.99),
        ASRResult.Word(text: "школу", start: 0.6, end: 1.0, confidence: 0.4),
    ]

    /// Says one take of two seconds and tells how long after the release its
    /// words landed, and which.
    private func landing(
        of take: ScriptedTake?,
        secondEar: SecondEarSource?,
        pipeline: TextPipeline = TextPipeline(),
        plainAfter: Duration = .zero,
        plainWords: [ASRResult.Word] = russianWords,
        scoreSpan: AcousticSpanScorer? = nil
    ) async -> (after: Duration, texts: [String]) {
        let audio = [Float](repeating: 0.2, count: 32_000)
        let inserter = FakeInserter()
        let controller = DictationController(
            capture: Capture(samples: audio, file: URL(fileURLWithPath: "/tmp/vc-late.wav")),
            transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
            transcribeSamples: { _ in
                try await Task.sleep(for: plainAfter)
                return ASRResult(
                    text: plainWords.map(\.text).joined(separator: " "), words: plainWords, audioDuration: 2,
                    processingDuration: 0.01, usedSpeakerConditioning: true
                )
            },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in pipeline },
            scoreSpan: scoreSpan
        )
        if let take { controller.voiceCleaner = { VoiceCleanerSource { take } } }
        if let secondEar { controller.secondEar = { secondEar } }
        voiceCleanerReports = []
        controller.onVoiceCleaner = { [weak self] in self?.voiceCleanerReports.append($0) }
        var landed: ContinuousClock.Instant?
        controller.onTextInserted = { _ in landed = .now }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await until { controller.state == .listening }
        let released = ContinuousClock.now
        controller.stop()
        await until { controller.state == .idle }
        return (released.duration(to: landed ?? .now), await inserter.insertedTexts)
    }

    /// The Lock's numbers for two seconds of somebody as near to the person.
    private nonisolated static func voice(_ likeness: Float, whispered: Bool = false) -> LeadingEarSource.Voice {
        .init(
            mark: [likeness], lock: Array(repeating: [likeness, likeness, -1, 1], count: 25).flatMap { $0 },
            whisperSteps: whispered ? Array(repeating: WhisperMode.Step(
                spokenLong: 0.2, whisperedLong: 0.5, loudness: 1, isVoiced: true
            ), count: 25) : []
        )
    }

    /// A take the second one leads: what it read, with which voice, and what
    /// was written.
    private func led(
        _ take: ScriptedTake, by voice: LeadingEarSource.Voice = voice(0.6), limit: Duration = .seconds(5),
        first: [ASRResult.Word] = russianWords, second: [ASRResult.Word] = russianWords,
        ofHalf: [ASRResult.Word]? = nil
    ) async -> (read: [Float?], voices: [LeadingEarSource.Voice], after: Duration, texts: [String]) {
        let heard = RecordedSamples(), voices = MeasurementBox<[LeadingEarSource.Voice]>()
        var ear = SecondEarSource(taught: [], readers: [.russian: { samples, _ in heard.record(samples); return nil }])
        ear.limit = { _ in limit }
        ear.leading = LeadingEarSource(voice: { _ in voice }, read: { samples, _, voice in
            heard.record(samples)
            voices.set((voices.get() ?? []) + [voice])
            return [samples.first == 0.7 ? ofHalf ?? second : second]
        })
        let result = await landing(of: take, secondEar: ear, plainWords: first)
        return (heard.all.map(\.first), voices.get() ?? [], result.after, result.texts)
    }

    /// What the cleaner makes of a take, and how much of it is the person.
    private nonisolated static func half(
        _ samples: [Float], by voice: LeadingEarSource.Voice = voice(0.5), likeness: Float = 0.6
    ) -> HalfCleanedTake {
        .init(sound: .init(samples: Array(repeating: 0.7, count: samples.count), voice: voice), likeness: likeness)
    }

    private func russianTake(
        _ half: (@Sendable ([Float]) async -> HalfCleanedTake?)? = nil
    ) -> ScriptedTake {
        let take = ScriptedTake { samples, _ in
            CleanedTakeReading(
                result: ASRResult(text: "Чужие слова", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true),
                cleanedSamples: Array(repeating: 0.7, count: samples.count)
            )
        }
        take.onHalfCleaned = half
        return take
    }

    func testAHalfCleanedTakeThatIsLateOrDamagedOrNotThePersonsIsReadAsRecorded() async {
        let late = russianTake { samples in
            try? await Task.sleep(for: .seconds(20))
            return Self.half(samples)
        }
        let first = await led(late, by: Self.voice(0.3), limit: .seconds(2))
        XCTAssertEqual(first.texts, ["Мы идём в школу"])
        XCTAssertEqual(first.read.last, 0.2)
        XCTAssertLessThan(first.after, .seconds(2), "half of the time is left for the reading")
        XCTAssertEqual(voiceCleanerReports.map(\.timedOut), [true])
        XCTAssertEqual(voiceCleanerReports.map(\.usedCleaned), [false])

        let halves: [@Sendable ([Float]) async -> HalfCleanedTake?] = [
            { Self.half(Array($0.dropLast())) }, { _ in .init(sound: nil, likeness: 0.1) }, { _ in nil },
        ]
        for half in halves {
            let other = await led(russianTake(half), by: Self.voice(0.3))
            XCTAssertEqual(other.read.last, 0.2)
            XCTAssertEqual(other.texts, ["Мы идём в школу"])
        }
    }

    /// Whether the person spoke at all is never up to that sound alone.
    func testATakeTheHalfCleanedSoundLeavesEmptyIsReadAsRecorded() async {
        for nothing in [[], [ASRResult.Word(text: "hm", start: 0, end: 0.4, confidence: 1)]] {
            let led = await led(russianTake { Self.half($0) }, by: Self.voice(0.05), ofHalf: nothing)
            XCTAssertEqual(led.read, [0.7, 0.2])
            XCTAssertEqual(led.texts, ["Мы идём в школу"])
            XCTAssertEqual(led.voices, [Self.voice(0.5), Self.voice(0.05)])
        }
    }

    /// Where only strangers speak, nothing the cleaner finds is like the person.
    func testWhereTheFirstHearsNobodyStrangersStayOut() async {
        for likeness in [0.4, .nan] as [Float] {
            let take = russianTake { Self.half($0, likeness: likeness) }
            let led = await led(take, first: [])
            XCTAssertEqual(led.texts, [], "\(likeness)")
            XCTAssertEqual(led.read, [], "\(likeness)")
            XCTAssertGreaterThanOrEqual(take.cancellations, 1)
        }
    }

    func testAWhisperedTakeIsNotCleaned() async {
        func finishes(whispered: Float) async -> Int {
            let steps = Array(repeating: WhisperMode.Step(
                spokenLong: 0.2, whisperedLong: whispered, loudness: 1, isVoiced: true
            ), count: 25)
            var ear = SecondEarSource(taught: [], readers: [.russian: { _, _ in Self.russian }])
            ear.limit = { _ in .seconds(5) }
            ear.whisperVoice = { _ in .init(mark: [], lock: [], whisperSteps: steps) }
            let take = ScriptedTake { _, _ in nil }
            let result = await landing(of: take, secondEar: ear)
            XCTAssertEqual(result.texts, ["Мы идём в школу"])
            return take.finishes
        }
        let whispered = await finishes(whispered: 0.5)
        XCTAssertEqual(whispered, 0)
        let spoken = await finishes(whispered: 0.1)
        XCTAssertEqual(spoken, 1)
    }

    private final class EventOrder: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [String] = []
        func record(_ e: String) { lock.withLock { events.append(e) } }
        var all: [String] { lock.withLock { events } }
    }

    private final class ExpectationFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var set = false
        var isSet: Bool { lock.withLock { set } }
        func mark() { lock.withLock { set = true } }
    }

    private final class TakeCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        var count: Int { lock.withLock { n } }
        func next() -> Int { lock.withLock { n += 1; return n } }
    }
}

extension VoiceCleanerControllerTests {
    private final class EnglishMix: VoiceCleanerTakeRunning {
        let revoked = ExpectationFlag()
        let suppliesWhole: Bool
        init(suppliesWhole: Bool = true) { self.suppliesWhole = suppliesWhole }
        var isOwnerValid: Bool { !revoked.isSet }
        func hear(_ samples: [Float]) {}
        func cancel() {}
        func finish(plainSamples: [Float], plainResult: ASRResult) async -> CleanedTakeReading? { nil }
        func mix(_ samples: [Float]) async -> [Float]? {
            suppliesWhole ? .init(repeating: 0.7, count: samples.count) : nil
        }
    }

    private struct CheckingPipeline: TextProcessing {
        let revoke: ExpectationFlag?
        func run(_ recognized: String) -> TextPipeline.Run {
            if recognized.contains("please") { revoke?.mark() }
            return TextPipeline().run(recognized)
        }
    }

    func testEnglishMixNeedsTheSameOwnerForWordsAndSuppression() async {
        enum Change: Sendable { case never, duringRead, duringCleanup }
        let text = "um we we should call the printer tomorrow and ask about the paper"
        let words = text.split(separator: " ").enumerated().map { index, word in
            ASRResult.Word(text: String(word), start: Double(index) * 0.4, end: Double(index) * 0.4 + 0.2, confidence: 0.6)
        }
        let plain = ASRResult(text: text, words: words, audioDuration: 6, processingDuration: 0, usedSpeakerConditioning: true)
        let original = "We should call the printer tomorrow and ask about the paper"
        let revised = "We should call the printer tomorrow, and ask about the paper, please."
        for suppress in [false, true] {
            for change in [Change.never, .duringRead, .duringCleanup] where !suppress || change != .duringCleanup {
                let capture = Capture(samples: .init(repeating: 0.2, count: 96_000), file: URL(fileURLWithPath: "/tmp/mix.wav"))
                let inserter = FakeInserter(), mix = EnglishMix(), heard = ExpectationFlag()
                let controller = DictationController(
                    capture: capture, transcribe: { _ in plain }, transcribeSamples: { _ in plain },
                    inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(),
                    pipeline: { _ in CheckingPipeline(revoke: change == .duringCleanup ? mix.revoked : nil) }
                )
                controller.voiceCleaner = { VoiceCleanerSource { mix } }
                controller.secondEar = {
                    var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
                    source.leadingEnglish = LeadingEnglishSource(voice: { _ in
                        Self.voice(suppress ? 0.1 : 0.6)
                    }, hearAhead: { _, _ in }) { samples, _, _ in
                        if samples.first == 0.7 { heard.mark() }
                        if change == .duringRead { mix.revoked.mark() }
                        return suppress ? "" : revised
                    }
                    return source
                }
                controller.onFinishedTake = { _ in true }
                var reports: [VoiceCleanerReport] = []
                controller.onVoiceCleaner = { reports.append($0) }
                controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
                await until { controller.state == .listening }
                controller.stop()
                await until { controller.state == .idle }
                XCTAssertTrue(heard.isSet)
                let revoke = change != .never
                XCTAssertEqual(mix.revoked.isSet, revoke)
                let pasted = await inserter.insertedTexts
                XCTAssertEqual(pasted, revoke ? [original] : suppress ? [] : [revised])
                if revoke { XCTAssertFalse(reports.contains(where: \.usedCleaned)) }
            }
        }
    }

    func testCachedEnglishAnswerChecksOwnerAgainOnlyForMixedSound() async {
        let phrase = "We can ship Friday after lunch please let them know"
        let words = phrase.split(separator: " ").enumerated().map { index, word in
            let start = Double(index < 6 ? index + 1 : index + 11)
            return ASRResult.Word(text: String(word), start: start, end: start + 0.25)
        }
        let plain = ASRResult(text: phrase, words: words, audioDuration: 24, processingDuration: 0)
        let samples = [Float](repeating: 0.2, count: 24 * 16_000)
        for (live, whole) in [(false, false), (true, false), (false, true)] {
            let mix = EnglishMix(suppliesWhole: whole)
            var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
            let reader = LeadingEnglishSource { samples, first in
                if first.isEmpty { return samples.first == 0.7 ? "We can ship Monday after lunch" : nil }
                return first
            }
            source.leadingEnglish = reader
            let early = EarlyEnglish(reader) { _ in true }
            if live {
                early.clean { .init(repeating: 0.7, count: $0.count) }
                early.hear(samples)
                let pieces = await early.finish()
                XCTAssertTrue(pieces.first?.text?.contains("Monday") == true)
            }
            let writing = TakeWriting(source, samples: samples, early: early, cleaner: mix)
            writing.begin(plain)
            let accepted = await writing.isWritten()
            XCTAssertTrue(accepted)
            mix.revoked.mark()
            XCTAssertEqual(writing.firstListen.isEnough(), !live && !whole)
            let answer = await writing.reading.finish(by: .now + .seconds(2))
            XCTAssertEqual(answer != nil, !live && !whole)
        }
    }
}
