import Combine
import DictationCore
import XCTest

/// What the page of numbers says, and what is counted for it.
@MainActor
final class NumbersPageTests: XCTestCase {
    private var language = AppLanguage.english

    override func setUp() async throws {
        language = L10n.shared.language
        L10n.shared.language = .english
    }

    override func tearDown() async throws { L10n.shared.language = language }

    // MARK: - The questions

    func testOnlyQuestionsThatHaveAnAnswerHereAreShown() {
        var counted = WhispersAndLips()
        XCTAssertEqual(
            NumbersView.shown(isCovered: true, counted: counted, hasYear: false), [.days, .hours, .pace],
            "a word is a word of a dictation, and those are covered"
        )
        counted.add(CountedSigns(words: 20, isWhispered: true, lipWords: 0, date: noon), id: nil, timeZone: .gmt)
        XCTAssertEqual(NumbersView.shown(isCovered: false, counted: counted, hasYear: true), NumbersView.allCases)
        XCTAssertEqual(NumbersView.allCases.filter(\.isTab), [.days, .hours, .pace])
    }

    func testNothingSaidIsNoZeroButAWayToBegin() {
        let empty = SpokenFacts([])
        let uncounted = WhispersAndLips()
        for answer in [
            NumbersAnswers.hours(empty), NumbersAnswers.pace(empty), NumbersAnswers.word(nil),
            NumbersAnswers.whispers(uncounted), NumbersAnswers.lips(uncounted),
        ] {
            XCTAssertTrue(answer.isEmpty)
            XCTAssertEqual(answer.sentence, "Nothing to count here yet.")
            XCTAssertEqual(answer.lines.count, 1)
            XCTAssertNil(answer.field.opens(0))
        }
    }

    func testOnlyWhatIsCountedFromTheDictationsReadsThem() {
        XCTAssertEqual(NumbersView.allCases.filter(\.readsTheLibrary), [.hours, .pace, .word])
        let mine = HistoryEntry(date: .now, text: "One", audioFileName: nil)
        let library = [
            mine,
            HistoryEntry(date: .now, text: "Two", audioFileName: nil, isUnfinished: true),
            HistoryEntry(date: .now, text: "Three", audioFileName: nil, isOtherVoice: true),
            HistoryEntry(date: .now, text: "", audioFileName: nil),
        ]
        XCTAssertEqual(library.compactMap(\.spokenTake).map(\.id), [mine.id])
    }

    func testAnotherTimeZoneIsCountedAnewAsMidnightIs() {
        let center = NotificationCenter()
        var heard: [Notification.Name] = []
        let ear = HomeDays.newTimes(in: center).sink { heard.append($0.name) }
        defer { ear.cancel() }
        center.post(name: .NSSystemTimeZoneDidChange, object: nil)
        center.post(name: .NSCalendarDayChanged, object: nil)
        XCTAssertEqual(heard, [.NSSystemTimeZoneDidChange, .NSCalendarDayChanged])
    }

    func testABookIsNamedOnceHalfOfItWasSaid() {
        XCTAssertNil(NumbersAnswers.book(words: 13_000))
        XCTAssertEqual(NumbersAnswers.book(words: 13_400), "That is 0.5 × Alice in Wonderland.")
        XCTAssertEqual(NumbersAnswers.book(words: 87_290), "That is 3.3 × Alice in Wonderland.")
        XCTAssertEqual(NumbersAnswers.book(words: 565_120), "That is 1 × War and Peace.")
    }

    func testTheHoursOpenTheNewestDictationOfTheHour() throws {
        let (early, late) = (UUID(), UUID())
        let facts = SpokenFacts([
            SpokenTake(id: early, date: fixture(at: 9), text: "One two three four five six", seconds: 3),
            SpokenTake(id: late, date: fixture(at: 23), text: "One two", seconds: 1),
        ], today: noon, timeZone: .gmt)
        let answer = NumbersAnswers.hours(facts)
        XCTAssertEqual(answer.sentence, "I talk most around %@.")
        XCTAssertEqual(answer.field.values.count, 24)
        XCTAssertEqual(answer.field.resting, 9)
        XCTAssertEqual(answer.field.opens(23), .entry(late))
        XCTAssertNil(answer.field.opens(3))
        XCTAssertTrue(answer.field.reading(9).hasSuffix(" · 6 words"), answer.field.reading(9))
    }

    func testAWordSaysHowOftenAndItsBestDay() throws {
        let takes = (0..<3).map {
            SpokenTake(id: UUID(), date: fixture(at: 10 + $0), text: "The lantern, a lantern", seconds: 2)
        }
        let facts = SpokenFacts(takes, today: noon, timeZone: .gmt)
        let word = try XCTUnwrap(facts.word("Lantern"))
        let answer = NumbersAnswers.word(word)
        XCTAssertEqual(answer.field.values.last, 6)
        XCTAssertEqual(answer.field.marks.last, "Today")
        XCTAssertNotEqual(answer.field.marks.first, answer.field.marks.middle)
        XCTAssertEqual(answer.field.resting, answer.field.values.count - 1)
        XCTAssertEqual(NumbersField(values: [0, 3, 0]).inInk, 1, "before the first word of a day it has no bar")
        XCTAssertTrue(answer.lines[0].hasSuffix(" · 6 ×"), answer.lines[0])
        XCTAssertEqual(NumbersAnswers.times(214), "214 ×")

        let never = NumbersAnswers.word(try XCTUnwrap(facts.word("umbrella")))
        XCTAssertTrue(never.isEmpty)
        XCTAssertEqual(never.lines, ["The picture shows the last eight weeks."])
    }

    func testAWordCanBeAskedAboutBeforeOneIsAFavourite() {
        let facts = SpokenFacts([SpokenTake(id: UUID(), date: noon, text: "A lamp", seconds: 1)])
        XCTAssertTrue(facts.favourites.isEmpty)
        let question = NumbersAnswers.word(nil, canAsk: !facts.isEmpty)
        XCTAssertEqual(question.sentence, "How often do I say %@?")
        XCTAssertEqual(question.value, "…")
        XCTAssertTrue(question.isEmpty)
        XCTAssertEqual(NumbersAnswers.word(facts.word("Lamp")).value, "lamp")
    }

    /// The field has eight weeks, and the count has all of them.
    func testADayIsOnlyTheBestWhereNoEarlierOneCanBeBetter() throws {
        func lines(earlier: String) throws -> [String] {
            let facts = SpokenFacts([
                SpokenTake(id: UUID(), date: noon, text: "Lamp lamp", seconds: 1),
                SpokenTake(id: UUID(), date: noon.addingTimeInterval(-90 * 86_400), text: earlier, seconds: 3),
            ], today: noon, timeZone: .gmt)
            return NumbersAnswers.word(try XCTUnwrap(facts.word("lamp"))).lines
        }
        XCTAssertEqual(try lines(earlier: "Lamp lamp lamp"), ["The picture shows the last eight weeks."])
        XCTAssertTrue(try lines(earlier: "Lamp")[0].hasSuffix(" · 2 ×"))
    }

    /// The page says that words came out differently. It never says that they
    /// came out right.
    func testTheLipsSayWhatTheyChanged() {
        var counted = WhispersAndLips()
        let id = UUID()
        counted.add(CountedSigns(words: 20, isWhispered: false, lipWords: 0, date: fixture(at: 9)), id: nil, timeZone: .gmt)
        counted.add(CountedSigns(words: 30, isWhispered: false, lipWords: 4, date: fixture(at: 10)), id: id, timeZone: .gmt)
        let answer = NumbersAnswers.lips(counted)
        XCTAssertEqual(answer.sentence, "%@ changed by lip reading.")
        XCTAssertEqual(answer.value, "4 words")
        XCTAssertEqual(answer.field.values.count, NumbersField.least, "two bars alone would stand far apart")
        XCTAssertEqual(answer.field.marks.first, "", "nothing stands there yet")
        XCTAssertNotEqual(answer.field.marks.last, "")
        XCTAssertEqual(answer.field.values.suffix(2), [20, 30])
        XCTAssertEqual(answer.field.below?.suffix(2), [0, 4])
        XCTAssertEqual(answer.field.opens(NumbersField.least - 1), .entry(id))
        XCTAssertNil(answer.field.opens(0))
        XCTAssertNil(answer.field.tapped(at: 0), "the free space must not open the resting bar")
        XCTAssertNil(answer.field.tapped(at: nil))
        XCTAssertEqual(answer.field.tapped(at: NumbersField.least - 1), .entry(id))
        XCTAssertEqual(answer.field.reading(0), "")
        XCTAssertFalse(answer.field.counts(0), "a free place shows no zero")
        XCTAssertTrue(answer.field.counts(NumbersField.least - 2))
        XCTAssertFalse(answer.field.counts(NumbersField.least))
        XCTAssertTrue(answer.lines[1].hasPrefix("Dictations: 2 · Changed: 1 · Counted since "), answer.lines[1])
    }

    // MARK: - Counting

    func testADictationLeavesOnlyNumbersOnTheDisk() async throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        let state = harness.makeState()
        let id = UUID()
        state.countSigns(signs("Maya brings the lantern", withoutLips: "Maya brings the lettuce", sawLips: true), id: id)
        state.countSigns(signs("Quietly now", isWhispered: true), id: nil)
        state.countSigns(signs("An ordinary sentence"), id: nil)
        await state.signsCounting?.value

        XCTAssertEqual(state.whispersAndLips.looks, 1)
        XCTAssertEqual(state.whispersAndLips.changedWords, 1)
        XCTAssertEqual(state.whispersAndLips.lastLooks.map(\.id), [id])
        XCTAssertEqual(state.whispersAndLips.whisperedTakes, 1)
        XCTAssertEqual(state.whispersAndLips.whisperedWords, 2)

        let file = try numbersFile(of: harness)
        let written = try String(contentsOf: file, encoding: .utf8)
        for word in ["Maya", "lantern", "lettuce", "Quietly"] { XCTAssertFalse(written.contains(word), word) }
        XCTAssertEqual(harness.makeState().whispersAndLips, state.whispersAndLips, "the next start knows them")
    }

    func testPracticeWhisperDoesNotReachTheNumbersAfterHistoryDeclinesIt() async throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        let state = harness.makeState()
        let count = try XCTUnwrap(state.controller?.onTakeSigns)
        let practice = signs("Only a rehearsal", withoutLips: "Only a reversal", sawLips: true, isWhispered: true)
        state.practise(practice.session, isForThePad: true)
        count(practice)
        state.endPractice()
        await state.signsCounting?.value
        XCTAssertEqual(state.whispersAndLips, WhispersAndLips())
        XCTAssertFalse(FileManager.default.fileExists(atPath: try numbersFile(of: harness).path))

        count(signs("Real words", sawLips: true, isWhispered: true))
        await state.signsCounting?.value
        XCTAssertEqual(state.whispersAndLips.looks, 1)
        XCTAssertEqual(state.whispersAndLips.whisperedWords, 2)
    }

    func testWhoeverKeepsNoDictationsIsNotCounted() async throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        let file = try numbersFile(of: harness)
        let state = harness.makeState()
        state.historyRetention = .never
        state.countSigns(signs("Quietly now", sawLips: true, isWhispered: true), id: nil)
        await state.signsCounting?.value
        XCTAssertEqual(state.whispersAndLips, WhispersAndLips())
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    /// Somebody can land in another time zone while the last dictation still waits.
    func testADictationIsCountedOnTheDayItHadWhereItWasSaid() async throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        let state = harness.makeState()
        let east = try XCTUnwrap(TimeZone(secondsFromGMT: 14 * 3_600))
        state.countSigns(signs("One two", sawLips: true, isWhispered: true), id: nil, at: noon, timeZone: east)
        state.countSigns(signs("Three", sawLips: true, isWhispered: true), id: nil, at: noon, timeZone: .gmt)
        await state.signsCounting?.value
        XCTAssertEqual(state.whispersAndLips.whispers.map(\.words), [1, 2])
        XCTAssertEqual(state.whispersAndLips.lastLooks.map(\.dayKey), ["2026-12-11", "2026-12-10"])
        XCTAssertEqual(harness.makeState().whispersAndLips, state.whispersAndLips, "in the order in which they were said")
    }

    func testAFileThatCannotBeReadIsNotWrittenOver() async throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        let file = try numbersFile(of: harness)
        try Data("not numbers".utf8).write(to: file)
        let state = harness.makeState()
        state.countSigns(signs("Quietly now", isWhispered: true), id: nil)
        await state.signsCounting?.value
        XCTAssertEqual(state.whispersAndLips, WhispersAndLips())
        XCTAssertEqual(try Data(contentsOf: file), Data("not numbers".utf8))
    }

    // MARK: - The page

    func testTheLibraryIsReadAndNeverWritten() async throws {
        let world = try await WindowWorld(.ordinary)
        defer { world.close() }
        XCTAssertEqual(world.state.history.compactMap(\.spokenTake).map(\.id), world.state.history.map(\.id))
    }

    /// The number of dictations stays the same then, and so does the newest one.
    func testACorrectedWordIsCountedAnew() async throws {
        let world = try await WindowWorld(.ordinary)
        defer { world.close() }
        let state = world.state
        let entry = try XCTUnwrap(state.history.first { $0.text.hasPrefix("Can we move dinner") })
        let before = NumbersPage.Counted(history: state.history, times: 0)
        XCTAssertEqual(before, NumbersPage.Counted(history: state.history, times: 0))
        let dinners = try XCTUnwrap(SpokenFacts(state.history.compactMap(\.spokenTake)).word("dinner")).count

        state.fixWordInHistory(
            entry: entry, WordCorrection(wordIndex: 3, spoken: "dinner", written: "supper", replaceAll: false, always: false)
        )
        XCTAssertNotEqual(before, NumbersPage.Counted(history: state.history, times: 0))
        let facts = SpokenFacts(state.history.compactMap(\.spokenTake))
        XCTAssertEqual(facts.word("dinner")?.count, dinners - 1)
        XCTAssertEqual(facts.word("supper")?.count, 1)
    }

    func testAskingForANumberOpensItsPage() {
        let window = WindowModel()
        window.openNumbers(.lips)
        XCTAssertEqual(window.page, .numbers)
        XCTAssertEqual(window.numbersView, .lips)
        window.leave()
        XCTAssertEqual(window.page, .home)
    }

    // MARK: - Helpers

    private let noon = Date(timeIntervalSince1970: 1_796_904_000)

    private func fixture(at hour: Int) -> Date {
        noon.addingTimeInterval(Double(hour - 12) * 3_600)
    }

    private func signs(
        _ text: String, withoutLips: String? = nil, sawLips: Bool = false, isWhispered: Bool = false
    ) -> TakeSigns {
        TakeSigns(
            session: DictationSessionID(), text: text, withoutLips: withoutLips, sawLips: sawLips, isWhispered: isWhispered
        )
    }

    private func numbersFile(of harness: AppHarness) throws -> URL {
        try AppPaths(root: harness.root).support().appending(path: WhispersAndLipsStore.fileName)
    }
}
