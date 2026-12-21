import XCTest
@testable import DictationCore

final class ChangeOfMindTests: XCTestCase {
    private func check(_ pairs: [(String, String)], file: StaticString = #filePath, line: UInt = #line) {
        for (said, meant) in pairs {
            XCTAssertEqual(ChangeOfMind.apply(said), meant, file: file, line: line)
        }
    }

    func testTheLastDayIsTheOneMeant() {
        check([
            ("Let's meet on Tuesday, no, Wednesday.", "Let's meet on Wednesday."),
            ("Let's meet on Tuesday, no, on Wednesday at 5.", "Let's meet on Wednesday at 5."),
            ("Send it on Monday, sorry, Tuesday morning.", "Send it on Tuesday morning."),
            ("Call me on Friday, wait, no, Thursday.", "Call me on Thursday."),
            ("The demo is on Thursday, no wait, Friday.", "The demo is on Friday."),
            ("I fly out on Sunday, or rather, Saturday.", "I fly out on Saturday."),
            ("The release is on Monday, I mean Tuesday.", "The release is on Tuesday."),
            ("The release is on Monday. I mean Tuesday.", "The release is on Tuesday."),
            ("It is on Monday. No, on Tuesday.", "It is on Tuesday."),
            ("Tuesday, no, Wednesday works for me.", "Wednesday works for me."),
            ("By next Monday, no, by Tuesday.", "By Tuesday."),
            ("Let's meet on Tuesday, no, tomorrow.", "Let's meet tomorrow."),
            ("Do it by Tuesday, no, tomorrow.", "Do it by tomorrow."),
            ("Monday, no, Tuesday, no, Wednesday.", "Wednesday."),
            ("The deadline is March, no, April.", "The deadline is April."),
            ("It starts in June, sorry, in July.", "It starts in July."),
        ])
    }

    func testTheLastNumberIsTheOneMeant() {
        check([
            ("Book a table for six, no, eight people.", "Book a table for eight people."),
            ("Book a table for six people, no, eight people.", "Book a table for eight people."),
            ("Move the call to 3, no, 4 p.m.", "Move the call to 4 p.m."),
            ("We need five, I mean, six laptops.", "We need six laptops."),
            ("The budget is 200, no, $300.", "The budget is $300."),
            ("Let's do it at 10, actually, 11.", "Let's do it at 11."),
            ("Set the timer for 20, no, 30 minutes.", "Set the timer for 30 minutes."),
            ("Give me one, no, two copies.", "Give me two copies."),
            ("Open chapter three, no, chapter four.", "Open chapter four."),
            ("On the 5th, no, the 6th of May.", "On the 6th of May."),
        ])
    }

    func testRussian() {
        check([
            ("Давай встретимся во вторник, нет, в среду.", "Давай встретимся в среду."),
            ("Перенеси звонок на три, нет, на четыре.", "Перенеси звонок на четыре."),
            ("Забронируй стол на шесть, нет, на восемь человек.", "Забронируй стол на восемь человек."),
            ("Дедлайн в марте, нет, в апреле.", "Дедлайн в апреле."),
            ("Отправь это в понедельник, ой, во вторник утром.", "Отправь это во вторник утром."),
            ("Нам нужно 5, точнее, 6 ноутбуков.", "Нам нужно 6 ноутбуков."),
            ("Позвони мне в пятницу, хотя нет, в четверг.", "Позвони мне в четверг."),
            ("Бюджет 200, нет, триста тысяч.", "Бюджет триста тысяч."),
            ("Презентация в четверг, то есть в пятницу.", "Презентация в пятницу."),
            ("я улетаю в воскресенье вернее в субботу", "я улетаю в субботу"),
            ("Закажи три варианта, нет, пять вариантов.", "Закажи пять вариантов."),
            ("Мы встречаемся завтра, нет, послезавтра.", "Мы встречаемся послезавтра."),
        ])
    }

    /// Nothing is lost when the correction could be something else.
    func testKeepsWhatCouldBeMeant() {
        let kept = [
            "Not on Tuesday, no, on Wednesday.",
            "I can't do Tuesday, no, Wednesday.",
            "He said Tuesday, no, Wednesday.",
            "Say Tuesday, no, Wednesday.",
            "One, no, two, yes, three, no.",
            "Let's do Monday, no, Tuesday is better.",
            "It costs $200, no, 300.",
            "Come at 5 p.m., no, 6.",
            "Send two thousand, no, three.",
            "He is twenty-five, no, six.",
            "He is 25, no, 6.",
            "I like the big one, no, two of them.",
            "On Friday, that is, tomorrow.",
            "We may, no, March is better.",
            "Tuesday, no Wednesday meeting this week.",
            "Five, no six people came.",
            "Is it Tuesday? No, Wednesday.",
            "It is Tuesday. No, Wednesday is my day off.",
            "On Tuesday, no, on Tuesday.",
            "At three, no, on Friday.",
            "There are five, no, blue ones.",
            "I need milk, no, bread.",
            "Не во вторник, нет, в среду.",
            "Встреча в 15, то есть в 3 часа.",
            "Приеду в пятницу, то есть завтра.",
            "Он сказал вторник, нет, среда.",
            "Во вторник, нет, среду.",
            "Двести тысяч, нет, триста.",
            "Двадцать пять, нет, шесть.",
            "Вопрос один, нет, два, да.",
            "На среду, нет, на четверг есть.",
            "",
            "Tuesday,",
            "Tuesday, no,",
            "Tuesday, no, ",
        ]
        check(kept.map { ($0, $0) })
    }

    func testLayoutAndQuotesSurvive() {
        check([
            ("Plan:\nTuesday, no, Wednesday.\nDone.", "Plan:\nWednesday.\nDone."),
            ("  At five, no, at six.  ", "  At six.  "),
            ("(On Tuesday, no, on Wednesday.)", "(On Tuesday, no, on Wednesday.)"),
            ("See “five, no, six”.", "See “five, no, six”."),
        ])
    }

    func testThePipelineSettlesItAndAMeetingKeepsWhatWasSaid() {
        let said = "Let's meet on Tuesday, um, no, Wednesday."
        XCTAssertEqual(TextPipeline().process(said).text, "Let's meet on Wednesday.")
        let meeting = TextPipeline(spokenCorrections: false).process(said).text
        XCTAssertTrue(meeting.contains("Tuesday"), meeting)
    }

    /// Local measurement on a text of one sentence a line. Prints every change.
    func testMeasureOnAText() throws {
        guard let path = ProcessInfo.processInfo.environment["CHANGE_OF_MIND_TEXT"] else { throw XCTSkip("local") }
        var lines = 0, out = ""
        for line in try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n") {
            lines += 1
            let after = ChangeOfMind.apply(String(line))
            if after != line { out += "MIND\t\(line)\t\(after)\n" }
        }
        try "\(lines) lines\n\(out)".write(toFile: path + ".mind", atomically: true, encoding: .utf8)
    }
}
