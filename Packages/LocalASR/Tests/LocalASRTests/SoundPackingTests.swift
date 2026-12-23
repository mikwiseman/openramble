@testable import LocalASR
import XCTest

/// A dictation that is stored smaller must be the same dictation, whatever its
/// length and whatever is in it.
final class SoundPackingTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appending(path: "packing-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// The file as Ramble's recorders write it.
    private func sound(_ samples: [Int16], header: (inout [UInt8]) -> Void = { _ in }) throws -> URL {
        func bytes<T: FixedWidthInteger>(_ value: T) -> [UInt8] { withUnsafeBytes(of: value.littleEndian) { Array($0) } }
        let size = samples.count * 2
        var head = Array("RIFF".utf8) + bytes(UInt32(size + 36)) + Array("WAVEfmt ".utf8) + bytes(UInt32(16))
        head += bytes(UInt16(1)) + bytes(UInt16(1)) + bytes(UInt32(16_000)) + bytes(UInt32(32_000))
        head += bytes(UInt16(2)) + bytes(UInt16(16)) + Array("data".utf8) + bytes(UInt32(size))
        header(&head)
        let url = folder.appending(path: "\(UUID().uuidString).wav")
        try (Data(head) + samples.withUnsafeBufferPointer { Data(buffer: $0) }).write(to: url)
        return url
    }

    /// Every number of samples around a block of the encoder, silence, the
    /// loudest there is, and noise, which FLAC can hardly make smaller.
    func testEverySampleComesBack() throws {
        var random = SystemRandomNumberGenerator()
        var takes: [[Int16]] = [4_608, 4_609, 9_215, 9_216, 9_217, 16_384, 16_385, 50_001].map { count in
            (0..<count).map { Int16(9_000 * sin(Double($0) / 11) * sin(Double($0) / 3_000)) }
        }
        takes.append([Int16](repeating: 0, count: 20_000))
        takes.append((0..<20_000).map { $0 / 50 % 2 == 0 ? .max : .min })
        takes.append((0..<20_000).map { _ in Int16.random(in: .min ... .max, using: &random) })
        for samples in takes {
            let plain = try sound(samples)
            let packed = folder.appending(path: SoundPacking.name(for: plain.lastPathComponent))
            try SoundPacking.pack(plain, to: packed)
            let again = folder.appending(path: "again-\(UUID().uuidString).wav")
            try SoundPacking.unpack(packed, to: again)
            XCTAssertEqual(try Data(contentsOf: again), try Data(contentsOf: plain), "\(samples.count) samples")
            XCTAssertEqual(try XCTUnwrap(SoundPacking.seconds(of: packed)), Double(samples.count) / 16_000, accuracy: 0.0001)
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertFalse(names.contains { $0.hasSuffix(SoundPacking.draftSuffix) })
    }

    /// The day a dictation was made decides how long it stays.
    func testItKeepsItsDates() throws {
        let plain = try sound([Int16](repeating: 5, count: 8_000))
        let day = Date(timeIntervalSinceNow: -86_400 * 9)
        try FileManager.default.setAttributes([.creationDate: day, .modificationDate: day], ofItemAtPath: plain.path)
        let packed = folder.appending(path: "a.flac")
        try SoundPacking.pack(plain, to: packed)
        let about = try FileManager.default.attributesOfItem(atPath: packed.path)
        for key in [FileAttributeKey.creationDate, .modificationDate] {
            XCTAssertEqual(try XCTUnwrap(about[key] as? Date).timeIntervalSince(day), 0, accuracy: 0.01)
        }
    }

    /// What would lose something, or cannot be packed, is refused, and nothing
    /// is left where the packed sound would be.
    func testWhatCannotBePackedWholeIsRefused() throws {
        let packed = folder.appending(path: "a.flac")
        let tone = (0..<8_000).map { Int16($0 % 300) }
        let short = try sound(Array(tone.prefix(4_607)))
        let saysLess = try sound(tone) { $0[40] = 100; $0[41] = 0 }
        let noSound = folder.appending(path: "text.wav")
        try Data("no sound".utf8).write(to: noSound)
        for file in [short, saysLess, noSound] {
            XCTAssertThrowsError(try SoundPacking.pack(file, to: packed))
            XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        }
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.contains(".flac") }, []
        )
    }
}
