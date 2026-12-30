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
        XCTAssertEqual(
            LipsReport(.init(isOpen: true, face: 1, pictures: 15), .noSay).line,
            "lips camera=open face=100% pictures=15/s result=asked-no-say"
        )
    }

    func testThePageHearsWhatThePersonCanChange() {
        func obstacle(_ outcome: LipsReport.Outcome, camera: Bool = true) -> LipsReport.Obstacle? {
            LipsReport(isCameraOpen: camera, face: nil, outcome: outcome).obstacle
        }
        XCTAssertNil(obstacle(.hadASay))
        XCTAssertNil(obstacle(.noSay), "they were read, and the ears had it already")
        XCTAssertEqual(obstacle(.noSay, camera: false), .noCamera)
        XCTAssertEqual(obstacle(.nobodySpoke), .noSound)
        XCTAssertEqual(obstacle(.nobodySpoke, camera: false), .noSound, "the camera wouldn't have helped")
        XCTAssertEqual(obstacle(.severalFaces), .severalFaces)
        XCTAssertEqual(obstacle(.faceJumped), .moved)
        XCTAssertEqual(obstacle(.tooLong), .tooLong)
        let told = Set(LipsReport.Outcome.allCases.compactMap { obstacle($0) } + [.noReader, .tooFewPictures])
        XCTAssertEqual(told, Set(LipsReport.Obstacle.allCases), "each of them can come")
    }

    /// Whispering louder helps nobody whom the camera doesn't see, so that is said first.
    func testAFaceThatNobodySawComesBeforeHowSomebodyWhispered() {
        func obstacle(_ outcome: LipsReport.Outcome, face: Double?, camera: Bool = true) -> LipsReport.Obstacle? {
            LipsReport(isCameraOpen: camera, face: face, outcome: outcome).obstacle
        }
        for outcome in [LipsReport.Outcome.spokenAloud, .nobodySpoke, .notSure, .anotherLanguage] {
            XCTAssertEqual(obstacle(outcome, face: 0), .noFace, "\(outcome)")
            XCTAssertNotEqual(obstacle(outcome, face: 0.8), .noFace, "\(outcome)")
            XCTAssertNotEqual(obstacle(outcome, face: 0, camera: false), .noFace, "\(outcome)")
        }
        XCTAssertNil(obstacle(.hadASay, face: 0))
    }

    func testTooFewPicturesAreTheReasonOnlyWhereTheFaceWasThere() {
        func obstacle(_ outcome: LipsReport.Outcome, _ pictures: Int?, face: Double = 0.9) -> LipsReport.Obstacle? {
            LipsReport(isCameraOpen: true, face: face, pictures: pictures, outcome: outcome).obstacle
        }
        for outcome in [LipsReport.Outcome.notSure, .noFace, .noAnswer] {
            XCTAssertEqual(obstacle(outcome, 14), .tooFewPictures, "\(outcome)")
            XCTAssertNotEqual(obstacle(outcome, 15), .tooFewPictures, "a dark room, \(outcome)")
            XCTAssertNotEqual(obstacle(outcome, nil), .tooFewPictures, "\(outcome)")
            XCTAssertNotEqual(obstacle(outcome, 14, face: 0.4), .tooFewPictures, "\(outcome)")
        }
        XCTAssertNil(obstacle(.hadASay, 9))
        XCTAssertEqual(obstacle(.spokenAloud, 9), .aloud)
    }

    func testWhoCannotBeAskedIsKnownWhenTheKeyIsUp() throws {
        func reason(_ signs: [Double], hasEnglishModel: Bool = true) throws -> LipsReport.Outcome? {
            try LipsReport.reason(XCTUnwrap(AimSigns(signs)), hasEnglishModel: hasEnglishModel)
        }
        XCTAssertEqual(LipsReport.reason(nil, hasEnglishModel: true), .notAimed)
        XCTAssertEqual(LipsReport.reason(nil, isInPieces: true, hasEnglishModel: true), .tooLong)
        XCTAssertEqual(try reason([0, 0, 0.2, 0, 0.8, -20]), .nobodySpoke)
        XCTAssertEqual(try reason([0, 0, 1, 0, 0, -0.5]), .spokenAloud)
        XCTAssertEqual(try reason([1, 0, 0, 0, 0, -0.5], hasEnglishModel: false), .noEnglishModel)
        XCTAssertNil(try reason([1, 0, 0, 0, 0, -0.5]))
    }
}
