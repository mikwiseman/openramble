#if os(macOS)
import DictationCore
import Foundation
import XCTest
import zlib
@testable import LocalASR

final class OreEnglishGuardTests: XCTestCase {
    /// A file as the lesson writes it, with nothing learned in it.
    private func file(border: Double, eyes: Data) throws -> URL {
        let sides = [("x", 1024), ("v", 512)].flatMap { side, n in
            [("n.weight", [n]), ("n.bias", [n]), ("a.weight", [256, n]), ("a.bias", [256]), ("t.weight", [256, 5]),
             ("t.bias", [256]), ("b.weight", [128, 256]), ("b.bias", [128])].map { ("\(side).\($0)", $1) }
        }
        var tables: [[String: Any]] = [], size = 0
        for (name, shape) in sides + [("w.weight", [256]), ("w.bias", [1]), ("scale", [1])] {
            tables.append(["n": name, "s": shape, "d": "f32", "o": size])
            size += (4 * shape.reduce(1, *) + 63) & ~63
        }
        let blobs = Data(count: size)
        let json = try JSONSerialization.data(withJSONObject: [
            "sound": 1024, "mouth": 512, "inside": 256, "meet": 128, "wrong": [4, 25], "border": border,
            "eyes_sha256": eyes.map { String(format: "%02x", $0) }.joined(), "t": tables,
        ] as [String: Any])
        let sum = blobs.withUnsafeBytes { crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, uInt(size)) }
        var data = Data("ORGUARD1".utf8)
        for number in [1, UInt32(json.count), UInt32(sum)] { withUnsafeBytes(of: number.littleEndian) { data.append(contentsOf: $0) } }
        data += Data(count: 12) + json
        data += Data(count: (64 - data.count % 64) % 64) + blobs
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).orguard")
        try data.write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testTheFileSaysFromWhereOnTheMouthIsHisAndToWhichCameraItBelongs() throws {
        let eyes = Data(repeating: 42, count: 32), url = try file(border: 0.95, eyes: eyes)
        XCTAssertEqual(try XCTUnwrap(OreEnglishGuard(file: url, eyesSHA256: eyes)).border, 0.95)
        XCTAssertNil(OreEnglishGuard(file: url, eyesSHA256: Data(repeating: 41, count: 32)))
        XCTAssertNil(OreEnglishGuard(file: url, eyesSHA256: Data()))
        XCTAssertNil(OreEnglishGuard(file: url.appendingPathExtension("gone"), eyesSHA256: eyes))
    }

    func testSoundAndMouthHaveToBeOfTheSameTake() throws {
        let eyes = Data(repeating: 42, count: 32), steps = 30
        let judge = try XCTUnwrap(OreEnglishGuard(file: try file(border: 0.95, eyes: eyes), eyesSHA256: eyes))
        let sound = EncoderTapFrames(frames: .init(repeating: 0.5, count: steps * 1024), frameCount: steps, dim: 1024)
        let face = [UInt8](repeating: 1, count: steps), mouth = [Float](repeating: 0.5, count: steps * 512)
        // It has learned nothing, so every place fits as well as every other.
        XCTAssertEqual(try XCTUnwrap(judge.score(sound: sound, mouth: mouth, face: face)), 0, accuracy: 1e-5)
        XCTAssertNil(judge.score(sound: sound, mouth: mouth, face: Array(face.dropLast())))
        XCTAssertNil(judge.score(sound: sound, mouth: Array(mouth.dropLast()), face: face))
        XCTAssertNil(judge.score(sound: .init(frames: [], frameCount: 0, dim: 1024), mouth: [], face: []))
    }
}
#endif
