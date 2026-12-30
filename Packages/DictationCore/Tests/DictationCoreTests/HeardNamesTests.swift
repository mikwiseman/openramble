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

    func testACaseEndingIsHeardThrough() {
        XCTAssertEqual(spell(["Raycast"], "Открой это в рейкасте."), "Открой это в Raycast.")
        XCTAssertEqual(spell(["Jenkins"], "Сборка идёт дженкинсом."), "Сборка идёт Jenkins.")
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

    func testANumberAtTheEndIsHeardAsADigitOrAWord() {
        let names = ["Tele2", "Windows 11", "iPhone"]
        XCTAssertEqual(spell(names, "У меня теле два, не ловит."), "У меня Tele2, не ловит.")
        XCTAssertEqual(spell(names, "Теле 2 и Теле2."), "Tele2 и Tele2.")
        XCTAssertEqual(spell(names, "Стоит виндоус одиннадцать."), "Стоит Windows 11.")
        for text in ["Теле, два раза.", "Теле три не бывает."] { XCTAssertEqual(spell(names, text), text) }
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
