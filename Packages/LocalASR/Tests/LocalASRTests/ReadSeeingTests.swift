#if os(macOS)
import CryptoKit
import DictationCore
import Foundation
import XCTest
@testable import LocalASR

/// The English model that sees the lips while it follows the voice: its small layers are opened for the lip reader they belong to.
final class ReadSeeingTests: XCTestCase {
    private var folder: URL!
    private var layers: URL { folder.appending(path: "sees.ormouth") }
    private let voice = SpeakerConditioning(ownerEmbedding: [1] + [Float](repeating: 0, count: 255), fddt: [Float](repeating: 0.5, count: 8))!
    private let sight = LipSight(rows: [1, 2, 3, 4, 5, 6], seen: [0, 1, 1], reader: 0x0102_0304_0506_0708)

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "seeing-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func ear(_ reader: Reader) async throws -> CohereSecondEar {
        let model = Data("an English model".utf8), file = folder.appending(path: "ear.gguf")
        try model.write(to: file)
        let ear = CohereSecondEar(file: file, published: [.init(
            path: "ear.gguf", byteCount: Int64(model.count), sha256: SHA256.hash(data: model).map { String(format: "%02x", $0) }.joined()
        )]) { _ in reader }
        let isWhole = await withCheckedContinuation { done in ear.prepare { done.resume(returning: $0) } }
        XCTAssertTrue(isWhole)
        return ear
    }

    private func read(_ ear: CohereSecondEar, _ sight: LipSight? = nil) async -> String? {
        await ear.readSeeing([Float](repeating: 0.1, count: 1_920), knowing: "meet me", speakerConditioning: voice, sight: sight ?? self.sight, layers: layers)
    }

    func testItOpensTheLayersOnceForEachFileAndLipReader() async throws {
        let reader = Reader(), ear = try await ear(reader)
        let without = await read(ear)
        XCTAssertNil(without, "there is no such file")
        XCTAssertEqual(reader.marks, [])

        try Data("layers".utf8).write(to: layers)
        for _ in 0..<2 {
            let text = await read(ear)
            XCTAssertEqual(text, "meet me by 3 pictures of 2, seen 1")
        }
        // The lowest byte comes first, as the engine writes it.
        XCTAssertEqual(reader.marks, [[8, 7, 6, 5, 4, 3, 2, 1] + [UInt8](repeating: 0, count: 24)])

        reader.takes = false
        let other = await read(ear, LipSight(rows: sight.rows, seen: sight.seen, reader: 9))
        let again = await read(ear, LipSight(rows: sight.rows, seen: sight.seen, reader: 9))
        XCTAssertNil(other, "they belong to another lip reader")
        XCTAssertNil(again)
        XCTAssertEqual(reader.marks.count, 2, "and nobody tries it for every take")
    }

    func testItNeedsAMouth() async throws {
        let reader = Reader(), ear = try await ear(reader)
        try Data("layers".utf8).write(to: layers)
        for sight in [LipSight(rows: [1, 2], seen: [0]), LipSight(rows: [1, 2, 3], seen: [1, 1]), LipSight(rows: [.nan, 1], seen: [1]), LipSight(rows: [], seen: [])] {
            let text = await read(ear, sight)
            XCTAssertNil(text)
        }
    }

    private final class Reader: CohereReader, @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [[UInt8]] = [], isRight = true
        var marks: [[UInt8]] { lock.withLock { asked } }
        var takes: Bool { get { lock.withLock { isRight } } set { lock.withLock { isRight = newValue } } }
        var hearsVoices: Bool { true }

        func warmUp() -> CohereReading { .nothing }
        func loadMouth(from _: URL?, eyesSHA256: Data?) -> Bool {
            lock.withLock {
                asked.append([UInt8](eyesSHA256 ?? Data()))
                return isRight
            }
        }
        func read(_: [Float], knowing _: String, until _: CohereSecondEar.Stop) -> CohereReading { .text("blind") }
        func read(
            _: [Float], knowing first: String, speakerConditioning: SpeakerConditioning?, mouthConditioning mouth: MouthConditioning?,
            until _: CohereSecondEar.Stop
        ) -> CohereReading {
            guard let mouth, speakerConditioning != nil else { return .text("blind") }
            return .text("\(first) by \(mouth.pictureCount) pictures of \(mouth.pictures.count / mouth.pictureCount), seen \(mouth.seen[1])")
        }
    }
}
#endif
