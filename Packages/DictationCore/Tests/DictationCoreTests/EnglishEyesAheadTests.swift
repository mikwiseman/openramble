import XCTest
@testable import DictationCore

final class EnglishEyesAheadTests: XCTestCase {
    func testTheMouthKeepsTheReadUntilItGivesItBack() {
        let reads = EnglishHelperReads()
        XCTAssertTrue(reads.isOpen)
        reads.take()
        XCTAssertFalse(reads.isOpen)
        reads.giveBack()
        XCTAssertTrue(reads.isOpen)
    }

    func testTimeoutDoesNotLetPlainFallbackAskTheSameHelperAgain() async {
        let reads = EnglishHelperReads()
        let calls = MeasurementBox<Int>()
        var source = SecondEarSource(
            taught: [], readers: [.english: { _, _ in XCTFail("second read"); return nil }],
            isEnglish: { _ in true }
        )
        source.leadingEnglish = LeadingEnglishSource { _, _ in calls.set(1); return nil }
        let end = source.limitingEnglish(reads)
        reads.take()
        let late = await end.leadingEnglish?.reading(ofPiece: [1], knowing: "")
        let fallback = await end.readers[.english]?([1], "")
        XCTAssertNil(late)
        XCTAssertNil(fallback)
        XCTAssertNil(calls.get())
        reads.giveBack()
        _ = await end.leadingEnglish?.reading(of: [1], recorded: [1], knowing: "")
        XCTAssertEqual(calls.get(), 1)
    }

    private struct Yes: EnglishMouthGuard {
        let border: Float = 0.95
        func score(sound: EncoderTapFrames, mouth: [Float], face: [UInt8]) -> Float? {
            XCTAssertEqual(sound.frameCount, 50)
            XCTAssertEqual(sound.frames.first, 1)
            XCTAssertEqual(sound.frames.last, 2)
            XCTAssertEqual(face.count, 50)
            return border
        }
    }

    private final class Provider: TakeEncoderHintsProviding {
        let sessionID = DictationSessionID()
        func hints(for stretch: TakeHintsStretch) async -> EncoderHints? { nil }
        func englishMouth(final: Bool) async -> EnglishMouth? {
            EnglishMouth(
                session: sessionID, eyesSHA256: Data(count: 32), pictures: Array(repeating: 1, count: 100 * 256),
                seen: Array(repeating: 1, count: 100), halfInput: Array(repeating: 1, count: 50 * 512), firstStep: 0
            )
        }
    }

    func testTwoRecordedPiecesReachTheGuardAndReaderAsOneTake() async throws {
        let provider = Provider(), calls = MeasurementBox<[Int]>()
        let helper = EnglishEyesSource(open: { _ in Yes() }) { samples, _, voice, film, offset in
            XCTAssertEqual(samples.count, 64_000)
            XCTAssertEqual(voice.lock.count, 50 * 4)
            XCTAssertEqual(film.session, provider.sessionID)
            calls.set((calls.get() ?? []) + [offset])
            return "I can hear you"
        }
        let take = EnglishEyesTake(session: provider.sessionID, provider: provider, source: helper)
        let leading = LeadingEnglishSource(voice: { samples in
            .init(mark: [1], lock: (0..<(samples.count / 1_280)).flatMap { _ in [0.1, 0.1, 1, 1] })
        }, hearAhead: { _, _ in }) { _, _, person in
            XCTAssertNotNil(person)
            return "a stranger"
        }
        var source = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { _ in true })
        source.leadingEnglish = leading
        let piece = Array(repeating: Float(0.1), count: 32_000)
        let first = ASRResult(text: "the owner", audioDuration: 2, processingDuration: 0, usedSpeakerConditioning: true)
        for start in [0, 32_000] {
            let frames = Array(repeating: Float(start == 0 ? 1 : 2), count: 25 * 1024)
            take.track.keep(.init(frames: frames, frameCount: 25, dim: 1024), samples: piece, from: start)
        }
        XCTAssertNil(calls.get())
        let answer = await take.answer(piece + piece, first: first, by: source) { piece + piece }
        let text = await answer?.text(lips: nil)
        XCTAssertEqual(text, "I can hear you")
        XCTAssertEqual(calls.get(), [0])
        take.end()
        XCTAssertNil(take.track.sound(for: piece + piece))
    }

    func testAQuietTailMayReuseLockButSpeechOrAnotherRecordingCannot() {
        let speech = Array(repeating: Float(0.2), count: 32_000)
        let rest = Array(repeating: Float(0), count: 3_200)
        let track = EnglishLockTrack()
        let tap = EncoderTapFrames(frames: Array(repeating: 1, count: 25 * 1024), frameCount: 25, dim: 1024)
        track.keep(tap, samples: speech, from: 0)
        XCTAssertEqual(track.sound(for: speech + rest)?.frameCount, 25)
        XCTAssertNil(track.sound(for: speech + speech))
        XCTAssertNil(track.sound(for: rest + speech))
        track.keep(tap, samples: speech, from: speech.count)
        XCTAssertEqual(track.sound(for: speech + speech)?.frameCount, 50)
        track.keep(tap, samples: speech, from: 0)
        XCTAssertNil(track.sound(for: speech + speech))
    }
}
