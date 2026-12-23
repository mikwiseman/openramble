import XCTest
@testable import DictationCore

final class WritingHabitsTests: XCTestCase {
    private func habits(typed texts: String...) -> WritingHabits {
        var habits = WritingHabits()
        for text in texts { habits.learn(typed: text) }
        return habits
    }

    func testKeepsRamblesWayUntilTheHabitIsPlain() {
        XCTAssertFalse(WritingHabits().leavesYoOut)
        XCTAssertFalse(WritingHabits().writesYouLarge)
        let few = habits(typed: "Он еще идет, ее отчет пришел.", "Мы еще придем, но нашел он ее.")
        XCTAssertEqual(few.withoutYo, 9)
        XCTAssertFalse(few.leavesYoOut)
    }

    func testAPersonWhoNeverWritesYoGetsNone() {
        var habits = habits(typed: "Он еще идет, ее отчет пришел.", "Он еще идет, ее отчет пришел.")
        XCTAssertEqual(habits.withoutYo, 10)
        XCTAssertTrue(habits.leavesYoOut)
        // Written both ways it is no habit.
        habits.learn(typed: "Ещё раз пришёл.")
        XCTAssertFalse(habits.leavesYoOut)
    }

    /// "Все" is a word of its own, a small "артем" is no name, and code,
    /// Ukrainian and Bulgarian say nothing about anybody's ё.
    func testCountsOnlyWordsNeverSpelledWithoutYo() {
        let habits = habits(
            typed: "Все небо, берет, артем.", "Напиши `еще` в коде.", "Можемо зустрітися в середу о третій?",
            "Това е черен котел.", "Hello there."
        )
        XCTAssertEqual(habits, WritingHabits())
    }

    func testACapitalYouInsideASentenceIsAHabit() {
        var habits = WritingHabits()
        for _ in 0..<5 { habits.learn(typed: "Если Вы не против, я напишу Вам завтра.") }
        XCTAssertEqual(habits.largeYou, 10)
        XCTAssertTrue(habits.writesYouLarge)
    }

    func testACapitalAtAStartIsNoHabit() {
        let habits = habits(
            typed: "Вы правы. Вам видно!\nВаш отчет готов", "Он сказал: «Вы правы»", "Сделаем по-Вашему", "Сделаем это Вы-то"
        )
        XCTAssertEqual(habits.largeYou, 0)
        XCTAssertEqual(habits.smallYou, 0)
    }

    /// Nobody takes the dots off a ё twice by accident.
    func testTwoWordsChangedByHandAreEnough() {
        var habits = WritingHabits()
        habits.learn(original: "Он ещё идёт к вам", edited: "Он еще идет к вам")
        XCTAssertTrue(habits.leavesYoOut)
        XCTAssertEqual(habits.smallYou, 0)
        // And put back twice, Ramble writes ё again.
        habits.learn(original: "Он еще идет", edited: "Он ещё идёт")
        XCTAssertFalse(habits.leavesYoOut)
        habits.learn(original: "Пишу вам и жду вас", edited: "Пишу Вам и жду Вас")
        XCTAssertTrue(habits.writesYouLarge)
    }

    /// In History one word is clicked and written again, without its sentence.
    func testAWordChangedOnItsOwnCounts() {
        var habits = WritingHabits()
        habits.learn(original: "вам", edited: "Вам")
        habits.learn(original: "ваш", edited: "Ваш")
        XCTAssertTrue(habits.writesYouLarge)
        habits.learn(original: "ещё", edited: "еще")
        habits.learn(original: "ещё", edited: "еще")
        XCTAssertTrue(habits.leavesYoOut)
    }

    func testOtherChangesSayNothing() {
        var habits = WritingHabits()
        habits.learn(original: "Он ещё идёт", edited: "Он идёт")
        habits.learn(original: "Он идёт", edited: "Он идёт еще")
        habits.learn(original: "Скажите вам", edited: "Скажите")
        XCTAssertEqual(habits, WritingHabits())
    }

    func testANewHabitShows() {
        var habits = WritingHabits()
        for _ in 0..<500 { habits.learn(typed: "Он еще идет.") }
        XCTAssertTrue(habits.leavesYoOut)
        XCTAssertLessThanOrEqual(habits.withoutYo, 200)
        for _ in 0..<20 { habits.learn(typed: "Он ещё идёт.") }
        XCTAssertFalse(habits.leavesYoOut)
    }

    func testThePipelineWritesThePersonsWay() {
        let said = "мы еще придем если вы не против по-вашему напиши `вам` еще"
        XCTAssertEqual(
            TextPipeline().process(said).text,
            "Мы ещё придём если вы не против по-вашему напиши `вам` ещё"
        )
        XCTAssertEqual(
            TextPipeline(context: DictationContext(leavesYoOut: true)).process(said).text,
            "Мы еще придем если вы не против по-вашему напиши `вам` еще"
        )
        XCTAssertEqual(
            TextPipeline(context: DictationContext(writesYouLarge: true)).process(said).text,
            "Мы ещё придём если Вы не против по-вашему напиши `вам` ещё"
        )
    }

    /// What the person put into the dictionary with ё is written with ё, in
    /// every case form, whatever they do elsewhere.
    func testATaughtNameKeepsItsYo() {
        let taught = TextPipeline(
            replacements: [DictionaryReplacement(spoken: "Семён", written: "Семён")],
            context: DictationContext(leavesYoOut: true)
        )
        XCTAssertEqual(taught.process("семен еще тут").text, "Семён еще тут")
        XCTAssertEqual(taught.process("позвони Семену еще раз").text, "Позвони Семёну еще раз")
        XCTAssertEqual(taught.process("мы ждем с Семеном").text, "Мы ждем с Семёном")
    }

    func testOnlyNumbersAreKept() throws {
        let stored = try JSONEncoder().encode(habits(typed: "Он еще идет к Вам."))
        XCTAssertEqual(try JSONDecoder().decode([String: Int].self, from: stored).count, 4)
    }

    func testWhatWasTypedBesideTheDictation() {
        func typed(_ current: String) -> String? {
            InsertedEditExtractor.typed(baseline: "Привет! Он ещё идёт.", current: current, inserted: "Он ещё идёт.")
        }
        XCTAssertEqual(typed("Привет! Он ещё идёт. Жду еще час"), " Жду еще час")
        XCTAssertEqual(typed("Привет, еще раз! Он ещё идёт."), ", еще раз")
        XCTAssertNil(typed("Привет! Он ещё идёт."))
        XCTAssertNil(typed("Привет! Он еще идёт."), "a change in our words is an edit")
        XCTAssertNil(typed("Привет! Он ещё не идёт."), "so is a word put between them")
        XCTAssertNil(typed("Он ещё идёт."), "nothing was written")
        XCTAssertNil(typed("Привет! Он ещё идёт." + String(repeating: "ещё ", count: 100)), "nobody types that fast")
    }
}
