import XCTest
@testable import DictationCore

/// The page of a year is the one `apps/desktop/ui/poster.js` draws. Its numbers
/// are recorded in `design/motion/golden.json`.
final class PosterTests: XCTestCase {
    private struct Golden: Decodable {
        struct Day: Decodable { let day, words, takes: Int }
        struct Reed: Decodable { let x, y, length, lean, width, ink, turn: Double }
        struct Sun: Decodable { let x, y, radius, turn: Double }
        struct Year: Decodable {
            let left, right, base: Double, sun: Sun, days: [Day], reeds: [Reed]
        }
        let year: Year
    }

    func testTheSameDaysAreTheSamePageOnEveryPlatform() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let golden = try JSONDecoder().decode(
            Golden.self, from: Data(contentsOf: root.appending(path: "design/motion/golden.json"))
        ).year
        let page = YearPage(days: golden.days.map { YearDay(day: $0.day, words: $0.words, takes: $0.takes) })
        func same(_ here: Double, _ there: Double, _ what: String) { XCTAssertEqual(here, there, accuracy: 0.005, what) }
        same(page.left, golden.left, "left")
        same(page.right, golden.right, "right")
        same(page.base, golden.base, "base")
        XCTAssertEqual(page.reeds.count, golden.reeds.count)
        for (at, (here, there)) in zip(page.reeds, golden.reeds).enumerated() {
            for (one, other) in [
                (here.x, there.x), (here.y, there.y), (here.length, there.length), (here.lean, there.lean),
                (here.width, there.width), (here.ink, there.ink), (here.turn, there.turn),
            ] { same(one, other, "day \(at)") }
        }
        let sun = try XCTUnwrap(page.sun)
        same(sun.x, golden.sun.x, "sun")
        same(sun.y, golden.sun.y, "sun")
        same(sun.radius, golden.sun.radius, "sun")
        same(sun.turn, golden.sun.turn, "sun")
    }

    /// Every day of the first `months` months of 2026: the 20th of January is
    /// the best, and on Sundays nothing is said.
    private func year(_ months: Int) -> [YearDay] {
        let first = RambleDay(key: "2026-01-01")!.serial
        let last = months == 12 ? RambleDay(key: "2027-01-01")!.serial : RambleDay(key: String(format: "2026-%02d-01", months + 1))!.serial
        return (first..<last).enumerated().map { at, serial in
            let takes = (serial + 4) % 7 == 0 ? 0 : 1 + (at * 7) % 9
            return YearDay(day: RambleDay(serial: serial).number, words: at == 19 ? 4000 : takes * (12 + (at * 37) % 90), takes: takes)
        }
    }

    func testEveryDayHasItsReedOnTheLineOfItsMonthAndNothingLeavesThePage() throws {
        for months in [1, 2, 7, 12] {
            let days = year(months)
            let page = YearPage(days: days)
            XCTAssertEqual(page.reeds.count, days.count)
            XCTAssertEqual(Set(page.reeds.map(\.y)).count, months)
            let sun = try XCTUnwrap(page.sun)
            XCTAssertEqual(sun.turn, page.reeds[19].turn, "the sun is with the best day")
            XCTAssertTrue(sun.x + sun.radius < page.width && sun.y - sun.radius > 0)
            for reed in page.reeds {
                XCTAssertTrue(reed.x > 0 && reed.x + sin(reed.lean) * reed.length < page.width, "nothing leaves the page")
                XCTAssertGreaterThan(reed.y - cos(reed.lean) * reed.length, 0, "nothing leaves the page")
                XCTAssertLessThan(reed.y, page.base - page.height * 0.03, "the words under it stay free")
            }
        }
    }

    func testADayOfLongBreathsBendsDeeper() {
        var days = year(1).map { YearDay(day: $0.day, words: 400, takes: 10) }
        days[5] = YearDay(day: days[5].day, words: 400, takes: 1)
        let reeds = YearPage(days: days).reeds
        XCTAssertGreaterThan(reeds[5].lean, reeds[4].lean + 0.3)
    }

    func testAYearWithoutAWordHasNoSun() {
        XCTAssertNil(YearPage(days: year(2).map { YearDay(day: $0.day, words: 0, takes: 0) }).sun)
        XCTAssertNil(YearPage(days: []).sun)
        XCTAssertTrue(YearPage(days: []).reeds.isEmpty)
    }

    /// The same page, small beside the numbers and large on its own.
    func testASmallPageIsTheLargeOneMadeSmaller() {
        let large = YearPage(days: year(7))
        let small = YearPage(days: year(7), width: 108, height: 135)
        for (one, other) in zip(large.reeds, small.reeds) {
            XCTAssertEqual(one.x, other.x * 10, accuracy: 1e-6)
            XCTAssertEqual(one.length, other.length * 10, accuracy: 1e-6)
            XCTAssertEqual(one.lean, other.lean, accuracy: 1e-9)
        }
    }

    /// It is written from the first day to the last, and only its sun is red.
    func testThePageIsWrittenFromTheFirstDayToTheLast() throws {
        let page = YearPage(days: year(3), width: 216, height: 270)
        XCTAssertEqual(try inked(page, grown: 0).all, 0)
        let half = try inked(page, grown: 0.5), whole = try inked(page, grown: 1)
        XCTAssertGreaterThan(half.all, 0)
        XCTAssertLessThan(half.all, whole.all)
        XCTAssertGreaterThan(whole.red, 100)
    }

    /// How many points of a drawn page are not empty, and how many are red.
    private func inked(_ page: YearPage, grown: Double) throws -> (all: Int, red: Int) {
        let width = Int(page.width), height = Int(page.height)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let red = CGColor(srgbRed: 1, green: 0.2, blue: 0.15, alpha: 1)
        try bytes.withUnsafeMutableBytes { raw in
            let context = try XCTUnwrap(CGContext(
                data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            page.draw(in: context, paint: .init(ink: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1), sun: red), grown: grown)
        }
        let points = stride(from: 0, to: bytes.count, by: 4)
        return (points.filter { bytes[$0 + 3] > 0 }.count, points.filter { bytes[$0] > 200 && bytes[$0 + 1] < 90 }.count)
    }

    func testAYearThatBothMonthsShareIsSaidOnce() {
        XCTAssertEqual(YearPage.yearOnce("янв. 2026 г. – дек. 2026 г.", year: 2026), "янв. – дек. 2026 г.")
        XCTAssertEqual(YearPage.yearOnce("янв. 2026\u{202F}г. – дек. 2026\u{202F}г.", year: 2026), "янв. – дек. 2026\u{202F}г.")
        XCTAssertEqual(YearPage.yearOnce("янв. 2026 г. — дек. 2026 г.", year: 2026), "янв. — дек. 2026 г.")
        XCTAssertEqual(YearPage.yearOnce("Jan 2026 – Dec 2026", year: 2026), "Jan – Dec 2026")
        for span in [
            "Jan – Dec 2026", "Dec 2025 – Nov 2026", "дек. 2025 г. – нояб. 2026 г.", "2026-01 – 2026-12", "2026. jan.–dec.",
            "December 2026", "",
        ] {
            XCTAssertEqual(YearPage.yearOnce(span, year: 2026), span)
        }
    }
}
