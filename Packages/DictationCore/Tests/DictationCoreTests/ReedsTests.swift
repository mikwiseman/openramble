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

    /// A field far too small or without days must not fail.
    func testAFieldWithNoRoomIsEmpty() {
        var tiny = ReedField.planted(width: 4, height: 4, size: .capsule)
        tiny.step(0.1, level: 1)
        var none = ReedField.planted(days: [], width: 300, height: 100)
        none.step(0.1, level: 1)
        XCTAssertTrue(none.reeds.isEmpty)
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
