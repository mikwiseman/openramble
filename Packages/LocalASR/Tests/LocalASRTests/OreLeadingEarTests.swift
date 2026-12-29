import CryptoKit
import DictationCore
import os
import XCTest
@testable import LocalASR

/// The second recognizer with its lesson.
///
/// Without the real files only the ways out can be tried. The rest wants both:
///
/// ```
/// OPENRAMBLE_TEST_SECOND_EAR=/path/to/second-ear-Q8_0.gguf \
/// OPENRAMBLE_TEST_LESSON=/path/to/lesson.orearlk \
/// OPENRAMBLE_TEST_AUDIO=/path/to/russian.wav \
///   swift test --package-path Packages/LocalASR --filter OreLeadingEarTests
/// ```
final class OreLeadingEarTests: XCTestCase {
    private var directory: URL!
    private var url: URL!
    private let clip = (0..<32_000).map { Float(sin(Double($0) * 0.1) * 0.1) }
    private let voice = LeadingEarSource.Voice(
        mark: [Float](repeating: 1 / 16, count: 256), lock: [Float](repeating: 0.5, count: 25 * 4)
    )

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "leading-ear-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appending(path: "ear.gguf", directoryHint: .notDirectory)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeEar() throws -> OreSecondEar {
        let data = EmptyNetwork.file(word: "да")
        try data.write(to: url)
        let sum = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return OreSecondEar(file: url, published: [.init(path: "ear.gguf", byteCount: Int64(data.count), sha256: sum)])
    }

    func testWithoutALessonItReadsNothing() async throws {
        let ear = try makeEar(), leading = OreLeadingEar(ear)
        XCTAssertFalse(leading.isHere)
        leading.prepare()
        let words = await leading.read(clip, pieces: [0..<32_000], voice: voice)
        XCTAssertNil(words)
    }

    /// Damaged, or made for another model: the leading ear is silent, and the
    /// second recognizer reads as it did.
    func testAWrongLessonTakesNothingFromTheSecondRecognizer() async throws {
        let ear = try makeEar(), leading = OreLeadingEar(ear)
        let before = await ear.read(clip)
        XCTAssertNotNil(before)
        for lesson in [Data(), Data("not a lesson".utf8), Data("OREARLK1".utf8) + Data(count: 4_096)] {
            try lesson.write(to: leading.file, options: .atomic)
            XCTAssertTrue(leading.isHere)
            for _ in 0..<2 {
                let words = await leading.read(clip, pieces: [0..<32_000], voice: voice)
                XCTAssertNil(words)
            }
            let after = await ear.read(clip)
            XCTAssertEqual(after, before)
        }
        // And one that opens with the lesson already there.
        let another = try makeEar()
        let text = await another.read(clip)
        XCTAssertEqual(text, before)
    }

    func testPiecesOutsideTheTakeAndVoicesOfAnotherSizeAreRefused() async throws {
        let leading = OreLeadingEar(try makeEar())
        try Data("not a lesson".utf8).write(to: leading.file)
        let outside = await leading.read(clip, pieces: [0..<32_001], voice: voice)
        XCTAssertNil(outside)
        let short = await leading.read(clip, pieces: [0..<32_000], voice: .init(mark: [1], lock: voice.lock))
        XCTAssertNil(short)
    }

    // MARK: The Lock's numbers

    func testTheNumbersOfTheLastStretchAreRemembered() {
        let voices = TakeVoice()
        let found = SpeakerConditioning(ownerEmbedding: voice.mark, fddt: voice.lock)
        voices.keep(found, for: clip)
        XCTAssertNil(voices.voice(for: clip), "nobody wanted it")
        voices.want(true)
        voices.keep(found, for: clip)
        XCTAssertEqual(voices.voice(for: clip), voice)
        XCTAssertNil(voices.voice(for: Array(clip.dropLast())), "another sound")
        voices.keep(nil, for: clip)
        XCTAssertNil(voices.voice(for: clip), "the Lock knew nobody")
        voices.keep(found, for: clip)
        voices.want(false)
        voices.want(true)
        XCTAssertNil(voices.voice(for: clip))
    }

    /// The recognizer and the sound cleaner ask about the same sound at the same
    /// time, and it is looked at once.
    func testWhoAsksAboutTheSameSoundGetsTheSameLook() async {
        let voices = TakeVoice(), clip = clip
        let looks = OSAllocatedUnfairLock(initialState: 0)
        let found = SpeakerConditioning(ownerEmbedding: voice.mark, fddt: voice.lock)
        let profile = VoiceLockProfile(embedding: voice.mark, enrolledSeconds: 20, sampleCount: 1, enrolledDeviceUID: nil)
        let look: @Sendable () async -> SpeakerConditioning? = {
            looks.withLock { $0 += 1 }
            try? await Task.sleep(for: .milliseconds(20))
            return found
        }
        async let first = voices.look(at: clip, for: profile, look)
        async let second = voices.look(at: clip, for: profile, look)
        let answers = await [first, second]
        XCTAssertEqual(answers, [found, found])
        XCTAssertEqual(looks.withLock { $0 }, 1)

        _ = await voices.look(at: Array(clip.dropLast()), for: profile, look)
        XCTAssertEqual(looks.withLock { $0 }, 2, "another sound")
        _ = await voices.look(at: clip, for: profile, look)
        XCTAssertEqual(looks.withLock { $0 }, 2, "the take is still known beside what was made of it")
        _ = await voices.look(at: clip, for: profile, asWhisper: true, look)
        XCTAssertEqual(looks.withLock { $0 }, 3, "held against the taught whisper it is another question")
        let ofWhisper = await voices.look(at: clip, for: profile, asWhisper: true) { nil }
        let whoAsksLater = await voices.look(at: clip, for: profile) { nil }
        XCTAssertEqual([ofWhisper, whoAsksLater], [found, found])
        var other = profile
        other.enrolledSeconds = 21
        _ = await voices.look(at: Array(clip.dropLast()), for: other, look)
        XCTAssertEqual(looks.withLock { $0 }, 4, "another voice")
    }

    // MARK: The real ones

    func testLiveReading() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let model = environment["OPENRAMBLE_TEST_SECOND_EAR"], let lesson = environment["OPENRAMBLE_TEST_LESSON"],
              let audio = environment["OPENRAMBLE_TEST_AUDIO"] else {
            throw XCTSkip("set OPENRAMBLE_TEST_SECOND_EAR, OPENRAMBLE_TEST_LESSON and OPENRAMBLE_TEST_AUDIO")
        }
        // Copies on the same disk take no room.
        let file = directory.appending(path: OreSecondEar.published[0].path)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: model), to: file)
        let ear = OreSecondEar(file: file), leading = OreLeadingEar(ear)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: lesson), to: leading.file)
        let samples = Array(try AudioFileReader().samples(from: URL(fileURLWithPath: audio)).prefix(20 * 16_000))
        let half = samples.count / 2
        let rows = samples.count / 1_280 + 1
        let owner = LeadingEarSource.Voice(
            mark: voice.mark, lock: (0..<rows).flatMap { _ in [Float(0.6), 0.6, 0, 1] }
        )

        let before = await ear.read(samples)
        let read = await leading.read(samples, pieces: [0..<half, half..<samples.count], voice: owner)
        let after = await ear.read(samples)
        XCTAssertFalse(try XCTUnwrap(before).isEmpty)
        XCTAssertTrue(before == after, "a plain reading knows nothing of the lesson")
        let pieces = try XCTUnwrap(read)
        XCTAssertEqual(pieces.count, 2)
        let words = pieces.flatMap(\.self)
        XCTAssertFalse(words.isEmpty)
        XCTAssertTrue(zip(words, words.dropFirst()).allSatisfy { $0.start <= $1.start })
        XCTAssertTrue(words.allSatisfy { (0...1).contains($0.confidence ?? -1) })
        XCTAssertTrue(pieces[1].allSatisfy { $0.start >= Double(half) / 16_000 - 0.05 }, "times of the whole take")

        // The memory given back, both the model and the lesson come again.
        ear.rest()
        let again = await leading.read(samples, pieces: [0..<half, half..<samples.count], voice: owner)
        XCTAssertTrue(again == read)

        // One bit of the lesson is another: the plain one still reads.
        var damaged = try Data(contentsOf: leading.file)
        damaged[damaged.count / 2] ^= 1
        try damaged.write(to: leading.file, options: .atomic)
        let nothing = await leading.read(samples, pieces: [0..<half], voice: owner)
        XCTAssertNil(nothing)
        let plain = await ear.read(samples)
        XCTAssertTrue(plain == before)

        let reading = Task { await leading.read(samples, pieces: [0..<samples.count], voice: owner) }
        reading.cancel()
        let stopped = await reading.value
        XCTAssertNil(stopped)
    }
}
