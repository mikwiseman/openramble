import XCTest
@testable import DictationCore

/// A taught Latin name inside Russian speech, written the way it was heard.
///
/// The spellings on the left are what Voice 5.1 wrote for these names, so each
/// is a real way to miss.
final class HeardNamesTests: XCTestCase {
    private func spell(_ names: [String], _ text: String) -> String {
        let dictionary = names.map { DictionaryReplacement(spoken: $0, written: $0) }
        return HeardNames.apply(dictionary, to: text, protecting: ProtectedSpanDetector.detect(in: text))
    }

    func testATaughtNameIsWrittenTheWayItWasTaught() {
        let heard = [
            ("Raycast", "Поставь рейкост вместо обычного поиска.", "Поставь Raycast вместо обычного поиска."),
            ("Mixpanel", "Посмотри воронку в микспоннел за неделю.", "Посмотри воронку в Mixpanel за неделю."),
            ("Granola", "Я записываю встречи через Грэнола каждый день.", "Я записываю встречи через Granola каждый день."),
            ("Framer", "перенеси лендинг из фреймер к нам.", "перенеси лендинг из Framer к нам."),
            ("Intercom", "Клиент написал в Интеркэм вчера.", "Клиент написал в Intercom вчера."),
            ("Zendesk", "Обращения приходят в Зендыск ночью.", "Обращения приходят в Zendesk ночью."),
            ("Bitrise", "Сборка упала в Битрайз на третьем шаге.", "Сборка упала в Bitrise на третьем шаге."),
            ("Bernstein", "Проект ведет Борнстайн из Лондона.", "Проект ведет Bernstein из Лондона."),
            ("Kowalski", "Файл прислал Кауолски утром.", "Файл прислал Kowalski утром."),
        ]
        for (name, text, expected) in heard { XCTAssertEqual(spell([name], text), expected) }
    }

    func testACaseEndingIsHeardThrough() {
        XCTAssertEqual(spell(["Raycast"], "Открой это в рейкасте."), "Открой это в Raycast.")
        XCTAssertEqual(spell(["Jenkins"], "Сборка идёт дженкинсом."), "Сборка идёт Jenkins.")
    }

    func testTheRightNameIsChosenAmongMany() {
        let names = ["Raycast", "Framer", "Mixpanel", "Gradle", "Granola", "Jenkins"]
        XCTAssertEqual(spell(names, "Обнови греддл, потом дженкинс."), "Обнови Gradle, потом Jenkins.")
    }

    func testAnOrdinaryRussianWordIsNeverTouched() {
        XCTAssertEqual(spell(["Segment"], "Все события идут в сегмент."), "Все события идут в сегмент.")
        XCTAssertEqual(spell(["Alisa"], "Алиса придёт завтра."), "Алиса придёт завтра.")
        XCTAssertEqual(spell(["Prisma"], "Через призму опыта."), "Через призму опыта.")
        XCTAssertEqual(spell(["Marina", "Anton"], "Марина и Антон спорят."), "Марина и Антон спорят.")
    }

    func testABrandBecomesTheNameThatWasTaught() {
        let names = ["Yandex", "Samsung", "Avito", "Ozon", "Uber", "iPhone", "Wildberries"]
        for (text, expected) in [
            ("Яндекс не открывается.", "Yandex не открывается."),
            ("Оплати в яндексе и на авито.", "Оплати в Yandex и на Avito."),
            ("Озон привёз самсунг.", "Ozon привёз Samsung."),
            ("Закажи на озоне или в убере.", "Закажи на Ozon или в Uber."),
            ("Мой айфон видит вайлдберриз.", "Мой iPhone видит Wildberries."),
        ] { XCTAssertEqual(spell(names, text), expected) }
    }

    func testABrandNobodyTaughtStays() {
        let text = "Яндекс и озон привезли айфон."
        XCTAssertEqual(spell(["Bitrise", "Framer"], text), text)
    }

    func testAWordBesideABrandStays() {
        let names = ["Uber", "Chrome", "Codex", "Familia", "Ozon", "UKassa", "Rust"]
        let text = "Убери это, кроме кодекса. Фамилия в указе, рост в зоне."
        XCTAssertEqual(spell(names, text), text)
    }

    func testAnUnknownWordThatSoundsDifferentStays() {
        let text = "Гранада, петергоф и ковалевской."
        XCTAssertEqual(spell(["Granola", "Peterson", "Kowalski"], text), text)
    }

    /// The recognizer writes a name it does not know in another way each time,
    /// so one taught spelling has to catch the others.
    func testATaughtRussianSpellingCatchesTheOthers() {
        let dictionary = [
            DictionaryReplacement(spoken: "Raycast", written: "Raycast"),
            DictionaryReplacement(spoken: "райкаст", written: "Raycast"),
            DictionaryReplacement(spoken: "молти", written: "Molti"),
        ]
        for (heard, expected) in [
            ("Открой рейкост.", "Открой Raycast."),
            ("Почини сборку моллти.", "Почини сборку Molti."),
            ("Напиши в молте.", "Напиши в Molti."),
        ] { XCTAssertEqual(HeardNames.apply(dictionary, to: heard, protecting: []), expected) }
    }

    /// What somebody wrote down is what the name sounds like, not its letters.
    func testATaughtRussianSpellingIsMeantAsItStands() {
        let dictionary = [
            DictionaryReplacement(spoken: "свифт лай", written: "SwiftLie"),
            // Taught to count only as it stands.
            DictionaryReplacement(spoken: "молти", written: "Molti", allowsPhoneticMatching: false),
        ]
        for text in ["Сатира Свифта смешная.", "Напиши про моллти."] {
            XCTAssertEqual(HeardNames.apply(dictionary, to: text, protecting: []), text)
        }
    }

    func testANameGluedToItsPrepositionIsHeard() {
        XCTAssertEqual(spell(["Raycast"], "Прорейкаст пока ни слова."), "Про Raycast пока ни слова.")
        XCTAssertEqual(spell(["Bitrise"], "Настройки длябитрайз лежат тут."), "Настройки для Bitrise лежат тут.")
        let text = "Приношенье, пронизан и продрейф."
        XCTAssertEqual(spell(["Notion", "Raycast", "Drive"], text), text)
    }

    func testAnotherWordOrPersonIsNotTheName() {
        for (name, text) in [
            ("Gradle", "Он взял кредл."), ("Zendesk", "Купи флешку Сандиск."), ("Claude", "Клод Моне писал пруды."),
            ("Claude", "Включи фильм с Жан-Клодом."), ("Claude", "Клаудия и Клаудию, обои клеют."),
        ] { XCTAssertEqual(spell([name], text), text) }
        XCTAssertEqual(spell(["Claudia"], "Клаудия дома."), "Claudia дома.")
        XCTAssertEqual(spell(["Gradle"], "Сборка в градле."), "Сборка в Gradle.")
        XCTAssertEqual(spell(["Claude"], "Спроси у клода."), "Спроси у Claude.")
    }

    func testWordsAndShortNamesAreNotNames() {
        XCTAssertEqual(spell(["rollback"], "Сделай роллбэк."), "Сделай роллбэк.")
        XCTAssertEqual(spell(["Miro"], "Доска в мыро."), "Доска в мыро.")
    }

    func testANumberAtTheEndIsHeardAsADigitOrAWord() {
        let names = ["Tele2", "Windows 11", "iPhone"]
        XCTAssertEqual(spell(names, "У меня теле два, не ловит."), "У меня Tele2, не ловит.")
        XCTAssertEqual(spell(names, "Теле 2 и Теле2."), "Tele2 и Tele2.")
        XCTAssertEqual(spell(names, "Стоит виндоус одиннадцать."), "Стоит Windows 11.")
        for text in ["Теле, два раза.", "Теле три не бывает."] { XCTAssertEqual(spell(names, text), text) }
    }

    func testAShortBrandIsWrittenTheWayItWasTaught() {
        let text = "Напиши в ВК или включи иви, а не ивы."
        XCTAssertEqual(spell(["VK", "ivi"], text), "Напиши в VK или включи ivi, а не ивы.")
        XCTAssertEqual(spell(["Raycast"], text), text)
        // Read letter by letter these sound the same, and nobody means them.
        XCTAssertEqual(spell(["VC", "WC", "Ivy"], text), text)
    }

    func testANameInAIsHeardInEveryCase() {
        XCTAssertEqual(
            spell(["Yota", "Toyota", "Tesla"], "Отключи йоту, в тойоте и под теслой."),
            "Отключи Yota, в Toyota и под Tesla."
        )
    }

    func testANameIsHeardBesideAHyphen() {
        XCTAssertEqual(
            spell(["Telegram", "Yandex"], "Телеграм-звонок, Яндекс-поиск, по-русски."),
            "Telegram-звонок, Yandex-поиск, по-русски."
        )
    }

    func testUkrainianIsLeftAlone() {
        let text = "Це питання для нього і для неї."
        XCTAssertEqual(spell(["Python"], text), text)
    }

    func testEnglishAndLatinTextIsLeftAlone() {
        let text = "Open Raycast and check the ray cast."
        XCTAssertEqual(spell(["Raycast"], text), text)
    }

    func testThePipelineWritesTheName() {
        let pipeline = TextPipeline(replacements: [DictionaryReplacement(spoken: "Bitrise", written: "Bitrise")])
        XCTAssertEqual(pipeline.process("сборка упала в битрайз").text, "Сборка упала в Bitrise")
    }

    func testTheWordListKnowsRussian() {
        for word in ["сегмент", "неделю", "разговаривали", "понедельник", "призму"] {
            XCTAssertTrue(RussianWords.common.contains(Array(word.utf16)), word)
        }
        for word in ["рейкост", "греддл", "битрайз"] {
            XCTAssertFalse(RussianWords.common.contains(Array(word.utf16)), word)
        }
    }

    /// Set `HEARD_NAMES_TEXT` and `HEARD_NAMES_LIST` to count what the pass changes.
    func testMeasureOnAText() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let text = environment["HEARD_NAMES_TEXT"], let list = environment["HEARD_NAMES_LIST"] else {
            throw XCTSkip("a measurement, run by hand")
        }
        let names = try String(contentsOfFile: list, encoding: .utf8).split(separator: "\n").map(String.init)
        let lines = try String(contentsOfFile: text, encoding: .utf8).split(separator: "\n").map(String.init)
        let dictionary = names.map { DictionaryReplacement(spoken: $0, written: $0) }
        let started = Date()
        let changed = UncheckedBox<[Int: String]>([:])
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: lines.count) { index in
            let result = HeardNames.apply(dictionary, to: lines[index], protecting: [])
            if result != lines[index] { lock.lock(); changed.value[index] = result; lock.unlock() }
        }
        print("HEARD lines \(lines.count) changed \(changed.value.count) seconds \(Date().timeIntervalSince(started))")
        for index in changed.value.keys.sorted().prefix(60) { print("HEARD \(lines[index].prefix(160)) => \(changed.value[index]!.prefix(160))") }
    }
}
