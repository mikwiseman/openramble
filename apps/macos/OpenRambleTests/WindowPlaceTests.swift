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

    /// Whoever teaches Ramble a voice, or went on to Settings while something
    /// was recorded, is not taken away from it.
    func testARecordingDoesNotTurnEveryPage() {
        let said = WindowPage.said([one])
        let all: [WindowPage] = [.home, said, .numbers, .recordScreen, .dictionary, .settings, .teachVoice, .welcome]
        XCTAssertEqual(all.filter { !$0.yieldsToAStart }, [.teachVoice, .welcome])
        XCTAssertEqual(all.filter(\.yieldsToAnEnd), [.home, said, .numbers])
    }

    /// One button that starts a recording at a time.
    func testThePageThatRecordsTheScreenHasTheOnlyButton() {
        let all: [WindowPage] = [.home, .said([one]), .numbers, .recordScreen, .dictionary, .settings, .teachVoice, .welcome]
        XCTAssertEqual(all.filter { !$0.hasRecordButton }, [.recordScreen, .teachVoice, .welcome])
    }

    @MainActor
    func testTheListOverThePageGoesWhenAPageIsAskedFor() {
        let window = WindowModel()
        window.openSearch()
        XCTAssertEqual(window.isListHidden, false)
        window.carryOut(.asItIs)
        window.carryOut(.recordButton)
        XCTAssertEqual(window.isListHidden, false, "the button is in the list, and the search too")
        window.carryOut(.page(.settings))
        XCTAssertNil(window.isListHidden)

        window.isListHidden = true
        window.carryOut(.page(.home))
        XCTAssertEqual(window.isListHidden, true, "what the person folded away stays away")
    }

    @MainActor
    func testReturnAndEscapeBelongToTheSearchWhileItIsTyped() {
        let window = WindowModel()
        XCTAssertNotNil(window.key(.defaultAction))
        window.isTypingSearch = true
        XCTAssertNil(window.key(.defaultAction), "Return would have started a recording")
        XCTAssertNil(window.key(.cancelAction))
    }

    @MainActor
    func testAnEntryOfTheDictionaryWaitsWhileAnotherPageIsOpen() {
        let window = WindowModel()
        window.go(to: .dictionary)
        window.dictionaryDraft.written = "Hearthlight"
        window.open(one)
        window.close()
        XCTAssertEqual(window.dictionaryDraft.written, "Hearthlight")
    }

    func testEverySettingIsFoundByItsName() {
        for setting in Setting.allCases {
            let query = setting.title.uppercased()
            let all = Setting.matching(query, hasAudioProcesses: true)
            let earlier = Setting.matching(query, hasAudioProcesses: false)
            XCTAssertTrue(all.contains(setting), setting.rawValue)
            XCTAssertEqual(earlier, all.filter { $0 != .quieterSound })
            if #available(macOS 14.2, *) {
                XCTAssertEqual(Setting.matching(query), all)
            } else {
                XCTAssertEqual(Setting.matching(query), earlier)
            }
        }
        XCTAssertEqual(Setting.matching("  "), [])
    }

    @MainActor
    func testSearchFindsWhoIsHeardByEitherMenuChoiceInEveryLanguage() {
        let original = L10n.shared.language
        defer { L10n.shared.language = original }
        // English and Russian carry "Only me" / "Только я" as an extra word on .voice too.
        let onlyMeIncludesVoice: Set<AppLanguage> = [.english, .russian]
        for language in AppLanguage.allCases {
            L10n.shared.language = language
            let onlyMe = L10n.mac("Only me")
            let expectedOnlyMe: [ListFind] = onlyMeIncludesVoice.contains(language)
                ? [.setting(.whoIsHeard), .setting(.voice)]
                : [.setting(.whoIsHeard)]
            XCTAssertEqual(
                ListFind.matching(" \(onlyMe) ", words: [], snippets: []),
                expectedOnlyMe,
                "\(language.rawValue) · \(onlyMe)"
            )
            let everyone = L10n.mac("Everyone here")
            XCTAssertEqual(
                ListFind.matching(" \(everyone) ", words: [], snippets: []),
                [.setting(.whoIsHeard)],
                "\(language.rawValue) · \(everyone)"
            )
            XCTAssertEqual(Setting.matching(L10n.tr("Voice Lock")), [.whoIsHeard, .voice], language.rawValue)
        }
    }

    @MainActor
    func testHandsFreeSearchFindsBothTheKeyAndThePause() {
        let original = L10n.shared.language
        defer { L10n.shared.language = original }
        // In these languages the clicker hint uses the same hands-free wording.
        let clickerUsesHandsFreeWording: Set<AppLanguage> = [
            .english, .russian, .bulgarian, .croatian, .czech, .danish, .french, .german,
            .italian, .polish, .portuguese, .slovak, .spanish, .swedish, .ukrainian,
        ]
        for language in AppLanguage.allCases {
            L10n.shared.language = language
            let expected: [Setting] = clickerUsesHandsFreeWording.contains(language)
                ? [.key, .handsFreeEnd, .clicker]
                : [.key, .handsFreeEnd]
            XCTAssertEqual(Setting.matching(L10n.mac("Hands-free")), expected, language.rawValue)
        }
        for (language, query) in [(AppLanguage.english, "hands-free"), (.english, "hands free"), (.russian, "без удержания")] {
            L10n.shared.language = language
            XCTAssertEqual(Setting.matching(query), [.key, .handsFreeEnd, .clicker], query)
        }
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
