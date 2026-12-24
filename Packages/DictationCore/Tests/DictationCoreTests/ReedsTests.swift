import CoreGraphics
import XCTest
@testable import DictationCore

/// The recording animation does what `apps/desktop/ui/reeds.js` does. Its
/// numbers are recorded in `design/motion/golden.json`.
final class ReedsTests: XCTestCase {
    private struct Golden: Decodable {
        struct Part: Decodable {
            let seconds: Double, phase: String, from: Double, to: Double
        }
        struct Reed: Decodable {
            let x, across: Double, depth: Int, length, width: Double, ear: Bool, stiff, own, turn: Double, place: [Double]
        }
        struct State: Decodable {
            let time, grown, down, lying, room, level: Double, leans: [Double]
        }
        /// A hand in the days, just before a part of the script.
        struct Hand: Decodable {
            let part: Int, x, speed: Double
        }
        struct Field: Decodable {
            let width, height: Double, size: String?, seed: UInt32, words: [Int]?
            let count: Int, watched: [Int], reeds: [Reed], states: [State], hand: [Hand]?
        }
        let frame: Double
        let script: [Part]
        let fields: [String: Field]
    }

    private func golden() throws -> Golden {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        return try JSONDecoder().decode(
            Golden.self, from: Data(contentsOf: root.appending(path: "design/motion/golden.json"))
        )
    }

    private func grown(_ field: Golden.Field) throws -> ReedField {
        if let words = field.words {
            return .planted(days: words, width: field.width, height: field.height, seed: field.seed)
        }
        let size = try XCTUnwrap(ReedField.Size(rawValue: field.size ?? ""))
        return .planted(width: field.width, height: field.height, size: size, seed: field.seed)
    }

    private func assertSame(_ pairs: [(Double, Double)], _ what: String, line: UInt = #line) {
        for (at, pair) in pairs.enumerated() {
            XCTAssertEqual(pair.0, pair.1, accuracy: 0.0005, "\(what), number \(at)", line: line)
        }
    }

    /// The listening window comes smaller, too: its reeds are fewer, and every
    /// one still has a word to lie down as.
    func testTheFieldsOfTheSmallerWindowsStillWriteALine() {
        for (width, height) in [(56.0, 22.0), (32 / 0.6, 13 / 0.6)] {
            let field = ReedField.planted(width: width, height: height, size: .capsule, seed: 3)
            XCTAssertGreaterThanOrEqual(field.reeds.count, 8)
            XCTAssertGreaterThanOrEqual(Set(field.reeds.map(\.place.x)).count, 3, "a line has a few words")
        }
    }

    /// Without a word beside them the lines of writing say alone that Ramble
    /// writes, so they can be darker, also in a window of another size.
    func testTheLinesOfWritingAreAsDarkAsAsked() {
        func shades(_ written: Double?) -> Set<Int> {
            var field = ReedField.planted(width: 56, height: 22, size: .capsule, seed: 3)
            if let written { field.written = written }
            for _ in 0..<20 { field.step(0.1, level: 0.8) }
            field = field.replanted(width: 60, height: 22, seed: 3)
            for _ in 0..<40 { field.step(0.1, level: 0, phase: .writing) }
            return Set(field.reeds.compactMap { field.pose($0, isChosen: false)?.shade })
        }
        XCTAssertEqual(shades(nil), [Int(0.1 * ReedField.shades)])
        XCTAssertEqual(shades(0.5), [Int(0.5 * ReedField.shades)])
    }

    /// Two that differ in the last digit were painted one over the other, and
    /// the first word of a line was thicker than the others.
    func testTheReedsOfOneWordLieInOnePlace() {
        for (width, height) in [(72.0, 28.0), (56.0, 22.0), (32 / 0.6, 13 / 0.6)] {
            var field = ReedField.planted(width: width, height: height, size: .capsule, seed: 7)
            for _ in 0..<20 { field.step(0.1, level: 0.8) }
            for _ in 0..<40 { field.step(0.1, level: 0, phase: .writing) }
            let tips = Set(field.reeds.compactMap { field.pose($0, isChosen: false)?.tip.x })
            XCTAssertEqual(tips.count, Set(field.reeds.map(\.place.x)).count)
        }
    }

    func testTheSameFieldGrowsAsOnTheOtherPlatforms() throws {
        let golden = try golden()
        XCTAssertEqual(golden.fields.count, 3)
        for (name, expected) in golden.fields {
            let field = try grown(expected)
            XCTAssertEqual(field.reeds.count, expected.count, name)
            for (index, there) in zip(expected.watched, expected.reeds) {
                let here = field.reeds[index]
                XCTAssertEqual(here.depth, there.depth, "\(name) \(index)")
                XCTAssertEqual(here.ear, there.ear, "\(name) \(index)")
                assertSame([
                    (here.x, there.x), (here.across, there.across), (here.length, there.length),
                    (here.width, there.width), (here.stiff, there.stiff), (here.own, there.own), (here.turn, there.turn),
                    (here.place.x, there.place[0]), (here.place.y, there.place[1]), (here.place.length, there.place[2]),
                ], "\(name), reed \(index)")
            }
        }
    }

    func testARecordingMovesItAsOnTheOtherPlatforms() throws {
        let golden = try golden()
        for (name, expected) in golden.fields {
            var field = try grown(expected)
            for (at, (part, there)) in zip(golden.script, expected.states).enumerated() {
                for hand in expected.hand ?? [] where hand.part == at { field.brush(at: hand.x, speed: hand.speed) }
                let phase = try XCTUnwrap(ReedField.Phase(rawValue: part.phase))
                let frames = Int((part.seconds / golden.frame).rounded())
                for frame in 0..<frames {
                    let level = part.from + (part.to - part.from) * Double(frame) / Double(frames)
                    field.step(golden.frame, level: level, phase: phase)
                }
                assertSame([
                    (field.time, there.time), (field.grown, there.grown), (field.down, there.down),
                    (field.lying, there.lying), (field.room, there.room), (field.level, there.level),
                ] + zip(expected.watched, there.leans).map { (field.reeds[$0].lean, $1) }, "\(name) after \(part.phase)")
            }
        }
    }

    /// Reduce Motion: nothing bends, and only the sun says how loud it is.
    func testReedsStandStillWhenMotionIsReduced() {
        var field = ReedField.planted(width: 300, height: 200)
        field.stand(level: 0.7, phase: .listening)
        XCTAssertEqual(field.grown, 1)
        XCTAssertEqual(field.level, 0.7)
        XCTAssertTrue(field.reeds.allSatisfy { $0.lean == 0 })
        // The next loudness has only the sun to change, and costs no more.
        let time = field.time
        field.stand(level: 0.3, phase: .listening)
        XCTAssertEqual(field.level, 0.3)
        XCTAssertEqual(field.time, time)
        field.stand(level: 0.7, phase: .writing)
        XCTAssertEqual(field.lying, 1)
        XCTAssertEqual(field.level, 0)
        field.stand(level: 0, phase: .resting)
        XCTAssertTrue(field.isBare)
    }

    func testAResizedFieldKeepsItsMoment() {
        var field = ReedField.planted(width: 300, height: 200)
        for _ in 0..<60 { field.step(1 / 60, level: 0.8) }
        let wider = field.replanted(width: 500, height: 200)
        XCTAssertGreaterThan(wider.reeds.count, field.reeds.count)
        XCTAssertEqual(wider.grown, field.grown)
        XCTAssertEqual(wider.level, field.level)
    }

    /// The buttons under a page come and go while the reeds are bent: they must
    /// not snap upright.
    func testAResizedFieldStaysBent() {
        var field = ReedField.planted(width: 400, height: 380)
        for _ in 0..<60 { field.step(1 / 60, level: 0.9) }
        XCTAssertGreaterThan(field.reeds.map(\.lean).max()!, 0.4)
        XCTAssertEqual(field.replanted(width: 400, height: 420).reeds.map(\.lean), field.reeds.map(\.lean))
        func mean(_ field: ReedField) -> Double { field.reeds.map(\.lean).reduce(0, +) / Double(field.reeds.count) }
        XCTAssertEqual(mean(field.replanted(width: 700, height: 380)), mean(field), accuracy: 0.05)
    }

    /// A field far too small or without days must not fail.
    func testAFieldWithNoRoomIsEmpty() {
        var tiny = ReedField.planted(width: 4, height: 4, size: .capsule)
        tiny.step(0.1, level: 1)
        var none = ReedField.planted(days: [], width: 300, height: 100)
        none.step(0.1, level: 1)
        XCTAssertTrue(none.reeds.isEmpty)
    }

    /// The seed head and its reed are filled together, and none cuts a hole in
    /// the other.
    func testASeedHeadIsSolid() throws {
        var field = ReedField.planted(days: [100], width: 40, height: 100)
        field.stand(level: 0, phase: .listening)
        let black = CGColor(gray: 0, alpha: 1)
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 40, height: 100, bitsPerComponent: 8, bytesPerRow: 40, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 100))
        context.translateBy(x: 0, y: 100)
        context.scaleBy(x: 1, y: -1)
        field.draw(in: context, paint: .init(ink: black, sun: black, sunHigh: black))
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        for x in 19...20 { XCTAssertLessThan(pixels[18 * 40 + x], 60, "the middle of the seed head") }
    }

    /// Reduce Motion: the days are there at once.
    func testStandingDaysAreFullyGrown() {
        var field = ReedField.planted(days: [120, 0, 300], width: 200, height: 100)
        field.stand(level: 0, phase: .listening)
        XCTAssertEqual(field.grown, 1)
        XCTAssertTrue(field.isStill)
    }

    /// The page of numbers draws nothing more once the days stand.
    func testTheDaysStandStillUntilAHandComes() {
        var field = ReedField.planted(days: [120, 0, 300, 80], width: 200, height: 100)
        XCTAssertEqual(field.chosen, 3)
        for _ in 0..<600 { field.step(1 / 60, level: 1) }
        XCTAssertTrue(field.isStill)
        field.brush(at: 125, speed: 400)
        XCTAssertFalse(field.isStill)
        for _ in 0..<600 { field.step(1 / 60, level: 0) }
        XCTAssertTrue(field.isStill)
    }

    /// Many words in one breath bend a day, and it rests there. A day without
    /// words stands, and the last ones do not leave the page.
    func testADayRestsAsDeepAsItWasSpoken() {
        let days = [(300, 30), (300, 2), (0, 0), (300, 10), (300, 1)].enumerated().map { at, day in
            YearDay(day: 20_261_201 + at, words: day.0, takes: day.1)
        }
        let winds = YearDay.winds(of: days)
        XCTAssertEqual(winds[2], 0)
        XCTAssertLessThan(winds[0], winds[3])
        XCTAssertLessThan(winds[3], winds[1])

        var field = ReedField.planted(days: days.map(\.words), winds: winds, width: 500, height: 100, beyond: 10)
        for _ in 0..<600 { field.step(1 / 60, level: 0) }
        XCTAssertTrue(field.isStill)
        let leans = field.reeds.map(\.lean)
        XCTAssertLessThan(leans[0], leans[1])
        XCTAssertGreaterThan(leans[1], 0.18)
        XCTAssertEqual(leans[2], 0, accuracy: 0.07)
        for reed in field.reeds { XCTAssertLessThanOrEqual(reed.x + sin(reed.lean) * reed.length, 510.5) }

        // A window that is pulled wider, and Reduce Motion, put them there at
        // once.
        var still = ReedField.planted(days: days.map(\.words), winds: winds, width: 500, height: 100, beyond: 10)
        still.stand(level: 0, phase: .listening)
        for (one, other) in zip(still.reeds, field.reeds) { XCTAssertEqual(one.lean, other.lean, accuracy: 0.002) }
    }

    /// Only the red sun is drawn in colour, and only while listening.
    func testTheSunIsUpOnlyWhileListening() throws {
        var field = ReedField.planted(width: 200, height: 160)
        for _ in 0..<60 { field.step(1 / 60, level: 0.4) }
        XCTAssertGreaterThan(try redPixels(field), 200)
        for _ in 0..<60 { field.step(1 / 60, level: 0, phase: .paused) }
        XCTAssertEqual(try redPixels(field), 0)
    }

    private func redPixels(_ field: ReedField) throws -> Int {
        let width = Int(field.width), height = Int(field.height)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let red = CGColor(srgbRed: 1, green: 0.2, blue: 0.15, alpha: 1)
        try bytes.withUnsafeMutableBytes { raw in
            let context = try XCTUnwrap(CGContext(
                data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.translateBy(x: 0, y: field.height)
            context.scaleBy(x: 1, y: -1)
            field.draw(in: context, paint: .init(ink: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1), sun: red, sunHigh: red))
        }
        return stride(from: 0, to: bytes.count, by: 4).filter { bytes[$0] > 200 && bytes[$0 + 1] < 90 }.count
    }
}
