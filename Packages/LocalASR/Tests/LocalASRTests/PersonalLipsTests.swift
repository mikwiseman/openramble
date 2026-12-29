#if os(macOS)
import CryptoKit
import DictationCore
import Foundation
import ORE
import XCTest
@testable import LocalASR

/// What a lesson taught about one person's lips is worn as soon as it lies in the models' folder, and gone as soon as it doesn't.
final class PersonalLipsTests: XCTestCase {
    private var models: URL!
    private var path: LipReadingPolicy.LocalModelPath!
    private var folder: URL { models.appending(path: "PersonalLips", directoryHint: .isDirectory) }
    private var note: URL { folder.appending(path: "lips.json") }

    override func setUpWithError() throws {
        models = FileManager.default.temporaryDirectory.appending(path: "personal-lips-\(UUID().uuidString)", directoryHint: .isDirectory)
        let reader = models.appending(path: "LipReader/lips.gguf")
        try FileManager.default.createDirectory(at: reader.deletingLastPathComponent(), withIntermediateDirectories: true)
        try SyntheticFlareGGUF.build().write(to: reader)
        path = try XCTUnwrap(LipReadingPolicy.LocalModelPath(reader.path))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: models)
    }

    /// Lays a part where the lesson helper lays it, and gives its file.
    @discardableResult
    private func lay(_ data: Data) throws -> URL {
        let sum = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let file = folder.appending(path: "\(sum.prefix(12))/lips.gguf")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
        try Data(#"{"base":"x","sha256":"\#(sum)","byteCount":\#(data.count)}"#.utf8).write(to: note)
        return file
    }

    /// How likely a word is after a take, and whether the take was read with a part.
    private func read(_ reader: OreLipsReader) async throws -> (score: Double, isPersonal: Bool) {
        let crops = OreLipsReaderTests.makeCrops(frameCount: 4), take = DictationSessionID()
        let began = await reader.begin(take)
        let fed = await reader.feed(lip: crops.lip, face: crops.face, frameCount: 4, for: take)
        let finished = await reader.finish(take)
        XCTAssertTrue(began && fed && finished)
        let isPersonal = await reader.isPersonal()
        return (reader.word(after: reader.initialPrefix, word: "cat").score, isPersonal)
    }

    func testAPartIsWornFromTheNextTakeOnAndForgottenAtOnce() async throws {
        let reader = OreLipsReader(modelPath: path, personal: PersonalLips(inModels: models)), mark = try readerMark()
        let plain = try await read(reader)
        XCTAssertFalse(plain.isPersonal)

        try lay(Self.learned(mark, by: 0.3))
        let mine = try await read(reader)
        XCTAssertTrue(mine.isPersonal)
        XCTAssertGreaterThan(abs(mine.score - plain.score), 1e-4)

        // Another lesson takes its place, without opening the reader again.
        try lay(Self.learned(mark, by: -0.3))
        let newer = try await read(reader)
        XCTAssertTrue(newer.isPersonal)
        XCTAssertGreaterThan(abs(newer.score - mine.score), 1e-4)

        try FileManager.default.removeItem(at: folder)
        let after = try await read(reader)
        XCTAssertFalse(after.isPersonal)
        XCTAssertEqual(after.score, plain.score)
    }

    /// The model that hears and sees at once learned from the reader as everybody has it. The take is read on with the part.
    func testWhatTheReaderMadeOfThePicturesIsToldWithoutThePart() async throws {
        let reader = OreLipsReader(modelPath: path, personal: PersonalLips(inModels: models)), mark = try readerMark()
        let crops = OreLipsReaderTests.makeCrops(frameCount: 4)
        func film() async -> (numbers: LipRows?, before: Double, after: Double) {
            let take = DictationSessionID()
            _ = await reader.begin(take)
            _ = await reader.feed(lip: crops.lip, face: crops.face, frameCount: 4, for: take)
            _ = await reader.finish(take)
            let before = reader.word(after: reader.initialPrefix, word: "cat").score
            let numbers = await reader.numbers(of: take)
            let other = await reader.numbers(of: DictationSessionID())
            XCTAssertNil(other, "another take's film isn't told")
            return (numbers, before, reader.word(after: reader.initialPrefix, word: "cat").score)
        }
        let plain = await film()
        XCTAssertEqual(plain.numbers?.numbers.isEmpty, false)
        XCTAssertEqual(plain.before, plain.after)
        try lay(Self.learned(mark, by: 0.3))
        let mine = await film()
        XCTAssertGreaterThan(abs(mine.before - plain.before), 1e-4)
        XCTAssertEqual(mine.numbers, plain.numbers)
        XCTAssertEqual(mine.after, mine.before, accuracy: 1e-9)
    }

    /// Wherever the reader lies, by hand or in a download's own folder, the lesson lies outside it.
    func testALessonOutlivesTheReaderBesideIt() async throws {
        let download = models.appending(path: "lip-reader/\(String(repeating: "a", count: 40))/lips", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: download, withIntermediateDirectories: true)
        let file = download.appending(path: "lips.gguf", directoryHint: .notDirectory)
        try FileManager.default.copyItem(atPath: path.path, toPath: file.path)
        let mark = try readerMark()
        let part = try lay(Self.learned(mark, by: 0.3))
        let own = OreLipsReader(
            modelPath: try XCTUnwrap(LipReadingPolicy.LocalModelPath(file.path)), personal: PersonalLips(inModels: models)
        )
        let mine = try await read(own)
        XCTAssertTrue(mine.isPersonal)
        let everybodys = try await read(OreLipsReader(modelPath: path))
        XCTAssertFalse(everybodys.isPersonal, "nobody told it where a lesson lies")

        try FileManager.default.removeItem(at: models.appending(path: "lip-reader"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: part.path))
    }

    func testAPartThatIsBrokenOrAnotherReadersChangesNothing() async throws {
        let reader = OreLipsReader(modelPath: path, personal: PersonalLips(inModels: models)), mark = try readerMark()
        let plain = try await read(reader)
        func isRefused(_ line: UInt = #line) async throws {
            let now = try await read(reader)
            XCTAssertFalse(now.isPersonal, line: line)
            XCTAssertEqual(now.score, plain.score, line: line)
        }
        try lay(Self.learned("0123456789abcdef", by: 0.3))
        try await isRefused()
        // Changed after it was written.
        let file = try lay(Self.learned(mark, by: 0.3))
        var data = try Data(contentsOf: file)
        data[data.count - 100] ^= 1
        try data.write(to: file)
        try await isRefused()
        // A note that points somewhere else.
        try Data(#"{"base":"x","sha256":"../../LipReader","byteCount":1}"#.utf8).write(to: note)
        try await isRefused()
        try Data("{}".utf8).write(to: note)
        try await isRefused()
    }

    func testALessonFindsThePartInUse() throws {
        let lips = PersonalLips(inModels: models)
        XCTAssertFalse(lips.isThere)
        XCTAssertNil(lips.file)
        let part = try lay(Data("a lesson".utf8))
        XCTAssertTrue(lips.isThere)
        XCTAssertEqual(lips.file?.path, part.path)
    }

    private func readerMark() throws -> String {
        let model = try XCTUnwrap(ore_lips_model_open(path.path, nil))
        defer { ore_lips_model_close(model) }
        return String(format: "%016llx", ore_lips_model_mark(model))
    }

    /// A part for the tiny reader, in the form that `NumbersFile` in VoiceLessons writes. Every scale is `x`, every pair makes nothing.
    private static func learned(_ mark: String, by x: Float) -> Data {
        var tables: [(name: String, sizes: [Int], value: Float)] = []
        func norm(_ name: String) { tables += [(name + ".scale", [64], x), (name + ".shift", [64], x / 10)] }
        for name in ["input_layernorm1", "input_layernorm2", "input_layernorm3", "post_layernorm", "conv.net.0", "conv.net.6"] { norm("enc.0." + name) }
        for (name, into, out) in [
            ("mlp1.gate_proj", 64, 128), ("mlp1.up_proj", 64, 128), ("mlp1.down_proj", 128, 64),
            ("mlp2.gate_proj", 64, 128), ("mlp2.up_proj", 64, 128), ("mlp2.down_proj", 128, 64),
            ("self_attn.q_proj", 64, 64), ("self_attn.k_proj", 64, 32), ("self_attn.v_proj", 64, 32), ("self_attn.o_proj", 64, 64),
            ("conv.net.1", 64, 128), ("conv.net.8", 64, 64),
        ] { tables += [("enc.0.\(name).down", [into, 2], x), ("enc.0.\(name).up", [out, 2], 0)] }
        for name in ["self_attn_layer_norm", "encoder_attn_layer_norm", "final_layer_norm"] { norm("dec.0." + name) }

        var out = Data("GGUF".utf8)
        func put<T: FixedWidthInteger>(_ x: T) { withUnsafeBytes(of: x.littleEndian) { out.append(contentsOf: $0) } }
        func put(_ text: String) {
            put(UInt64(text.utf8.count))
            out.append(contentsOf: text.utf8)
        }
        func fill() { out.append(Data(count: (64 - out.count % 64) % 64)) }
        put(UInt32(3))
        put(UInt64(tables.count))
        put(UInt64(3))
        for (name, value) in [("general.architecture", "flare-lips-learned"), ("flare.learned.reader", mark)] {
            put(name)
            put(UInt32(8))
            put(value)
        }
        put("general.alignment")
        put(UInt32(4))
        put(UInt32(64))
        var place = 0
        for table in tables {
            put(table.name)
            put(UInt32(table.sizes.count))
            table.sizes.forEach { put(UInt64($0)) }
            put(UInt32(0))
            put(UInt64(place))
            place += (table.sizes.reduce(4, *) + 63) / 64 * 64
        }
        fill()
        for table in tables {
            for _ in 0..<table.sizes.reduce(1, *) { put(table.value.bitPattern) }
            fill()
        }
        return out
    }
}
#endif
