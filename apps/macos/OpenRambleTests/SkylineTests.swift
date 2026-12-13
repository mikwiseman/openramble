import XCTest

/// A live pose draws the same three bars as the app and the menu.
final class SkylineTests: XCTestCase {
    func testSilenceKeepsThreeDots() {
        var skyline = Skyline()
        XCTAssertEqual(skyline.levels, [2, 2, 2])
        skyline.hear(0, at: 1)
        XCTAssertEqual(skyline.levels, [2, 2, 2])
    }

    func testAConstantVoiceKeepsTheListeningPose() {
        var skyline = Skyline()
        skyline.hear(1, at: 1)
        XCTAssertEqual(skyline.levels, [5, 8, 6])
        skyline.hear(1, at: 1.5)
        XCTAssertEqual(skyline.levels, [5, 8, 6])
        skyline.hear(2, at: 2)
        XCTAssertEqual(skyline.levels, [5, 8, 6])
        skyline.hear(-1, at: 3)
        XCTAssertEqual(skyline.levels, Skyline.rest)
    }

    func testABlockThatAppearsStaysForTheHold() {
        var skyline = Skyline(hold: 0.18)
        skyline.hear(1, at: 1)
        let raised = skyline.levels
        skyline.hear(0, at: 1.1)
        XCTAssertEqual(skyline.levels, raised, "too soon to drop")
        skyline.hear(0, at: 1.2)
        XCTAssertEqual(skyline.levels, [2, 2, 2])
    }

    func testABlockThatLeavesStaysAwayForTheHold() {
        var skyline = Skyline(hold: 0.18)
        skyline.hear(1, at: 1)
        skyline.hear(0, at: 1.2)
        skyline.hear(1, at: 1.3)
        XCTAssertEqual(skyline.levels, [2, 2, 2], "too soon to rise again")
        skyline.hear(1, at: 1.4)
        XCTAssertEqual(skyline.levels, Skyline.peak)
    }

    func testANewTakeStartsAtRest() {
        var skyline = Skyline()
        skyline.hear(1, at: 1)
        skyline = Skyline()
        XCTAssertEqual(skyline, Skyline())
        XCTAssertEqual(skyline.levels, Skyline.rest)
    }
}
