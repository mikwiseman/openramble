import XCTest

/// The voice sign, live: five columns of one to five blocks.
///
/// The bottom block always stands, a column grows and shrinks only at its top,
/// and every block that appears stays at least `hold`, and every block that
/// leaves stays away as long, so the sign never flickers faster than an eye
/// can read it.
final class SkylineTests: XCTestCase {
    func testSilenceKeepsTheBottomBlockStanding() {
        var skyline = Skyline()
        XCTAssertEqual(skyline.levels, [1, 1, 1, 1, 1])
        skyline.hear(0, at: 1)
        XCTAssertEqual(skyline.levels, [1, 1, 1, 1, 1])
    }

    func testAVoiceRaisesTheColumnsWithinFiveBlocks() {
        var skyline = Skyline()
        skyline.hear(1, at: 1)
        XCTAssertTrue(skyline.levels.allSatisfy { (1...5).contains($0) })
        XCTAssertGreaterThanOrEqual(skyline.levels.max() ?? 0, 4, "a full voice reaches the top")
        XCTAssertGreaterThan(skyline.levels.reduce(0, +), 5)
    }

    func testABlockThatAppearsStaysForTheHold() {
        var skyline = Skyline(hold: 0.18)
        skyline.hear(1, at: 1)
        let raised = skyline.levels
        skyline.hear(0, at: 1.1)
        XCTAssertEqual(skyline.levels, raised, "too soon to drop")
        skyline.hear(0, at: 1.2)
        XCTAssertEqual(skyline.levels, [1, 1, 1, 1, 1])
    }

    func testABlockThatLeavesStaysAwayForTheHold() {
        var skyline = Skyline(hold: 0.18)
        skyline.hear(1, at: 1)
        skyline.hear(0, at: 1.2)
        skyline.hear(1, at: 1.3)
        XCTAssertEqual(skyline.levels, [1, 1, 1, 1, 1], "too soon to rise again")
        skyline.hear(1, at: 1.4)
        XCTAssertGreaterThan(skyline.levels.max() ?? 0, 1)
    }

    func testANewTakeStartsAtRest() {
        var skyline = Skyline()
        skyline.hear(1, at: 1)
        skyline = Skyline()
        XCTAssertEqual(skyline, Skyline())
        XCTAssertEqual(skyline.levels, Skyline.rest)
    }
}
