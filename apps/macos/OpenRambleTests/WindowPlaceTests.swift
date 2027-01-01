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

    /// There Escape takes back the sentence that is being said. It ended the whole first run with it.
    @MainActor
    func testEscapeLeavesTheNumbersButNotTheFirstRun() {
        let window = WindowModel()
        window.openNumbers(.word)
        window.escape()
        XCTAssertEqual(window.page, .home)
        window.go(to: .welcome)
        window.escape()
        XCTAssertEqual(window.page, .welcome)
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

    /// There is one Record, and it glides. Wherever it comes to rest it is whole, and not on the
    /// dock of the page.
    func testRecordStaysInTheWindowAndOffTheDock() {
        for width in stride(from: CGFloat(620), through: 1_600, by: 20) {
            for isHidden in [nil, true, false] as [Bool?] {
                let shape = WindowShape(width: width, isListHidden: isHidden)
                for (hasDock, isRunning, isItsPage) in [
                    (false, false, false), (true, false, false), (false, true, false), (true, true, false), (false, true, true),
                ] {
                    let place = RecordPlace(
                        in: width, shape: shape, short: 120, screen: 30,
                        hasDock: hasDock, isRunning: isRunning, isItsPage: isItsPage
                    )
                    let what = "\(width), \(place.spot)"
                    XCTAssertGreaterThanOrEqual(place.leading, 0, what)
                    XCTAssertLessThanOrEqual(place.leading + place.size.width, width, what)
                    if !isRunning, place.spot != .besideDock { XCTAssertTrue(place.hasScreenButton, what) }
                    guard hasDock, !shape.showsList else { continue }
                    let isOver = place.foot >= DockSize.foot + DockSize.height
                    if isOver { continue }
                    // Both together are as wide as the words, and the dock keeps what it needs.
                    let words = min(WindowSize.page, width) - shape.side * 2
                    let start = (width - words) / 2
                    let dock = words - place.room.end
                    XCTAssertGreaterThanOrEqual(dock, DockSize.least, what)
                    XCTAssertEqual(place.leading, start + dock + DockSize.gap, accuracy: 0.01, what)
                    XCTAssertEqual(place.leading + place.size.width, start + words, accuracy: 0.01, what)
                    XCTAssertEqual(place.hasScreenButton, width >= 660, "\(what): the screen sign goes only from the smallest window")
                }
            }
        }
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

    /// ⌘, (and `.page(.settings)`) always opens Settings at its first page, not the last sub-page visited.
    @MainActor
    func testSettingsShortcutOpensTheFirstPageOfSettings() {
        let window = WindowModel()
        window.carryOut(.setting(.recordKeys))
        XCTAssertEqual(window.settingsGroup, .shortcuts)
        XCTAssertEqual(window.pointedSetting, .recordKeys)

        window.carryOut(.page(.home))
        window.carryOut(.page(.settings))
        XCTAssertEqual(window.page, .settings)
        XCTAssertEqual(window.settingsGroup, .dictation)
        XCTAssertNil(window.pointedSetting)

        window.carryOut(.settings(.ramble))
        window.carryOut(.page(.home))
        window.carryOut(.settings(.dictation))
        XCTAssertEqual(window.page, .settings)
        XCTAssertEqual(window.settingsGroup, .dictation)
        XCTAssertNil(window.pointedSetting)
    }

    @MainActor
    func testReturnAndEscapeBelongToTheSearchWhileItIsTyped() {
        let window = WindowModel()
        XCTAssertNotNil(window.key(.defaultAction))
        window.isTypingSearch = true
        XCTAssertNil(window.key(.defaultAction), "Return would have started a recording")
        XCTAssertNil(window.key(.cancelAction))
    }

    /// In a narrow window the opened list covers the page, so Return and Escape must not
    /// fire shortcuts on the hidden page underneath.
    @MainActor
    func testReturnAndEscapeDoNotReachThePageBehindTheNarrowList() {
        let window = WindowModel()
        window.go(to: .recordScreen)
        window.isNarrow = true
        XCTAssertNotNil(window.key(.defaultAction))
        XCTAssertNotNil(window.key(.cancelAction))

        window.turnTheList()
        XCTAssertEqual(window.isListHidden, false)
        XCTAssertTrue(window.isListOverThePage)
        XCTAssertNil(window.key(.defaultAction), "Return in the list would start recording the screen")
        XCTAssertNil(window.key(.cancelAction), "Escape must put the list away before leaving the page")

        window.putListAway()
        XCTAssertFalse(window.isListOverThePage)
        XCTAssertNotNil(window.key(.defaultAction))
        XCTAssertNotNil(window.key(.cancelAction))

        // A page that stands alone has no list to cover it.
        window.isListHidden = false
        window.go(to: .welcome)
        XCTAssertFalse(window.isListOverThePage)
        XCTAssertNotNil(window.key(.defaultAction))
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
        for language in AppLanguage.allCases {
            L10n.shared.language = language
            let onlyMe = L10n.mac("Only me")
            // It works only with a voice that Ramble knows, so "My voice" is found with it. What
            // Ramble can do when people talk around you is found too, right after the switch.
            XCTAssertEqual(
                ListFind.matching(" \(onlyMe) ", words: [], snippets: []),
                [.setting(.whoIsHeard), .setting(.situation(.people)), .setting(.voice)],
                "\(language.rawValue) · \(onlyMe)"
            )
            let everyone = L10n.mac("Everyone")
            // In many languages "everyone" and "all" are one word, so more is found, but after it.
            XCTAssertEqual(
                ListFind.matching(" \(everyone) ", words: [], snippets: []).first,
                .setting(.whoIsHeard),
                "\(language.rawValue) · \(everyone)"
            )
            XCTAssertEqual(Setting.matching(L10n.tr("Voice Lock")), [.whoIsHeard, .voice], language.rawValue)
        }
    }

    @MainActor
    func testHandsFreeSearchFindsBothTheKeyAndThePause() {
        let original = L10n.shared.language
        defer { L10n.shared.language = original }
        for language in AppLanguage.allCases {
            L10n.shared.language = language
            XCTAssertEqual(
                Setting.matching(L10n.mac("Hands-free")), [.key, .handsFreeEnd, .clicker], language.rawValue
            )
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
