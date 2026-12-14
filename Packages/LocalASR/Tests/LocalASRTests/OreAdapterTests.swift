import DictationCore
import XCTest
@testable import LocalASR

/// The recognizer Intel Macs ship with. It runs on Apple silicon too, on the
/// engine's Arm kernels, so these tests run on either Mac.
///
/// The tests that need a model are skipped without one, like the live tests
/// of the other adapter:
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
        let asyncScore = await adapter.scoreSpan("Qwen", startMs: 0, endMs: 500)
        XCTAssertNil(asyncScore)
        let syncScore = adapter.scoreSpanSynchronously("Qwen", startMs: 0, endMs: 500)
        XCTAssertNil(syncScore)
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
        let quietWord = raw.prefix(16_000).map { $0 * scale * 0.25 } // -24 dBFS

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

        let matchedAsync = await adapter.scoreSpan(first.text, startMs: startMs, endMs: endMs)
        let matchedSync = adapter.scoreSpanSynchronously(first.text, startMs: startMs, endMs: endMs)
        let mismatched = adapter.scoreSpanSynchronously("xylophone", startMs: startMs, endMs: endMs)
        guard let matchedAsync, let matchedSync, let mismatched else {
            return XCTFail("expected finite scores from ore_score_span")
        }
        XCTAssertEqual(matchedAsync, matchedSync, accuracy: 1e-4)
        XCTAssertGreaterThan(matchedSync, mismatched)

        // Multi-clip batch must disable span scoring so frames cannot alias a different clip.
        _ = try await adapter.transcribe(batch: [samples, samples], timestamps: true)
        XCTAssertNil(adapter.scoreSpanSynchronously(first.text, startMs: startMs, endMs: endMs))
    }

    private func modelDirectory() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["OPENRAMBLE_TEST_MODEL_DIR"], !path.isEmpty else {
            throw XCTSkip("set OPENRAMBLE_TEST_MODEL_DIR to run the live engine tests")
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    private func audioSamples() throws -> [Float] {
        guard let path = ProcessInfo.processInfo.environment["OPENRAMBLE_TEST_AUDIO"], !path.isEmpty else {
            throw XCTSkip("set OPENRAMBLE_TEST_AUDIO to run the live engine tests")
        }
        return try AudioFileReader().samples(from: URL(fileURLWithPath: path))
    }
}
