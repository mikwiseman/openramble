import DictationCore
import Foundation
import XCTest
@testable import LocalASR

/// The recognizer Intel Macs ship with. It runs on Apple silicon too, on the
/// engine's Arm kernels, so these tests run on either Mac.
///
/// The tests that need a model take the one under `WAI_MODELS_ROOT`, as the
/// end-to-end tests do, and a sentence by one of macOS's voices. Without a model
/// they are skipped. Another model or another recording:
///
/// ```
/// OPENRAMBLE_TEST_MODEL_DIR=/path/to/revision \
/// OPENRAMBLE_TEST_AUDIO=/path/to/take.wav \
///   swift test --package-path Packages/LocalASR --filter OreAdapterTests
/// ```
final class OreAdapterTests: XCTestCase {
    func testEveryPlatformShipsOpenRambleOwnEngine() {
        let engine = LocalTranscriber.shippingEngine()
        XCTAssertTrue(engine is OreAdapter)
    }

    func testTheSingleModelFileIsFound() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ore-find-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("x".utf8).write(to: directory.appendingPathComponent("parakeet-ultra-Q4_K_M.gguf"))
        try Data("x".utf8).write(to: directory.appendingPathComponent("README.md"))
        let found = try ParakeetInput.modelFile(in: directory)
        XCTAssertEqual(found.lastPathComponent, "parakeet-ultra-Q4_K_M.gguf")
    }

    func testEmptyAndDuplicateModelDirectoriesFailClosed() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ore-dup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("x".utf8).write(to: directory.appendingPathComponent("README.md"))
        XCTAssertThrowsError(try ParakeetInput.modelFile(in: directory)) { error in
            guard case ASREngineError.modelsUnavailable = error else {
                return XCTFail("expected modelsUnavailable, got \(error)")
            }
        }
        try Data("x".utf8).write(to: directory.appendingPathComponent("a.gguf"))
        try Data("x".utf8).write(to: directory.appendingPathComponent("b.gguf"))
        XCTAssertThrowsError(try ParakeetInput.modelFile(in: directory)) { error in
            guard case let ASREngineError.modelsUnavailable(message) = error else {
                return XCTFail("expected modelsUnavailable, got \(error)")
            }
            XCTAssertTrue(message.contains("2"), message)
        }
    }

    func testRequiredSampleRateMatchesEngine() {
        XCTAssertEqual(OreAdapter.requiredSampleRate, 16_000)
    }

    func testShippingVoice51KeepsTheReleasedAppleDecoder() throws {
        XCTAssertEqual(try ModelManifest.bundled().modelID, "openramble-voice-v5-gguf")
        XCTAssertEqual(OreAdapter.defaultBeamWidth, 1)
    }

    func testTheTableOfUsualSpellingsTravelsWithThePackage() throws {
        let table = try XCTUnwrap(OreAdapter.usualSpelling())
        defer { munmap(UnsafeMutableRawPointer(mutating: table.baseAddress), table.count) }
        XCTAssertEqual(table.prefix(4).map { $0 }, Array("ORS1".utf8))
    }

    /// Half a minute of sound takes about as long as a dictation may wait for
    /// a second listen. With that limit the same file came out in two ways,
    /// found by the check of the finished 0.69.0 image.
    func testNoClockDecidesAboutTheWordsOfAFile() {
        XCTAssertEqual(OreAdapter.listeningAgain(marks: true, isDictation: true), 300)
        XCTAssertEqual(OreAdapter.listeningAgain(marks: true, isDictation: false), 0, "a file")
        XCTAssertEqual(OreAdapter.listeningAgain(marks: false, isDictation: true), 0, "words still being said")
    }

    func testRecognizingBeforeAModelIsLoadedSaysSo() async {
        let adapter = OreAdapter()
        do {
            _ = try await adapter.transcribe(samples: [Float](repeating: 0, count: 16_000))
            XCTFail("an adapter with no model recognized something")
        } catch ASREngineError.modelsNotLoaded {
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    func testWarmUpAndEmptyBufferAndUnloadFailSafeWithoutModel() async {
        let adapter = OreAdapter()
        do {
            try await adapter.warmUpInference()
            XCTFail("warm-up without model succeeded")
        } catch ASREngineError.modelsNotLoaded {
        } catch {
            XCTFail("unexpected error: \(error)")
        }
        do {
            _ = try await adapter.transcribe(samples: [])
            XCTFail("empty buffer succeeded")
        } catch ASREngineError.modelsNotLoaded {
        } catch ASREngineError.unsupportedAudioFormat {
        } catch {
            XCTFail("unexpected error: \(error)")
        }
        await adapter.unload()
        let loaded = await adapter.isLoaded
        XCTAssertFalse(loaded)
    }

    func testControlCallsBeforeModelLoadAreSafeNoOps() async {
        let adapter = OreAdapter(gpuEnabled: false)
        adapter.setGPUEnabledImmediately(true)
        adapter.wakeGPUImmediately()
        adapter.prewarmGPUImmediately()
        await adapter.setGPUEnabled(false)
        await adapter.setActiveCPUThreads(1)
        await adapter.setActiveCPUThreads(0)
        await adapter.trimMemory()
        let kernels = await adapter.kernels
        let threads = await adapter.activeThreads
        XCTAssertNil(kernels)
        XCTAssertNil(threads)
        let probs = try? await adapter.speechProbabilities(samples: [Float](repeating: 0, count: 16_000))
        XCTAssertNil(probs)
        let hasSpeech = try? await adapter.hasSpeechAfter(cutSample: 8_000, in: [Float](repeating: 0, count: 16_000))
        XCTAssertNil(hasSpeech)
        XCTAssertNil(adapter.scoreSpanSynchronously("Qwen", startMs: 0, endMs: 500))
    }

    func testAFileThatIsNotAModelFailsToLoadWithAReason() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ore-adapter-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("not a model".utf8).write(to: directory.appendingPathComponent("model.gguf"))

        let adapter = OreAdapter()
        do {
            try await adapter.loadModels(from: directory)
            XCTFail("a file that is not a model loaded")
        } catch let ASREngineError.modelsUnavailable(reason) {
            XCTAssertFalse(reason.isEmpty)
        }
        let loaded = await adapter.isLoaded
        XCTAssertFalse(loaded)
    }

    /// Runs real audio through OreAdapter and checks the active backend
    /// ("metal" on Apple silicon macOS, CPU kernels elsewhere), determinism,
    /// and word timestamp contract.
    func testLiveRecognitionUsesExpectedBackendAndIsDeterministic() async throws {
        let directory = try modelDirectory()
        let samples = Array(try audioSamples().prefix(15 * 16_000))

        let adapter = OreAdapter()
        try await adapter.loadModels(from: directory)
        try await adapter.warmUpInference()
        let kernels = await adapter.kernels
        #if os(macOS) && arch(arm64)
        XCTAssertEqual(kernels, "metal")
        #endif
        let first = try await adapter.transcribe(samples: samples)
        let second = try await adapter.transcribe(samples: samples)
        print("[ore] kernels=\(kernels ?? "?") first=\(first.processingDuration) second=\(second.processingDuration)")
        XCTAssertFalse(first.text.isEmpty)
        XCTAssertEqual(first.text, second.text)
        XCTAssertTrue(first.words.isEmpty, "ordinary dictation must not ask for timestamps")
        await adapter.unload()
    }

    func testABatchKeepsItsOrderItsWordTimesAndYieldsToPriority() async throws {
        let adapter = OreAdapter()
        try await adapter.loadModels(from: try modelDirectory())
        let audio = try audioSamples()
        let clips = [Array(audio.prefix(15 * 16_000)), Array(audio.prefix(9 * 16_000))]
        var reference: [ASRResult] = []
        for clip in clips { reference.append(try await adapter.transcribe(samples: clip, timestamps: true)) }

        let batch = try await adapter.transcribe(batch: clips, timestamps: true)
        XCTAssertEqual(batch.count, clips.count)
        for index in batch.indices {
            let result = try batch[index].get()
            XCTAssertEqual(result.text, reference[index].text)
            XCTAssertFalse(result.words.isEmpty)
            XCTAssertEqual(result.words.map(\.text).joined(separator: " "), result.text)
            var previous = 0.0
            for word in result.words {
                XCTAssertGreaterThanOrEqual(word.start, previous)
                XCTAssertGreaterThanOrEqual(word.end, word.start)
                XCTAssertLessThanOrEqual(word.end, result.audioDuration)
                previous = word.start
            }
        }

        // Priority is a yield, not a poisoned model or a successful empty result.
        let yielded = try await adapter.transcribe(batch: clips, shouldYield: { true })
        for result in yielded {
            guard case .failure(.cancelled) = result else { return XCTFail("priority did not yield") }
        }
        let next = try await adapter.transcribe(samples: clips[0])
        XCTAssertEqual(next.text, reference[0].text)
        await adapter.unload()
    }

    /// A taught word that is not in the take changes nothing, and taking the
    /// words away again gives the first text back.
    func testTaughtWordsAreSetAndCleared() async throws {
        let adapter = OreAdapter()
        try await adapter.loadModels(from: try modelDirectory())
        let samples = Array(try audioSamples().prefix(9 * 16_000))
        let plain = try await adapter.transcribe(samples: samples)

        await adapter.setVocabulary(["Zyxwvut Qponml", "  "])
        let taught = try await adapter.transcribe(samples: samples)
        XCTAssertEqual(taught.text, plain.text)

        await adapter.setVocabulary([])
        let cleared = try await adapter.transcribe(samples: samples)
        XCTAssertEqual(cleared.text, plain.text)
        await adapter.unload()
    }

    /// How sure the engine was of a word is said only when somebody asks, and
    /// asking changes neither the words nor their times.
    func testCertaintyIsReportedOnlyWhenAsked() async throws {
        let adapter = OreAdapter()
        try await adapter.loadModels(from: try modelDirectory())
        let samples = Array(try audioSamples().prefix(15 * 16_000))
        let plain = try await adapter.transcribe(samples: samples, timestamps: true)
        XCTAssertFalse(plain.words.isEmpty)
        XCTAssertTrue(plain.words.allSatisfy { $0.confidence == nil })

        let asked = try await adapter.transcribe(
            batch: [samples], timestamps: true, speakerConditioning: nil, certainty: true
        )[0].get()
        XCTAssertTrue(asked.words.allSatisfy { (0...1).contains($0.confidence ?? -1) })
        XCTAssertTrue(Set(asked.words.map(\.confidence)).count > 1)
        XCTAssertTrue(asked.text == plain.text)
        XCTAssertTrue(asked.words.map { [$0.start, $0.end] } == plain.words.map { [$0.start, $0.end] })

        let after = try await adapter.transcribe(samples: samples, timestamps: true)
        XCTAssertTrue(after.words == plain.words)
        await adapter.unload()
    }

    /// The languages a person writes in change nothing in a take of many
    /// words, whichever they are.
    func testLanguagesLeaveALongTakeAlone() async throws {
        let adapter = OreAdapter()
        try await adapter.loadModels(from: try modelDirectory())
        let samples = Array(try audioSamples().prefix(9 * 16_000))
        let plain = try await adapter.transcribe(samples: samples)

        await adapter.setLanguages(["en", "ru"])
        let known = try await adapter.transcribe(samples: samples)
        XCTAssertEqual(known.text, plain.text)

        await adapter.setLanguages([])
        let cleared = try await adapter.transcribe(samples: samples)
        XCTAssertEqual(cleared.text, plain.text)
        await adapter.unload()
    }

    func testAVeryShortTakeIsAccepted() async throws {
        let adapter = OreAdapter()
        try await adapter.loadModels(from: try modelDirectory())
        let result = try await adapter.transcribe(samples: [Float](repeating: 0, count: 200))
        XCTAssertEqual(result.audioDuration, 200.0 / 16_000, accuracy: 1e-9)
        await adapter.unload()
    }

    /// Toggling Metal off and back on, trimming scratch memory, and stepping CPU
    /// threads down to 1 and back to default must preserve transcription output
    /// and taught vocabulary on the same open session.
    func testDynamicGPUToggleTrimAndThreadCapPreserveOutput() async throws {
        let directory = try modelDirectory()
        let samples = Array(try audioSamples().prefix(8 * 16_000))

        let adapter = OreAdapter(gpuEnabled: false)
        try await adapter.loadModels(from: directory)
        let cpuKernels = await adapter.kernels
        XCTAssertNotEqual(cpuKernels, "metal")
        let defaultThreads = await adapter.activeThreads ?? 0
        XCTAssertGreaterThanOrEqual(defaultThreads, 1)

        await adapter.setActiveCPUThreads(1)
        let throttledThreads = await adapter.activeThreads
        XCTAssertEqual(throttledThreads, 1)
        let cpuResult = try await adapter.transcribe(samples: samples)
        XCTAssertFalse(cpuResult.text.isEmpty)

        await adapter.setActiveCPUThreads(0)
        let restoredThreads = await adapter.activeThreads
        XCTAssertEqual(restoredThreads, defaultThreads)

        await adapter.trimMemory()
        let stillLoaded = await adapter.isLoaded
        XCTAssertTrue(stillLoaded)

        adapter.setGPUEnabledImmediately(true)
        #if (os(macOS) || os(iOS)) && arch(arm64)
        let gpuKernels = await adapter.kernels
        XCTAssertEqual(gpuKernels, "metal")
        #endif
        adapter.wakeGPUImmediately()
        adapter.prewarmGPUImmediately()
        let gpuResult = try await adapter.transcribe(samples: samples)
        XCTAssertFalse(gpuResult.text.isEmpty)

        await adapter.trimMemory()
        adapter.wakeGPUImmediately()
        adapter.prewarmGPUImmediately()
        let afterTrimResult = try await adapter.transcribe(samples: samples)
        XCTAssertEqual(afterTrimResult.text, gpuResult.text)

        adapter.setGPUEnabledImmediately(false)
        let backToCPU = try await adapter.transcribe(samples: samples)
        XCTAssertEqual(backToCPU.text, cpuResult.text)
        await adapter.unload()
    }

    func testAnIsolatedChirpStaysEmptyButQuietAndRepeatedSpeechSurvive() async throws {
        let directory = try modelDirectory()
        let speech = Array(try audioSamples().prefix(8 * 16_000))
        let adapter = OreAdapter()
        try await adapter.loadModels(from: directory)
        defer { Task { await adapter.unload() } }

        // A rising tone with a smooth attack and decay. It has enough dynamic
        // range to trigger onset recovery even though there are no words.
        var chirp = [Float](repeating: 0, count: 32_000)
        for i in 0..<6_800 {
            let t = Double(i) / 6_800
            let phase = Double(i) * (2 * Double.pi * 240 / 16_000) * (1 + 0.4 * t)
            let envelope = sin(Double.pi * t)
            let sample = 14_000 * sin(phase) * envelope * envelope
            chirp[2_400 + i] = Float(Int16(sample)) / 32_768
        }
        let noise = try await adapter.transcribe(samples: chirp)
        XCTAssertTrue(noise.text.isEmpty, "a chirp created text")

        let plain = try await adapter.transcribe(samples: speech)
        let words = plain.text.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        XCTAssertFalse(words.isEmpty)
        let quietStart = speech.enumerated().map { i, sample in
            sample * min(1, 0.06 + Float(i) / 9_600)
        }
        let quiet = try await adapter.transcribe(samples: quietStart)
        let first = quiet.text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).first
        XCTAssertTrue(first?.lowercased() == words.first?.lowercased(), "quiet onset was lost")

        let twice = speech + [Float](repeating: 0, count: 12_800) + speech
        let repeated = try await adapter.transcribe(samples: twice)
        let count = repeated.text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).count
        XCTAssertGreaterThanOrEqual(count, words.count * 2 - 1, "repeated speech was lost")
    }

    func testNeuralVADDetectsQuietTrailingSpeechAndIgnoresSilence() async throws {
        let directory = try modelDirectory()
        let raw = try audioSamples()
        let rawPeak = raw.reduce(Float(0)) { max($0, abs($1)) }
        let scale: Float = rawPeak > 1e-6 ? (0.25 / rawPeak) : 1.0
        let speech = raw.prefix(3 * 16_000).map { $0 * scale } // -12 dBFS
        // The loudest second: a clip may begin with a breath or a pause.
        func energy(_ start: Int) -> Float { raw[start..<start + 16_000].reduce(0) { $0 + $1 * $1 } }
        let loudest = try XCTUnwrap(stride(from: 0, through: raw.count - 16_000, by: 4_000).max { energy($0) < energy($1) })
        let quietWord = raw[loudest..<loudest + 16_000].map { $0 * scale * 0.25 } // -24 dBFS

        let adapter = OreAdapter()
        try await adapter.loadModels(from: directory)
        defer { Task { await adapter.unload() } }

        // Speech + 1.0 s trailing silence -> cut 400 ms after speech must report NO speech after cut.
        let cutSample = speech.count + 6_400
        let silentTail = speech + [Float](repeating: 0, count: 16_000)
        guard let probs = try await adapter.speechProbabilities(samples: silentTail) else {
            throw XCTSkip("loaded model has no neural VAD head")
        }
        XCTAssertGreaterThan(probs.probabilities.count, 10)
        XCTAssertEqual(probs.frameSamples, 1280)
        let speechInSilence = try await adapter.hasSpeechAfter(cutSample: cutSample, in: silentTail)
        XCTAssertEqual(speechInSilence, false, "trailing silence after 400 ms pad must not trigger VAD")

        // Speech + 0.5 s pause + quiet (-24 dBFS) trailing speech + 0.5 s silence
        // -> cut 400 ms after speech (100 ms before quietWord) MUST detect the quiet trailing speech.
        let quietTail = speech
            + [Float](repeating: 0, count: 8_000)
            + quietWord
            + [Float](repeating: 0, count: 8_000)
        let speechInQuiet = try await adapter.hasSpeechAfter(cutSample: cutSample, in: quietTail)
        XCTAssertEqual(speechInQuiet, true, "-24 dBFS trailing word after cut must be detected by neural VAD")
    }

    func testScoreSpanRanksRecognizedWordAboveUnrelatedWordAndClearsOnMultiClipBatch() async throws {
        let directory = try modelDirectory()
        let samples = Array(try audioSamples().prefix(9 * 16_000))

        let adapter = OreAdapter()
        try await adapter.loadModels(from: directory)
        defer { Task { await adapter.unload() } }

        let result = try await adapter.transcribe(samples: samples, timestamps: true)
        guard let first = result.words.first else {
            return XCTFail("expected timed words from live audio")
        }
        let startMs = Int64((first.start * 1000.0).rounded())
        let endMs = Int64((first.end * 1000.0).rounded())

        let matched = adapter.scoreSpanSynchronously(first.text, startMs: startMs, endMs: endMs)
        let mismatched = adapter.scoreSpanSynchronously("xylophone", startMs: startMs, endMs: endMs)
        guard let matched, let mismatched else {
            return XCTFail("expected finite scores from ore_score_span")
        }
        XCTAssertGreaterThan(matched, mismatched)

        // Multi-clip batch must disable span scoring so frames cannot alias a different clip.
        _ = try await adapter.transcribe(batch: [samples, samples], timestamps: true)
        XCTAssertNil(adapter.scoreSpanSynchronously(first.text, startMs: startMs, endMs: endMs))
    }

    func testSpeakerConditioningDetectionAndDeferResetEndToEnd() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ore-ts-test-\(UUID().uuidString)", isDirectory: true)
        let legacyDir = root.appendingPathComponent("legacy", isDirectory: true)
        let tsDir = root.appendingPathComponent("ts", isDirectory: true)
        try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try Self.writeSyntheticGGUF(to: legacyDir.appendingPathComponent("legacy.gguf"), withTS: false)
        try Self.writeSyntheticGGUF(to: tsDir.appendingPathComponent("ts.gguf"), withTS: true)

        let clip: [Float] = (0..<16_000).map { i in
            let t = Float(i) / 16_000.0
            let env = 0.5 + 0.5 * sin(2.0 * Float.pi * 3.0 * t)
            let carrier = 0.15 * sin(2.0 * Float.pi * 180.0 * t)
                + 0.10 * sin(2.0 * Float.pi * 430.0 * t)
                + 0.08 * cos(2.0 * Float.pi * 910.0 * t)
                + 0.05 * sin(2.0 * Float.pi * 1_750.0 * t)
            return env * carrier
        }
        let owner = [Float](repeating: 1.0 / 16.0, count: OreSpeakerEngine.embeddingDimension)
        var fddt = [Float](repeating: 0, count: 13 * 4)
        fddt[0] = 1.0
        fddt[3] = 1.0
        let cond = try XCTUnwrap(SpeakerConditioning(ownerEmbedding: owner, fddt: fddt))

        for gpuEnabled in [false, true] {
            let legacy = OreAdapter(threadCount: 1, gpuEnabled: gpuEnabled)
            let unloadedFlag = await legacy.hasSpeakerConditioning
            XCTAssertFalse(unloadedFlag)
            XCTAssertFalse(legacy.hasSpeakerConditioningImmediately)
            let unloadedPostOff = await legacy.usePostFilter(voiceLockEnabled: false)
            let unloadedPostOn = await legacy.usePostFilter(voiceLockEnabled: true)
            XCTAssertFalse(unloadedPostOff)
            XCTAssertFalse(unloadedPostOn)

            try await legacy.loadModels(from: legacyDir)
            let legacyFlag = await legacy.hasSpeakerConditioning
            XCTAssertFalse(legacyFlag)
            XCTAssertFalse(legacy.hasSpeakerConditioningImmediately)
            let legacyPostOff = await legacy.usePostFilter(voiceLockEnabled: false)
            let legacyPostOn = await legacy.usePostFilter(voiceLockEnabled: true)
            XCTAssertFalse(legacyPostOff)
            XCTAssertTrue(legacyPostOn)
            let legacyResult = try await legacy.transcribe(
                samples: clip,
                timestamps: true,
                speakerConditioning: cond
            )
            XCTAssertFalse(legacyResult.usedSpeakerConditioning)
            await legacy.unload()

            let ts = OreAdapter(threadCount: 1, gpuEnabled: gpuEnabled)
            try await ts.loadModels(from: tsDir)
            let tsFlag = await ts.hasSpeakerConditioning
            XCTAssertTrue(tsFlag)
            XCTAssertTrue(ts.hasSpeakerConditioningImmediately)
            let tsPostOff = await ts.usePostFilter(voiceLockEnabled: false)
            let tsPostOn = await ts.usePostFilter(voiceLockEnabled: true)
            XCTAssertFalse(tsPostOff)
            XCTAssertFalse(tsPostOn)

            let uncondBefore = try await ts.transcribe(samples: clip, timestamps: true)
            XCTAssertFalse(uncondBefore.usedSpeakerConditioning)

            let conditioned = try await ts.transcribe(
                samples: clip,
                timestamps: true,
                speakerConditioning: cond
            )
            XCTAssertTrue(conditioned.usedSpeakerConditioning)
            XCTAssertNotEqual(
                conditioned.text,
                uncondBefore.text,
                "TS-FastConformer FiLM+FDDT conditioning must alter output (gpu=\(gpuEnabled))"
            )

            // Defer reset proof: immediately following unconditioned run matches baseline!
            let uncondAfter = try await ts.transcribe(samples: clip, timestamps: true)
            XCTAssertFalse(uncondAfter.usedSpeakerConditioning)
            XCTAssertEqual(uncondAfter.text, uncondBefore.text)
            await ts.unload()
            XCTAssertFalse(ts.hasSpeakerConditioningImmediately)
        }
    }

    private static func writeSyntheticGGUF(to url: URL, withTS: Bool) throws {
        let D: UInt64 = 32
        let DFF: UInt64 = 64
        let C: UInt64 = 32
        let NMELS: UInt64 = 8
        let KK: UInt64 = 3
        let PH: UInt64 = 8
        let JH: UInt64 = 8
        let NVOCAB: UInt64 = 3
        let NDUR: UInt64 = 2
        let JN: UInt64 = NVOCAB + NDUR
        let FILM_R: UInt64 = 4

        func appendU32(_ buf: inout Data, _ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { buf.append(contentsOf: $0) }
        }
        func appendI32(_ buf: inout Data, _ v: Int32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { buf.append(contentsOf: $0) }
        }
        func appendU64(_ buf: inout Data, _ v: UInt64) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { buf.append(contentsOf: $0) }
        }
        func appendF32(_ buf: inout Data, _ v: Float) {
            appendU32(&buf, v.bitPattern)
        }
        func appendStr(_ buf: inout Data, _ s: String) {
            let bytes = Data(s.utf8)
            appendU64(&buf, UInt64(bytes.count))
            buf.append(bytes)
        }
        func kvU32(_ buf: inout Data, _ k: String, _ v: UInt32) {
            appendStr(&buf, k); appendU32(&buf, 4); appendU32(&buf, v)
        }
        func kvI32(_ buf: inout Data, _ k: String, _ v: Int32) {
            appendStr(&buf, k); appendU32(&buf, 5); appendI32(&buf, v)
        }
        func kvF32(_ buf: inout Data, _ k: String, _ v: Float) {
            appendStr(&buf, k); appendU32(&buf, 6); appendF32(&buf, v)
        }
        func kvBool(_ buf: inout Data, _ k: String, _ v: Bool) {
            appendStr(&buf, k); appendU32(&buf, 7); buf.append(v ? 1 : 0)
        }
        func kvStr(_ buf: inout Data, _ k: String, _ v: String) {
            appendStr(&buf, k); appendU32(&buf, 8); appendStr(&buf, v)
        }

        var kv = Data()
        var nKV: UInt64 = 0
        kvStr(&kv, "general.architecture", "parakeet"); nKV += 1
        kvStr(&kv, "stt.parakeet.head_kind", "tdt"); nKV += 1
        kvStr(&kv, "stt.parakeet.encoder.att_context_style", "regular"); nKV += 1
        kvStr(&kv, "stt.parakeet.encoder.conv_norm_type", "batch_norm"); nKV += 1
        kvStr(&kv, "stt.parakeet.joint.activation", "relu"); nKV += 1
        kvStr(&kv, "stt.frontend.type", "mel"); nKV += 1
        kvStr(&kv, "stt.frontend.window", "hann"); nKV += 1
        kvStr(&kv, "stt.frontend.normalize", "per_feature"); nKV += 1
        kvU32(&kv, "stt.parakeet.encoder.n_layers", 1); nKV += 1
        kvU32(&kv, "stt.parakeet.encoder.d_model", UInt32(D)); nKV += 1
        kvU32(&kv, "stt.parakeet.encoder.n_heads", 2); nKV += 1
        kvU32(&kv, "stt.parakeet.encoder.d_ff", UInt32(DFF)); nKV += 1
        kvU32(&kv, "stt.parakeet.encoder.conv_kernel", UInt32(KK)); nKV += 1
        kvU32(&kv, "stt.parakeet.encoder.subsampling_factor", 8); nKV += 1
        kvU32(&kv, "stt.parakeet.encoder.subsampling_channels", UInt32(C)); nKV += 1
        kvBool(&kv, "stt.parakeet.encoder.use_bias", false); nKV += 1
        kvBool(&kv, "stt.parakeet.encoder.xscaling", false); nKV += 1
        kvI32(&kv, "stt.parakeet.encoder.att_context_left", -1); nKV += 1
        kvI32(&kv, "stt.parakeet.encoder.att_context_right", -1); nKV += 1
        kvU32(&kv, "stt.parakeet.predictor.hidden", UInt32(PH)); nKV += 1
        kvU32(&kv, "stt.parakeet.predictor.n_layers", 1); nKV += 1
        kvU32(&kv, "stt.parakeet.predictor.vocab", UInt32(NVOCAB)); nKV += 1
        kvU32(&kv, "stt.parakeet.joint.hidden", UInt32(JH)); nKV += 1
        kvU32(&kv, "stt.parakeet.joint.num_extra_outputs", UInt32(NDUR)); nKV += 1
        kvU32(&kv, "tokenizer.ggml.blank_token_id", UInt32(NVOCAB - 1)); nKV += 1
        kvU32(&kv, "stt.frontend.num_mels", UInt32(NMELS)); nKV += 1
        kvU32(&kv, "stt.frontend.sample_rate", 16_000); nKV += 1
        kvU32(&kv, "stt.frontend.n_fft", 512); nKV += 1
        kvU32(&kv, "stt.frontend.win_length", 400); nKV += 1
        kvU32(&kv, "stt.frontend.hop_length", 160); nKV += 1
        kvF32(&kv, "stt.frontend.f_min", 0.0); nKV += 1
        kvF32(&kv, "stt.frontend.f_max", 8_000.0); nKV += 1
        kvF32(&kv, "stt.frontend.pre_emphasis", 0.97); nKV += 1
        kvF32(&kv, "stt.frontend.dither", 0.0); nKV += 1
        appendStr(&kv, "stt.parakeet.tdt.durations")
        appendU32(&kv, 9); appendU32(&kv, 4); appendU64(&kv, 2)
        appendU32(&kv, 0); appendU32(&kv, 1); nKV += 1
        appendStr(&kv, "tokenizer.ggml.tokens")
        appendU32(&kv, 9); appendU32(&kv, 8); appendU64(&kv, 3)
        appendStr(&kv, "\u{2581}hello"); appendStr(&kv, "\u{2581}world"); appendStr(&kv, "<blk>"); nKV += 1
        if withTS {
            kvU32(&kv, "openramble.ts.has_film", 1); nKV += 1
            kvU32(&kv, "openramble.ts.film_dim", 256); nKV += 1
            kvU32(&kv, "openramble.ts.film_rank", UInt32(FILM_R)); nKV += 1
            kvU32(&kv, "openramble.ts.has_fddt", 1); nKV += 1
            kvU32(&kv, "openramble.ts.fddt_dim", 4); nKV += 1
        }

        var tensors: [(String, [UInt64], [Float])] = []
        func add(_ name: String, _ dims: [UInt64], _ values: [Float]) {
            tensors.append((name, dims, values))
        }
        let d = Int(D), dff = Int(DFF), c = Int(C), kk = Int(KK)
        let ph = Int(PH), jh = Int(JH), nv = Int(NVOCAB), jn = Int(JN), fr = Int(FILM_R)
        let ones = { (n: Int) in [Float](repeating: 1.0, count: n) }
        let zeros = { (n: Int) in [Float](repeating: 0.0, count: n) }

        add("enc.pre_encode.conv.0.weight", [3, 3, 1, C], [Float](repeating: 0.05, count: 9 * c))
        add("enc.pre_encode.conv.0.bias", [C], zeros(c))
        add("enc.pre_encode.conv.2.weight", [3, 3, 1, C], [Float](repeating: 0.05, count: 9 * c))
        add("enc.pre_encode.conv.2.bias", [C], zeros(c))
        add("enc.pre_encode.conv.3.weight", [1, 1, C, C], [Float](repeating: 0.05, count: c * c))
        add("enc.pre_encode.conv.3.bias", [C], zeros(c))
        add("enc.pre_encode.conv.5.weight", [3, 3, 1, C], [Float](repeating: 0.05, count: 9 * c))
        add("enc.pre_encode.conv.5.bias", [C], zeros(c))
        add("enc.pre_encode.conv.6.weight", [1, 1, C, C], [Float](repeating: 0.05, count: c * c))
        add("enc.pre_encode.conv.6.bias", [C], zeros(c))
        add("enc.pre_encode.out.weight", [C * (NMELS / 8), D], [Float](repeating: 0.1, count: c * Int(NMELS / 8) * d))
        add("enc.pre_encode.out.bias", [D], zeros(d))

        add("enc.blocks.0.norm_ff1.weight", [D], ones(d))
        add("enc.blocks.0.norm_ff1.bias", [D], zeros(d))
        add("enc.blocks.0.ff1.linear1.weight", [D, DFF], [Float](repeating: 0.02, count: d * dff))
        add("enc.blocks.0.ff1.linear2.weight", [DFF, D], [Float](repeating: 0.02, count: dff * d))
        add("enc.blocks.0.norm_attn.weight", [D], ones(d))
        add("enc.blocks.0.norm_attn.bias", [D], zeros(d))
        add("enc.blocks.0.attn.linear_q.weight", [D, D], [Float](repeating: 0.02, count: d * d))
        add("enc.blocks.0.attn.linear_k.weight", [D, D], [Float](repeating: 0.02, count: d * d))
        add("enc.blocks.0.attn.linear_v.weight", [D, D], [Float](repeating: 0.02, count: d * d))
        add("enc.blocks.0.attn.linear_out.weight", [D, D], [Float](repeating: 0.02, count: d * d))
        add("enc.blocks.0.attn.linear_pos.weight", [D, D], [Float](repeating: 0.02, count: d * d))
        add("enc.blocks.0.attn.pos_bias_u", [D / 2, 2], zeros(d))
        add("enc.blocks.0.attn.pos_bias_v", [D / 2, 2], zeros(d))
        add("enc.blocks.0.norm_conv.weight", [D], ones(d))
        add("enc.blocks.0.norm_conv.bias", [D], zeros(d))
        add("enc.blocks.0.conv.pointwise1.weight", [1, D, 2 * D], [Float](repeating: 0.02, count: 2 * d * d))
        add("enc.blocks.0.conv.depthwise.weight", [KK, 1, D], [Float](repeating: 0.1, count: kk * d))
        add("enc.blocks.0.conv.bn.weight", [D], ones(d))
        add("enc.blocks.0.conv.bn.bias", [D], zeros(d))
        add("enc.blocks.0.conv.bn.running_mean", [D], zeros(d))
        add("enc.blocks.0.conv.bn.running_var", [D], ones(d))
        add("enc.blocks.0.conv.pointwise2.weight", [1, D, D], [Float](repeating: 0.02, count: d * d))
        add("enc.blocks.0.norm_ff2.weight", [D], ones(d))
        add("enc.blocks.0.norm_ff2.bias", [D], zeros(d))
        add("enc.blocks.0.ff2.linear1.weight", [D, DFF], [Float](repeating: 0.02, count: d * dff))
        add("enc.blocks.0.ff2.linear2.weight", [DFF, D], [Float](repeating: 0.02, count: dff * d))
        add("enc.blocks.0.norm_out.weight", [D], ones(d))
        add("enc.blocks.0.norm_out.bias", [D], zeros(d))

        if withTS {
            add("enc.layers.0.spk_film.w1", [256, FILM_R], [Float](repeating: 0.25, count: 256 * fr))
            add("enc.layers.0.spk_film.b1", [FILM_R], ones(fr))
            add("enc.layers.0.spk_film.w2", [FILM_R, 2 * D], zeros(fr * 2 * d))
            add("enc.layers.0.spk_film.b2", [2 * D], zeros(2 * d))
            var fw = zeros(4 * 2 * d)
            fw[d * 4] = 20.0
            fw[(d + 1) * 4] = -20.0
            add("enc.layers.0.spk_fddt.w", [4, 2 * D], fw)
            add("enc.layers.0.spk_fddt.b", [2 * D], zeros(2 * d))
        }

        add("pred.embed.weight", [PH, NVOCAB], zeros(ph * nv))
        add("pred.lstm.0.Wx", [PH, 4 * PH], zeros(4 * ph * ph))
        add("pred.lstm.0.Wh", [PH, 4 * PH], zeros(4 * ph * ph))
        add("pred.lstm.0.bias", [4 * PH], zeros(4 * ph))
        var jEncW = zeros(d * jh)
        jEncW[0] = 5.0
        add("joint.enc.weight", [D, JH], jEncW)
        add("joint.enc.bias", [JH], zeros(jh))
        add("joint.pred.weight", [PH, JH], zeros(ph * jh))
        add("joint.pred.bias", [JH], zeros(jh))
        var jOutW = zeros(jh * jn)
        jOutW[0] = 2.0
        add("joint.out.weight", [JH, JN], jOutW)
        var jOutB = zeros(jn)
        jOutB[0] = -10.0
        jOutB[1] = -20.0
        jOutB[2] = 0.0
        jOutB[4] = 5.0
        add("joint.out.bias", [JN], jOutB)

        var header = Data("GGUF".utf8)
        appendU32(&header, 3)
        appendU64(&header, UInt64(tensors.count))
        appendU64(&header, nKV)
        header.append(kv)

        var dataOff: UInt64 = 0
        for (name, dims, values) in tensors {
            appendStr(&header, name)
            appendU32(&header, UInt32(dims.count))
            for dim in dims { appendU64(&header, dim) }
            appendU32(&header, 0) // F32
            appendU64(&header, dataOff)
            let bytes = UInt64(values.count * 4)
            dataOff = (dataOff + bytes + 31) & ~31
        }
        let headerPad = (32 - (header.count % 32)) % 32
        if headerPad > 0 { header.append(Data(count: headerPad)) }

        var out = header
        for (_, _, values) in tensors {
            let start = out.count
            for v in values { appendF32(&out, v) }
            let written = out.count - start
            let pad = (32 - (written % 32)) % 32
            if pad > 0 { out.append(Data(count: pad)) }
        }
        try out.write(to: url)
    }

    /// A look at a running take leaves out the marks the engine adds to
    /// spontaneous speech. The take that comes after it must not.
    func testATakeAfterALookStillHasItsMarks() async throws {
        let adapter = OreAdapter()
        try await adapter.loadModels(from: modelDirectory())
        let samples = try audioSamples()

        func look() async throws -> String {
            let read = try await adapter.transcribe(batch: [samples], speakerConditioning: nil, marks: false)
            return try XCTUnwrap(read.first).get().text
        }
        func take() async throws -> String {
            let read = try await adapter.transcribe(batch: [samples])
            return try XCTUnwrap(read.first).get().text
        }
        func words(_ text: String) -> [String] {
            text.lowercased().split { !($0.isLetter || $0.isNumber || $0 == "'") }.map(String.init)
        }

        let before = try await take()
        let looked = try await look()
        let after = try await take()
        let whole = try await adapter.transcribe(samples: samples).text
        XCTAssertEqual(after, before, "a take is the same whatever was looked at before it")
        XCTAssertEqual(whole, before)
        XCTAssertEqual(words(looked), words(before), "a look hears the same words")
        try XCTSkipIf(looked == before, "this recording has marks of its own: use one of spontaneous English")
    }

    private func modelDirectory() throws -> URL {
        let environment = ProcessInfo.processInfo.environment
        if let path = environment["OPENRAMBLE_TEST_MODEL_DIR"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        guard let root = environment["WAI_MODELS_ROOT"], !root.isEmpty,
              let installed = ModelInstallLayout.readyEngineDirectory(
                  manifests: [try .bundled()], root: URL(fileURLWithPath: root, isDirectory: true))
        else { throw XCTSkip("set WAI_MODELS_ROOT or OPENRAMBLE_TEST_MODEL_DIR to run the live engine tests") }
        return installed
    }

    private func audioSamples() throws -> [Float] {
        guard let path = ProcessInfo.processInfo.environment["OPENRAMBLE_TEST_AUDIO"], !path.isEmpty else {
            return try SpeakerDiarizerWindowTests.synthesize("Checking work without the Internet", voice: "Samantha")
        }
        return try AudioFileReader().samples(from: URL(fileURLWithPath: path))
    }
}
