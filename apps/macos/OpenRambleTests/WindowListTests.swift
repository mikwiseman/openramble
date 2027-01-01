import AppKit
import DictationCore
import SwiftUI
import XCTest

/// The list at the left of the window: its parts, what a row says, and what a
/// search finds beside what was said.
final class WindowListTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Moscow")!
        return calendar
    }()
    private var now: Date { date(9, 18) }

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0, _ second: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute, second: second))!
    }

    private func said(_ text: String, _ date: Date, isKept: Bool = false, app: String? = nil) -> HistoryEntry {
        HistoryEntry(date: date, text: text, audioFileName: nil, isKept: isKept, durationSeconds: 7, appName: app)
    }

    private func recorded(_ title: String?, _ date: Date, end: MeetingEndReason? = nil) -> MeetingRecordingMetadata {
        MeetingRecordingMetadata(
            startedAt: date, duration: 1860, title: title,
            systemAudio: SystemAudioSummary(wasRequested: false), endReason: end
        )
    }

    private func contents(
        _ dictations: [HistoryEntry], _ recordings: [MeetingRecordingMetadata] = [],
        scope: LibraryScope = .all, found: Set<UUID>? = nil, similar: [UUID] = []
    ) -> ListContents {
        ListIndex.contents(
            dictations: dictations, recordings: recordings, scope: scope, found: found, similar: similar,
            now: now, calendar: calendar
        )
    }

    // MARK: - The parts

    func testPinnedComesFirstAndThenTheDays() {
        let calm = said("calm", date(9, 9)), lease = said("lease", date(8, 21)), lamp = said("lamp", date(6, 12))
        let kept = said("kept", date(7, 12), isKept: true)
        let shop = recorded("Plans for the new shop", date(9, 8))

        // The store keeps its own order, and the list does not depend on it.
        let list = contents([lamp, kept, calm, lease], [shop])

        XCTAssertEqual(list.parts.map(\.kind), [.pinned, .today, .yesterday, .day(date(6, 0))])
        XCTAssertEqual(list.order, [kept.id, calm.id, shop.id, lease.id, lamp.id])
        XCTAssertEqual(list.parts.prefix(3).map(\.title), ["Pinned", "Today", "Yesterday"])
    }

    func testTheNamesOfThePartsStandAmongTheRows() {
        let calm = said("calm", date(9, 9)), tea = said("tea", date(9, 8)), kept = said("kept", date(7, 12), isKept: true)
        let lines = contents([calm, tea, kept]).lines
        XCTAssertEqual(lines.map(\.id), [.heading(.pinned), .item(kept.id), .heading(.today), .item(calm.id), .item(tea.id)])
        XCTAssertEqual(lines.map(\.item?.id), [nil, kept.id, nil, calm.id, tea.id])
        XCTAssertEqual(contents([]).lines, [])
    }

    func testAnotherYearIsSaid() {
        let day = date(6, 0)
        XCTAssertFalse(ListPart.name(of: day, now: now, calendar: calendar).contains("2026"))
        let later = calendar.date(byAdding: .year, value: 1, to: now)!
        XCTAssertTrue(ListPart.name(of: day, now: later, calendar: calendar).contains("2026"))
    }

    func testTheFilterAndTheSearchLeaveTheRestOut() {
        let calm = said("calm", date(9, 9)), lease = said("lease", date(8, 21))
        let shop = recorded("shop", date(9, 8)), talk = recorded("talk", date(6, 8))

        XCTAssertEqual(contents([calm, lease], [shop, talk], scope: .dictations).order, [calm.id, lease.id])
        XCTAssertEqual(contents([calm, lease], [shop, talk], scope: .recordings).order, [shop.id, talk.id])
        XCTAssertEqual(contents([calm, lease], [shop, talk], found: [lease.id, shop.id]).order, [shop.id, lease.id])
        XCTAssertTrue(contents([calm], [shop], found: []).isEmpty)
        let matches: Set<UUID> = [calm.id, shop.id]
        let near = [talk.id, lease.id]
        XCTAssertEqual(
            contents([calm, lease], [shop, talk], scope: .recordings, found: matches, similar: near).order,
            [shop.id, talk.id]
        )
        XCTAssertEqual(
            contents([calm, lease], [shop, talk], scope: .dictations, found: matches, similar: near).order,
            [calm.id, lease.id]
        )
    }

    func testTheChoiceDependsOnTheLibraryBeforeSearching() {
        let entry = said("calm", now), shop = recorded("shop", now)
        XCTAssertFalse(LibraryScope.canChoose([], []))
        XCTAssertFalse(LibraryScope.canChoose([entry], []))
        XCTAssertFalse(LibraryScope.canChoose([], [shop]))
        XCTAssertTrue(LibraryScope.canChoose([entry], [shop]))
        XCTAssertTrue(contents([entry], [shop], scope: .recordings, found: [entry.id]).isEmpty)
    }

    func testArrowsFollowTheWordsInEitherDirectionAndStopAtTheEnds() {
        for rtl in [false, true] {
            let words = rtl ? Array(LibraryScope.allCases.reversed()) : LibraryScope.allCases
            for (index, word) in words.enumerated() {
                XCTAssertEqual(word.moved(right: true, rightToLeft: rtl), words[min(index + 1, 2)])
                XCTAssertEqual(word.moved(right: false, rightToLeft: rtl), words[max(index - 1, 0)])
            }
        }
    }

    @MainActor
    func testClosingTheWindowKeepsTheKindButDropsTheSearch() {
        let window = WindowModel()
        window.scope = .dictations
        window.search.query = "lamp"
        window.close()
        XCTAssertTrue(window.search.isBlank)
        XCTAssertEqual(window.scope, .dictations)
    }

    func testWhatIsSimilarStandsLastAndTheClosestFirst() {
        let calm = said("calm", date(9, 9)), lease = said("lease", date(8, 21)), lamp = said("lamp", date(6, 12))
        let list = contents([calm, lease, lamp], found: [calm.id], similar: [lamp.id, UUID(), lease.id])

        XCTAssertEqual(list.parts.map(\.kind), [.today, .similar])
        XCTAssertEqual(list.order, [calm.id, lamp.id, lease.id])
    }

    func testRecordingsOfOneMinuteSayTheSecond() {
        let one = recorded(nil, date(9, 8, 2, 5)), two = recorded(nil, date(9, 8, 2, 40)), other = recorded(nil, date(9, 8, 4))
        XCTAssertEqual(contents([], [one, two, other]).saysSeconds, [one.id, two.id])
    }

    func testTwentyThousandDictationsAreSortedAtOnce() {
        let many = (0..<20_000).map { said("take", now.addingTimeInterval(-Double($0) * 900)) }
        let start = ContinuousClock.now
        XCTAssertEqual(contents(many).order.count, 20_000)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(1))
    }

    // MARK: - Choosing

    func testAnEmptyChoiceNeverLeavesThePage() {
        let one = UUID(), two = UUID()
        XCTAssertNil(ListIndex.page(choosing: [], from: .home))
        XCTAssertNil(ListIndex.page(choosing: [], from: .said([one])))
        XCTAssertNil(ListIndex.page(choosing: [one], from: .said([one])))
        XCTAssertEqual(ListIndex.page(choosing: [one, two], from: .said([one])), .said([one, two]))
        XCTAssertEqual(ListIndex.page(choosing: [one], from: .settings), .said([one]))

        // The table tells of the rows that it has so far. That is no click.
        XCTAssertNil(ListIndex.page(choosing: [one], from: .said([one, two]), isFilling: true))
        XCTAssertEqual(ListIndex.page(choosing: [one], from: .said([one, two])), .said([one]))
        XCTAssertEqual(ListIndex.page(choosing: [one], from: .home, isFilling: true), .said([one]))
    }

    /// The list says nothing of these two, so they are heard beside it.
    func testASecondClickNamesAndAClickOnTheOpenRowPutsTheListAway() {
        let one = UUID(), two = UUID()
        XCTAssertNil(ListIndex.click(1, on: one, from: .said([one]), isOverThePage: false))
        XCTAssertEqual(ListIndex.click(2, on: one, from: .said([one]), isOverThePage: false), .name)
        XCTAssertNil(ListIndex.click(3, on: one, from: .said([one]), isOverThePage: false))

        XCTAssertEqual(ListIndex.click(1, on: one, from: .said([one]), isOverThePage: true), .putTheListAway)
        XCTAssertNil(ListIndex.click(1, on: two, from: .said([one]), isOverThePage: true), "the choice does it")
        XCTAssertNil(ListIndex.click(1, on: one, from: .said([one, two]), isOverThePage: true))
        XCTAssertNil(ListIndex.click(1, on: one, from: .home, isOverThePage: true))
    }

    func testTheRunningRecordingIsNotGone() {
        let calm = said("calm", date(9, 9)), shop = recorded("shop", date(9, 8))
        let live = UUID(), deleted = UUID()
        XCTAssertEqual(
            ListIndex.gone([calm.id, shop.id, live, deleted], dictations: [calm], recordings: [shop], live: live),
            [deleted]
        )
    }

    // MARK: - What a row says

    func testARowIsOneLine() {
        XCTAssertEqual(ListIndex.line(of: "One\ntwo\n\nthree"), "One two three")
        XCTAssertLessThanOrEqual(ListIndex.line(of: String(repeating: "word ", count: 5_000)).count, 160)
    }

    @MainActor
    func testARowThatIsTooLongEndsAfterAWholeWord() {
        let long = "Please move dinner to seven, and tell the others that the train is late"
        let cut = WholeWords.of(long, in: ListRow.width)
        XCTAssertTrue(cut.hasSuffix("…"), cut)
        let kept = String(cut.dropLast())
        XCTAssertTrue(long.hasPrefix(kept), cut)
        XCTAssertTrue([" ", ","].contains(long.dropFirst(kept.count).first), cut)
        XCTAssertEqual(WholeWords.of("Move dinner", in: ListRow.width), "Move dinner")
    }

    /// Onest has no narrow space, and "9:57" would touch "AM".
    func testATimeKeepsItsSpace() {
        XCTAssertFalse(RowWords.time(of: date(9, 9)).contains("\u{202F}"))
    }

    func testADictationSaysItsWordsAndItsApp() {
        let words = RowWords(said("Move dinner to seven", date(9, 9), app: "Messages"), isCovered: false)
        XCTAssertEqual(words.head, "Move dinner to seven")
        XCTAssertEqual(words.place, "Messages")
        XCTAssertNil(words.placeSymbol)
        XCTAssertTrue(words.spokenValue.hasPrefix("Move dinner to seven, "))
        XCTAssertTrue(words.spokenValue.hasSuffix(", Messages"))
        XCTAssertNil(RowWords(said("Move", date(9, 9), app: " "), isCovered: false).place)
    }

    func testADictationThatStaysSaysSoAndHowLongItIs() {
        let name = String(repeating: "A long app name ", count: 8) + "Editor"
        for isCovered in [false, true] {
            let kept = RowWords(said("The train leaves at nine.", date(9, 9), isKept: true, app: name), isCovered: isCovered)
            XCTAssertTrue(kept.spokenValue.contains("Pinned"))
            XCTAssertTrue(kept.spokenValue.contains(RecordingTime.spoken(7)))
            XCTAssertTrue(kept.spokenValue.hasSuffix(name))
        }
        // An entry of an earlier version knows neither its length nor its app.
        let earlier = HistoryEntry(date: date(9, 9), text: "First", audioFileName: nil)
        let empty = HistoryEntry(id: earlier.id, date: earlier.date, text: "First", audioFileName: nil, durationSeconds: 0, appName: "  ")
        XCTAssertEqual(RowWords(empty, isCovered: false), RowWords(earlier, isCovered: false))
    }

    /// Enough to tell two rows apart, and not a page read aloud.
    func testALongDictationIsNotReadToItsEnd() {
        let long = said(String(repeating: "The train leaves at nine. ", count: 40), date(9, 9))
        XCTAssertLessThan(RowWords(long, isCovered: false).spokenValue.count, 250)
    }

    func testNothingRecognizedIsSaidQuietly() {
        let words = RowWords(said("", date(9, 9)), isCovered: false)
        XCTAssertEqual(words.head, "Nothing recognized")
        XCTAssertTrue(words.isHeadQuiet)
    }

    func testCoveredWordsAreNeitherShownNorSpoken() throws {
        let text = "the lease is signed on Thursday"
        let id = UUID()
        let passage = try XCTUnwrap(LocalRambleRecallIndex.passage(
            of: RecallDocument(id: id, createdAt: date(9, 9), text: text), for: "lease"
        ))
        for words in [
            RowWords(said(text, date(9, 9)), passage: passage, isCovered: true),
            RowWords(recorded("The lease of the shop", date(9, 8)), passage: passage, isCovered: true),
        ] {
            XCTAssertNil(words.marks)
            for spoken in [words.head ?? "", words.spokenName, words.spokenValue] {
                XCTAssertFalse(spoken.contains("lease"))
                XCTAssertFalse(spoken.contains("Thursday"))
            }
        }
        XCTAssertEqual(RowWords(said(text, date(9, 9)), passage: passage, isCovered: false).marks, passage)
    }

    func testALongerSentenceIsALongerBar() {
        let short = ListIndex.coveredShare(of: "Yes"), long = ListIndex.coveredShare(of: String(repeating: "a", count: 80))
        XCTAssertLessThan(short, long)
        XCTAssertLessThan(ListIndex.coveredShare(of: String(repeating: "a", count: 9_000)), 1)
    }

    func testARecordingSaysItsNameItsLengthAndWhatWentWrong() {
        let shop = RowWords(recorded("Plans for the new shop", date(9, 9)), isCovered: false)
        XCTAssertEqual(shop.head, "Plans for the new shop")
        XCTAssertEqual(shop.place, RecordingTime.brief(1860))
        XCTAssertEqual(shop.placeSymbol, "waveform")
        var screen = recorded(nil, date(9, 8))
        screen.captureKind = .screen
        XCTAssertEqual(RowWords(screen, isCovered: true).placeSymbol, "display")
        XCTAssertNil(shop.warning)

        let nameless = RowWords(recorded(nil, date(9, 9), end: .diskFull), isCovered: false)
        XCTAssertEqual(nameless.head, "Voice note")
        let warning = RecordingsPlaceholder.endNote(for: .diskFull)
        XCTAssertNotNil(warning)
        XCTAssertEqual(nameless.warning, warning)
        XCTAssertTrue(nameless.spokenValue.contains(warning ?? "?"))
    }

    func testAnUnknownLengthIsNoLength() {
        XCTAssertNil(RowWords.length(nil))
        XCTAssertNil(RowWords.length(0))
        XCTAssertNil(RowWords.length(.nan))
        XCTAssertEqual(RowWords.length(0.2), 1)
        XCTAssertEqual(RowWords.length(7.4), 7)
    }

    // MARK: - Beside what was said

    func testASearchFindsSettingsFirstAndThenTheDictionary() {
        let words = [
            DictionaryReplacement(spoken: "key cloak", written: "Keycloak"),
            DictionaryReplacement(spoken: "kikloak", written: "Keycloak"),
            DictionaryReplacement(spoken: "lamp", written: "Lamp"),
        ]
        let snippets = [VoiceSnippet(trigger: "my key", expansion: "Under\nthe mat")]
        let finds = ListFind.matching("key", words: words, snippets: snippets, most: 100)

        XCTAssertEqual(finds.first, .setting(.key))
        XCTAssertEqual(finds.suffix(2), [.word("Keycloak"), .word("Under the mat")])
        XCTAssertEqual(finds.filter { $0 == .word("Keycloak") }.count, 1)
        XCTAssertTrue(ListFind.matching("  ", words: words, snippets: snippets).isEmpty)
        XCTAssertTrue(ListFind.matching("key", words: words, snippets: snippets, scope: .recordings).isEmpty)
    }

    func testNoMoreThanFiveStandAboveWhatWasSaid() {
        let words = (0..<20).map { DictionaryReplacement(spoken: "e\($0)", written: "E\($0)") }
        XCTAssertEqual(ListFind.matching("e", words: words, snippets: []).count, 5)
    }

    func testAnEmptyListSaysWhy() {
        func note(_ isSearching: Bool, _ hasAnswer: Bool, _ isEmpty: Bool, _ scope: LibraryScope = .all) -> String? {
            ListIndex.note(query: isSearching ? "  window " : "", hasAnswer: hasAnswer, isEmpty: isEmpty, scope: scope)
        }
        XCTAssertNil(note(false, false, false))
        XCTAssertEqual(note(false, false, true), L10n.tr("No dictations yet"))
        XCTAssertEqual(note(false, false, true, .recordings), L10n.mac("No recordings yet"))
        XCTAssertNil(note(true, false, true), "the answer is on its way")
        XCTAssertEqual(note(true, true, true), L10n.tr("Nothing found"))
        XCTAssertNil(note(true, false, true, .recordings))
        XCTAssertEqual(note(true, true, true, .recordings), L10n.mac("No recordings with “%@”.", "window"))
        XCTAssertEqual(note(true, true, true, .dictations), L10n.mac("No dictations with “%@”.", "window"))
        XCTAssertNil(note(true, true, false))
    }
}

/// Deleting from the list, in an app with a library.
@MainActor
final class WindowDeleteTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws { harness = try AppHarness() }
    override func tearDown() async throws { harness.tearDown() }

    private func library(_ texts: [String]) throws -> AppState {
        let folder = try AppPaths(root: harness.root).support().appending(path: "History", directoryHint: .isDirectory)
        let store = DictationHistoryStore(directory: folder)
        for text in texts { _ = try store.record(text: text, audio: nil, limit: 0) }
        let state = harness.makeState()
        state.reloadHistoryForTests()
        XCTAssertEqual(state.history.count, texts.count)
        return state
    }

    func testTheNextRowTakesThePlaceOfWhatWasDeleted() throws {
        let state = try library(["one", "two", "three"])
        let window = WindowModel()
        let order = window.listContents(of: state.history, state.recordings).order

        window.open(order[1])
        window.delete([order[1]], in: state, player: RecordingPlayer())

        XCTAssertFalse(state.history.contains { $0.id == order[1] })
        XCTAssertEqual(window.page, .said([order[2]]))
    }

    func testDeletingEverythingLeadsHome() throws {
        let state = try library(["one", "two"])
        let window = WindowModel()
        let all = Set(state.history.map(\.id))
        window.go(to: .said(all))
        window.delete(all, in: state, player: RecordingPlayer())
        XCTAssertEqual(window.page, .home)
    }

    /// Return came before the answer, so it waits for it and then opens what a
    /// click on the first row would.
    func testReturnInTheSearchOpensWhatWasLookedFor() async throws {
        let state = try library(["the lease ends in May", "the lamp is broken"])
        let window = WindowModel()
        window.search.find = { await state.searchHistory($0) }
        window.isListHidden = false
        let list = ListModel()
        list.sort(state, window)
        var isDone = false

        window.search.query = "lamp"
        list.openFirst(state, window, RecordingPlayer()) { isDone = true }
        XCTAssertEqual(window.page, .home)
        for _ in 0..<12_000 where !isDone { try await Task.sleep(for: .milliseconds(5)) }

        let lamp = try XCTUnwrap(state.history.first { $0.text.contains("lamp") })
        XCTAssertEqual(window.page, .said([lamp.id]))
        XCTAssertNil(window.isListHidden, "it lay over the page")
    }

    func testReturnCannotReplaceALaterChoiceBeforeDelete() async throws {
        let state = try library(["First lighthouse", "Second lighthouse"])
        let window = WindowModel(), list = ListModel(), player = RecordingPlayer()
        window.search.find = { await state.searchHistory($0) }
        list.sort(state, window)
        let order = list.contents.order
        window.search.query = "lighthouse"
        list.openFirst(state, window, player) { XCTFail("the old Return took the keyboard") }
        window.open(order[1])
        for _ in 0..<12_000 where window.search.results == nil { try await Task.sleep(for: .milliseconds(5)) }
        guard window.search.results != nil else { return XCTFail("The search never answered") }
        list.sort(state, window)
        XCTAssertEqual(list.contents.order, order)
        XCTAssertEqual(window.page.open, order[1])
        window.delete(window.page.chosen.intersection(list.contents.order), in: state, player: player)
        state.reloadHistoryForTests()
        XCTAssertEqual(state.history.map(\.id), [order[0]])
    }

    /// Naming another recording kept the first field open and lost its name.
    func testTheNameBeingWrittenIsKeptWhenAnotherOneBegins() throws {
        let state = harness.makeState()
        let store = try XCTUnwrap(state.meetingStore)
        let recordings = [0.0, 60].map {
            MeetingRecordingMetadata(
                startedAt: Date(timeIntervalSince1970: 1_796_000_000 + $0), duration: 60,
                systemAudio: SystemAudioSummary(wasRequested: false)
            )
        }
        for recording in recordings { try store.write(recording) }
        state.reloadRecordings()
        let list = ListModel()

        list.beginNaming(recordings[0], in: state)
        list.name = "Plans for the shop"
        list.beginNaming(recordings[1], in: state)

        XCTAssertEqual(list.naming, recordings[1].id)
        XCTAssertEqual(list.name, "")
        XCTAssertEqual(state.recordings.first { $0.id == recordings[0].id }?.title, "Plans for the shop")
    }

    /// Return, a name, Return and Return again: the first field says goodbye
    /// when the second one is already there, and closed it.
    func testTheFirstFieldDoesNotEndTheSecondNaming() throws {
        let state = harness.makeState()
        let store = try XCTUnwrap(state.meetingStore)
        try store.write(MeetingRecordingMetadata(
            startedAt: Date(timeIntervalSince1970: 1_796_000_000), duration: 60,
            systemAudio: SystemAudioSummary(wasRequested: false)
        ))
        state.reloadRecordings()
        let list = ListModel()

        list.beginNaming(try XCTUnwrap(state.recordings.first), in: state)
        let first = list.turn
        list.name = "Plans"
        list.finishNaming(first, in: state)
        let recording = try XCTUnwrap(state.recordings.first)
        XCTAssertEqual(recording.title, "Plans")

        list.beginNaming(recording, in: state)
        list.name = "Plans for the shop"
        list.finishNaming(first, in: state)
        XCTAssertEqual(list.naming, recording.id)
        XCTAssertEqual(state.recordings.first?.title, "Plans")

        list.finishNaming(list.turn, in: state)
        XCTAssertNil(list.naming)
        XCTAssertEqual(state.recordings.first?.title, "Plans for the shop")
    }

    /// The table does not say that the pointer left a row that is gone. Without
    /// this the row came back lit, with the pointer elsewhere.
    func testARowThatWentAwayIsNoLongerUnderThePointer() throws {
        let state = try library(["one", "two"])
        let window = WindowModel()
        let list = ListModel()
        list.sort(state, window)
        list.hovered = state.history[0].id
        list.sort(state, window)
        XCTAssertEqual(list.hovered, state.history[0].id, "it is still there")
        window.scope = .recordings
        list.sort(state, window)
        XCTAssertNil(list.hovered)
    }

    func testWhatComesBackIsOpenAgain() throws {
        let state = try library(["one", "two", "three"])
        let window = WindowModel()
        let two = state.history[1].id
        window.open(two)
        window.delete([two], in: state, player: RecordingPlayer())
        window.putBackDeleted(in: state)
        XCTAssertEqual(window.page, .said([two]))
        XCTAssertEqual(state.history.count, 3)
    }

    /// Three were chosen, then a tab took them out of sight: Delete means what
    /// the person sees.
    func testOnlyWhatIsInTheListIsChosen() throws {
        let state = try library(["one", "two", "three"])
        let window = WindowModel()
        let all = Set(state.history.map(\.id))
        window.go(to: .said(all))
        XCTAssertEqual(window.shownChoice(in: state), all)
        window.scope = .recordings
        XCTAssertEqual(window.shownChoice(in: state), [])
        window.open(state.history[0].id)
        XCTAssertEqual(window.shownChoice(in: state), [state.history[0].id], "the one that is open is meant")
    }

    func testAnotherRowThatIsDeletedChangesNothing() throws {
        let state = try library(["one", "two"])
        let window = WindowModel()
        window.go(to: .settings)
        window.delete([state.history[0].id], in: state, player: RecordingPlayer())
        XCTAssertEqual(window.page, .settings)
        XCTAssertEqual(state.history.count, 1)
    }
}
