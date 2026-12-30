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

    func testOnlyATakeWithACleanerIsHeardByIt() async {
        let audio = [Float](repeating: 0.2, count: 32_000)
        let capture = Capture(samples: audio, file: URL(fileURLWithPath: "/tmp/vc-off.wav"))
        let inserter = FakeInserter()
        let controller = makeController(capture, inserter)
        let take = ScriptedTake { _, _ in nil }
        for enabled in [false, true, false, false] {
            controller.voiceCleaner = { enabled ? VoiceCleanerSource { take } : nil }
            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            await until { controller.state == .listening }
            await capture.emit([1])
            controller.stop()
            await until { controller.state == .idle }
        }
        let changes = await capture.audioSinkChanges
        XCTAssertEqual(changes, [false, true, false, false])
        await until { !take.heardSamples.isEmpty }
        XCTAssertEqual(take.heardSamples, [1])
        let words = await inserter.insertedTexts
        XCTAssertEqual(words, Array(repeating: "Plain text", count: 4))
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

    func testTurningTheSecondEarOffDuringCleaningDoesNotUseItsEarlierReader() async {
        let audio = [Float](repeating: 0.2, count: 32_000)
        let capture = Capture(samples: audio, file: URL(fileURLWithPath: "/tmp/vc-ear-off.wav"))
        let inserter = FakeInserter()
        let controller = makeController(capture, inserter)
        let gate = AsyncGate()
        let take = ScriptedTake { samples, _ in
            await gate.wait()
            return CleanedTakeReading(
                result: ASRResult(text: Self.russian, words: Self.russianWords, audioDuration: 2, processingDuration: 0),
                cleanedSamples: samples
            )
        }
        controller.voiceCleaner = { VoiceCleanerSource { take } }
        controller.secondEar = {
            SecondEarSource(taught: [], hearsLongTakes: true, readers: [.russian: { _, _ in
                XCTFail("a reader captured at key-down cannot be used after the switch went off")
                return nil
            }])
        }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await until { controller.state == .listening }
        controller.stop()
        await until { take.finishes == 1 }
        controller.secondEar = { nil }
        await gate.open()
        await until { controller.state == .idle }
        let words = await inserter.insertedTexts
        XCTAssertEqual(words, ["Мы идём в школу"])
    }

    func testAHelperCannotTurnCleanedWordsIntoATakeBack() async {
        let first = "Take the bus. Scratch, uh, hat. Take the train."
        let words: [ASRResult.Word] = first.split(separator: " ").enumerated().map { index, word in
            let start = Double(index) / 5
            return .init(text: String(word), start: start, end: start + 0.2, confidence: 0.5)
        }
        let take = ScriptedTake { samples, _ in
            CleanedTakeReading(
                result: ASRResult(text: first, words: words, audioDuration: 2, processingDuration: 0),
                cleanedSamples: samples
            )
        }
        let helper = RecordedSamples()
        let ear = SecondEarSource(taught: [], readers: [.english: { samples, _ in
            helper.record(samples)
            return "Take the bus. Scratch, uh, that. Take the train."
        }], isEnglish: { _ in true })
        let landed = await landing(of: take, secondEar: ear)
        XCTAssertEqual(helper.all.count, 1)
        XCTAssertEqual(landed.texts, [TextPipeline().process(first).text])
    }

    func testQueuedMicrophoneLossRestoresVolumeAndCancelsItsCleanerBeforeHandover() async throws {
        let capture = Capture(samples: Array(repeating: 0.2, count: 32_000), file: URL(fileURLWithPath: "/tmp/vc-loss.wav"))
        let inserter = FakeInserter()
        let gate = AsyncGate()
        let controller = makeController(capture, inserter) { _ in
            await gate.wait()
            return ASRResult(text: "first", audioDuration: 2, processingDuration: 0)
        }
        var hearing: [Bool] = []
        controller.onMicrophoneAwake = { hearing.append(true) }
        controller.onMicrophoneStopped = { hearing.append(false) }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await until { hearing == [true] }
        controller.stop()
        let next = ScriptedTake { _, _ in nil }
        controller.voiceCleaner = { VoiceCleanerSource { next } }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await until { hearing == [true, false, true] }
        let session = await capture.session
        controller.interrupt(session: try XCTUnwrap(session), reason: "Disconnected")
        XCTAssertEqual(hearing, [true, false, true, false])
        XCTAssertGreaterThan(next.cancellations, 0)
        await gate.open()
        await until { controller.state == .idle && !controller.isTakeWaiting }
        XCTAssertEqual(next.finishes, 0)
        XCTAssertEqual(hearing, [true, false, true, false])
        let words = await inserter.insertedTexts
        XCTAssertEqual(words, ["First"])
    }

    func testOriginalKeyUpCanExhaustTheAllowanceBeforeCleaningAndCheckingWords() async {
        let capture = Capture(samples: Array(repeating: 0.2, count: 32_000), file: URL(fileURLWithPath: "/tmp/vc-key.wav"))
        let inserter = FakeInserter()
        let controller = makeController(capture, inserter) { _ in
            ASRResult(text: Self.russian, words: Self.russianWords, audioDuration: 2, processingDuration: 0)
        }
        let take = ScriptedTake { _, _ in nil }
        let helper = RecordedSamples()
        controller.voiceCleaner = { VoiceCleanerSource { take } }
        controller.secondEar = {
            SecondEarSource(taught: [], readers: [.russian: { samples, _ in helper.record(samples); return nil }])
        }
        var timeout: Bool?
        controller.onVoiceCleaner = { timeout = $0.timedOut }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await until { controller.state == .listening }
        controller.stop(releasedAt: .now - .milliseconds(1_310))
        await until { controller.state == .idle }
        XCTAssertEqual(take.finishes, 0)
        XCTAssertEqual(timeout, true)
        XCTAssertTrue(helper.all.isEmpty)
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

    /// The file check and the live controller must select the same recognizer
    /// text. A plain read can spend the whole budget before cleaning starts.
    func testCheckCleanerUsesTheReleaseAndTheWordsLeftAfterCleanup() async {
        let plain = ASRResult(text: "plain words", audioDuration: 2, processingDuration: 0.1,
                              usedSpeakerConditioning: true)
        let cases = [
            ("Yes", true, true, "plain words"),
            ("Scratch that.", false, true, "plain words"),
            ("Uh.", false, true, "plain words"),
            ("Yes", false, false, "plain words"),
            ("yes", false, true, "yes"),
        ]
        for (text, expired, ownerValid, expected) in cases {
            let take = ScriptedTake(ownerValid: { ownerValid }) { sound, _ in
                CleanedTakeReading(
                    result: ASRResult(text: text, audioDuration: 2, processingDuration: 0.01,
                                      usedSpeakerConditioning: true),
                    cleanedSamples: sound
                )
            }
            let release = ContinuousClock.now.advanced(by: expired ? .milliseconds(-1350) : .zero)
            let choice = await DictationController.finishCleaner(
                take, after: release, plainSamples: [0.2], plainResult: plain, pipeline: TextPipeline()
            )
            XCTAssertEqual(choice.cleaned?.reading.result.text ?? plain.text, expected)
            XCTAssertEqual(release.duration(to: choice.deadline), .milliseconds(1300))
            XCTAssertEqual(choice.timedOut, expired)
            XCTAssertEqual(take.finishes, expired ? 0 : 1)
            XCTAssertEqual(take.cancellations, 1)
        }
    }

    func testWhenCleanerReplacesReadingSecondEarHearsCleanedAndRecordingStaysPlain() async throws {
        let plainAudio = [Float](repeating: 0.2, count: 32_000)
        let cleanedAudio = [Float](repeating: 0.7, count: 32_000)
        let plainFile = URL(fileURLWithPath: "/tmp/vc-plain-\(UUID().uuidString).wav")
        let capture = Capture(samples: plainAudio, file: plainFile)
        let inserter = FakeInserter()
        let secondEarHeard = RecordedSamples()
        var archivedURLs: [URL] = []
        var reports: [VoiceCleanerReport] = []

        let take = ScriptedTake { _, _ in
            CleanedTakeReading(
                result: ASRResult(
                    text: "мы идем в магозин",
                    words: [
                        ASRResult.Word(text: "мы", start: 0, end: 0.2, confidence: 0.99),
                        ASRResult.Word(text: "идем", start: 0.2, end: 0.5, confidence: 0.99),
                        ASRResult.Word(text: "в", start: 0.5, end: 0.6, confidence: 0.99),
                        ASRResult.Word(text: "магозин", start: 0.6, end: 1.0, confidence: 0.4),
                    ],
                    audioDuration: 2,
                    processingDuration: 0.02,
                    usedSpeakerConditioning: true
                ),
                cleanedSamples: cleanedAudio
            )
        }

        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
            transcribeSamples: { _ in
                ASRResult(text: "чужой голос мы идем в магозин", audioDuration: 2, processingDuration: 0.02, usedSpeakerConditioning: true)
            },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() }
        )
        controller.voiceCleaner = { VoiceCleanerSource { take } }
        controller.onVoiceCleaner = { reports.append($0) }
        controller.secondEar = {
            SecondEarSource(taught: [], readers: [.russian: { samples, _ in
                secondEarHeard.record(samples)
                return "мы идем в магазин"
            }])
        }
        controller.onTakeFinished = { _, url, _, _, _ in
            archivedURLs.append(url)
            return true
        }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await until { controller.state == .listening }
        await capture.emit(Array(plainAudio.prefix(8_000)))
        controller.stop()
        await until { controller.state == .idle }

        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, ["Мы идём в магазин"])
        XCTAssertEqual(take.heardSamples.count, 8_000)
        XCTAssertEqual(take.finishes, 1)
        XCTAssertEqual(secondEarHeard.all.count, 1)
        XCTAssertEqual(secondEarHeard.all.first, cleanedAudio, "SecondEar must hear cleaned audio when cleaned reading is used")
        XCTAssertEqual(archivedURLs, [plainFile], "Kept recording must remain the plain recording")
        XCTAssertEqual(reports.first?.usedCleaned, true)
        XCTAssertEqual(reports.first?.timedOut, false)
    }

    func testWhenCleanerDeclinesPlainTextStandsAndSecondEarHearsPlain() async {
        let plainAudio = [Float](repeating: 0.2, count: 32_000)
        let capture = Capture(samples: plainAudio, file: URL(fileURLWithPath: "/tmp/vc-keep-plain.wav"))
        let inserter = FakeInserter()
        let secondEarHeard = RecordedSamples()
        let take = ScriptedTake { _, _ in nil }

        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
            transcribeSamples: { _ in
                ASRResult(
                    text: "мы идем в магозин",
                    words: [
                        ASRResult.Word(text: "мы", start: 0, end: 0.2, confidence: 0.99),
                        ASRResult.Word(text: "идем", start: 0.2, end: 0.5, confidence: 0.99),
                        ASRResult.Word(text: "в", start: 0.5, end: 0.6, confidence: 0.99),
                        ASRResult.Word(text: "магозин", start: 0.6, end: 1.0, confidence: 0.4),
                    ],
                    audioDuration: 2,
                    processingDuration: 0.02,
                    usedSpeakerConditioning: true
                )
            },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() }
        )
        controller.voiceCleaner = { VoiceCleanerSource { take } }
        controller.secondEar = {
            SecondEarSource(taught: [], readers: [.russian: { samples, _ in
                secondEarHeard.record(samples)
                return "мы идем в магазин"
            }])
        }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await until { controller.state == .listening }
        controller.stop()
        await until { controller.state == .idle }

        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, ["Мы идём в магазин"])
        XCTAssertEqual(secondEarHeard.all.first, plainAudio, "SecondEar must hear plain audio when plain reading is kept")
    }

    func testEmptyPlainTextCancelsCleanerAndTypesNothing() async {
        let plainAudio = [Float](repeating: 0.2, count: 32_000)
        let capture = Capture(samples: plainAudio, file: URL(fileURLWithPath: "/tmp/vc-empty.wav"))
        let inserter = FakeInserter()
        let take = ScriptedTake { _, _ in
            XCTFail("cleaner finish must not run when plain text is empty")
            return nil
        }

        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
            transcribeSamples: { _ in
                ASRResult(text: "", audioDuration: 2, processingDuration: 0.01, usedSpeakerConditioning: true)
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
        await until { controller.state == .idle }

        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, [])
        XCTAssertEqual(take.finishes, 0)
        XCTAssertGreaterThanOrEqual(take.cancellations, 1)
    }

    func testCleanerExceeding1500msAfterKeyUpFallsBackToPlainText() async {
        let plainAudio = [Float](repeating: 0.2, count: 32_000)
        let capture = Capture(samples: plainAudio, file: URL(fileURLWithPath: "/tmp/vc-timeout.wav"))
        let inserter = FakeInserter()
        var reports: [VoiceCleanerReport] = []
        let take = ScriptedTake { _, _ in
            try? await Task.sleep(for: .seconds(5))
            return CleanedTakeReading(
                result: ASRResult(text: "too late", audioDuration: 2, processingDuration: 0.01),
                cleanedSamples: plainAudio
            )
        }

        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
            transcribeSamples: { _ in
                ASRResult(text: "plain words stand", audioDuration: 2, processingDuration: 0.01, usedSpeakerConditioning: true)
            },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() }
        )
        controller.voiceCleaner = { VoiceCleanerSource { take } }
        controller.onVoiceCleaner = { reports.append($0) }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await until { controller.state == .listening }
        let stopped = ContinuousClock.now
        controller.stop()
        await until { controller.state == .idle }
        let elapsed = stopped.duration(to: .now)

        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, ["Plain words stand"])
        XCTAssertLessThan(elapsed, .seconds(3))
        XCTAssertEqual(reports.first?.usedCleaned, false)
        XCTAssertEqual(reports.first?.timedOut, true)
        XCTAssertGreaterThanOrEqual(take.cancellations, 1)
    }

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

    func testSecondDictationStartingAtOnceGetsIndependentCleanerSession() async {
        let plainAudio = [Float](repeating: 0.2, count: 32_000)
        let capture = Capture(samples: plainAudio, file: URL(fileURLWithPath: "/tmp/vc-next.wav"))
        let inserter = FakeInserter()
        let firstEntered = ExpectationFlag()
        let releaseFirst = AsyncGate()
        let created = TakeCounter()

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
        controller.voiceCleaner = {
            VoiceCleanerSource {
                let id = created.next()
                return ScriptedTake { _, _ in
                    if id == 1 {
                        firstEntered.mark()
                        await releaseFirst.wait()
                        return CleanedTakeReading(
                            result: ASRResult(text: "first cleaned", audioDuration: 2, processingDuration: 0.01),
                            cleanedSamples: plainAudio
                        )
                    }
                    return CleanedTakeReading(
                        result: ASRResult(text: "second cleaned", audioDuration: 2, processingDuration: 0.01),
                        cleanedSamples: plainAudio
                    )
                }
            }
        }

        // Start take 1 and release key so it enters cleaner.finish.
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await until { controller.state == .listening }
        controller.stop()
        await until { firstEntered.isSet }

        // Start take 2 immediately while take 1 is still transcribing/cleaning.
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        controller.stop()
        await releaseFirst.open()
        await until { controller.state == .idle && !controller.isTakeWaiting }

        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, ["First cleaned", "Second cleaned"])
        XCTAssertEqual(created.count, 2)
    }

    func testRejectedOrTimedOutCleanerInvalidatesAcousticSpanScoring() async {
        let plainAudio = [Float](repeating: 0.2, count: 32_000)
        let plainWords = [
            ASRResult.Word(text: "мы", start: 0, end: 0.2, confidence: 0.99),
            ASRResult.Word(text: "идем", start: 0.2, end: 0.5, confidence: 0.99),
            ASRResult.Word(text: "в", start: 0.5, end: 0.6, confidence: 0.99),
            ASRResult.Word(text: "школу", start: 0.6, end: 1.0, confidence: 0.4),
        ]

        // 1. Cleaner invoked the recognizer on cleaned audio, then rejected it.
        //    "школу" -> "магазин" does not sound alike, so only `scoreSpan` can
        //    accept it; with the stale session invalidated, `scoreSpan` must not
        //    be called and "школу" must stand.
        do {
            let capture = Capture(samples: plainAudio, file: URL(fileURLWithPath: "/tmp/vc-stale-reject.wav"))
            let inserter = FakeInserter()
            let scoreCalls = TakeCounter()
            let take = ScriptedTake(touchedRecognizer: true) { _, _ in nil }
            let controller = DictationController(
                capture: capture,
                transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
                transcribeSamples: { _ in
                    ASRResult(
                        text: "мы идем в школу",
                        words: plainWords,
                        audioDuration: 2,
                        processingDuration: 0.02,
                        usedSpeakerConditioning: true
                    )
                },
                inserter: inserter,
                overlay: FakeOverlay(),
                sounds: FakeSounds(),
                pipeline: { _ in TextPipeline() },
                scoreSpan: { _, _, _ in _ = scoreCalls.next(); return -1.0 }
            )
            controller.voiceCleaner = { VoiceCleanerSource { take } }
            controller.secondEar = {
                SecondEarSource(
                    taught: [],
                    asksTheVoice: [.russian],
                    readers: [.russian: { _, _ in "мы идем в магазин" }]
                )
            }

            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            await until { controller.state == .listening }
            controller.stop()
            await until { controller.state == .idle }
            XCTAssertEqual(scoreCalls.count, 0, "stale engine session after rejected cleaned read must never score plain spans")
            let inserted = await inserter.insertedTexts
            XCTAssertEqual(inserted, ["Мы идём в школу"])
        }

        // 2. Quiet take where cleaner never touched the recognizer: scoreSpan stays available.
        do {
            let capture = Capture(samples: plainAudio, file: URL(fileURLWithPath: "/tmp/vc-quiet-score.wav"))
            let inserter = FakeInserter()
            let scoreCalls = TakeCounter()
            let take = ScriptedTake(touchedRecognizer: false) { _, _ in nil }
            let controller = DictationController(
                capture: capture,
                transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
                transcribeSamples: { _ in
                    ASRResult(
                        text: "мы идем в школу",
                        words: plainWords,
                        audioDuration: 2,
                        processingDuration: 0.02,
                        usedSpeakerConditioning: true
                    )
                },
                inserter: inserter,
                overlay: FakeOverlay(),
                sounds: FakeSounds(),
                pipeline: { _ in TextPipeline() },
                scoreSpan: { _, _, _ in _ = scoreCalls.next(); return -1.0 }
            )
            controller.voiceCleaner = { VoiceCleanerSource { take } }
            controller.secondEar = {
                SecondEarSource(
                    taught: [],
                    asksTheVoice: [.russian],
                    readers: [.russian: { _, _ in "мы идем в магазин" }]
                )
            }

            controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
            await until { controller.state == .listening }
            controller.stop()
            await until { controller.state == .idle }
            XCTAssertGreaterThan(scoreCalls.count, 0, "quiet take that never invoked cleaned ASR still owns the engine session")
            let inserted = await inserter.insertedTexts
            XCTAssertEqual(inserted, ["Мы идём в магазин"])
        }
    }

    private final class Follower: TakeSoundFollowing, @unchecked Sendable {
        private let lock = NSLock()
        private var events: [String] = []
        var all: [String] { lock.withLock { events } }
        private func note(_ event: String) { lock.withLock { events.append(event) } }
        func hear(_ samples: [Float]) { note("heard \(samples.count)") }
        func stretchEnded(_ count: Int) { note("cut \(count)") }
        func takeIsOver() { note("over") }
        func forget() { note("forgotten") }
    }

    /// Who works ahead hears the take with and without a cleaner, learns of its
    /// cuts, and lets go of it at the end.
    func testAFollowerHearsTheTakeAndItsCuts() async {
        let sound = [Float](repeating: 0.2, count: 32_000)
        let capture = Capture(samples: sound, file: URL(fileURLWithPath: "/tmp/vc-follower.wav"))
        let follower = Follower()
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
            transcribeSamples: { _ in ASRResult(text: "plain", audioDuration: 1, processingDuration: 0) },
            inserter: FakeInserter(),
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() }
        )
        controller.soundFollower = { follower }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await until { controller.state == .listening }
        await capture.emit(Array(sound.prefix(16_000)))
        await until { follower.all.count == 1 }
        await capture.commit(Array(sound.prefix(12_000)))
        await until { follower.all.count == 2 }
        controller.stop()
        await until { controller.state == .idle }
        XCTAssertEqual(follower.all, ["heard 16000", "cut 12000", "over", "forgotten"])
    }

    func testStopLiveChecksRunsAfterFreezeAndBeforePlainRecognition() async {
        let plainAudio = [Float](repeating: 0.2, count: 32_000)
        let capture = Capture(samples: plainAudio, file: URL(fileURLWithPath: "/tmp/vc-stop-live.wav"))
        let inserter = FakeInserter()
        let order = EventOrder()
        let take = ScriptedTake(
            touchedRecognizer: false,
            onStopLiveChecks: { order.record("stopLiveChecks") },
            onFinish: { _, _ in
                order.record("finish")
                return nil
            }
        )

        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
            transcribeSamples: { _ in
                order.record("transcribeSamples")
                return ASRResult(text: "plain", audioDuration: 2, processingDuration: 0.01, usedSpeakerConditioning: true)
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
        await until { controller.state == .idle }

        XCTAssertEqual(take.stopLiveChecksCalls, 1)
        XCTAssertEqual(take.over?.count, 32_000)
        XCTAssertEqual(take.over?.isReadWhole, true)
        XCTAssertEqual(order.all, ["stopLiveChecks", "transcribeSamples", "finish"])
    }

    func testFileBackedTenMinuteTakeWithNilBufferedSamplesSkipsCleanerCleanly() async {
        let capture = Capture(samples: nil, file: URL(fileURLWithPath: "/tmp/vc-10min.wav"), duration: 600)
        let inserter = FakeInserter()
        let take = ScriptedTake(touchedRecognizer: false) { _, _ in
            XCTFail("finish must not run when bufferedSamples is nil past the PCM cap")
            return nil
        }

        let controller = DictationController(
            capture: capture,
            transcribe: { _ in
                ASRResult(text: "ten minute dictation", audioDuration: 600, processingDuration: 0.1, usedSpeakerConditioning: true)
            },
            transcribeSamples: { _ in
                XCTFail("file-backed take uses transcribe(url)")
                return ASRResult(text: "", audioDuration: 0, processingDuration: 0)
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
        await until { controller.state == .idle }

        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, ["Ten minute dictation"])
        XCTAssertEqual(take.stopLiveChecksCalls, 1)
        XCTAssertNil(take.over)
        XCTAssertEqual(take.finishes, 0)
        XCTAssertGreaterThanOrEqual(take.cancellations, 1)
    }

    /// The microphone keeps the last sink it was given until the next take. The
    /// voice and the sound of the take before must not stay with it.
    func testNothingKeepsATakeAfterItsEnd() async {
        let capture = Capture(samples: [Float](repeating: 0.2, count: 32_000), file: URL(fileURLWithPath: "/tmp/vc-kept.wav"))
        let controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
            transcribeSamples: { _ in
                ASRResult(text: "plain", audioDuration: 2, processingDuration: 0.01, usedSpeakerConditioning: true)
            },
            inserter: FakeInserter(),
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() }
        )
        weak var kept: ScriptedTake?
        controller.voiceCleaner = {
            let take = ScriptedTake { _, _ in nil }
            kept = take
            return VoiceCleanerSource { take }
        }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await until { controller.state == .listening }
        await capture.emit([Float](repeating: 0.2, count: 1_600))
        // It hears on a queue of its own, so not at once.
        await until { kept?.heardSamples.count == 1_600 }
        controller.stop()
        await until { controller.state == .idle }
        await until { kept == nil }
        XCTAssertNil(kept)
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

    func testChangedOwnerWhileHelperListensRestoresPlainReading() async {
        let changed = ExpectationFlag()
        let ear = SecondEarSource(taught: [], readers: [.russian: { _, _ in
            changed.mark()
            return nil
        }])
        let take = ScriptedTake(ownerValid: { !changed.isSet }) { samples, _ in
            CleanedTakeReading(
                result: ASRResult(text: "мы идем в магазин", audioDuration: 2, processingDuration: 0.01,
                                  usedSpeakerConditioning: true),
                cleanedSamples: samples
            )
        }
        let result = await landing(of: take, secondEar: ear)
        XCTAssertTrue(changed.isSet)
        XCTAssertEqual(result.texts, ["Мы идём в школу"])
    }

    func testOneWordIsEnoughAfterCleanup() async {
        let result = await landing(of: ScriptedTake { samples, _ in
            CleanedTakeReading(
                result: ASRResult(text: "Yes", audioDuration: 2, processingDuration: 0.01, usedSpeakerConditioning: true),
                cleanedSamples: samples
            )
        }, secondEar: nil)
        XCTAssertEqual(result.texts, ["Yes"])
    }

    func testHyphenatedAnswerSurvivesCleanup() async {
        let result = await landing(of: ScriptedTake { samples, _ in
            CleanedTakeReading(
                result: ASRResult(text: "Uh-uh.", audioDuration: 2, processingDuration: 0.01, usedSpeakerConditioning: true),
                cleanedSamples: samples
            )
        }, secondEar: nil)
        XCTAssertEqual(result.texts, ["Uh-uh."])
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

    /// Where the person is the loudest, nobody reads anything cleaned in a take the
    /// second one leads, and nobody waits for the cleaner.
    func testATakeTheSecondEarLeadsIsReadAsRecorded() async {
        let take = russianTake { Self.half($0) }
        let led = await led(take)
        XCTAssertEqual(led.texts, ["Мы идём в школу"])
        XCTAssertEqual(led.read, [0.2])
        XCTAssertEqual(led.voices, [Self.voice(0.6)])
        XCTAssertEqual(take.finishes, 0)
        XCTAssertEqual(take.halfCleanings, 0)
        XCTAssertEqual(take.cancellations, 1)
        XCTAssertEqual(voiceCleanerReports.count, 0)
    }

    /// Where somebody else is heard over the person, it reads the half cleaned take
    /// once, with the Lock's numbers for that sound. Whose words may stand is still
    /// asked of the take as it was recorded.
    func testWhereSomebodyIsLouderTheLeadingEarReadsTheHalfCleanedTake() async {
        let take = russianTake { Self.half($0, by: Self.voice(0)) }
        let led = await led(take, by: Self.voice(0.3))
        XCTAssertEqual(led.texts, ["Мы идём в школу"])
        XCTAssertEqual(led.read.last, 0.7)
        XCTAssertEqual(led.voices, [Self.voice(0)])
        XCTAssertEqual(take.finishes, 0, "Voice 5.1 never reads it")
        XCTAssertEqual(take.cancellations, 1)
        XCTAssertEqual(voiceCleanerReports.map(\.usedCleaned), [true])
        XCTAssertEqual(voiceCleanerReports.map(\.timedOut), [false])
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

    /// The cleaner was never asked about whispers.
    func testAWhisperedTakeIsLedAsItWasRecorded() async {
        let take = russianTake { Self.half($0) }
        let led = await led(take, by: Self.voice(0.3, whispered: true))
        XCTAssertEqual(led.read.last, 0.2)
        XCTAssertEqual(take.halfCleanings, 0)
    }

    /// With the Lock on, the first one hears nobody while the person speaks
    /// among others. The second one, which does, writes the take alone.
    func testWhereTheFirstHearsNobodyTheLeadingEarWritesWhatThePersonSays() async {
        let take = russianTake { Self.half($0, likeness: 0.6) }
        let led = await led(take, first: [])
        XCTAssertEqual(led.texts, ["Мы идём в школу"])
        XCTAssertEqual(led.read, [0.7], "the half cleaned take, once")
        XCTAssertEqual(led.voices, [Self.voice(0.5)])
        XCTAssertEqual(take.finishes, 0, "Voice 5.1 never reads it")
        XCTAssertEqual(take.halfCleanings, 1)
        XCTAssertEqual(take.cancellations, 1)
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

    func testATakeWithoutAWordStaysOneWhereNobodyElseSpokeOrTheOtherOneIsNoHelp() async {
        let alone = await led(russianTake(), first: [])
        XCTAssertEqual(alone.texts, [])
        XCTAssertEqual(alone.read, [])
        let silent = await led(russianTake { Self.half($0, likeness: 0.6) }, first: [], second: [])
        XCTAssertEqual(silent.texts, [])
        XCTAssertEqual(silent.read, [0.7])
        // It writes English in Latin letters, and that is not its language.
        let english = [ASRResult.Word(text: "Good", start: 0, end: 0.4, confidence: 1), .init(text: "morning", start: 0.4, end: 1, confidence: 1)]
        let latin = await led(russianTake { Self.half($0, likeness: 0.6) }, first: [], second: english)
        XCTAssertEqual(latin.texts, [])
    }

    func testNobodyWaitsLongerForATakeWithoutAWord() async {
        let late = russianTake { samples in
            try? await Task.sleep(for: .seconds(20))
            return Self.half(samples, likeness: 0.6)
        }
        let led = await led(late, limit: .seconds(1), first: [])
        XCTAssertEqual(led.texts, [])
        XCTAssertLessThan(led.after, .seconds(2))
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

    func testSecondEarAfterALateCleanerStaysWithinTheSame1500ms() async {
        let slowEar = SecondEarSource(taught: [], readers: [.russian: { _, _ in
            try? await Task.sleep(for: .milliseconds(700))
            return nil
        }])
        // The cleaner never answers.
        let stalled = await landing(of: ScriptedTake { _, _ in
            try? await Task.sleep(for: .seconds(4))
            return nil
        }, secondEar: slowEar)
        XCTAssertEqual(stalled.texts, ["Мы идём в школу"])
        XCTAssertLessThanOrEqual(stalled.after, VoiceCleanerSource.postKeyUpLimit)

        // It says no after 1.1 s, and then the second one is asked.
        let declined = await landing(of: ScriptedTake { _, _ in
            try? await Task.sleep(for: .milliseconds(1_100))
            return nil
        }, secondEar: slowEar)
        XCTAssertEqual(declined.texts, ["Мы идём в школу"])
        XCTAssertLessThanOrEqual(declined.after, VoiceCleanerSource.postKeyUpLimit)

        // Half of the time went into the plain reading.
        let late = await landing(of: ScriptedTake { _, _ in nil }, secondEar: slowEar, plainAfter: .milliseconds(900))
        XCTAssertEqual(late.texts, ["Мы идём в школу"])
        XCTAssertLessThanOrEqual(late.after, VoiceCleanerSource.postKeyUpLimit)
    }

    func testDecidingByEarAfterTheCleanerStaysWithinTheSame1500ms() async {
        let ear = SecondEarSource(
            taught: [], asksTheVoice: [.russian], readers: [.russian: { _, _ in "мы идем в магазин" }]
        )
        let result = await landing(
            of: ScriptedTake(touchedRecognizer: false) { _, _ in nil },
            secondEar: ear,
            scoreSpan: { _, _, _ in Thread.sleep(forTimeInterval: 1); return -1 }
        )
        XCTAssertEqual(result.texts, ["Мы идём в школу"])
        XCTAssertLessThanOrEqual(result.after, VoiceCleanerSource.postKeyUpLimit)
    }

    func testWithoutACleanerTheSecondEarKeepsItsOwnTime() async {
        var ear = SecondEarSource(taught: [], readers: [.russian: { _, _ in
            try? await Task.sleep(for: .milliseconds(1_700))
            return "мы идем в школу"
        }])
        ear.limit = { _ in .seconds(5) }
        let result = await landing(of: nil, secondEar: ear)
        XCTAssertGreaterThanOrEqual(result.after, .milliseconds(1_700))
    }

    func testQueuedPlainReadingDoesNotWaitForStalledCleaner() async {
        await checkQueuedReading(firstDelay: .milliseconds(700))
        // The cleaner is already waiting when the next key comes up.
        await checkQueuedReading(firstDelay: .milliseconds(50))
    }

    private func checkQueuedReading(firstDelay: Duration) async {
        let audio = [Float](repeating: 0.2, count: 16_000)
        let calls = TakeCounter()
        let inserter = FakeInserter()
        let controller = DictationController(
            capture: Capture(samples: audio, file: URL(fileURLWithPath: "/tmp/vc-pair.wav")),
            transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
            transcribeSamples: { _ in
                let text = calls.next() == 1 ? "first" : "second"
                try await Task.sleep(for: text == "first" ? firstDelay : .milliseconds(700))
                return ASRResult(text: text, audioDuration: 1, processingDuration: 0.7)
            },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds()
        )
        controller.voiceCleaner = { VoiceCleanerSource { ScriptedTake { _, _ in
            try? await Task.sleep(for: .seconds(5))
            return nil
        } } }
        var landed: [ContinuousClock.Instant] = []
        controller.onTextInserted = { _ in landed.append(.now) }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await until { controller.state == .listening }
        controller.stop()
        await until { calls.count == 1 }
        try? await Task.sleep(for: .milliseconds(50))
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try? await Task.sleep(for: .milliseconds(300))
        let released = ContinuousClock.now
        controller.stop()
        await until { controller.state == .idle && !controller.isTakeWaiting }
        let texts = await inserter.insertedTexts
        XCTAssertEqual(texts, ["First", "Second"])
        XCTAssertEqual(landed.count, 2)
        XCTAssertLessThanOrEqual(released.duration(to: landed.last ?? .now), VoiceCleanerSource.postKeyUpLimit)
    }

    /// The time of a take that was said while the one before was cleaned counts
    /// from its own release, not from its turn.
    func testATakeThatWaitedItsTurnCountsFromItsOwnRelease() async {
        let audio = [Float](repeating: 0.2, count: 32_000)
        let inserter = FakeInserter()
        let created = TakeCounter()
        let firstEntered = ExpectationFlag()
        let controller = DictationController(
            capture: Capture(samples: audio, file: URL(fileURLWithPath: "/tmp/vc-queued.wav")),
            transcribe: { _ in ASRResult(text: "", audioDuration: 0, processingDuration: 0) },
            transcribeSamples: { _ in
                ASRResult(text: "plain", audioDuration: 2, processingDuration: 0.01, usedSpeakerConditioning: true)
            },
            inserter: inserter,
            overlay: FakeOverlay(),
            sounds: FakeSounds(),
            pipeline: { _ in TextPipeline() }
        )
        controller.voiceCleaner = {
            VoiceCleanerSource {
                let id = created.next()
                return ScriptedTake { _, _ in
                    if id == 1 { firstEntered.mark() }
                    try? await Task.sleep(for: .milliseconds(900))
                    return CleanedTakeReading(
                        result: ASRResult(text: "cleaned \(id)", audioDuration: 2, processingDuration: 0.01),
                        cleanedSamples: audio
                    )
                }
            }
        }
        var landed: [ContinuousClock.Instant] = []
        controller.onTextInserted = { _ in landed.append(.now) }

        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        await until { controller.state == .listening }
        controller.stop()
        await until { firstEntered.isSet }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        let released = ContinuousClock.now
        controller.stop()
        await until { controller.state == .idle && !controller.isTakeWaiting }

        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted, ["Cleaned 1", "Plain"])
        XCTAssertLessThanOrEqual(released.duration(to: landed.last ?? .now), VoiceCleanerSource.postKeyUpLimit)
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

    private actor AsyncGate {
        private var opened = false
        private var waiters: [CheckedContinuation<Void, Never>] = []
        func wait() async {
            if opened { return }
            await withCheckedContinuation { waiters.append($0) }
        }
        func open() {
            opened = true
            let w = waiters
            waiters = []
            w.forEach { $0.resume() }
        }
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

    func testRevokedHalfCleanedRussianReadingLeavesTheOriginalWords() async {
        let revoked = ExpectationFlag()
        let take = ScriptedTake(ownerValid: { !revoked.isSet }) { _, _ in nil }
        take.onHalfCleaned = { Self.half($0) }
        var source = SecondEarSource(taught: [], readers: [.russian: { _, _ in nil }])
        source.leading = LeadingEarSource(voice: { _ in Self.voice(0.3) }) { samples, _, _ in
            if samples.first == 0.7 { revoked.mark() }
            return [Array(Self.russianWords.dropLast()) + [.init(text: "магазин", start: 0.6, end: 1.0)]]
        }
        let result = await landing(of: take, secondEar: source)
        XCTAssertTrue(revoked.isSet)
        XCTAssertEqual(result.texts, ["Мы идём в школу"])
        XCTAssertFalse(voiceCleanerReports.contains(where: \.usedCleaned))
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
