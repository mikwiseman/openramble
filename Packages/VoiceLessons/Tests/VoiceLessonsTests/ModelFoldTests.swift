import Foundation
import Testing
@testable import VoiceLessons

/// A model file of two blocks and 32 values, as small as the format allows.
private struct Tiny {
    var data = Data()

    mutating func put(_ x: some FixedWidthInteger) { withUnsafeBytes(of: x.littleEndian) { data.append(contentsOf: $0) } }
    mutating func put(_ text: String) {
        put(UInt64(text.utf8.count))
        data.append(contentsOf: text.utf8)
    }

    init() {
        let tables: [(String, [Int], Int, Data)] = [
            ("enc.pre_encode.out.weight", [32, 32], 8, Data((0..<32).flatMap { row in
                withUnsafeBytes(of: Half.half(0.5).littleEndian, Array.init) + (0..<32).map { UInt8(bitPattern: Int8($0 - row)) }
            })),
            ("enc.pre_encode.out.bias", [32], 0, [Float](repeating: 2, count: 32).withUnsafeBytes { Data($0) }),
            ("enc.blocks.0.norm_out.weight", [32], 0, [Float](repeating: 3, count: 32).withUnsafeBytes { Data($0) }),
            ("enc.blocks.0.norm_out.bias", [32], 0, [Float](repeating: 4, count: 32).withUnsafeBytes { Data($0) }),
            ("half", [2], 1, Data([0, 0x3C, 0, 0xC0])),
        ]
        data.append(contentsOf: Array("GGUF".utf8))
        put(UInt32(3)); put(UInt64(tables.count)); put(UInt64(3))
        put("stt.parakeet.encoder.n_layers"); put(UInt32(4)); put(UInt32(2))
        put("stt.parakeet.encoder.d_model"); put(UInt32(4)); put(UInt32(32))
        put("words"); put(UInt32(9)); put(UInt32(8)); put(UInt64(2)); put("a"); put("ж")
        var place = 0
        for (name, sizes, kind, bytes) in tables {
            put(name); put(UInt32(sizes.count))
            sizes.forEach { put(UInt64($0)) }
            put(UInt32(kind)); put(UInt64(place))
            place += (bytes.count + 31) / 32 * 32
        }
        while data.count % 32 != 0 { data.append(0) }
        for (_, _, _, bytes) in tables {
            data.append(bytes)
            while data.count % 32 != 0 { data.append(0) }
        }
    }
}

@Suite("What was learned goes into a copy of the model") struct ModelFoldTests {
    func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func aFileIsRead() throws {
        let at = try folder().appendingPathComponent("m")
        #expect(FileManager.default.createFile(atPath: at.path, contents: Tiny().data))
        let file = try SpeechModelFile(at)
        #expect(file.settings["words"] == .list([.text("a"), .text("ж")]))
        #expect(try file.values("half") == [1, -2])
        #expect(try file.values("enc.pre_encode.out.weight")[32 * 3 + 5] == 0.5 * (5 - 3))
        #expect(throws: LessonError.self) { try file.values("nothing") }
        #expect(FileManager.default.createFile(atPath: at.path + "2", contents: Tiny().data.dropLast(300)))
        #expect(throws: LessonError.self) { try SpeechModelFile(URL(fileURLWithPath: at.path + "2")) }
    }

    /// A file that is refused gives its memory back once. Given back twice, the second time takes
    /// away what another thread was handed in between, and the program ends in the middle of a read.
    @Test func aRefusedFileTakesNobodysMemory() async throws {
        let folder = try folder(), whole = folder.appendingPathComponent("m"), short = folder.appendingPathComponent("s")
        #expect(FileManager.default.createFile(atPath: whole.path, contents: Tiny().data))
        #expect(FileManager.default.createFile(atPath: short.path, contents: Tiny().data.dropLast(300)))
        try await withThrowingTaskGroup(of: Void.self) { group in
            for reader in 0..<4 {
                group.addTask {
                    for _ in 0..<500 {
                        if reader % 2 == 0 {
                            #expect(throws: LessonError.broken("model-short")) { try SpeechModelFile(short) }
                        } else {
                            let half = try SpeechModelFile(whole).values("half")
                            #expect(half == [1, -2])
                        }
                    }
                }
            }
            try await group.waitForAll()
        }
    }

    @Test func scalesAndShiftsAreWritten() throws {
        let folder = try folder(), from = folder.appendingPathComponent("m"), to = folder.appendingPathComponent("n")
        #expect(FileManager.default.createFile(atPath: from.path, contents: Tiny().data))
        let numbers = [Float](repeating: 0.5, count: 32) + .init(repeating: 1, count: 32) + .init(repeating: -0.25, count: 32) + .init(repeating: 10, count: 32)
        try ModelFold.write(numbers, from: from, to: to)
        let file = try SpeechModelFile(to)
        #expect(try file.values("enc.pre_encode.out.weight")[32 * 3 + 5] == 0.75 * (5 - 3))
        #expect(try file.values("enc.pre_encode.out.bias")[7] == 2 * 1.5 + 1)
        #expect(try file.values("enc.blocks.0.norm_out.weight")[7] == 3 * 0.75)
        #expect(try file.values("enc.blocks.0.norm_out.bias")[7] == 4 * 0.75 + 10)
        let mode = try FileManager.default.attributesOfItem(atPath: to.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)
        #if os(macOS)
        #expect(try to.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #endif
        try ModelFold.write(.init(repeating: 0, count: 128), from: from, to: folder.appendingPathComponent("same"))
        #expect(FileManager.default.contentsEqual(atPath: from.path, andPath: folder.appendingPathComponent("same").path))
        #expect(throws: LessonError.broken("fold-size")) { try ModelFold.write(.init(repeating: .nan, count: 128), from: from, to: folder.appendingPathComponent("x")) }
        #expect(throws: LessonError.broken("fold-count")) { try ModelFold.write([], from: from, to: folder.appendingPathComponent("x")) }
    }

    @Test func halfFloats() {
        #expect((0...UInt16.max).allSatisfy { Half.float($0).isNaN || Half.half(Half.float($0)) == $0 })
        #if arch(arm64) || os(Linux)
        var chance = SplitMix(seed: 7)
        for _ in 0..<200_000 {
            let x = Float(bitPattern: UInt32(truncatingIfNeeded: chance.next()))
            #expect(x.isNaN || Half.half(x) == Float16(x).bitPattern)
        }
        #endif
    }
}
