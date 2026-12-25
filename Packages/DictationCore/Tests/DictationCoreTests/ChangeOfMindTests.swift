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

    /// It has to be clear which words the person takes back.
    func testKeepsEveryWordWhenThePartTakenBackIsNotClear() {
        let kept = [
            // A range or a pair said again: how much of the first goes is not said.
            "Let's meet from 3 to 5, no, from 4 to 6.",
            "Change lines 10 to 20, no, 30 to 40.",
            "We meet on Monday and Wednesday, no, Tuesday and Thursday.",
            "It takes five or six, no, seven or eight days.",
            "Встреча с 3 до 5, нет, с 4 до 6.",
            "Занятия в понедельник и среду, нет, во вторник и четверг.",
            "Размер 5 на 10, нет, 6 на 12.",
            "Занятия в понедельник и в среду, нет, в четверг и в пятницу.",
            // Another preposition does not answer to the words before the first value.
            "We launch at the end of March, no, in April.",
            "We need it by the end of May, no, by June.",
            "We finish in early March, no, in April.",
            "Мы запускаемся в конце марта, нет, в апреле.",
            "Приеду 25 декабря, нет, в январе.",
            "Сдадим к концу мая, нет, к июню.",
            // The second may be only the end of the first.
            "Meet me at 5:30, no, 45.",
            "The bill was 230, no, 40.",
            "It happened in 2015, no, 16.",
            "My flight is at six fifteen, no, twenty.",
            "On May 21st, no, 2nd.",
            "Это стоит сто двадцать, нет, тридцать.",
            "Самолёт в шесть пятнадцать, нет, двадцать.",
            "Номер восемь девятьсот двенадцать, нет, тринадцать.",
            "Приеду 25-го, нет, 6-го.",
            // The first is only the end of a bigger one.
            "We had two hundred and fifty, no, three hundred.",
            "It takes 1 hour 30, no, 2 hours.",
            "He is 6 foot 2, no, 5 foot 11.",
            "Это стоит тысяча пятьсот, нет, две тысячи.",
            "Бюджет 10 000, нет, 15 000.",
            "Бюджет 10\u{00a0}000, нет, 15\u{00a0}000.",
            "Это займёт час тридцать, нет, два часа.",
            // What is left would name another day, or no day.
            "Let's meet the day after tomorrow, no, Friday.",
            "He called the day before yesterday, no, Monday.",
            "Let's meet the day after tomorrow, no, on Friday.",
            "Начнём с понедельника, нет, завтра.",
            "Сдадим к понедельнику, нет, завтра.",
            // An apology, or a day that is taken.
            "We are closed on Sunday, sorry, Monday at nine we open again.",
            "I'm busy on Monday, sorry, Tuesday I can do.",
            "Я занят в понедельник, извини, во вторник смогу.",
            "Мы закрыты в воскресенье, извините, в понедельник открываемся в девять.",
            "Вряд ли в понедельник, нет, во вторник.",
            // The second opens its own clause, or joins the first.
            "Let's do Monday, no, Tuesday I'm busy.",
            "I work on Saturday, actually Sunday too.",
            "Давай в понедельник, нет, во вторник я занят.",
            "Давай в понедельник, нет, во вторник у меня врач.",
            // More exact, not another: the words before the first would become false.
            "We have over 200, actually 230 users.",
            "It took less than 10, actually 7 minutes.",
            "Пришло почти 100, точнее 97 человек.",
            "Уложимся меньше чем в 10, точнее в 7 минут.",
            // "То есть" that explains.
            "Нужно сдать до пятницы, то есть в четверг.",
            "На следующий день после вторника, то есть в среду.",
            // Words that also give an order.
            "If the font size is 12, make that 14.",
            "If the value is 0, make that 1.",
            "Press 1, wait, 5 seconds, then press 2.",
            "Нажми 1, подожди, 5 секунд, потом нажми 2.",
            // A "not" said again.
            "Not five, no, not six.",
            "No meetings Monday, no, no meetings Tuesday.",
            "Не в пятницу, нет, не в субботу.",
            "Не пять, нет, не шесть, а семь.",
            // An answer to each.
            "Question one, no, question two, no, question three, no.",
            "Monday, no, Tuesday, no, Wednesday, maybe.",
            "Вопрос 1, нет, вопрос 2, нет, вопрос 3, нет.",
            "Понедельник, нет, вторник, нет, среда, возможно.",
            // "Точнее" that compares.
            "GPT 5 точнее 4.",
            "Метод 2 точнее 1.",
            // A keycap is a picture, not a digit.
            "5\u{fe0f}\u{20e3}, no, 6\u{fe0f}\u{20e3}.",
        ]
        check(kept.map { ($0, $0) })
    }

    func testOneWholeValueForAnotherStillGoes() {
        check([
            ("Let's meet from 3 to 5, no, 6.", "Let's meet from 3 to 6."),
            ("From Monday to Wednesday, no, to Thursday.", "From Monday to Thursday."),
            ("We had one hundred and twenty, no, one hundred and thirty.", "We had one hundred and thirty."),
            ("It costs 100, no, 50 dollars.", "It costs 50 dollars."),
            ("I need 15, no, 9 chairs.", "I need 9 chairs."),
            ("Invite twenty-five, no, thirty people.", "Invite thirty people."),
            ("Meet me at 5:30, no, 6.", "Meet me at 6."),
            ("On May 5, no, 6.", "On May 6."),
            ("On the 15th, no, the 9th.", "On the 9th."),
            ("Come at around 5, no, 6.", "Come at around 6."),
            ("Two thousand five hundred, no, three thousand.", "Three thousand."),
            ("С понедельника по среду, нет, по четверг.", "С понедельника по четверг."),
            ("Созвонимся завтра, нет, в четверг.", "Созвонимся в четверг."),
            ("Счёт на сто пятьдесят, нет, двести рублей.", "Счёт на двести рублей."),
            ("Это займёт час тридцать, нет, час сорок.", "Это займёт час сорок."),
            ("5 мая, нет, июня.", "5 июня."),
            ("Пригласи двадцать пять, нет, тридцать человек.", "Пригласи тридцать человек."),
        ])
    }

    func testASumAndWhatItComesToBothStay() {
        check([
            ("0,08 умножу на 20. Нет, 1,6.", "0,08 умножу на 20. Нет, 1,6."),
            ("48 плюс 12, нет, 60.", "48 плюс 12, нет, 60."),
            ("6 на 8, ой, 48.", "6 на 8, ой, 48."),
            ("It is 5 times 3, sorry, 15.", "It is 5 times 3, sorry, 15."),
            ("100 divided by 4, sorry, 25.", "100 divided by 4, sorry, 25."),
            ("Перенеси звонок с 3 на 5, нет, 6.", "Перенеси звонок с 3 на 6."),
            ("Перенеси дела на 5, нет, 6.", "Перенеси дела на 6."),
            ("Умножь на 6, нет, на 7.", "Умножь на 7."),
            ("Скидка минус 5, ой, 10 процентов.", "Скидка минус 10 процентов."),
        ])
    }

    func testMathInAnEarlierSentenceCannotBlockACorrection() {
        let pipeline = TextPipeline()
        XCTAssertEqual(pipeline.process("Divide evenly. Arrive by 5, no, 6.").text, "Divide evenly. Arrive by 6.")
        XCTAssertEqual(pipeline.process("Раздели поровну. Встреча на 5, нет, 6.").text, "Раздели поровну. Встреча на 6.")
    }

    func testChangingANumberKeepsOnlyTheCorrection() {
        let pipeline = TextPipeline()
        for change in [
            "Поменяй", "Исправь", "Замените", "Заменить", "Поменяй цену", "Перенесите пункт",
            "Переставьте задачу", "Изменить значение",
        ] {
            XCTAssertEqual(pipeline.process("\(change) 12 на 15, нет, 16.").text, "\(change) 12 на 16.")
        }
        XCTAssertEqual(pipeline.process("Divide the bill by 3, no, 4.").text, "Divide the bill by 4.")
        for sum in ["Умножьте 12 на 15, нет, 180.", "Сколько будет 6 на 8, ой, 48.", "Раздели 12 на 3, нет, 4."] {
            XCTAssertEqual(pipeline.process(sum).text, sum)
        }
    }

    func testMovingAnAppointmentIsNotMultiplication() {
        check([
            ("Перенеси встречу в 12 на 5, нет, 6.", "Перенеси встречу в 12 на 6."),
            ("Переставь задачу 12 на 5, нет, 6.", "Переставь задачу 12 на 6."),
            ("Замени 12 на 5, нет, 6.", "Замени 12 на 6."),
            ("Переставь 12 на 5, нет, 6.", "Переставь 12 на 6."),
            ("Подели счёт на 3, нет, 4.", "Подели счёт на 4."),
        ])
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
