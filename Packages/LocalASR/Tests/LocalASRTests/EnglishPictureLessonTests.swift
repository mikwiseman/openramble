#if os(macOS)
import DictationCore
import Foundation
import XCTest
@testable import LocalASR

final class EnglishPictureLessonTests: XCTestCase {
    private struct Session: EyesEngineRunning {
        let value: Float
        var fails = false
        var short = false
        var dimension: Int { 256 }
        var fileSHA256: Data? { Data(repeating: UInt8(value), count: 32) }
        func begin() -> Bool { true }
        func feed(pixels: [UInt8], seen: [UInt8], count: Int) -> Bool { !fails }
        func finish(maxSteps: Int) -> [Float]? { Array(repeating: value, count: maxSteps * 256) }
        func readPictures() -> (pictures: [Float], seen: [UInt8], count: Int)? {
            let n = short ? 3 : 4
            return (Array(repeating: value, count: n * 256), Array(repeating: 1, count: n), n)
        }
        func readHalfInput(maxSteps: Int) -> [Float]? { Array(repeating: value, count: maxSteps * 512) }
    }

    func testHelperFailureAllowsPrimaryAudioAndHintsButNoEnglishFilm() throws {
        for helper in [Session(value: 2), Session(value: 2, fails: true), Session(value: 2, short: true)] {
            let engine = PairedPictureEngine(primary: Session(value: 1), helper: helper)
            XCTAssertEqual(engine.fileSHA256, Data(repeating: 1, count: 32))
            XCTAssertEqual(engine.pictureSHA256, Data(repeating: 2, count: 32))
            engine.setCapturePictures(true)
            XCTAssertTrue(engine.begin())
            XCTAssertTrue(engine.feed(pixels: [], seen: [], count: 4))
            XCTAssertEqual(engine.finish(maxSteps: 2), Array(repeating: 1, count: 512))
            XCTAssertEqual(engine.readHalfInput(maxSteps: 2), Array(repeating: 1, count: 1024))
            if helper.fails || helper.short {
                XCTAssertNil(engine.readPictures())
            } else {
                XCTAssertEqual(engine.readPictures()?.pictures, Array(repeating: 2, count: 1024))
            }
            engine.setCapturePictures(false)
            XCTAssertNil(engine.readPictures())
            XCTAssertTrue(engine.begin())
            engine.setCapturePictures(true)
            XCTAssertNil(engine.readPictures())
        }
    }

    func testModelBoundPicturesAndIndependentGuard() throws {
        let env = ProcessInfo.processInfo.environment
        guard let folders = env["RAMBLE_TEST_PAIRED_EYES"], let original = env["RAMBLE_TEST_ORIGINAL_EYES"] else {
            throw XCTSkip("Needs local camera and English reader fixtures")
        }
        let pack = EnglishPictureLesson.matched60(at: URL(fileURLWithPath: folders))
        let root = URL(fileURLWithPath: original)
        let ear = root.appending(path: "SecondEar/second-ear-en-whisper-Q3_K_S.gguf")
        let base = try XCTUnwrap(LipReadingPolicy.LocalModelPath(root.appending(path: "Eyes/mouth.eyes").path))
        let primary = try OreAdapter.EyesEngine(modelPath: base)
        let baseline = try OreAdapter.EyesEngine(modelPath: base)
        let alternative = try OreAdapter.EyesEngine(modelPath: XCTUnwrap(LipReadingPolicy.LocalModelPath(pack.pictureURL.path)))
        let pair = try XCTUnwrap(pack.using(primary))
        XCTAssertNil(pack.using(alternative))
        let files = EnglishEyesFiles(beside: ear, digest: pack.guardDigest, lesson: pack)
        XCTAssertTrue(files.verified())
        XCTAssertFalse(EnglishEyesFiles(beside: ear, digest: pack.pictureDigest, lesson: pack).verified())
        let reader = try XCTUnwrap(OreScribeReader(ear))
        XCTAssertTrue(reader.loadLock(from: ear.deletingPathExtension().appendingPathExtension("orearlk")))
        XCTAssertFalse(reader.loadMouth(from: files.mouthURL, eyesSHA256: pack.guardDigest))
        XCTAssertTrue(reader.loadMouth(from: files.mouthURL, eyesSHA256: pack.pictureDigest))
        for engine in [pair, baseline, alternative] as [any EyesEngineRunning] {
            engine.setCapturePictures(true)
            engine.setCaptureHalfInput(true)
        }
        for n in [1, 61] {
            for engine in [pair, baseline, alternative] as [any EyesEngineRunning] { XCTAssertTrue(engine.begin()) }
            for frame in 0..<n {
                let image: [UInt8] = (0..<(88 * 88)).map { UInt8(truncatingIfNeeded: $0 ^ frame) }
                for engine in [pair, baseline, alternative] as [any EyesEngineRunning] {
                    XCTAssertTrue(engine.feed(pixels: image, seen: [frame % 7 == 6 ? 0 : 1], count: 1))
                }
                if frame > 1 {
                    XCTAssertEqual(pair.readPictures()?.count, frame - 1)
                    XCTAssertEqual(pair.readPictures()?.pictures, alternative.readPictures()?.pictures)
                }
            }
            let steps = (n + 1) / 2
            XCTAssertEqual(pair.finish(maxSteps: steps), baseline.finish(maxSteps: steps))
            XCTAssertNotNil(alternative.finish(maxSteps: steps))
            XCTAssertEqual(pair.readHalfInput(maxSteps: steps), baseline.readHalfInput(maxSteps: steps))
            let helper = try XCTUnwrap(pair.readPictures())
            XCTAssertEqual(helper.count, n)
            XCTAssertEqual(helper.pictures, alternative.readPictures()?.pictures)
            XCTAssertEqual(helper.seen, baseline.readPictures()?.seen)
            XCTAssertFalse(helper.pictures == baseline.readPictures()?.pictures)
        }
    }
}
#endif
