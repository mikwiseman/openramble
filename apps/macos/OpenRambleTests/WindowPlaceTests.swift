import XCTest

final class WindowPlaceTests: XCTestCase {
    private let one = UUID(), two = UUID(), three = UUID()

    func testAPageThatDoesOneThingLeadsBackToWhereItWasOpened() {
        var place = WindowPlace()
        place.go(to: .said([one]))
        place.go(to: .teachVoice)
        place.go(to: .recordScreen)
        place.leave()
        XCTAssertEqual(place.page, .said([one]))
        place.leave()
        XCTAssertEqual(place.page, .said([one]), "Escape does not leave a page that is a place")
    }

    func testTheNextOneTakesThePlaceOfWhatWasDeleted() {
        var place = WindowPlace()
        place.go(to: .said([one]))
        place.forget([one], next: two)
        XCTAssertEqual(place.page, .said([two]))
        place.forget([two])
        XCTAssertEqual(place.page, .home)
    }

    func testOnlyWhatIsGoneLeavesAChoice() {
        var place = WindowPlace()
        place.go(to: .said([one, two, three]))
        place.forget([two], next: three)
        XCTAssertEqual(place.page, .said([one, three]))
        place.forget([UUID()], next: two)
        XCTAssertEqual(place.page, .said([one, three]))
    }

    func testEscapeDoesNotLeadToSomethingDeleted() {
        var place = WindowPlace()
        place.go(to: .said([one]))
        place.go(to: .teachVoice)
        place.forget([one])
        place.leave()
        XCTAssertEqual(place.page, .home)
    }

    func testANarrowWindowHidesTheListUntilItIsAskedFor() {
        XCTAssertTrue(WindowShape(width: 860, isListHidden: nil).isListBeside)
        XCTAssertFalse(WindowShape(width: 859, isListHidden: nil).showsList)
        let asked = WindowShape(width: 700, isListHidden: false)
        XCTAssertTrue(asked.showsList)
        XCTAssertFalse(asked.isListBeside)
        XCTAssertFalse(WindowShape(width: 1200, isListHidden: true).showsList)
        XCTAssertFalse(WindowShape(width: 1200, isListHidden: false, page: .welcome).showsList)
    }

    func testEverySettingIsFoundByItsName() {
        for setting in Setting.allCases {
            XCTAssertTrue(Setting.matching(setting.title.uppercased()).contains(setting), setting.rawValue)
        }
        XCTAssertEqual(Setting.matching("  "), [])
    }

    func testASettingIsFoundByTheNameItHadBefore() {
        XCTAssertEqual(Setting.matching(L10n.tr("Voice Lock")), [.whoIsHeard, .voice])
        XCTAssertEqual(Setting.matching(L10n.tr("Integrations")), [.aiApps, .commandLine])
    }

    /// Two rows with one name could not be told apart in the search.
    func testNoTwoSettingsHaveOneName() {
        XCTAssertEqual(Set(Setting.allCases.map(\.title)).count, Setting.allCases.count)
    }
}
