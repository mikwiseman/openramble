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
        XCTAssertEqual(
            NumbersView.shown(isCovered: false, readsLips: true, hasYear: true), NumbersView.allCases
        )
        XCTAssertEqual(
            NumbersView.shown(isCovered: true, readsLips: false, hasYear: false), [.days, .hours, .pace, .whispers],
            "a word is a word of a dictation, and those are covered"
        )
    }

    func testNothingSaidIsNoZeroButAWayToBegin() {
        let empty = SpokenFacts([])
        for answer in [NumbersAnswers.hours(empty), NumbersAnswers.pace(empty), NumbersAnswers.word(nil)] {
            XCTAssertTrue(answer.isEmpty)
            XCTAssertEqual(answer.sentence, "Nothing to count here yet.")
            XCTAssertEqual(answer.lines.count, 1)
            XCTAssertNil(answer.field.opens(0))
        }
        XCTAssertEqual(NumbersAnswers.whispers(WhispersAndLips()).sentence, "No whispers yet.")
        XCTAssertEqual(NumbersAnswers.lips(WhispersAndLips(), isOn: true).sentence, "My lips have said nothing yet.")
        XCTAssertNotEqual(
            NumbersAnswers.lips(WhispersAndLips(), isOn: true).lines, NumbersAnswers.lips(WhispersAndLips(), isOn: false).lines,
            "while they are off, nothing is counted from now on"
        )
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
            SpokenTake(id: early, date: today(at: 9), text: "One two three four five six", seconds: 3),
            SpokenTake(id: late, date: today(at: 23), text: "One two", seconds: 1),
        ])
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
            SpokenTake(id: UUID(), date: today(at: 10 + $0), text: "The lantern, a lantern", seconds: 2)
        }
        let word = try XCTUnwrap(SpokenFacts(takes).word("Lantern"))
        let answer = NumbersAnswers.word(word)
        XCTAssertEqual(answer.field.values.last, 6)
        XCTAssertEqual(answer.field.resting, answer.field.values.count - 1)
        XCTAssertTrue(answer.lines[0].hasSuffix(" · 6 ×"), answer.lines[0])
        XCTAssertEqual(NumbersAnswers.times(214), "214 ×")

        let never = NumbersAnswers.word(try XCTUnwrap(SpokenFacts(takes).word("umbrella")))
        XCTAssertTrue(never.isEmpty)
        XCTAssertEqual(never.lines, ["The field shows the last eight weeks."])
    }

    /// The page says that words came out differently. It never says that they
    /// came out right.
    func testTheLipsSayWhatTheyChanged() {
        var counted = WhispersAndLips()
        let id = UUID()
        counted.add(CountedSigns(words: 20, isWhispered: false, lipWords: 0, date: today(at: 9)), id: nil)
        counted.add(CountedSigns(words: 30, isWhispered: false, lipWords: 4, date: today(at: 10)), id: id)
        let answer = NumbersAnswers.lips(counted, isOn: true)
        XCTAssertEqual(answer.sentence, "%@ changed by my lips.")
        XCTAssertEqual(answer.value, "4 words")
        XCTAssertEqual(answer.field.values.count, NumbersField.least, "two reeds alone would be trees")
        XCTAssertEqual(answer.field.values.suffix(2), [20, 30])
        XCTAssertEqual(answer.field.below?.suffix(2), [0, 4])
        XCTAssertEqual(answer.field.opens(NumbersField.least - 1), .entry(id))
        XCTAssertNil(answer.field.opens(0))
        XCTAssertEqual(answer.field.reading(0), "")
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
        XCTAssertEqual(world.state.spokenTakes.count, world.state.history.count)
        XCTAssertEqual(world.state.spokenTakes.map(\.id), world.state.history.map(\.id))
    }

    /// The number of dictations stays the same then, and so does the newest one.
    func testACorrectedWordIsCountedAnew() async throws {
        let world = try await WindowWorld(.ordinary)
        defer { world.close() }
        let state = world.state
        let entry = try XCTUnwrap(state.history.first { $0.text.hasPrefix("Can we move dinner") })
        let before = NumbersPage.Counted(history: state.history, midnights: 0)
        XCTAssertEqual(before, NumbersPage.Counted(history: state.history, midnights: 0))
        let dinners = try XCTUnwrap(SpokenFacts(state.spokenTakes).word("dinner")).count

        state.fixWordInHistory(
            entry: entry, WordCorrection(wordIndex: 3, spoken: "dinner", written: "supper", replaceAll: false, always: false)
        )
        XCTAssertNotEqual(before, NumbersPage.Counted(history: state.history, midnights: 0))
        let facts = SpokenFacts(state.spokenTakes)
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

    private func today(at hour: Int) -> Date {
        let calendar = Calendar.current
        return calendar.date(bySettingHour: hour, minute: 5, second: 0, of: .now) ?? .now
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
