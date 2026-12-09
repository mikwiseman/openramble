import DictationCore
import SwiftUI
import XCTest

@MainActor
final class InterfaceDirectionTests: XCTestCase {
    func testOnlyARightToLeftLanguageTurnsTheWindowFrames() {
        for language in AppLanguage.allCases {
            let arguments = InterfaceDirection.launchArguments(adding: language, to: [:])
            if language.isRightToLeft {
                XCTAssertEqual(arguments["AppleTextDirection"] as? Bool, true, language.rawValue)
                XCTAssertEqual(arguments["NSForceRightToLeftWritingDirection"] as? Bool, true, language.rawValue)
            } else {
                XCTAssertTrue(arguments.isEmpty, language.rawValue)
            }
        }
        XCTAssertTrue(AppLanguage.hebrew.isRightToLeft, "Hebrew is the language this rule exists for")
    }

    func testOtherLaunchArgumentsStay() {
        let arguments = InterfaceDirection.launchArguments(
            adding: .hebrew,
            to: ["AppleLanguages": ["he"], "presence": "both"]
        )
        XCTAssertEqual(arguments["AppleLanguages"] as? [String], ["he"])
        XCTAssertEqual(arguments["presence"] as? String, "both")
        XCTAssertEqual(arguments.count, 4)
    }

    func testADirectionGivenOnTheCommandLineWins() {
        let arguments = InterfaceDirection.launchArguments(
            adding: .hebrew,
            to: ["AppleTextDirection": "NO", "NSForceRightToLeftWritingDirection": "NO"]
        )
        XCTAssertEqual(arguments["AppleTextDirection"] as? String, "NO")
        XCTAssertEqual(arguments["NSForceRightToLeftWritingDirection"] as? String, "NO")
    }

    func testTheFrameKeepsItsDirectionWhileTheContentFollowsTheLanguage() {
        // English at launch, Hebrew chosen while running: the frame stays.
        XCTAssertEqual(InterfaceDirection.ofFrames(appKit: .leftToRight), .leftToRight)
        XCTAssertEqual(InterfaceDirection.ofFrames(appKit: .rightToLeft), .rightToLeft)
        XCTAssertEqual(InterfaceDirection.ofContent(in: .hebrew), .rightToLeft)
        XCTAssertEqual(InterfaceDirection.ofContent(in: .english), .leftToRight)
    }
}
