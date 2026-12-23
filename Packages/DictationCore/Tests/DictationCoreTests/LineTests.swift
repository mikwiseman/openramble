import XCTest
@testable import DictationCore

/// The line a voice leaves is the one `apps/desktop/ui/line.js` draws. Its
/// numbers are recorded in `design/motion/golden.json`.
final class LineTests: XCTestCase {
    private struct Golden: Decodable {
        struct Sound: Decodable { let rate, part: Int, loud: [Int] }
        struct Count: Decodable { let seconds: Double, reeds: Int }
        struct Reed: Decodable { let width, ink: Double, stand: [Double] }
        struct Narrow: Decodable { let room: Double, reeds: [Reed] }
        struct Moving: Decodable { let played, grown: Double, stand: [[Double]] }
        struct Line: Decodable {
            let sound: Sound, counts: [Count], wind: [UInt8], reeds: [Reed], narrow: Narrow, moving: Moving
        }
        let line: Line
    }

    private func golden() throws -> Golden.Line {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        return try JSONDecoder().decode(
            Golden.self, from: Data(contentsOf: root.appending(path: "design/motion/golden.json"))
        ).line
    }

    /// The made-up sound of the golden file, as 16-bit samples.
    private func samples(_ sound: Golden.Sound) -> [Int16] {
        (0..<sound.loud.count * sound.part).map { Int16(((($0 * 37) % 201) - 100) * sound.loud[$0 / sound.part]) }
    }

    private func assertSame(_ here: ReedLine.Stand, _ there: [Double], _ what: String, line: UInt = #line) {
        let numbers = [here.foot, here.belly, here.tip].flatMap { [Double($0.x), Double($0.y)] }
        XCTAssertEqual(there.count, 6, what, line: line)
        for (one, other) in zip(numbers, there) { XCTAssertEqual(one, other, accuracy: 0.0005, what, line: line) }
    }

    private func assertSame(_ here: ReedLine, _ there: [Golden.Reed], _ what: String, line: UInt = #line) {
        XCTAssertEqual(here.reeds.count, there.count, what, line: line)
        for (at, reed) in there.enumerated() where at < here.reeds.count {
            XCTAssertEqual(here.reeds[at].width, reed.width, accuracy: 0.0005, "\(what), reed \(at)", line: line)
            XCTAssertEqual(here.reeds[at].ink, reed.ink, accuracy: 0.0005, "\(what), reed \(at)", line: line)
            assertSame(here.stand(at), reed.stand, "\(what), reed \(at)", line: line)
        }
    }

    // MARK: The same line as on the other platforms

    func testALongerDictationLeavesALongerLine() throws {
        for (seconds, reeds) in try golden().counts.map({ ($0.seconds, $0.reeds) }) {
            XCTAssertEqual(ReedLine.reeds(in: seconds), reeds, "\(seconds) seconds")
        }
        XCTAssertEqual(ReedLine.reeds(in: -3), 12)
        XCTAssertEqual(ReedLine.reeds(in: .nan), 12)
        XCTAssertEqual(ReedLine.reeds(in: .infinity), 100)
    }

    func testTheSameSoundHasTheSameWind() throws {
        let golden = try golden()
        let file = try wav(samples(golden.sound), rate: golden.sound.rate)
        XCTAssertEqual(ReedLine.wind(of: file), golden.wind)
    }

    func testTheSameWindLeavesTheSameLine() throws {
        let golden = try golden()
        let wide = ReedLine(wind: golden.wind)
        assertSame(wide, golden.reeds, "wide")
        XCTAssertEqual(wide.width, Double(golden.wind.count) * 3)
        assertSame(ReedLine(wind: golden.wind, room: golden.narrow.room), golden.narrow.reeds, "narrow")
        for (at, there) in golden.moving.stand.enumerated() {
            assertSame(wide.stand(at, played: golden.moving.played, grown: golden.moving.grown), there, "moving, reed \(at)")
        }
    }

    // MARK: What it shows is what was heard

    /// A quiet phrase, a pause and a loud phrase, in half decibels below full scale.
    private let phrases = [UInt8](repeating: 70, count: 12) + [UInt8](repeating: 140, count: 9) + [UInt8](repeating: 36, count: 15)

    func testTheLoudPartIsTallDeepAndDarkAndAPauseIsAStub() {
        let reeds = ReedLine(wind: phrases).reeds
        func mean(_ part: Range<Int>, _ name: KeyPath<ReedLine.Reed, Double>) -> Double {
            reeds[part].map { $0[keyPath: name] }.reduce(0, +) / Double(part.count)
        }
        for name in [\ReedLine.Reed.length, \.lean, \.ink, \.width] {
            XCTAssertGreaterThan(mean(21..<36, name), mean(0..<12, name), "loud over quiet")
            XCTAssertGreaterThan(mean(0..<12, name), mean(12..<21, name), "quiet over silent")
        }
        XCTAssertLessThan(mean(12..<21, \.length), 3)
    }

    func testAQuietMicrophoneLeavesTheSameLineAsACloseOne() {
        for (near, far) in zip(ReedLine.gusts(phrases), ReedLine.gusts(phrases.map { $0 + 80 })) {
            XCTAssertEqual(near, far, accuracy: 1e-9)
        }
    }

    func testSilenceAndAFanLeaveNoWind() {
        XCTAssertEqual(ReedLine.gusts([UInt8](repeating: 255, count: 40)).max(), 0)
        XCTAssertLessThan(ReedLine.gusts((0..<40).map { 80 + UInt8($0 % 2) }).max() ?? 1, 0.3)
        XCTAssertEqual(ReedLine.gusts([]), [])
        XCTAssertTrue(ReedLine(wind: []).reeds.isEmpty)
    }

    func testNoReedLeavesTheRow() {
        for (room, gap) in [(Double.infinity, 3.0), (60, 3), (480, 4.5), (60, 4.5)] {
            let line = ReedLine(wind: phrases, room: room, gap: gap)
            XCTAssertLessThanOrEqual(line.width, room)
            for at in line.reeds.indices {
                let tip = line.stand(at).tip
                XCTAssertTrue(tip.y >= 0 && tip.y < line.height, "reed \(at): \(tip)")
            }
        }
    }

    func testAGustGoesThroughTheLineWhereItPlaysAndNowhereElse() {
        let line = ReedLine(wind: phrases)
        func moved(_ at: Int) -> Double { line.stand(at, played: 0.5).tip.x - line.stand(at).tip.x }
        XCTAssertGreaterThan(moved(18), 0.2)
        XCTAssertEqual(moved(2), 0, accuracy: 1e-6)
        XCTAssertEqual(moved(34), 0, accuracy: 1e-6)
    }

    func testANewLineGrowsFromItsFirstReedToItsLast() {
        let line = ReedLine(wind: phrases)
        func tall(_ at: Int, _ grown: Double) -> Double { line.height - 1 - line.stand(at, grown: grown).tip.y }
        XCTAssertEqual(tall(0, 0), 0)
        XCTAssertGreaterThan(tall(0, 0.5), 0)
        XCTAssertEqual(tall(35, 0.5), 0)
        XCTAssertEqual(tall(35, 1), line.height - 1 - line.stand(35).tip.y)
    }

    // MARK: Painting

    /// What was heard is dark, the rest is pale, and a reed that has not come out
    /// of the ground is not there.
    func testWhatWasHeardIsDarkAndTheRestIsPale() {
        let line = ReedLine(wind: phrases)
        let whole = line.shapes().map(\.ink)
        XCTAssertEqual(whole, whole.sorted())
        XCTAssertGreaterThan(whole.last ?? 0, 0.9)
        XCTAssertLessThan(line.shapes(played: 0).map(\.ink).max() ?? 1, 0.4)
        XCTAssertGreaterThan(line.shapes(played: 1).map(\.ink).max() ?? 0, 0.9)
        XCTAssertTrue(line.shapes(grown: 0).isEmpty)
        // With Reduce Motion the ink still says what was heard, and no reed moves.
        let still = line.shapes(played: 0.5, isStill: true)
        XCTAssertEqual(boxes(still).width, boxes(line.shapes()).width, accuracy: 1e-9)
        XCTAssertLessThan(still.map(\.ink).max() ?? 1, 0.9, "the loud part is still to come")
    }

    private func boxes(_ shapes: [ReedLine.Shape]) -> CGRect {
        shapes.reduce(CGRect.null) { $0.union($1.path.boundingBoxOfPath) }
    }

    // MARK: Reading a sound

    func testAHeaderWithoutSizesIsReadToTheEndOfTheFile() throws {
        let golden = try golden()
        // As a recording that was cut off by a crash leaves it.
        let file = try wav(samples(golden.sound), rate: golden.sound.rate, says: 0)
        XCTAssertEqual(ReedLine.wind(of: file), golden.wind)
    }

    func testMoreThanTheSoundInTheFileIsPassedOver() throws {
        let golden = try golden()
        let file = try wav(samples(golden.sound), rate: golden.sound.rate, notes: Data("made up".utf8))
        XCTAssertEqual(ReedLine.wind(of: file), golden.wind)
    }

    func testTwoChannelsAreHeardTogether() throws {
        let golden = try golden()
        let both = samples(golden.sound).flatMap { [$0, $0] }
        let file = try wav(both, rate: golden.sound.rate, channels: 2)
        XCTAssertEqual(ReedLine.wind(of: file), golden.wind)
    }

    /// The sound comes in blocks, and where one ends must not be heard.
    func testBlocksOfAnySizeGiveTheSameWind() throws {
        let golden = try golden()
        let samples = samples(golden.sound)
        for size in [1, 333, 4_096, samples.count] {
            var meter = WindMeter(frames: samples.count, reeds: golden.wind.count)
            for start in stride(from: 0, to: samples.count, by: size) {
                samples[start..<min(samples.count, start + size)].withUnsafeBufferPointer { meter.hear($0) }
            }
            XCTAssertEqual(meter.wind, golden.wind, "blocks of \(size)")
        }
    }

    func testAFewSamplesAreALineAndNoneAreNot() throws {
        XCTAssertEqual(ReedLine.wind(of: try wav([900, -900, 900], rate: 16_000))?.count, 12)
        XCTAssertNil(ReedLine.wind(of: try wav([], rate: 16_000)))
    }

    /// Where it fills a row, a short dictation leaves more reeds, and a long one its own.
    func testALineCanBeAskedForMoreReeds() throws {
        let golden = try golden()
        let file = try wav(samples(golden.sound), rate: golden.sound.rate)
        XCTAssertEqual(ReedLine.wind(of: file, atLeast: golden.wind.count + 30)?.count, golden.wind.count + 30)
        XCTAssertEqual(ReedLine.wind(of: file, atLeast: golden.wind.count - 5), golden.wind)
    }

    /// An hour is 115 MB. It is heard in blocks, and quickly.
    func testAnHourIsReadWithoutBeingLoaded() throws {
        let file = folder.appending(path: "hour.wav")
        let minute = try Data(contentsOf: wav([Int16](repeating: 1_000, count: 960_000), rate: 16_000, says: 0))
        XCTAssertTrue(FileManager.default.createFile(atPath: file.path, contents: minute))
        let handle = try FileHandle(forWritingTo: file)
        // The rest of the hour is a hole in the file: it takes no room on the disk.
        try handle.truncate(atOffset: 44 + 115_200_000)
        try handle.close()
        let wind = try XCTUnwrap(ReedLine.wind(of: file))
        XCTAssertEqual(wind.count, 100)
        XCTAssertEqual([wind[0], wind[1], wind[99]], [61, 64, 255])
    }

    func testARowThatIsGoneStopsTheReading() async throws {
        let file = try wav([Int16](repeating: 1_000, count: 960_000), rate: 16_000)
        let reading = Task { () -> [UInt8]? in
            while !Task.isCancelled { await Task.yield() }
            return ReedLine.wind(of: file)
        }
        reading.cancel()
        let wind = await reading.value
        XCTAssertNil(wind)
    }

    /// No line, and nothing for the person to be told.
    func testWhatCannotBeReadLeavesNoLine() throws {
        XCTAssertNil(ReedLine.wind(of: folder.appending(path: "nothing.wav")))
        XCTAssertNil(ReedLine.wind(of: folder))
        XCTAssertNil(ReedLine.wind(of: URL(string: "https://ramble.is/a.wav")!))
        for (at, bytes) in [Data(), Data("RIFF".utf8), Data(repeating: 7, count: 400), Data(count: 44)].enumerated() {
            let file = folder.appending(path: "broken\(at).wav")
            try bytes.write(to: file)
            XCTAssertNil(ReedLine.wind(of: file), "\(at)")
        }
        XCTAssertNil(ReedLine.wind(of: try wav([1, 2, 3, 4], rate: 16_000, bits: 24)))
        XCTAssertNil(ReedLine.wind(of: try wav([1, 2, 3, 4], rate: 0)))
        // A chunk that says it is longer than any file.
        var endless = try Data(contentsOf: try wav([], rate: 16_000, says: .max))
        endless.replaceSubrange(16..<20, with: [255, 255, 255, 255])
        let file = folder.appending(path: "endless.wav")
        try endless.write(to: file)
        XCTAssertNil(ReedLine.wind(of: file))
    }

    // MARK: Files

    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "line-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    /// A WAV file. `says` is the length its header claims, `notes` a chunk before the sound.
    private func wav(
        _ samples: [Int16], rate: Int, channels: UInt16 = 1, bits: UInt16 = 16, says: UInt32? = nil, notes: Data? = nil
    ) throws -> URL {
        var file = Data("RIFF".utf8)
        func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) } }
        add(UInt32(36 + samples.count * 2))
        file.append(Data("WAVEfmt ".utf8))
        add(UInt32(16)); add(UInt16(1)); add(channels); add(UInt32(rate))
        add(UInt32(rate) * UInt32(channels) * 2); add(channels * 2); add(bits)
        if let notes {
            file.append(Data("LIST".utf8))
            add(UInt32(notes.count))
            file.append(notes)
            // A chunk of an odd length is followed by one byte of nothing.
            if notes.count % 2 == 1 { file.append(0) }
        }
        file.append(Data("data".utf8))
        add(says ?? UInt32(samples.count * 2))
        samples.withUnsafeBufferPointer { file.append(Data(buffer: $0)) }
        let url = folder.appending(path: "\(UUID().uuidString).wav")
        try file.write(to: url)
        return url
    }
}
