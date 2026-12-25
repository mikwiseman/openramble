import CryptoKit
import XCTest
@testable import LocalASR

/// The second recognizer's file, from the look for it to a reading.
///
/// Most of it runs on a network of the same kind with nothing learned, which
/// writes one word at every frame. The real one is read only when it is named:
///
/// ```
/// OPENRAMBLE_TEST_SECOND_EAR=/path/to/second-ear-Q8_0.gguf \
/// OPENRAMBLE_TEST_AUDIO=/path/to/russian.wav \
///   swift test --package-path Packages/LocalASR --filter OreSecondEarTests
/// ```
final class OreSecondEarTests: XCTestCase {
    private var directory: URL!
    private var url: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "second-ear-\(UUID().uuidString)", directoryHint: .isDirectory)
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

    /// Whether the file was found whole.
    private func prepare(_ ear: OreSecondEar) async -> Bool {
        await withCheckedContinuation { continuation in ear.prepare { continuation.resume(returning: $0) } }
    }

    private let clip = (0..<32_000).map { Float(sin(Double($0) * 0.1) * 0.1) }

    // MARK: Reading

    func testItReadsWithTheRightFile() async throws {
        let data = EmptyNetwork.file(word: "да")
        try data.write(to: url)
        let ear = OreSecondEar(file: url, published: [entry(data)])
        let isWhole = await prepare(ear)
        XCTAssertTrue(isWhole)
        let text = await ear.read(clip)
        let words = try XCTUnwrap(text).split(separator: " ")
        XCTAssertGreaterThan(words.count, 20)
        XCTAssertEqual(Set(words), ["да"])

        // Its memory given back, it takes it again.
        ear.rest()
        let again = await ear.read(clip)
        XCTAssertEqual(again, text)
        let nothing = await ear.read([])
        XCTAssertNil(nothing)
        let tooShort = await ear.read([Float](repeating: 0, count: 100))
        XCTAssertEqual(tooShort, "")
    }

    func testACancelledReadingGivesNothingAndTheNextOneIsWhole() async throws {
        let data = EmptyNetwork.file(word: "да")
        try data.write(to: url)
        let ear = OreSecondEar(file: url, published: [entry(data)])
        let clip = clip
        let reading = Task {
            while !Task.isCancelled { await Task.yield() }
            return await ear.read(clip)
        }
        reading.cancel()
        let stopped = await reading.value
        XCTAssertNil(stopped)
        let next = await ear.read(clip)
        XCTAssertNotNil(next)
    }

    // MARK: What can be wrong

    func testNoFileGivesNothing() async {
        let ear = OreSecondEar(file: url, published: [entry(Data([1]))])
        let isWhole = await prepare(ear), text = await ear.read(clip)
        XCTAssertFalse(isWhole)
        XCTAssertNil(text)
    }

    /// One bit of it is another: the length is right and the sum is not. When
    /// the right file is put there, it is read without a restart.
    func testADamagedFileGivesNothingUntilItIsReplaced() async throws {
        let data = EmptyNetwork.file(word: "да")
        var damaged = data
        damaged[data.count / 2] ^= 1
        try damaged.write(to: url)
        let ear = OreSecondEar(file: url, published: [entry(data)])
        for _ in 0..<2 {
            let isWhole = await prepare(ear), text = await ear.read(clip)
            XCTAssertFalse(isWhole)
            XCTAssertNil(text)
        }

        try FileManager.default.removeItem(at: url)
        try data.write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(5)], ofItemAtPath: url.path)
        let isWhole = await prepare(ear), text = await ear.read(clip)
        XCTAssertTrue(isWhole)
        XCTAssertNotNil(text)
    }

    func testAReplacementCanKeepTheDamagedFilesDateAndSize() async throws {
        let good = EmptyNetwork.file(word: "go")
        var bad = good
        bad[bad.count / 2] ^= 1
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let ear = OreSecondEar(file: url, published: [entry(good)])
        for bytes in [bad, good] {
            try bytes.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
            let whole = await prepare(ear)
            XCTAssertEqual(whole, bytes == good)
        }
    }

    /// The sum is right and it is no model: cut short before it was published.
    func testAFileOfAnotherKindGivesNothing() async throws {
        let whole = EmptyNetwork.file(word: "да")
        for data in [Data("not a model".utf8), whole.prefix(whole.count / 2), whole.prefix(60)] {
            try data.write(to: url)
            let ear = OreSecondEar(file: url, published: [entry(data)])
            let isWhole = await prepare(ear), text = await ear.read(clip)
            XCTAssertTrue(isWhole, "it is the published file, and only cannot be opened")
            XCTAssertNil(text)
        }
    }

    func testAFileThatDisappearsGivesNothing() async throws {
        let data = EmptyNetwork.file(word: "да")
        try data.write(to: url)
        let ear = OreSecondEar(file: url, published: [entry(data)])
        let before = await ear.read(clip)
        XCTAssertNotNil(before)
        try FileManager.default.removeItem(at: url)
        let after = await ear.read(clip)
        XCTAssertNil(after)
    }

    func testWhileMemoryIsShortItIsNotUsed() async throws {
        let data = EmptyNetwork.file(word: "да")
        try data.write(to: url)
        let ear = OreSecondEar(file: url, published: [entry(data)])
        ear.memoryPressure(.critical)
        // The file is not what is wrong, so Settings must not say so.
        let isWhole = await prepare(ear), short = await ear.read(clip)
        XCTAssertTrue(isWhole)
        XCTAssertNil(short)
        ear.memoryPressure(.warning)
        let warned = await ear.read(clip)
        XCTAssertNotNil(warned)
        ear.memoryPressure(.normal)
        let normal = await ear.read(clip)
        XCTAssertEqual(normal, warned)
    }

    // MARK: Looking for it

    func testOnlyAFileOfTheRightSizeIsFound() throws {
        let published = [entry(Data(count: 30), path: "a.gguf"), entry(Data(count: 20), path: "b.gguf")]
        func found() -> String? { OreSecondEar.file(inModels: directory, published: published)?.lastPathComponent }
        XCTAssertNil(found())
        let folder = OreSecondEar.folder(inModels: directory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        XCTAssertNil(found())
        try Data(count: 29).write(to: folder.appending(path: "a.gguf"))
        XCTAssertNil(found())
        #if arch(arm64)
        try Data(count: 20).write(to: folder.appending(path: "b.gguf"))
        XCTAssertEqual(found(), "b.gguf")
        try Data(count: 30).write(to: folder.appending(path: "a.gguf"))
        XCTAssertEqual(found(), "a.gguf")
        #endif
    }

    // MARK: The real one

    func testLiveReading() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let file = environment["OPENRAMBLE_TEST_SECOND_EAR"], let audio = environment["OPENRAMBLE_TEST_AUDIO"] else {
            throw XCTSkip("set OPENRAMBLE_TEST_SECOND_EAR and OPENRAMBLE_TEST_AUDIO")
        }
        let samples = Array(try AudioFileReader().samples(from: URL(fileURLWithPath: audio)).prefix(30 * 16_000))
        let ear = OreSecondEar(file: URL(fileURLWithPath: file))
        let isWhole = await prepare(ear)
        XCTAssertTrue(isWhole)
        let first = await ear.read(samples), second = await ear.read(samples)
        XCTAssertFalse(try XCTUnwrap(first).isEmpty)
        XCTAssertTrue(first == second)
    }
}

/// The smallest file `ore_ear` accepts: one layer, all weights zero, and a
/// head that finds one word likeliest whatever it hears.
private enum EmptyNetwork {
    static func file(word: String) -> Data {
        var tensors: [(name: String, sizes: [Int], values: [Float])] = []
        func add(_ name: String, _ sizes: Int..., fill: Float = 0) {
            tensors.append((name, sizes, [Float](repeating: fill, count: sizes.reduce(1, *))))
        }
        func linear(_ name: String, _ from: Int, _ to: Int) {
            add(name + ".w", from, to)
            add(name + ".b", to)
        }
        add("mel.window", 320, fill: 1)
        add("mel.fb", 161, 64, fill: 1)
        linear("fe.c1", 9, 16)
        linear("fe.c2", 144, 16)
        linear("fe.c3", 144, 32)
        add("fe.cd.w", 32, 9)
        add("fe.cd.b", 32)
        linear("fe.cp1", 32, 32)
        linear("fe.cp2", 32, 32)
        linear("fe.out", 480, 32)
        add("lang.emb", 128, 1)
        add("s0.proj", 32, 64)
        add("s0.back", 64, 32)
        add("s0.rs", 2)
        add("s0.in", 1)
        for (part, to) in [("ff1a", 64), ("ff1b", 64), ("ff2a", 64), ("ff2b", 64), ("qk", 128), ("vg", 192),
                           ("ao", 64), ("ca", 128), ("cb", 64)] {
            linear("l0." + part, 64, to)
        }
        for part in ["an", "no", "wm", "dw.b"] { add("l0." + part, 64) }
        add("l0.dw.w", 64, 3)
        add("out.norm", 2, fill: 1)
        linear("fuse.a", 32, 32)
        add("fuse.a.lang", 128, 32)
        linear("fuse.b", 32, 32)
        add("e2e.embed", 32, 2)
        add("e2e.wx", 32, 128)
        add("e2e.wh", 32, 128)
        add("e2e.wb", 128)
        linear("e2e.pred", 32, 32)
        linear("e2e.enc", 32, 32)
        add("e2e.out.w", 32, 2)
        add("e2e.out.b", 2)
        tensors[tensors.count - 1].values = [1, 0]  // the word, then the blank

        var data = Data("GGUF".utf8)
        func put(_ value: some FixedWidthInteger) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func put(_ text: String) {
            put(UInt64(text.utf8.count))
            data.append(contentsOf: text.utf8)
        }
        func pad() { data.append(Data(count: (64 - data.count % 64) % 64)) }
        put(UInt32(3))
        put(UInt64(tensors.count))
        put(UInt64(4))
        put("general.architecture"); put(UInt32(8)); put("zapformer-rnnt")
        put("general.alignment"); put(UInt32(4)); put(UInt32(64))
        put("e2e.pieces"); put(UInt32(9)); put(UInt32(8)); put(UInt64(1)); put("\u{2581}" + word)
        put("e2e.types"); put(UInt32(9)); put(UInt32(5)); put(UInt64(1)); put(UInt32(1))
        var offset = 0
        for tensor in tensors {
            put(tensor.name)
            put(UInt32(tensor.sizes.count))
            for size in tensor.sizes { put(UInt64(size)) }
            put(UInt32(0))
            put(UInt64(offset))
            offset += (tensor.values.count * 4 + 63) / 64 * 64
        }
        pad()
        for tensor in tensors {
            tensor.values.withUnsafeBytes { data.append(contentsOf: $0) }
            pad()
        }
        return data
    }
}
