import Foundation
import XCTest
@testable import DictationCore

final class EnglishMouthTests: XCTestCase {
    private let id = DictationSessionID()
    private let digest = Data(repeating: 1, count: 32)

    private struct Guard: EnglishMouthGuard {
        let border: Float = 0.95
        func score(sound: EncoderTapFrames, mouth: [Float], face: [UInt8]) -> Float? {
            XCTAssertEqual(sound.dim, 1024)
            XCTAssertEqual(sound.frameCount, 14)
            XCTAssertEqual(mouth.count, 14 * 512)
            XCTAssertEqual(mouth.first, 1)
            XCTAssertEqual(mouth.last, 14)
            XCTAssertEqual(face, Array(repeating: 1, count: 14))
            return 0.25
        }
    }

    func testSameTakeAndClockForGuardAndHelper() throws {
        let rows = (0..<15).flatMap { Array(repeating: Float($0), count: 512) }
        let film = try XCTUnwrap(EnglishMouth(
            session: id, eyesSHA256: digest, pictures: Array(rows.dropLast(256)),
            seen: (0..<29).map { $0.isMultiple(of: 2) ? 1 : 0 },
            halfInput: rows, firstStep: -1
        ))
        let sound = EncoderTapFrames(frames: Array(repeating: 2, count: 14 * 1024), frameCount: 14, dim: 1024)
        XCTAssertEqual(film.score(by: Guard(), session: id, sound: sound), 0.25)
        XCTAssertNil(film.score(by: Guard(), session: DictationSessionID(), sound: sound))
        XCTAssertEqual(film.offset(for: 0), 1_280)
        XCTAssertEqual(film.offset(for: 12_800 + 639), 14_719)
        XCTAssertEqual(film.offset(for: 12_800 + 640), 14_720)
        XCTAssertEqual(film.pictures, Array(rows.dropLast(256)))
        XCTAssertEqual(film.pictureSHA256, digest)
    }

    private struct Epoch: EyesEngineRunning {
        let first: Int
        var fileSHA256: Data? = nil
        var pictureSHA256: Data? = nil
        let dimension = 256
        func begin() -> Bool { true }
        func feed(pixels: [UInt8], seen: [UInt8], count: Int) -> Bool { true }
        func finish(maxSteps: Int) -> [Float]? { nil }
        func readPictures() -> (pictures: [Float], seen: [UInt8], count: Int)? {
            let rows = (first..<(first + 4)).flatMap { Array(repeating: Float($0), count: 512) }
            return (rows, Array(repeating: 1, count: 8), 8)
        }
        func readHalfInput(maxSteps: Int) -> [Float]? { readPictures()?.pictures }
    }

    func testPictureModelAndGuardRemainBoundAcrossCameraRollover() throws {
        let second = Data(repeating: 2, count: 32)
        var film = EnglishFilm()
        film.append(
            engine: Epoch(first: 1, fileSHA256: digest, pictureSHA256: second),
            epochStart: 0, skip: 0, through: 3, capacity: 20
        )
        let first = try XCTUnwrap(film.snapshot(session: id, digest: digest, shift: 0))
        XCTAssertEqual(first.eyesSHA256, digest)
        XCTAssertEqual(first.pictureSHA256, second)
        XCTAssertNil(film.snapshot(session: id, digest: second, shift: 0))
        for changed in [
            Epoch(first: 3, fileSHA256: digest, pictureSHA256: digest),
            Epoch(first: 3, fileSHA256: second, pictureSHA256: second),
            Epoch(first: 3, fileSHA256: digest)
        ] {
            var rotated = film
            rotated.append(engine: changed, epochStart: 2, skip: 1, through: 4, capacity: 20)
            XCTAssertNil(rotated.snapshot(session: id, digest: digest, shift: 0))
        }
        film.append(
            engine: Epoch(first: 3, fileSHA256: digest, pictureSHA256: second),
            epochStart: 2, skip: 1, through: 4, capacity: 20
        )
        XCTAssertEqual(film.snapshot(session: id, digest: digest, shift: 0)?.pictureSHA256, second)
    }

    func testRolloverDropsReplayAndKeepsCameraGapsUnseen() throws {
        var film = EnglishFilm()
        film.append(engine: Epoch(first: 1), epochStart: 0, skip: 0, through: 3, capacity: 20)
        film.append(engine: Epoch(first: 3), epochStart: 2, skip: 1, through: 4, capacity: 20)
        film.append(engine: Epoch(first: 9), epochStart: 8, skip: 0, through: 4, capacity: 20)
        let out = try XCTUnwrap(film.snapshot(session: id, digest: digest, shift: 0))
        XCTAssertEqual(out.pictures, out.halfInput)
        XCTAssertEqual(out.seen.count, 24)
        XCTAssertEqual(out.seen[12..<16], [0, 0, 0, 0])
        XCTAssertEqual(stride(from: 0, to: out.pictures.count, by: 512).map { Int(out.pictures[$0]) },
                       [1, 2, 3, 4, 5, 6, 0, 0, 9, 10, 11, 12])
    }

    func testMissingOrDamagedRowsCannotReachGuard() {
        let features = Array(repeating: Float(1), count: 256)
        func film(_ digest: Data?, _ rows: [Float], _ seen: [UInt8], _ half: [Float]) -> EnglishMouth? {
            EnglishMouth(session: id, eyesSHA256: digest, pictures: rows, seen: seen, halfInput: half, firstStep: 0)
        }
        XCTAssertNil(film(nil, features, [1], features + features))
        XCTAssertNil(film(digest, features, [1, 1], features + features))
        XCTAssertNil(film(digest, features, [1], features))
        XCTAssertNil(film(digest, features, [0], features + features))
        XCTAssertNil(film(digest, features, [2], features + features))
        XCTAssertNil(film(digest, features, [1], [.nan] + features.dropFirst() + features))
    }

    func testSoundMustBeFromTheRecordedTakeAndHaveNoGapOrStaleTail() {
        let track = EnglishLockTrack()
        let part = Array(repeating: Float(1), count: 1_280)
        let end = Array(repeating: Float(2), count: 1_280)
        func tap(_ value: Float) -> EncoderTapFrames {
            .init(frames: Array(repeating: value, count: 1024), frameCount: 1, dim: 1024)
        }
        track.keep(tap(7), samples: part, from: 0)
        XCTAssertNil(track.sound(for: part + end))
        track.keep(tap(8), samples: end, from: part.count)
        XCTAssertEqual(track.sound(for: part + end)?.frames, tap(7).frames + tap(8).frames)
        XCTAssertNil(track.sound(for: part + part))
        track.keep(tap(9), samples: part, from: 0)
        XCTAssertNil(track.sound(for: part + end))
        track.end()
        track.keep(tap(9), samples: part, from: 0)
        XCTAssertNil(track.sound(for: part))
    }

    func testLiveHelperGetsAllPicturesWhileGuardWaitsForCompleteTimeBlocks() throws {
        struct Live: EyesEngineRunning {
            let dimension = 256
            func begin() -> Bool { true }
            func feed(pixels: [UInt8], seen: [UInt8], count: Int) -> Bool { true }
            func finish(maxSteps: Int) -> [Float]? { nil }
            func readPictures() -> (pictures: [Float], seen: [UInt8], count: Int)? {
                (Array(repeating: 1, count: 50 * 256), Array(repeating: 1, count: 50), 50)
            }
            func readHalfInput(maxSteps: Int) -> [Float]? { Array(repeating: 2, count: 13 * 512) }
        }
        var film = EnglishFilm()
        film.append(engine: Live(), epochStart: 0, skip: 0, through: 25, capacity: 100, live: true)
        let pictures = try XCTUnwrap(film.snapshot(session: id, digest: digest, shift: 0))
        XCTAssertEqual(pictures.seen.count, 50)
        XCTAssertEqual(pictures.halfInput.count, 13 * 512)
    }

    func testTapCanStopAtTheLastPauseButNeverMissSpeech() {
        let samples = Array(repeating: Float(0.1), count: 32_000)
        let track = EnglishLockTrack()
        track.keep(.init(frames: Array(repeating: 1, count: 25 * 1024), frameCount: 25, dim: 1024),
                   samples: samples, from: 0)
        XCTAssertEqual(track.sound(for: samples + Array(repeating: 0, count: 3_200))?.frameCount, 25)
        XCTAssertNil(track.sound(for: samples + samples))
    }
}
