import XCTest

@testable import DictationCore

/// The same cases as `apps/desktop/tests/shape.test.mjs`.
final class ShapedLineTests: XCTestCase {
    func testMarksBecomeKindsAndLeaveTheWords() {
        XCTAssertEqual(ShapedLine.lines(of: "# Launch\n\n- The build is ready\n\n- [ ] Send the notes"), [
            ShapedLine(.title, "Launch"),
            ShapedLine(.point, "The build is ready"),
            ShapedLine(.task, "Send the notes"),
        ])
    }

    func testADashOrANumberSignInsideALineIsOnlyASign() {
        XCTAssertEqual(ShapedLine.lines(of: "Hi,\n\nTicket # 4 - it is open"), [
            ShapedLine(.text, "Hi,"),
            ShapedLine(.text, "Ticket # 4 - it is open"),
        ])
    }
}
