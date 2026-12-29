@testable import DictationCore
import XCTest

/// The line in the Mac's own journal about the camera and the lips.
final class LipsReportTests: XCTestCase {
    func testTheLineSaysWhatBecameOfThem() {
        XCTAssertEqual(
            LipsReport(.init(isOpen: true, face: 0.824), .hadASay).line, "lips camera=open face=82% result=had-a-say"
        )
        XCTAssertEqual(LipsReport(.init(), .noSay).line, "lips camera=no face=no result=asked-no-say")
        XCTAssertEqual(LipsReport(.init(isOpen: true), .tooLate).line, "lips camera=open face=unknown result=too-late")
    }

    func testWhoCannotBeAskedIsKnownWhenTheKeyIsUp() throws {
        func reason(_ signs: [Double], hasEnglishModel: Bool = true) throws -> LipsReport.Outcome? {
            try LipsReport.reason(XCTUnwrap(AimSigns(signs)), hasEnglishModel: hasEnglishModel)
        }
        XCTAssertEqual(LipsReport.reason(nil, hasEnglishModel: true), .notAimed)
        XCTAssertEqual(try reason([0, 0, 0.2, 0, 0.8, -20]), .nobodySpoke)
        XCTAssertEqual(try reason([0, 0, 1, 0, 0, -0.5]), .spokenAloud)
        XCTAssertEqual(try reason([1, 0, 0, 0, 0, -0.5], hasEnglishModel: false), .noEnglishModel)
        XCTAssertNil(try reason([1, 0, 0, 0, 0, -0.5]))
    }

    func testWhatBecameOfAWhisper() {
        func outcome(_ read: TwiceRead, asked: Bool = true, late: Bool = false, other: Bool = false) -> LipsReport.Outcome {
            LipsReport.outcome(of: read, wereAsked: asked, areLate: late, isAnotherLanguage: other)
        }
        XCTAssertEqual(outcome(.text("so I told him", waited: .zero, lips: LipsSaid())), .hadASay)
        XCTAssertEqual(outcome(.text("so I told him", waited: .zero)), .noSay)
        XCTAssertEqual(outcome(.text("so I told him", waited: .zero), late: true), .tooLate)
        XCTAssertEqual(outcome(.first), .noSay)
        XCTAssertEqual(outcome(.nobody, asked: false), .nobodySpoke)
        XCTAssertEqual(outcome(.notAsked, asked: false, other: true), .anotherLanguage)
        XCTAssertEqual(outcome(.notAsked, other: true), .anotherLanguage)
        XCTAssertEqual(outcome(.notAsked, asked: false), .notAsked)
    }
}
