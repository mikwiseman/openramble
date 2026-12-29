#if os(macOS)
import CryptoKit
import DictationCore
import XCTest
@testable import LocalASR

/// The second recognizer for English, from the look for its file to a reading.
///
/// Most of it runs with a stand-in for the recognizer, so it needs neither the
/// model nor transcribe.cpp. The real one is read only when it is named: by
/// Ramble's own engine, and by transcribe.cpp when scripts/build-cohere-ear.sh
/// has built it:
///
/// ```
/// OPENRAMBLE_TEST_ENGLISH_EAR=/path/to/second-ear-en-Q3_K_S.gguf \
/// OPENRAMBLE_TEST_ENGLISH_READINGS=/path/to/readings.jsonl \
/// OPENRAMBLE_TEST_ENGLISH_CLIPS=/path/to/folder/with/the/clips \
///   swift test --package-path Packages/LocalASR --filter CohereSecondEarTests
/// ```
///
/// Each line of the readings is `{"file": "clip.wav", "text": "What it heard."}`.
final class CohereSecondEarTests: XCTestCase {
    private var directory: URL!
    private var url: URL!
    private let model = Data("a model".utf8)
    private let clip = [Float](repeating: 0.1, count: 32_000)

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "second-ear-en-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appending(path: "ear.gguf", directoryHint: .notDirectory)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func entry(_ data: Data, path: String = "ear.gguf") -> ModelManifest.File {
        ModelManifest.File(
            path: path, byteCount: Int64(data.count),
            sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        )
    }

    private func ear(_ log: Log = Log()) -> CohereSecondEar {
        CohereSecondEar(file: url, published: [entry(model)]) { _ in StandIn(log) }
    }

    /// Whether the file was found whole.
    private func prepare(_ ear: CohereSecondEar) async -> Bool {
        await withCheckedContinuation { continuation in ear.prepare { continuation.resume(returning: $0) } }
    }

    // MARK: Reading

    func testItReadsWithTheRightFile() async throws {
        try model.write(to: url)
        let log = Log(), ear = ear(log)
        let isWhole = await prepare(ear)
        XCTAssertTrue(isWhole)
        let text = await ear.read(clip)
        XCTAssertEqual(text, "32000 samples")
        XCTAssertEqual(log.events, ["open", "warm", "read"])
        XCTAssertEqual(log.first, "")
        _ = await ear.read(clip, knowing: "what the first one wrote")
        XCTAssertEqual(log.first, "what the first one wrote")
        XCTAssertEqual(log.events, ["open", "warm", "read", "read"])

        // Its memory given back, it takes it again.
        ear.rest()
        let again = await ear.read(clip)
        XCTAssertEqual(again, text)
        XCTAssertEqual(log.events, ["open", "warm", "read", "read", "closed", "open", "read"])
        let nothing = await ear.read([])
        XCTAssertNil(nothing)
    }

    /// Every dictation begins with `prepare`. One that follows soon finds all
    /// of it in memory.
    func testItIsWarmedUpOnlyWhenItHasRested() async throws {
        try model.write(to: url)
        let log = Log(), ear = ear(log)
        for _ in 0..<3 { _ = await prepare(ear) }
        _ = await prepare(ear)
        XCTAssertGreaterThanOrEqual(log.timesReadAhead, 2, "but the system may have dropped its pages")
        _ = await ear.read(clip)
        XCTAssertEqual(log.events, ["open", "warm", "read"])
        ear.rest()
        _ = await prepare(ear)
        _ = await ear.read(clip)
        XCTAssertEqual(log.events.suffix(3), ["open", "warm", "read"])
    }

    func testACancelledReadingGivesNothingAndTheNextOneIsWhole() async throws {
        try model.write(to: url)
        let log = Log(), ear = ear(log), clip = clip
        let reading = Task {
            while !Task.isCancelled { await Task.yield() }
            return await ear.read(clip)
        }
        reading.cancel()
        let stopped = await reading.value
        XCTAssertNil(stopped)
        XCTAssertEqual(log.events, [], "nothing is opened for it")

        // And one that has begun.
        log.next = .untilStopped
        let long = Task { await ear.read(clip) }
        while log.events.last != "read" { await Task.yield() }
        long.cancel()
        let cut = await long.value
        XCTAssertNil(cut)
        let next = await ear.read(clip)
        XCTAssertNotNil(next)
        XCTAssertEqual(log.events, ["open", "read", "read"], "it stays open")
    }

    func testCancelledBeforeReturningAnEmptyReadingIsNotSilence() async throws {
        try model.write(to: url)
        let log = Log(), ear = ear(log), clip = clip
        log.next = .lateBlank
        let reading = Task { await ear.read(clip) }
        while log.events.last != "read" { await Task.yield() }
        reading.cancel()
        let answer = await reading.value
        XCTAssertNil(answer)
        let next = await ear.read(clip)
        XCTAssertEqual(next, "32000 samples")
    }

    func testUnusableVoiceOrCancelledTakeCannotReuseTheRoomReading() throws {
        guard let original = ProcessInfo.processInfo.environment["RAMBLE_TEST_ORIGINAL_EYES"] else {
            throw XCTSkip("Needs a local English reader with Voice Lock")
        }
        let file = URL(fileURLWithPath: original).appending(path: "SecondEar/second-ear-en-whisper-Q3_K_S.gguf")
        let reader = try XCTUnwrap(OreScribeReader(file))
        let owner = try XCTUnwrap(SpeakerConditioning(ownerEmbedding: .init(repeating: 0.0625, count: 256)))
        let stop = CohereSecondEar.Stop()
        let sound = [Float](repeating: 0, count: 16_000)
        XCTAssertTrue(reader.loadLock(from: file.deletingPathExtension().appendingPathExtension("orearlk")))
        XCTAssertEqual(reader.hearAhead(sound, speakerConditioning: nil, until: stop), .text(""))
        XCTAssertEqual(reader.hearAhead(sound, speakerConditioning: owner, until: stop), .nothing)
        XCTAssertEqual(reader.read(sound, knowing: "", speakerConditioning: owner, until: stop), .nothing)
        XCTAssertEqual(reader.hearAhead(sound, speakerConditioning: nil, until: stop), .text(""))
        stop.now()
        XCTAssertEqual(reader.hearAhead(sound, speakerConditioning: nil, until: stop), .nothing)
        XCTAssertEqual(reader.read(sound, knowing: "", until: stop), .nothing)
        guard case .text = reader.read(sound, knowing: "", until: .init()) else {
            return XCTFail("a stopped read canceled its successor")
        }
    }

    func testNoWordsFromZeroSamplesEvenAfterAPrediction() throws {
        guard let original = ProcessInfo.processInfo.environment["RAMBLE_TEST_ORIGINAL_EYES"] else {
            throw XCTSkip("Needs a local English reader")
        }
        let file = URL(fileURLWithPath: original).appending(path: "SecondEar/second-ear-en-whisper-Q3_K_S.gguf")
        let reader = try XCTUnwrap(OreScribeReader(file))
        let sound = [Float](repeating: 0, count: 16_000)
        let stop = CohereSecondEar.Stop()
        XCTAssertEqual(reader.read(sound, knowing: "", until: stop), .text(""))
        _ = reader.hearAhead(sound, speakerConditioning: nil, until: stop)
        XCTAssertEqual(reader.read(sound, knowing: "yes", until: stop), .text(""))
        XCTAssertEqual(reader.read([], knowing: "", until: stop), .nothing)
    }

    func testSharedMelCannotStandInForALookAtWhoIsTalking() async throws {
        guard let original = ProcessInfo.processInfo.environment["RAMBLE_TEST_ORIGINAL_EYES"],
              let directory = VoiceLockCoreMLTests.speakerModelDirectory() else {
            throw XCTSkip("Needs a speaker model and a local English reader with Voice Lock")
        }
        let mark = [Float](repeating: 0.0625, count: 256)
        let profile = VoiceLockProfile(embedding: mark, enrolledSeconds: 12, sampleCount: 4, enrolledDeviceUID: nil)
        let staged = await OreSpeakerEngine().unseen(profile, mark: mark, modelDirectory: directory)
        let owner = try XCTUnwrap(staged)
        XCTAssertNotNil(owner.look)
        XCTAssertEqual(owner.steps, 0)
        let file = URL(fileURLWithPath: original).appending(path: "SecondEar/second-ear-en-whisper-Q3_K_S.gguf")
        let reader = try XCTUnwrap(OreScribeReader(file))
        XCTAssertTrue(reader.loadLock(from: file.deletingPathExtension().appendingPathExtension("orearlk")))
        let fingerprint = OreAudioFingerprint(samples: [Float](repeating: 0.01, count: 16_000))
        let mel = [Float](repeating: 0, count: 128 * 101)
        func prepare(_ lock: SpeakerConditioning?) -> CohereReading {
            reader.preEncode(mel: mel, nMels: 128, nFrames: 101, sampleCount: 16_000,
                             fingerprint: fingerprint, speakerConditioning: lock, until: .init())
        }
        XCTAssertEqual(prepare(nil), .text(""))
        XCTAssertEqual(prepare(owner), .nothing)
        XCTAssertEqual(prepare(nil), .text(""))
    }

    /// The sound is there before the first recognizer's words are.
    func testItHearsAheadWhereItIsOpen() async throws {
        try model.write(to: url)
        let log = Log(), ear = ear(log), clip = clip
        await ear.hearAhead(clip)
        XCTAssertEqual(log.events, [], "nothing is opened for it")
        _ = await prepare(ear)
        await ear.hearAhead(clip)
        await ear.hearAhead([])
        await ear.hearAhead(.init(repeating: 0, count: 35 * 16_000 + 1))
        let text = await ear.read(clip)
        XCTAssertEqual(text, "32000 samples")
        XCTAssertEqual(log.events, ["open", "warm", "ahead", "read"])

        // Whoever asked for it no longer needs it.
        log.next = .untilStopped
        let ahead = Task { await ear.hearAhead(clip) }
        while log.events.last != "ahead" { await Task.yield() }
        ahead.cancel()
        await ahead.value
        let next = await ear.read(clip)
        XCTAssertEqual(next, text)
        XCTAssertEqual(log.events.suffix(2), ["ahead", "read"], "it stays open")
    }

    /// A part of the take waits for its turn and is no longer needed. The sound that
    /// is being listened to is another one's, and goes on.
    func testAReadingGivenUpLeavesTheOneListenedToAlone() async throws {
        try model.write(to: url)
        let log = Log(), ear = ear(log), clip = clip
        _ = await prepare(ear)
        log.next = .untilStopped
        let over = expectation(description: "stopped")
        over.isInverted = true
        let ahead = Task { await ear.hearAhead(clip); over.fulfill() }
        while log.events.last != "ahead" { await Task.yield() }
        let part = Task { await ear.read(clip) }
        try await Task.sleep(for: .milliseconds(20))
        part.cancel()
        await fulfillment(of: [over], timeout: 0.2)
        ahead.cancel()
        await ahead.value
        let nothing = await part.value
        XCTAssertNil(nothing)
        XCTAssertEqual(log.events, ["open", "warm", "ahead"])
    }

    /// The lesson lies beside the file, under its name.
    func testItListensForOnePersonWhereItHasTheLesson() async throws {
        try model.write(to: url)
        let log = Log(), ear = ear(log), lesson = directory.appending(path: "ear.orearlk")
        let person = SpeakerConditioning(
            ownerEmbedding: [Float](repeating: 1 / 16, count: OreSpeakerEngine.embeddingDimension), fddt: [0.5, 0.5, 0, 1]
        )
        XCTAssertNotNil(person)
        _ = await prepare(ear)
        XCTAssertFalse(ear.hearsVoices)
        let deaf = await ear.read(clip, speakerConditioning: person)
        XCTAssertNil(deaf, "its words would be taken for his")

        // It comes while the file is open, and a damaged one is known by the next take.
        for (isRight, date) in [(false, 1), (true, 2), (false, 3)] {
            log.isRightLesson = isRight
            try Data("lesson \(date)".utf8).write(to: lesson)
            XCTAssertTrue(ear.hearsVoices, "nobody has looked at it")
            _ = await prepare(ear)
            XCTAssertEqual(ear.hearsVoices, isRight)
            let text = await ear.read(clip, speakerConditioning: person)
            XCTAssertEqual(text, isRight ? "32000 samples, for him" : nil)
            let plain = await ear.read(clip)
            XCTAssertEqual(plain, "32000 samples")
        }
        log.isRightLesson = true
        ear.rest()
        _ = await prepare(ear)
        XCTAssertTrue(ear.hearsVoices, "the engine takes it with the file")
        try FileManager.default.removeItem(at: lesson)
        XCTAssertFalse(ear.hearsVoices)
    }

    func testAfterAFailureItIsOpenedAgain() async throws {
        try model.write(to: url)
        let log = Log(), ear = ear(log)
        log.next = .broken
        let failed = await ear.read(clip), next = await ear.read(clip)
        XCTAssertNil(failed)
        XCTAssertNotNil(next)
        XCTAssertEqual(log.events, ["open", "read", "closed", "open", "read"])
    }

    /// Weighing sentences gives the memory back as well when there was too little of it.
    func testTooLittleMemoryForWeighingStartsAnew() async throws {
        try model.write(to: url)
        let log = Log(), ear = ear(log)
        log.next = .broken
        let failed = await ear.judge(["hello"], in: clip)
        XCTAssertNil(failed)
        let judged = await ear.judge(["hello"], in: clip)
        XCTAssertEqual(judged?.map(\.written), ["hello"])
        XCTAssertEqual(log.events, ["open", "judge", "closed", "open", "judge"])
    }

    // MARK: What can be wrong

    func testNoFileGivesNothing() async {
        let log = Log(), ear = ear(log)
        let isWhole = await prepare(ear), text = await ear.read(clip)
        XCTAssertFalse(isWhole)
        XCTAssertNil(text)
        XCTAssertEqual(log.events, [])
    }

    /// The length is right and the sum is not. When the right file is put
    /// there, it is read without a restart.
    func testADamagedFileGivesNothingUntilItIsReplaced() async throws {
        var damaged = model
        damaged[3] ^= 1
        try damaged.write(to: url)
        let log = Log(), ear = ear(log)
        for _ in 0..<2 {
            let isWhole = await prepare(ear), text = await ear.read(clip)
            XCTAssertFalse(isWhole)
            XCTAssertNil(text)
        }
        XCTAssertEqual(log.events, [], "a damaged model may end the program")

        try FileManager.default.removeItem(at: url)
        try model.write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(5)], ofItemAtPath: url.path)
        let isWhole = await prepare(ear), text = await ear.read(clip)
        XCTAssertTrue(isWhole)
        XCTAssertNotNil(text)
    }

    func testAReplacementCannotInheritVerificationFromAnIdenticalDateAndSize() async throws {
        var damaged = model
        damaged[3] ^= 1
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let log = Log(), ear = ear(log)
        for bytes in [model, damaged] {
            try bytes.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
            let whole = await prepare(ear)
            XCTAssertEqual(whole, bytes == model)
            ear.rest()
        }
        let answer = await ear.read(clip)
        XCTAssertNil(answer)
        XCTAssertEqual(log.events, ["open", "warm", "closed"])
    }

    /// The sum is right and it is no model. This one goes to the recognizers.
    func testAFileOfAnotherKindGivesNothing() async throws {
        let engines: [@Sendable (URL) -> (any CohereReader)?] = [{ CohereEarReader($0) }, { OreScribeReader($0) }]
        for data in [model, Data("GGUF".utf8), Data("GGUF".utf8) + Data(count: 4000)] {
            try data.write(to: url)
            for engine in engines {
                let ear = CohereSecondEar(file: url, published: [entry(data)], open: engine)
                let isWhole = await prepare(ear), text = await ear.read(clip)
                XCTAssertTrue(isWhole, "it is the published file, and only cannot be opened")
                XCTAssertNil(text)
            }
        }
    }

    /// The style is for one reading: the next one is word for word again.
    func testItWritesForAReaderWhereItIsAsked() async throws {
        try model.write(to: url)
        let log = Log(), ear = ear(log)
        log.writesClean = true
        let clean = await ear.read(clip, knowing: "words", clean: true), plain = await ear.read(clip)
        XCTAssertEqual(clean, "\(clip.count) samples, clean")
        XCTAssertEqual(plain, "\(clip.count) samples")
        log.writesClean = false
        let other = await ear.read(clip, clean: true)
        XCTAssertNil(other, "a file with one style can't, and its own style is not what was asked")
    }

    /// The language is for one reading as well: the next one is told English again.
    func testItReadsInAnotherLanguageWhereItIsAsked() async throws {
        try model.write(to: url)
        let log = Log(), ear = ear(log)
        log.knowsOthers = true
        for (language, name) in [(nil, "any language"), ("it", "it")] {
            let own = await ear.read(clip, knowing: "words", isWhispered: true, language: language)
            XCTAssertEqual(own, "\(clip.count) samples, \(name)")
            let english = await ear.read(clip)
            XCTAssertEqual(english, "\(clip.count) samples")
        }
        log.knowsOthers = false
        let other = await ear.read(clip, language: "it")
        XCTAssertNil(other, "one that doesn't know it would write English")
    }

    func testAFileThatDisappearsGivesNothing() async throws {
        try model.write(to: url)
        let log = Log(), ear = ear(log)
        let before = await ear.read(clip)
        XCTAssertNotNil(before)
        try FileManager.default.removeItem(at: url)
        let after = await ear.read(clip)
        XCTAssertNil(after)
        XCTAssertEqual(log.events.last, "closed")
    }

    func testWhileMemoryIsShortItIsNotUsed() async throws {
        try model.write(to: url)
        let log = Log(), ear = ear(log)
        ear.memoryPressure(.critical)
        // The file is not what is wrong, so Settings must not say so.
        let isWhole = await prepare(ear), short = await ear.read(clip)
        XCTAssertTrue(isWhole)
        XCTAssertNil(short)
        XCTAssertEqual(log.events, [])
        ear.memoryPressure(.normal)
        let normal = await ear.read(clip)
        XCTAssertNotNil(normal)
        ear.memoryPressure(.warning)
        XCTAssertEqual(log.events.last, "closed", "a warning takes the memory back")
        let warned = await ear.read(clip)
        XCTAssertEqual(warned, normal)
    }

    // MARK: Looking for it

    func testOnlyAFileOfTheRightSizeIsFound() throws {
        let published = [entry(Data(count: 30), path: "a.gguf"), entry(Data(count: 20), path: "b.gguf")]
        func found() -> String? { CohereSecondEar.file(inModels: directory, published: published)?.lastPathComponent }
        XCTAssertNil(found())
        let folder = CohereSecondEar.folder(inModels: directory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        XCTAssertNil(found())
        try Data(count: 29).write(to: folder.appending(path: "a.gguf"))
        XCTAssertNil(found())
        try Data(count: 20).write(to: folder.appending(path: "b.gguf"))
        XCTAssertEqual(found(), "b.gguf")
        try Data(count: 30).write(to: folder.appending(path: "a.gguf"))
        XCTAssertEqual(found(), "a.gguf")
    }

    /// The app reads the files its own engine was measured with, also where
    /// transcribe.cpp is in it for another model. The larger one isn't among them.
    func testOnlyAFileThisAppReadsIsFound() throws {
        let folder = CohereSecondEar.folder(inModels: directory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for file in CohereSecondEar.published {
            // As long as the real one, and nothing on the disk.
            let url = folder.appending(path: file.path, directoryHint: .notDirectory)
            XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: nil))
            let handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: UInt64(file.byteCount))
            try handle.close()
        }
        func found() -> String? { CohereSecondEar.file(inModels: directory)?.lastPathComponent }
        #if arch(arm64)
        XCTAssertEqual(found(), "second-ear-en-whisper-Q3_K_S.gguf")
        try FileManager.default.removeItem(at: folder.appending(path: "second-ear-en-whisper-Q3_K_S.gguf"))
        XCTAssertEqual(found(), "second-ear-en-Q3_K_S.gguf")
        try FileManager.default.removeItem(at: folder.appending(path: "second-ear-en-Q3_K_S.gguf"))
        XCTAssertNil(found())
        #else
        XCTAssertNil(found())
        XCTAssertFalse(CohereSecondEar.isBuilt)
        #endif
    }

    // MARK: The real one

    private struct Reading: Decodable {
        let file, text: String

        func compare(_ heard: String, words: inout Int, others: inout Int) {
            let expected = text.split(whereSeparator: \.isWhitespace)
            let actual = heard.split(whereSeparator: \.isWhitespace)
            XCTAssertEqual(actual.isEmpty, expected.isEmpty, file)
            words += expected.count
            others += actual.difference(from: expected).count
        }
    }

    /// Ramble's own engine with the real file, which must hear about the same
    /// words as in the readings: its arithmetic is another, so one in fifty may
    /// differ. Told the words, it hears the same.
    func testLiveReadingWithOurOwnEngine() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let file = environment["OPENRAMBLE_TEST_ENGLISH_EAR"],
              let readings = environment["OPENRAMBLE_TEST_ENGLISH_READINGS"],
              let clips = environment["OPENRAMBLE_TEST_ENGLISH_CLIPS"] else {
            throw XCTSkip("set OPENRAMBLE_TEST_ENGLISH_EAR, _READINGS and _CLIPS")
        }
        let ear = CohereSecondEar(file: URL(fileURLWithPath: file), published: CohereSecondEar.published) { OreScribeReader($0) }
        let isWhole = await prepare(ear)
        XCTAssertTrue(isWhole)
        var words = 0, others = 0
        for line in try String(contentsOfFile: readings, encoding: .utf8).split(separator: "\n").prefix(40) {
            let reading = try JSONDecoder().decode(Reading.self, from: Data(line.utf8))
            let url = URL(fileURLWithPath: clips).appending(path: reading.file, directoryHint: .notDirectory)
            let samples = try AudioFileReader().samples(from: url)
            let heard = await ear.read(samples), told = await ear.read(samples, knowing: reading.text)
            let answer = try XCTUnwrap(heard, reading.file)
            XCTAssertEqual(answer, try XCTUnwrap(told, reading.file), reading.file)
            reading.compare(answer, words: &words, others: &others)
        }
        XCTAssertGreaterThan(words, 0)
        XCTAssertLessThanOrEqual(others * 25, words)
        let tooShort = await ear.read([Float](repeating: 0.1, count: 100))
        XCTAssertEqual(tooShort, "")
        let tooLong = await ear.read([Float](repeating: 0.1, count: 36 * 16_000))
        XCTAssertNil(tooLong)
    }

    /// The clips are read as they were when this recognizer was measured, on
    /// another day and by a program of its own.
    func testLiveReading() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard CohereSecondEar.isBuilt, let file = environment["OPENRAMBLE_TEST_ENGLISH_EAR"],
              let readings = environment["OPENRAMBLE_TEST_ENGLISH_READINGS"],
              let clips = environment["OPENRAMBLE_TEST_ENGLISH_CLIPS"] else {
            throw XCTSkip("build it and set OPENRAMBLE_TEST_ENGLISH_EAR, _READINGS and _CLIPS")
        }
        let lines = try String(contentsOfFile: readings, encoding: .utf8).split(separator: "\n")
        let some = try stride(from: 0, to: lines.count, by: max(1, lines.count / 12))
            .map { try JSONDecoder().decode(Reading.self, from: Data(lines[$0].utf8)) }
        let found = Dictionary(
            try FileManager.default.subpathsOfDirectory(atPath: clips)
                .map { URL(fileURLWithPath: clips).appending(path: $0, directoryHint: .notDirectory) }
                .map { ($0.lastPathComponent, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        let ear = CohereSecondEar(file: URL(fileURLWithPath: file), published: CohereSecondEar.published) { CohereEarReader($0) }
        let isWhole = await prepare(ear)
        XCTAssertTrue(isWhole)
        var texts: [String] = [], words = 0, others = 0
        for reading in some {
            let samples = try AudioFileReader().samples(from: XCTUnwrap(found[reading.file]))
            let heard = await ear.read(samples)
            let text = try XCTUnwrap(heard, "\(reading.file) gives nothing")
            texts.append(text)
            reading.compare(text, words: &words, others: &others)
        }
        // The same chip gives the same letters. From another machine one word
        // in fifty may be another, which counts twice here.
        XCTAssertGreaterThan(words, 0)
        XCTAssertLessThanOrEqual(others * 25, words)

        let tooShort = await ear.read([Float](repeating: 0.1, count: 100))
        XCTAssertEqual(tooShort, "")
        let silence = await ear.read([Float](repeating: 0, count: 5 * 16_000))
        XCTAssertLessThan(silence?.count ?? 0, 40)
        // Given back and taken again, it reads the same.
        ear.rest()
        let first = try XCTUnwrap(some.first), firstText = try XCTUnwrap(texts.first)
        let again = await ear.read(try AudioFileReader().samples(from: XCTUnwrap(found[first.file])))
        XCTAssertTrue(again == firstText)
    }

    /// Both readers on the same 24 clips, three times each, in changing order,
    /// ours told Voice 5.1's words (`CLIP.wav<TAB>words`). Prints only the
    /// middle and the slowest tenth of the waiting time, never any words.
    func testLiveSpeedSideBySide() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard CohereSecondEar.isBuilt,
              let file = environment["OPENRAMBLE_TEST_ENGLISH_EAR"],
              let clips = environment["OPENRAMBLE_TEST_ENGLISH_CLIPS"],
              let first = environment["OPENRAMBLE_TEST_ENGLISH_FIRST"] else {
            throw XCTSkip("build it and set OPENRAMBLE_TEST_ENGLISH_EAR, _CLIPS and _FIRST")
        }
        let entries: [(file: String, first: String)] = try String(contentsOfFile: first, encoding: .utf8)
            .split(whereSeparator: \.isNewline)
            .compactMap { line in
                let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
                guard let path = parts.first, !path.isEmpty else { return nil }
                let words = parts.count > 1 ? String(parts[1]) : ""
                return (String(path), words)
            }
        let count = min(24, entries.count)
        guard count == 24 else {
            XCTFail("need at least 24 clips, got \(entries.count)")
            return
        }
        let chosen = (0..<count).map { entries[$0 * entries.count / count] }

        var found: [String: URL] = [:]
        for subpath in try FileManager.default.subpathsOfDirectory(atPath: clips).sorted() {
            let url = URL(fileURLWithPath: clips).appending(path: subpath, directoryHint: .notDirectory)
            found[subpath] = found[subpath] ?? url
            found[url.lastPathComponent] = found[url.lastPathComponent] ?? url
        }
        let loaded: [(samples: [Float], first: String)] = try chosen.map { entry in
            _ = try XCTUnwrap(entry.first.first { !$0.isWhitespace }, "no Voice words for \(entry.file)")
            let name = URL(fileURLWithPath: entry.file).lastPathComponent
            let url = try XCTUnwrap(found[entry.file] ?? found[name])
            return (try AudioFileReader().samples(from: url), entry.first)
        }

        let modelURL = URL(fileURLWithPath: file)
        let other = CohereSecondEar(file: modelURL, published: CohereSecondEar.published) { CohereEarReader($0) }
        let ours = CohereSecondEar(file: modelURL, published: CohereSecondEar.published) {
            OreScribeReader($0, requireMetal: true)
        }
        defer {
            other.rest()
            ours.rest()
        }
        let otherWhole = await prepare(other)
        let oursWhole = await prepare(ours)
        guard otherWhole && oursWhole else { return XCTFail("both readers need the published model") }

        let orders = [
            Array(0..<count),
            Array((0..<count).reversed()),
            Array(stride(from: 0, to: count, by: 2)) + Array(stride(from: 1, to: count, by: 2)),
        ]
        func milliseconds(_ duration: Duration) -> Double {
            Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) * 1e-15
        }
        func measure(_ read: @Sendable () async -> String?) async throws -> Double {
            let started = ContinuousClock.now
            let heard = await read()
            let waited = started.duration(to: .now)
            _ = try XCTUnwrap(heard?.first { !$0.isWhitespace }, "missing words or Metal fallback, timing stopped")
            return milliseconds(waited)
        }

        var otherTimes: [Double] = []
        var ourTimes: [Double] = []
        for (round, order) in orders.enumerated() {
            for (step, index) in order.enumerated() {
                let clip = loaded[index]
                if (round + step).isMultiple(of: 2) {
                    let otherMs = try await measure { await other.read(clip.samples) }
                    otherTimes.append(otherMs)
                    let ourMs = try await measure { await ours.read(clip.samples, knowing: clip.first) }
                    ourTimes.append(ourMs)
                } else {
                    let ourMs = try await measure { await ours.read(clip.samples, knowing: clip.first) }
                    ourTimes.append(ourMs)
                    let otherMs = try await measure { await other.read(clip.samples) }
                    otherTimes.append(otherMs)
                }
            }
        }
        guard otherTimes.count == count * orders.count, ourTimes.count == count * orders.count else {
            return XCTFail("incomplete speed comparison")
        }

        func summary(_ times: [Double]) -> (middle: Double, slowestTenth: Double) {
            let sorted = times.sorted()
            let n = sorted.count
            let middle = (sorted[(n - 1) / 2] + sorted[n / 2]) / 2
            let slowestTenth = sorted[(n * 9 + 9) / 10 - 1]
            return (middle, slowestTenth)
        }
        let otherStats = summary(otherTimes)
        let ourStats = summary(ourTimes)
        let line = "second-ear-en speed (\(count) clips x \(orders.count)): " + String(
            format: "transcribe.cpp middle=%.0f ms slowest-tenth=%.0f ms; own middle=%.0f ms slowest-tenth=%.0f ms",
            otherStats.middle, otherStats.slowestTenth, ourStats.middle, ourStats.slowestTenth
        )
        print(line)
    }
}

/// Another one for Russian, read by transcribe.cpp. It is opened, checked and closed
/// by the same rules. Its waiting time is measured only when the
/// file and a folder of clips are named, and only where scripts/build-cohere-ear.sh
/// has built transcribe.cpp:
///
/// ```
/// OPENRAMBLE_TEST_THEWHISPER=/path/to/second-ear-ru-thewhisper-Q8_0.gguf \
/// OPENRAMBLE_TEST_RUSSIAN_CLIPS=/path/to/folder/with/clips \
///   swift test -c release --package-path Packages/LocalASR --filter TheWhisperEarTests
/// ```
final class TheWhisperEarTests: XCTestCase {
    private var directory: URL!
    private var url: URL!
    private let model = Data("a model".utf8)
    private let clip = [Float](repeating: 0.1, count: 32_000)

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "second-ear-ru-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appending(path: "ear.gguf", directoryHint: .notDirectory)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func ear(_ log: Log) -> TheWhisperEar {
        TheWhisperEar(file: url, published: [.init(
            path: "ear.gguf", byteCount: Int64(model.count),
            sha256: SHA256.hash(data: model).map { String(format: "%02x", $0) }.joined()
        )]) { _ in StandIn(log) }
    }

    private func prepare(_ ear: TheWhisperEar) async -> Bool {
        await withCheckedContinuation { continuation in ear.prepare { continuation.resume(returning: $0) } }
    }

    func testItReadsRestsAndReadsAgain() async throws {
        try model.write(to: url)
        let log = Log(), ear = ear(log)
        // Every dictation begins with it, and it is warmed up once.
        for _ in 0..<3 {
            let isWhole = await prepare(ear)
            XCTAssertTrue(isWhole)
        }
        let text = await ear.read(clip)
        XCTAssertEqual(text, "32000 samples")
        XCTAssertEqual(log.events, ["open", "warm", "read"])
        ear.rest()
        let again = await ear.read(clip)
        XCTAssertEqual(again, text)
        XCTAssertEqual(log.events, ["open", "warm", "read", "closed", "open", "read"])
        let nothing = await ear.read([])
        XCTAssertNil(nothing)
    }

    func testAnotherFileIsNeverOpened() async throws {
        try Data("a modeL".utf8).write(to: url)
        let log = Log(), ear = ear(log)
        let isWhole = await prepare(ear)
        XCTAssertFalse(isWhole)
        let text = await ear.read(clip)
        XCTAssertNil(text)
        XCTAssertEqual(log.events, [])
    }

    func testACancelledReadingGivesNothingAndTheNextOneIsWhole() async throws {
        try model.write(to: url)
        let log = Log(), ear = ear(log), clip = clip
        log.next = .untilStopped
        let long = Task { await ear.read(clip) }
        while log.events.last != "read" { await Task.yield() }
        long.cancel()
        let cut = await long.value
        XCTAssertNil(cut)
        let next = await ear.read(clip)
        XCTAssertEqual(next, "32000 samples")
    }

    /// The way of the app: at the limit it tells the reading to stop.
    private func readInTime(_ ear: TheWhisperEar) async -> String? {
        let samples = [Float](repeating: 0.1, count: 1600), reading = Task { await ear.read(samples) }
        try? await Task.sleep(for: SecondEarSource.limit(forSamples: samples.count))
        reading.cancel()
        return await reading.value
    }

    func testNobodyWaitsForeverForAMacThatIsTooSlow() async throws {
        try model.write(to: url)
        let log = Log(), ear = ear(log)
        func read(slow: [Bool]) async {
            for isSlow in slow {
                if isSlow { log.next = .untilStopped }
                let text = await readInTime(ear)
                XCTAssertEqual(text == nil, isSlow)
            }
        }
        let reads = { Array(repeating: "read", count: $0) }
        // Two were slow, one wasn't, and three in a row were too many: it hurries.
        await read(slow: [true, true, false, true, true, true])
        var events = ["open"] + reads(6) + ["hurry"]
        XCTAssertEqual(log.events, events)
        // It still hurries after a rest.
        await read(slow: [true, true, false])
        ear.rest()
        await read(slow: [true, true])
        events += reads(3) + ["closed", "open", "hurry"] + reads(2)
        XCTAssertEqual(log.events, events)
        // The third in a row again, and nobody waits for it any more.
        await read(slow: [true])
        events += reads(1) + ["closed"]
        XCTAssertEqual(log.events, events)
        let isWhole = await prepare(ear)
        XCTAssertTrue(isWhole, "nothing is wrong with the file")
        let text = await ear.read(clip)
        XCTAssertNil(text)
        XCTAssertEqual(log.events, events)
    }

    /// Ramble often asks before a take is over, and doesn't need the answer after all.
    func testWhatWasNotNeededAnyMoreWasNotSlow() async throws {
        try model.write(to: url)
        let log = Log(), ear = ear(log), clip = clip
        for number in 1...4 {
            log.next = .untilStopped
            let reading = Task { await ear.read(clip) }
            while log.events.count(where: { $0 == "read" }) < number { await Task.yield() }
            reading.cancel()
            let cut = await reading.value
            XCTAssertNil(cut)
        }
        let text = await ear.read(clip)
        XCTAssertNotNil(text)
    }

    func testAMacShortOfMemoryDoesWithoutIt() async throws {
        try model.write(to: url)
        let log = Log(), ear = ear(log)
        ear.memoryPressure(.critical)
        let short = await ear.read(clip)
        XCTAssertNil(short)
        ear.memoryPressure(.normal)
        let enough = await ear.read(clip)
        XCTAssertNotNil(enough)
    }

    /// There is one for Russian at a time, and this one only where it was asked for.
    func testItTakesThePlaceOfTheFirstOneAndNeverJoinsIt() throws {
        func russian(_ item: VoiceBundleItem) throws -> SecondEarModel {
            let models = SecondEarModel.all(russian: item)
            XCTAssertEqual(models.map(\.language), SecondEarModel.all().map(\.language))
            return try XCTUnwrap(models.first { $0.language == .russian })
        }
        XCTAssertEqual(try russian(.russianHelper).files, OreSecondEar.published)
        XCTAssertEqual(try russian(.russianHelper), SecondEarModel.all().first { $0.language == .russian })
        let other = try russian(.otherRussianHelper)
        XCTAssertEqual(other.files, TheWhisperEar.published)
        XCTAssertEqual(other.manifest?.files, [TheWhisperEar.file])
        XCTAssertEqual(SecondEarModel.readsTheWhisper, !other.files.isEmpty)
        if !CohereSecondEar.isBuilt { XCTAssertFalse(SecondEarModel.readsTheWhisper) }
    }

    /// How long a person would wait for it, and what it takes of the memory.
    func testLiveSpeed() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let file = environment["OPENRAMBLE_TEST_THEWHISPER"],
              let folder = environment["OPENRAMBLE_TEST_RUSSIAN_CLIPS"] else {
            throw XCTSkip("needs the model and a folder of clips")
        }
        guard !TheWhisperEar.published.isEmpty else { throw XCTSkip("needs scripts/build-cohere-ear.sh") }
        let clips = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "wav" }.sorted { $0.path < $1.path }.prefix(24)
            .map { try AudioFileReader().samples(from: $0) }
        try XCTSkipIf(clips.isEmpty, "no clips in the folder")
        let ear = TheWhisperEar(file: URL(fileURLWithPath: file)), before = Self.memory()
        let isWhole = await prepare(ear)
        XCTAssertTrue(isWhole)
        var waits: [Double] = [], length = 0.0
        for samples in clips {
            let began = ContinuousClock.now
            let text = await ear.read(samples)
            XCTAssertNotNil(text)
            let waited = began.duration(to: .now).components
            waits.append(Double(waited.seconds) * 1000 + Double(waited.attoseconds) * 1e-15)
            length += Double(samples.count) / 16_000
        }
        waits.sort()
        // Numbers only: never what was said.
        print(String(
            format: "second-ear-ru-thewhisper: %d clips of %.1f s in the middle, wait middle=%.0f ms slowest-tenth=%.0f ms, memory=%.0f MB",
            waits.count, length / Double(waits.count), waits[waits.count / 2], waits[(waits.count * 9 + 9) / 10 - 1],
            Double(Self.memory() - before) / 1e6
        ))
        ear.rest()
    }

    private static func memory() -> Int64 {
        var usage = rusage_info_v4()
        _ = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        return Int64(usage.ri_phys_footprint)
    }
}

/// What the stand-in was asked, and what it does next.
private final class Log: @unchecked Sendable {
    enum Next { case text, untilStopped, lateBlank, broken }

    private let lock = NSLock()
    private var all: [String] = []
    private var following = Next.text
    private var known: String?
    private var clean = false
    private var lesson = false
    /// Whether the lesson beside the file is a good one.
    var isRightLesson: Bool { get { lock.withLock { lesson } } set { lock.withLock { lesson = newValue } } }
    var writesClean: Bool { get { lock.withLock { clean } } set { lock.withLock { clean = newValue } } }
    private var others = false
    var knowsOthers: Bool { get { lock.withLock { others } } set { lock.withLock { others = newValue } } }
    var events: [String] { lock.withLock { all } }
    /// For the next reading only.
    var next: Next {
        get { lock.withLock { defer { following = .text }; return following } }
        set { lock.withLock { following = newValue } }
    }
    /// The words the last reading was told.
    var first: String? {
        get { lock.withLock { known } }
        set { lock.withLock { known = newValue } }
    }
    func add(_ event: String) { lock.withLock { all.append(event) } }
    /// How often the open file was brought back into memory. It is no event of its own.
    var timesReadAhead: Int { lock.withLock { ahead } }
    func readAhead() { lock.withLock { ahead += 1 } }
    private var ahead = 0
}

private final class StandIn: CohereReader {
    private let log: Log
    private var isClean = false
    var writesClean: Bool { log.writesClean }
    private var language: String? = "en"
    func setLanguage(_ language: String?) -> Bool {
        guard language == "en" || log.knowsOthers else { return false }
        self.language = language
        return true
    }
    /// Without it nobody asks a reader to listen ahead.
    var supportsSharedMelPreEncode: Bool { true }
    func setClean(_ clean: Bool) { isClean = clean }
    func hurry() { log.add("hurry") }
    private(set) var hearsVoices: Bool
    func loadLock(from file: URL?) -> Bool {
        // Match ore_scribe_model_load_lock. A failed replacement is
        // transactional. The old lesson remains until explicit removal.
        if file != nil, !log.isRightLesson { return false }
        hearsVoices = file != nil
        return hearsVoices
    }

    init(_ log: Log) {
        self.log = log
        hearsVoices = log.isRightLesson
        log.add("open")
    }

    deinit { log.add("closed") }

    func read(_ samples: [Float], knowing first: String, until stop: CohereSecondEar.Stop) -> CohereReading {
        let next = log.next
        log.first = first
        log.add("read")
        switch next {
        case .text:
            let spoken = language == "en" ? "" : ", \(language ?? "any language")"
            return .text("\(samples.count) samples" + (isClean ? ", clean" : "") + spoken)
        case .broken: return .broken
        case .untilStopped, .lateBlank:
            while !stop.isAsked { usleep(1000) }
            return next == .lateBlank ? .text("") : .nothing
        }
    }

    func read(
        _ samples: [Float], knowing first: String, speakerConditioning: SpeakerConditioning?,
        until stop: CohereSecondEar.Stop
    ) -> CohereReading {
        let reading = read(samples, knowing: first, until: stop)
        guard speakerConditioning != nil, case .text(let text) = reading else { return reading }
        return .text(text + ", for him")
    }

    func hearAhead(
        _: [Float], speakerConditioning _: SpeakerConditioning?, until stop: CohereSecondEar.Stop
    ) -> CohereReading {
        let next = log.next
        log.add("ahead")
        while next == .untilStopped, !stop.isAsked { usleep(1000) }
        return next == .text ? .text("") : .nothing
    }

    func judge(_ sentences: [String], in _: [Float], until _: CohereSecondEar.Stop) -> (CohereReading, [LipListeners.Judged]?) {
        let next = log.next
        log.add("judge")
        return next == .text ? (.text(""), sentences.map { .init(chances: [-0.1], written: $0) }) : (.broken, nil)
    }

    func readAhead() { log.readAhead() }

    func warmUp() -> CohereReading {
        log.add("warm")
        return .nothing
    }
}
#endif
