@testable import DictationCore
import XCTest

/// Names found in a person's own dictations, and what they do to the next one.
final class OwnNamesTests: XCTestCase {
    func testANameWrittenInLatinTwiceIsFound() {
        let takes = [
            "Мой новый iPhone не видит сеть.",
            "Позвони мне в Telegram, когда iPhone зарядится.",
            "Напиши в Telegram вечером.",
        ]
        XCTAssertEqual(OwnNames.found(in: takes), ["iPhone", "Telegram"])
    }

    func testANameInOneDictationMayBeASlip() {
        XCTAssertEqual(OwnNames.found(in: ["Открой Raycast, потом ещё раз Raycast.", "Проверь почту."]), [])
    }

    func testAnEnglishDictationTeachesNoNames() {
        let takes = [
            "Raphael sent the Figma file. Спасибо.",
            "Ask Raphael about the Figma file. Хорошо.",
        ]
        XCTAssertEqual(OwnNames.found(in: takes), [])
    }

    func testACapitalAtTheStartOfASentenceSaysNothing() {
        let takes = ["Update готов. Cursor завис.", "Update готов! Cursor завис?"]
        XCTAssertEqual(OwnNames.found(in: takes), [])
        XCTAssertEqual(OwnNames.found(in: ["WhatsApp завис.", "Опять завис. WhatsApp упал."]), ["WhatsApp"])
    }

    func testAWordWrittenSmallAsOftenIsAWord() {
        let takes = ["Сделай Deploy сейчас.", "Нужен Deploy вечером.", "Опять deploy упал.", "Этот deploy долгий."]
        XCTAssertEqual(OwnNames.found(in: takes), [])
    }

    func testTheMostUsedSpellingWins() {
        let takes = ["Включи WiFi дома.", "Наш Wi-Fi упал.", "Пароль от Wi-Fi старый."]
        XCTAssertEqual(OwnNames.found(in: takes), ["Wi-Fi"])
    }

    func testANameOfTwoWordsStaysWhole() {
        let takes = ["Я купил это в Maxi Market вчера.", "Доставка из Maxi Market, Huawei и Bosch."]
        XCTAssertEqual(OwnNames.found(in: takes), ["Maxi Market"])
    }

    func testANameMostlyInRussianLettersStaysRussian() {
        let russian = (0..<7).map { "Рафаэлло придёт в \($0) часов." }
        XCTAssertEqual(OwnNames.found(in: russian + ["Письмо от Rafaello пришло.", "Ответь Rafaello сегодня."]), [])
        // A brand is Latin however it is heard.
        let brand = (0..<7).map { "Самсунг сломался \($0) раз." }
        XCTAssertEqual(OwnNames.found(in: brand + ["Мой Samsung новый.", "Почини Samsung сегодня."]), ["Samsung"])
    }

    /// Once a slip became a name, every later take would confirm it.
    func testASlipOfTheRecognizerIsNoName() {
        let slips = ["Письмо от Rafaello пришло.", "Ответь Rafaello сегодня."]
        let said = ["Рафаэлло здесь.", "Где Рафаэлло?", "Рафаэлло придёт."]
        XCTAssertEqual(OwnNames.found(in: slips + said), [])

        let surname = ["Письмо от Kuznetsov пришло.", "Ответь Ivan Kuznetsov сегодня."]
        XCTAssertEqual(OwnNames.found(in: surname), [])
        XCTAssertEqual(OwnNames.found(in: ["Позвони Petrenko.", "Где Petrenko?"]), [])

        // Beside an ordinary word a slip changes nothing.
        let nine = OwnNames.found(in: ["Созвон в Devite утра.", "Встреча в Devite вечера."])
        let pipeline = TextPipeline(context: DictationContext(ownNames: nine))
        XCTAssertEqual(pipeline.process("приду в девять").text, "Приду в девять")
    }

    func testUkrainianAndBulgarianAreLeftAlone() {
        XCTAssertEqual(OwnNames.found(in: ["Мій iPhone не працює.", "Де мій iPhone зараз?"]), [])
    }

    func testNoMoreThanAHundred() {
        let letters = Array("abcdefghijkl")
        let names = letters.flatMap { one in letters.map { "Name\(one)\($0)" } }
        let takes = names.map { "Это \($0) здесь." }
        XCTAssertEqual(OwnNames.found(in: takes + takes).count, 100)
    }

    func testTheNextDictationIsWrittenTheSameWay() {
        let names = OwnNames.found(in: ["Открой Bitrise сейчас.", "Упал Bitrise ночью."])
        let pipeline = TextPipeline(context: DictationContext(ownNames: names))
        XCTAssertEqual(pipeline.process("сборка упала в битрайз").text, "Сборка упала в Bitrise")
        XCTAssertEqual(TextPipeline().process("сборка упала в битрайз").text, "Сборка упала в битрайз")
    }

    func testATaughtNameComesFirst() {
        let taught = [DictionaryReplacement(spoken: "Bitryse", written: "Bitryse")]
        XCTAssertEqual(HeardNames.apply(taught, ownNames: ["Bitrise"], to: "в битрайз", protecting: []), "в Bitryse")
        for spoken in ["Bitrise", "битрейз"] {
            let russian = [DictionaryReplacement(spoken: spoken, written: "Битрайз")]
            XCTAssertEqual(HeardNames.apply(russian, ownNames: ["Bitrise"], to: "в битрайзе", protecting: []), "в битрайзе")
        }
    }

    func testAnOrdinaryWordIsNeverTouched() {
        let text = "Все события идут в сегмент."
        XCTAssertEqual(HeardNames.apply([], ownNames: ["Segment"], to: text, protecting: []), text)
    }

    func testOwnNamesTurnNoOtherStageOn() {
        XCTAssertFalse(DictationContext(ownNames: ["Bitrise"]).isActive)
    }
}
