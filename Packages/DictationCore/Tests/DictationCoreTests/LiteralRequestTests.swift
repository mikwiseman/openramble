import XCTest
@testable import DictationCore

final class LiteralRequestTests: XCTestCase {
    private func assertLiteral(_ phrases: [String], line: UInt = #line) {
        for mode in PromptMode.allCases {
            let path = TextPipeline(allowPressReturnCommand: true, mode: mode)
            for phrase in phrases {
                let output = path.process(phrase)
                XCTAssertNil(output.command, "\(mode) • \(phrase)", line: line)
                XCTAssertEqual(output.text, phrase, "\(mode) • \(phrase)", line: line)
            }
        }
    }

    func testBothAmountsStayWhenRequested() {
        assertLiteral([
            "Record both prices, 30 euros, no, 40 euros.",
            "Keep both numbers. 15, sorry, 16.",
            "Оставь обе цены. 15 евро, нет, 16 евро.",
            "Сохрани оба числа. 15, нет, 16.",
        ])
    }

    func testANegationOrAnEarlierRequestStillAllowsCorrectionsAndSending() {
        for mode in PromptMode.allCases {
            let path = TextPipeline(allowPressReturnCommand: true, mode: mode)
            for (phrase, expected) in [
                ("Do not keep both numbers. 15, sorry, 16.",
                 "Do not keep both numbers. 16."),
                ("Не оставляй обе цены. 15 евро, нет, 16 евро.",
                 "Не оставляй обе цены. 16 евро."),
                ("Keep both numbers. The meeting ended. I need 15, no, 9 chairs.",
                 "Keep both numbers. The meeting ended. I need 9 chairs."),
                ("Оставь обе цены. Встреча прошла. Купи пять, нет, семь книг.",
                 "Оставь обе цены. Встреча прошла. Купи семь книг."),
            ] {
                let output = path.process(phrase)
                XCTAssertNil(output.command, phrase)
                XCTAssertEqual(output.text, expected, phrase)
            }
            let offer = path.process("Quote this price for Friday, sorry, Tuesday. Send it.")
            XCTAssertEqual(offer.text, "Quote this price for Tuesday.")
            XCTAssertEqual(offer.command, .pressReturn)
        }
    }

    func testVerbatimDraftKeepsHesitationsAndConditionalAmounts() {
        assertLiteral([
            "Repeat verbatim the following words. Seven, uh, no, eleven envelopes.",
            "Запиши дословно. Девять, э, нет, десять пустых рамок без стекла.",
            "Repeat verbatim the following words. You may raise the cap by €20, no, €30 only if the backup fails.",
        ])
    }

    func testVerbatimDraftCannotSubmitItself() {
        assertLiteral([
            "Repeat verbatim the following words. Draft ready. Send it.",
            "Write verbatim. git status dash dash short. Send it.",
            "Quote this. 30 euros, no, 40 euros. Send it.",
            "Запиши дословно. План готов. Отправь.",
            "Repeat verbatim the following words. Send it.",
            "Запиши дословно. Отправь.",
        ])
    }

    func testOnlyTheRequestedWordsStayLiteral() {
        let pipeline = TextPipeline(mode: .prose)
        for phrase in [
            "Quote this we meet on Friday, sorry, Saturday.",
            "Скажи понедельник, точнее, среда, именно как написано.",
            "Пожалуйста, запиши дословно мы созвонимся в четверг, вернее, в воскресенье.",
            "Quote this Can we move the, can we move the table outside?",
            "Скажи дословно Нам нужно посмотреть на, нам нужно посмотреть на последний чертёж.",
            "I need both dates in the record. Move the call to Wednesday, sorry, Friday.",
            "Мне нужны обе даты в записи. Перенеси встречу на четверг, вернее, на субботу.",
            "Quote this I I need the ladder now.",
            "«Мы отдадим два, нет, три листа завтра».",
            "«Мы уезжаем в четверг, точнее, в пятницу утром».",
            "Copy the phrase Lunch costs five, no, eight pounds per person.",
            "Скопируй фразу Самолёты летят в субботу, точнее, в среду до рассвета.",
            "Transcribe verbatim We visited five, no, nine times.",
            "Повтори дословно Мы были там два, нет, три раза.",
            "Повтори дословно В комнате пять, нет, семь растений.",
            "Скопируй фразу На столе пять, нет, семь книг.",
            "Copy the phrase On stage there are five, no, eight chairs.",
        ] {
            XCTAssertEqual(pipeline.run(phrase).output.text, phrase, phrase)
        }
    }

    func testRecipientCountAfterANamedPhraseCanStillBeCorrected() {
        let pipeline = TextPipeline(mode: .prose)
        let quoted = "Copy this phrase: Good morning to five, no, seven people."
        XCTAssertEqual(pipeline.process(quoted).text, quoted)
        XCTAssertEqual(
            pipeline.process("Copy this phrase Good morning to five, no, seven people.").text,
            "Copy this phrase Good morning to seven people."
        )
        XCTAssertEqual(
            pipeline.process("Copy this phrase Good morning into five, no, seven files.").text,
            "Copy this phrase Good morning into seven files."
        )
    }

    func testKeepCorrectingOrdinarySpeechNextToLiteralWords() {
        let pipeline = TextPipeline(mode: .prose)
        for (phrase, expected) in [
            ("“We travel on Friday, sorry, on Monday after lunch.”",
             "\"We travel on Friday, sorry, on Monday after lunch.\""),
            ("Quote this “Good morning,” then leave on Friday, sorry, Saturday.",
             "Quote this \"Good morning,\" then leave on Saturday."),
            ("Quote this price for Friday, sorry, Tuesday.",
             "Quote this price for Tuesday."),
            ("I need both dates corrected. Move it to Wednesday, sorry, Friday.",
             "I need both dates corrected. Move it to Friday."),
            ("Оставь обе даты? Мы пойдём в среду, точнее, в пятницу.",
             "Оставь обе даты? Мы пойдём в пятницу."),
            ("Quote this We meet on Friday, sorry, Saturday. Move the call to Wednesday, sorry, Friday.",
             "Quote this We meet on Friday, sorry, Saturday. Move the call to Friday."),
            ("Сохрани обе даты. Я нашёл шесть, нет, восемь книг в шкафу.",
             "Сохрани обе даты. Я нашёл восемь книг в шкафу."),
            ("I can quote the price. Book a table for six, no, eight.",
             "I can quote the price. Book a table for eight."),
            ("Перенеси встречу на четверг, вернее, на субботу.",
             "Перенеси встречу на субботу."),
            ("Do not keep both dates. Move it to Wednesday, sorry, Friday.",
             "Do not keep both dates. Move it to Friday."),
            ("Мне нужны обе даты. Встреча прошла. Мы пойдём в среду, точнее, в пятницу.",
             "Мне нужны обе даты. Встреча прошла. Мы пойдём в пятницу."),
            ("Can we move the, can we move the table outside?",
             "Can we move the table outside?"),
            ("Write exactly five, no, ten lines.",
             "Write exactly ten lines."),
            ("Keep the phrase for Saturday, sorry, for Sunday.",
             "Keep the phrase for Sunday."),
            ("Сохрани слова в файле в среду, точнее, в пятницу.",
             "Сохрани слова в файле в пятницу."),
            ("Оставь слова до четверга, точнее, до пятницы.",
             "Оставь слова до пятницы."),
            ("Copy the phrase to the report on Wednesday, sorry, on Friday.",
             "Copy the phrase to the report on Friday."),
            ("Copy the phrase from our list on Sunday, sorry, on Wednesday.",
             "Copy the phrase from our list on Wednesday."),
            ("Скопируй фразу Анны в среду, вернее, в четверг.",
             "Скопируй фразу Анны в четверг."),
            ("Скопируй фразу номер три, нет, семь.",
             "Скопируй фразу номер семь."),
            ("Copy the phrase five, no, seven times.",
             "Copy the phrase seven times."),
            ("Скопируй фразу в письмо в среду, точнее, в пятницу.",
             "Скопируй фразу в письмо в пятницу."),
            ("Copy this phrase Hello five, no, eight times.",
             "Copy this phrase Hello eight times."),
            ("Скопируй фразу Привет два, нет, пять раз.",
             "Скопируй фразу Привет пять раз."),
            ("Copy this phrase Great results into my file on Sunday, sorry, on Thursday.",
             "Copy this phrase Great results into my file on Thursday."),
            ("Скопируй фразу Доброе утро на плакат в среду, вернее, в пятницу.",
             "Скопируй фразу Доброе утро на плакат в пятницу."),
            ("Transcribe verbatim from page six, no, page nine.",
             "Transcribe verbatim from page 9."),
            ("Copy verbatim chapter five, no, seven.",
             "Copy verbatim chapter 7."),
            ("Repeat verbatim two, no, three times.",
             "Repeat verbatim three times."),
            ("Скажи дословно два, нет, три раза.",
             "Скажи дословно три раза."),
            ("Запиши дословно в книгу в среду, вернее, в пятницу.",
             "Запиши дословно в книгу в пятницу."),
            ("Запиши слово в слово со страницы три, нет, семь.",
             "Запиши слово в слово со страницы семь."),
            ("Повтори дословно В файл пять, нет, семь раз.",
             "Повтори дословно В файл семь раз."),
            ("Повтори дословно В строку пять, нет, семь из списка.",
             "Повтори дословно В строку семь из списка."),
            ("Transcribe verbatim On page five, no, eight of the report.",
             "Transcribe verbatim On page 8 of the report."),
        ] {
            XCTAssertEqual(pipeline.run(phrase).output.text, expected, phrase)
        }
    }
}
