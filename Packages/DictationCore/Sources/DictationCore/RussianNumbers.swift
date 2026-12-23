import Foundation

/// Writes a Russian number said in words the way it is written: in digits.
///
/// The recognizer writes most Russian numbers in digits itself, but not every
/// time. On the FLEURS Russian test set, read by people, 30% of the sentences
/// with a number came back with at least one of them in words, and the same
/// sentence read by two people came back as "25 листовок" and "двадцать пять
/// листовок". This stage makes the rest look like what the recognizer writes
/// when it gets it right. Digits do not decline, so a number in any case
/// becomes the same digits and the words around it keep their endings.
///
/// - Ten and above: "сорок пять стульев" becomes "45 стульев", "с десяти до
///   восемнадцати" becomes "с 10 до 18". A round number with one scale word
///   keeps that word, as the recognizer does: "пятнадцать тысяч рублей"
///   becomes "15 тысяч рублей", "три миллиона" becomes "3 миллиона". Any
///   other number is written whole: "тысяча двести" is "1200", "миллион
///   двести тысяч" is "1 200 000", grouped by a space from five digits on.
/// - Below ten, only with a unit, money or a percent ("пять килограммов" is
///   "5 килограммов", "двадцать процентов" is "20%") or beside a number that
///   became digits ("от пяти до пятнадцати" is "от 5 до 15"). Otherwise it
///   stays a word, as in written Russian: "погибли два человека".
/// - Times after a preposition: "в четырнадцать тридцать" is "в 14:30", "на
///   шестнадцать ноль ноль" is "на 16:00", "в девять утра" is "в 9 утра".
/// - Dates and years, which are said as ordinals: "двадцать пятого декабря" is
///   "25 декабря", "двенадцатого числа" is "12 числа", "в тысяча девятьсот
///   девяносто первом году" is "в 1991 году".
/// - Any other ordinal from eleven on, in digits with the ending that was said,
///   as Russian writes it: "на сорок втором этаже" is "на 42-м этаже", "до
///   девятнадцатой версии" is "до 19-й версии", "двадцать пятого" is
///   "25-го", and the decades "в девяностых" and "двухтысячные" are "в 90-х"
///   and "2000-е", also before "числа": "двадцатые числа" is "20-е числа". A
///   century or a millennium takes Roman numerals, and so does every ordinal
///   in a list that ends in one: "в двадцать первом веке" is "в XXI веке",
///   "одиннадцатый, двенадцатый и тринадцатый века" is "XI, XII и XIII века".
///   Ordinals below eleven, a round one said as one word ("в сотый раз"), and
///   a name, which is a capitalised ordinal or one after a capitalised word
///   inside a sentence ("Людовик Четырнадцатый", "при Людовике
///   четырнадцатом"), stay words.
/// - "минус" and "плюс" before a number are its sign: "минус десять градусов"
///   is "-10 градусов", "от минус пяти до плюс десяти" is "от -5 до +10".
///   After a number ("15 минус 13", "100 тысяч плюс 20%") or another sign
///   ("плюс минус 5") they stay words.
/// - Decimals said as decimals: "три целых четырнадцать сотых" is "3,14", "два с
///   половиной миллиона" is "2,5 миллиона", "полтора процента" is "1,5%",
///   "тридцать шесть и шесть" at the end of a sentence is "36,6", "три
///   запятая пять" is "3,5", "версия два точка ноль" is "версия 2.0".
/// - A range: "десять пятнадцать минут" is "10–15 минут". Two numbers from
///   ten up that are not a range, or three numbers or more in a row, are a
///   phone number or a code: "сто двадцать три четыреста пятьдесят шесть" is
///   "123 456", "четыре семь два девять" is "4729". After a name that has
///   versions or the word "порт" it is one number: "питон три двенадцать" is
///   "питон 3.12", "порт восемьдесят восемьдесят" is "порт 8080".
///
/// A scale word on its own stays a word, since "тысячи людей" means many
/// people and not a thousand. So do "сорока" alone (a magpie) and "сто" in
/// "сто раз" and "на все сто". Ukrainian and Bulgarian text is left alone
/// (`CyrillicLanguage`), since many number words are spelled the same there.
enum RussianNumbers {
    static func write(_ text: String) -> String {
        guard !CyrillicLanguage.isNotRussian(text) else { return text }
        var pieces = WrittenForms.Pieces(text)
        guard pieces.items.contains(where: { piece in
            !piece.locked
                && (Self.isNumberWord(piece.word) || Self.percentWords.contains(piece.word) || Self.signs[piece.word] != nil)
        }) else { return text }
        let replacements = Reader(items: pieces.items).replacements()
        for replacement in replacements.sorted(by: { $0.start > $1.start }) {
            let tail = pieces.items[replacement.end].tail
            pieces.items[replacement.start].text = replacement.text + tail
            if replacement.end > replacement.start {
                pieces.items.removeSubrange((replacement.start + 1)...replacement.end)
            }
        }
        let signed = writeSigns(&pieces.items)
        return replacements.isEmpty && !signed ? text : pieces.rendered
    }

    // MARK: Signs

    static let signs: [String: String] = ["минус": "-", "плюс": "+"]

    /// "минус 10 градусов" is "-10 градусов", "плюс 5" is "+5". After a
    /// number it is arithmetic ("15 минус 3") and stays a word.
    static func writeSigns(_ items: inout [WrittenForms.Piece]) -> Bool {
        var changed = false
        var index = 0
        while index + 1 < items.count {
            let piece = items[index]
            if let sign = signs[piece.word], !piece.locked, piece.tail.isEmpty, !items[index + 1].locked,
               isPlainNumber(items[index + 1].core) || isPhone(items[index + 1].core),
               index == 0 || !endsInNumber(items[index - 1]), index == 0 || signs[items[index - 1].word] == nil {
                items[index].text = sign + items[index + 1].text
                items.remove(at: index + 1)
                changed = true
            }
            index += 1
        }
        return changed
    }

    /// "15", "пятнадцать", "100 тысяч": after one, a sign is arithmetic.
    static func endsInNumber(_ piece: WrittenForms.Piece) -> Bool {
        let last = piece.core.split(separator: " ").last.map(String.init) ?? piece.core
        return isPlainNumber(last) || isNumberWord(last.lowercased())
    }

    /// A number as written: "10", "3,5", "1.5", "20%".
    static func isPlainNumber(_ core: String) -> Bool {
        let number = core.hasSuffix("%") ? String(core.dropLast()) : core
        guard let first = number.first, let last = number.last, first.isASCII, first.isNumber, last.isASCII,
              last.isNumber else { return false }
        return number.allSatisfy { ($0.isASCII && $0.isNumber) || $0 == "," || $0 == "." }
    }

    /// "7 912 345 67 89", "7-812-321-4560".
    static func isPhone(_ core: String) -> Bool {
        func isDigit(_ byte: UInt8) -> Bool { (0x30...0x39).contains(byte) }
        guard let first = core.utf8.first, let last = core.utf8.last, isDigit(first), isDigit(last) else { return false }
        return core.utf8.allSatisfy { isDigit($0) || $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "-") }
            && core.utf8.count(where: isDigit) >= 10
    }

    // MARK: Words

    enum Kind { case zero, unit, teen, tens, hundred, scale }

    struct Word {
        let value: Int
        let kind: Kind
        let ordinal: Bool
    }

    static func isNumberWord(_ word: String) -> Bool {
        cardinals[word] != nil || ordinal(word) != nil || halves.contains(word)
    }

    static func lookUp(_ word: String) -> Word? {
        if let cardinal = cardinals[word] { return cardinal }
        if let value = ordinal(word) {
            return Word(value: value, kind: kind(of: value), ordinal: true)
        }
        return nil
    }

    static func kind(of value: Int) -> Kind {
        switch value {
        case 0: .zero
        case 1...9: .unit
        case 10...19: .teen
        case 20...99: .tens
        case 100...999: .hundred
        default: .scale
        }
    }

    /// Every case of every cardinal number word.
    static let cardinals: [String: Word] = {
        let forms: [(Int, [String])] = [
            (0, ["ноль", "нуль", "ноля", "нуля", "нолю", "нулю", "нолём", "нолем", "нулём", "нулем", "ноле", "нуле"]),
            (1, ["один", "одна", "одно", "одни", "одного", "одной", "одному", "одним", "одном", "одну", "одною", "одних", "одними"]),
            (2, ["два", "две", "двух", "двум", "двумя"]),
            (3, ["три", "трёх", "трех", "трём", "трем", "тремя"]),
            (4, ["четыре", "четырёх", "четырех", "четырём", "четырем", "четырьмя"]),
            (5, ["пять", "пяти", "пятью"]),
            (6, ["шесть", "шести", "шестью"]),
            (7, ["семь", "семи", "семью"]),
            (8, ["восемь", "восьми", "восемью", "восьмью"]),
            (9, ["девять", "девяти", "девятью"]),
            (10, ["десять", "десяти", "десятью"]),
            (11, ["одиннадцать", "одиннадцати", "одиннадцатью"]),
            (12, ["двенадцать", "двенадцати", "двенадцатью"]),
            (13, ["тринадцать", "тринадцати", "тринадцатью"]),
            (14, ["четырнадцать", "четырнадцати", "четырнадцатью"]),
            (15, ["пятнадцать", "пятнадцати", "пятнадцатью"]),
            (16, ["шестнадцать", "шестнадцати", "шестнадцатью"]),
            (17, ["семнадцать", "семнадцати", "семнадцатью"]),
            (18, ["восемнадцать", "восемнадцати", "восемнадцатью"]),
            (19, ["девятнадцать", "девятнадцати", "девятнадцатью"]),
            (20, ["двадцать", "двадцати", "двадцатью"]),
            (30, ["тридцать", "тридцати", "тридцатью"]),
            (40, ["сорок", "сорока"]),
            (50, ["пятьдесят", "пятидесяти", "пятьюдесятью"]),
            (60, ["шестьдесят", "шестидесяти", "шестьюдесятью"]),
            (70, ["семьдесят", "семидесяти", "семьюдесятью"]),
            (80, ["восемьдесят", "восьмидесяти", "восемьюдесятью", "восьмьюдесятью"]),
            (90, ["девяносто", "девяноста"]),
            (100, ["сто", "ста"]),
            (200, ["двести", "двухсот", "двумстам", "двумястами", "двухстах"]),
            (300, ["триста", "трёхсот", "трехсот", "трёмстам", "тремстам", "тремястами", "трёхстах", "трехстах"]),
            (400, ["четыреста", "четырёхсот", "четырехсот", "четырёмстам", "четыремстам", "четырьмястами", "четырёхстах", "четырехстах"]),
            (500, ["пятьсот", "пятисот", "пятистам", "пятьюстами", "пятистах"]),
            (600, ["шестьсот", "шестисот", "шестистам", "шестьюстами", "шестистах"]),
            (700, ["семьсот", "семисот", "семистам", "семьюстами", "семистах"]),
            (800, ["восемьсот", "восьмисот", "восьмистам", "восемьюстами", "восьмьюстами", "восьмистах"]),
            (900, ["девятьсот", "девятисот", "девятистам", "девятьюстами", "девятистах"]),
            (1_000, ["тысяча", "тысячи", "тысяче", "тысячу", "тысячей", "тысячею", "тысяч", "тысячам", "тысячами", "тысячах"]),
            (1_000_000, ["миллион", "миллиона", "миллиону", "миллионом", "миллионе", "миллионы", "миллионов", "миллионам", "миллионами", "миллионах"]),
            (1_000_000_000, ["миллиард", "миллиарда", "миллиарду", "миллиардом", "миллиарде", "миллиарды", "миллиардов", "миллиардам", "миллиардами", "миллиардах"]),
        ]
        var table: [String: Word] = [:]
        for (value, words) in forms {
            for word in words {
                table[word] = Word(value: value, kind: kind(of: value), ordinal: false)
            }
        }
        return table
    }()

    /// Ordinal stems; an ordinal is a stem and an adjective ending.
    static let ordinalStems: [(String, Int)] = [
        ("перв", 1), ("втор", 2), ("четвёрт", 4), ("четверт", 4), ("пят", 5), ("шест", 6), ("седьм", 7),
        ("восьм", 8), ("девят", 9), ("десят", 10), ("одиннадцат", 11), ("двенадцат", 12), ("тринадцат", 13),
        ("четырнадцат", 14), ("пятнадцат", 15), ("шестнадцат", 16), ("семнадцат", 17), ("восемнадцат", 18),
        ("девятнадцат", 19), ("двадцат", 20), ("тридцат", 30), ("сороков", 40), ("пятидесят", 50),
        ("шестидесят", 60), ("семидесят", 70), ("восьмидесят", 80), ("девяност", 90), ("сот", 100),
        ("двухсот", 200), ("трёхсот", 300), ("трехсот", 300), ("четырёхсот", 400), ("четырехсот", 400),
        ("пятисот", 500), ("шестисот", 600), ("семисот", 700), ("восьмисот", 800), ("девятисот", 900),
        ("тысячн", 1_000), ("двухтысячн", 2_000),
    ]

    /// Singular endings only: a day and a year are one of something, and
    /// the plural "сотых" and "десятых" are fractions.
    static let ordinalEndings: Set<String> = ["ый", "ой", "ого", "ому", "ым", "ом", "ая", "ую", "ое"]

    static let thirdForms: Set<String> = [
        "третий", "третьего", "третьему", "третьим", "третьем", "третья", "третьей", "третью", "третье",
    ]

    /// Plural endings, read only for the decades ("девяностые", "в двадцатых")
    /// and the two thousands, since "десятых" and "сотых" are fractions.
    static let pluralEndings: Set<String> = ["ые", "ых", "ым", "ыми"]

    /// The plural endings that only a decade has; "двадцатым" is also one day.
    static let decadeEndings = ["ые", "ых", "ыми"]

    static func ordinal(_ word: String) -> Int? {
        if thirdForms.contains(word) { return 3 }
        for (stem, value) in ordinalStems where word.hasPrefix(stem) {
            let ending = String(word.dropFirst(stem.count))
            if ordinalEndings.contains(ending) { return value }
            if pluralEndings.contains(ending), (20...90).contains(value) || value == 2_000 { return value }
        }
        return nil
    }

    /// The ending written after an ordinal's digits, from the ending said:
    /// "втором" is "-м", "двадцать пятого" is "-го", "девятнадцатой" is "-й".
    static func ordinalSuffix(_ word: String) -> String? {
        let endings: [(String, String)] = [
            ("ого", "го"), ("его", "го"), ("ому", "му"), ("ему", "му"), ("ыми", "ми"), ("ими", "ми"),
            ("ый", "й"), ("ий", "й"), ("ой", "й"), ("ей", "й"), ("ым", "м"), ("им", "м"), ("ом", "м"),
            ("ем", "м"), ("ая", "я"), ("яя", "я"), ("ья", "я"), ("ую", "ю"), ("юю", "ю"), ("ью", "ю"),
            ("ое", "е"), ("ее", "е"), ("ье", "е"), ("ые", "е"), ("ие", "е"), ("ых", "х"), ("их", "х"),
        ]
        return endings.first { word.hasSuffix($0.0) }?.1
    }

    /// What a Roman numeral counts in Russian: "в XXI веке", "II тысячелетие".
    static let centuryWords: Set<String> = [
        "век", "века", "веку", "веком", "веке", "веков", "векам", "веками", "веках", "столетие", "столетия",
        "столетию", "столетием", "столетии", "тысячелетие", "тысячелетия", "тысячелетию", "тысячелетием",
        "тысячелетии",
    ]

    static func roman(_ value: Int) -> String {
        var rest = value
        var result = ""
        for (amount, letters) in [(10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")] {
            while rest >= amount {
                result += letters
                rest -= amount
            }
        }
        return result
    }

    /// "полтора часа", "полторы тысячи", "полутора процентов".
    static let halves: Set<String> = ["полтора", "полторы", "полутора"]

    static let percentWords: Set<String> = [
        "процент", "процента", "проценту", "процентом", "проценте", "проценты", "процентов", "процентам",
        "процентами", "процентах",
    ]

    /// Units and money: a number below ten is written in digits before them.
    static let unitWords: Set<String> = {
        var words: Set<String> = [
            "рубль", "рубля", "рублю", "рублём", "рублем", "рубле", "рубли", "рублей", "рублям", "рублями", "рублях",
            "евро", "копейка", "копейки", "копейке", "копейку", "копейкой", "копеек", "копейкам", "копейками",
            "копейках", "тонна", "тонны", "тонне", "тонну", "тонной", "тонн", "тоннам", "тоннами", "тоннах",
            "штука", "штуки", "штуке", "штуку", "штукой", "штук", "штукам", "штуками", "штуках",
            "км", "кг", "см", "мм", "мл", "гб", "мб", "тб", "кб", "ггц", "мгц", "мач", "квт", "вт",
        ]
        let masculine = [
            "метр", "километр", "сантиметр", "миллиметр", "килограмм", "грамм", "литр", "миллилитр", "градус",
            "байт", "килобайт", "мегабайт", "гигабайт", "терабайт", "дюйм", "доллар", "цент", "фунт", "юань",
            "килобит", "мегабит", "гигабит", "ватт", "киловатт",
        ]
        for stem in masculine {
            for ending in ["", "а", "у", "ом", "е", "ы", "ов", "ам", "ами", "ах"] { words.insert(stem + ending) }
        }
        // "юаней", "юаня": the stem ends in a soft sign in the other cases.
        words.formUnion(["юаня", "юаню", "юанем", "юане", "юани", "юаней", "юаням", "юанями", "юанях"])
        return words
    }()

    /// Months in the genitive: the only case a date takes after a day.
    static let months: Set<String> = [
        "января", "февраля", "марта", "апреля", "мая", "июня", "июля", "августа", "сентября", "октября",
        "ноября", "декабря",
    ]

    static let yearWords: Set<String> = ["год", "года", "году", "годом", "годе"]

    /// After an hour: "в девять утра". Not "дня", since "на два дня" is a
    /// length of time.
    static let partsOfDay: Set<String> = ["утра", "вечера", "ночи"]

    /// What has a number for its name: "глава три". The forms with "в" and
    /// "на" are left out: "в квартире пять" may count people.
    static let numbered: Set<String> = [
        "глава", "главу", "страница", "страницу", "квартира", "квартиру", "подъезд", "корпус", "кабинет", "пункт",
        "шаг", "слайд", "версия", "версию", "вариант", "серия", "серию", "сезон", "палата", "палату", "рисунок",
        "таблица", "таблицу",
    ]

    /// Words a time follows: "в 14:30", "к 9:30", "на 16:00".
    static let timePrepositions: Set<String> = [
        "в", "во", "к", "ко", "до", "после", "около", "на", "с", "со", "по", "от",
    ]

    /// What two numbers in a row count when they are a range, not a time:
    /// "на десять пятнадцать минут".
    static let countedWords: Set<String> = [
        "минута", "минуты", "минуту", "минут", "минутами", "минутах", "секунда", "секунды", "секунду", "секунд",
        "час", "часа", "часов", "часам", "часами", "день", "дня", "дней", "дням", "днями", "неделя", "недели",
        "недель", "месяц", "месяца", "месяцев", "год", "года", "лет", "раз", "раза", "человек", "человека",
    ]

    /// Words that tie two numbers: "от пяти до пятнадцати", "45 из 117".
    static let connectors: Set<String> = ["до", "на", "из", "и", "или", "по", "от", "x", "х"]

    /// What can stand before an amount: "около сорока", "более сорока".
    static let amountPrepositions: Set<String> = [
        "около", "до", "после", "более", "менее", "свыше", "от", "из", "с", "со", "к", "порядка", "почти",
    ]

    static let wholeWords: Set<String> = ["целая", "целой", "целую", "целых", "целыми"]

    /// Number words in the nominative, the case of "тридцать шесть и шесть".
    static let nominatives: Set<String> = [
        "один", "одна", "одно", "два", "две", "три", "четыре", "пять", "шесть", "семь", "восемь", "девять",
        "десять", "одиннадцать", "двенадцать", "тринадцать", "четырнадцать", "пятнадцать", "шестнадцать",
        "семнадцать", "восемнадцать", "девятнадцать", "двадцать", "тридцать", "сорок", "пятьдесят",
        "шестьдесят", "семьдесят", "восемьдесят", "девяносто", "сто", "двести", "триста", "четыреста",
        "пятьсот", "шестьсот", "семьсот", "восемьсот", "девятьсот",
    ]

    /// The fraction word after "целых", and how many digits it stands for.
    static func fractionDigits(_ word: String) -> Int? {
        for (stem, digits) in [("десят", 1), ("сот", 2), ("тысячн", 3)] where word.hasPrefix(stem) {
            if ["ая", "ой", "ую", "ых", "ыми"].contains(String(word.dropFirst(stem.count))) { return digits }
        }
        return nil
    }

    /// Names a version stands right after: "питон три двенадцать".
    static let versionedNames: Set<String> = [
        "питон", "питона", "питоне", "пайтон", "пайтона", "пайтоне", "python", "нода", "ноду", "ноды", "node", "версия",
        "версии", "версию", "java", "джава", "ios", "macos", "postgres", "постгрес", "gpt",
    ]

    static let portWords: Set<String> = ["порт", "порту", "порта", "портом", "порте", "port"]

    static let versionWords: Set<String> = ["версия", "версии", "версию", "версией", "версий", "версиям"]

    // MARK: Writing digits

    /// "2543", and from five digits on grouped by a space as the recognizer
    /// writes them: "15 000", "1 200 000".
    static func digits(_ value: Int) -> String {
        let plain = String(value)
        guard plain.count >= 5 else { return plain }
        var groups: [String] = []
        var rest = Substring(plain)
        while rest.count > 3 {
            groups.insert(String(rest.suffix(3)), at: 0)
            rest = rest.dropLast(3)
        }
        groups.insert(String(rest), at: 0)
        return groups.joined(separator: " ")
    }

    // MARK: Reading

    struct Replacement {
        let start: Int
        let end: Int
        let text: String
    }

    /// One number said in words: the pieces it spans and what it adds up to.
    struct Group {
        var start: Int
        var end: Int
        var value: Int
        var ordinal: Bool
        var scales: Int
        /// The last word is the only scale word, after a multiplier:
        /// "пятнадцать тысяч". Such a number keeps its scale word.
        var roundScale: Bool
        /// A scale word with nothing before it in the group: "тысяча двести".
        var bareScaleStart: Bool
        var words: Int
    }

    struct Reader {
        let items: [WrittenForms.Piece]

        func word(_ index: Int) -> String? {
            guard items.indices.contains(index), !items[index].locked else { return nil }
            return items[index].word
        }

        /// No punctuation closes the piece, so the words after it belong to
        /// the same phrase.
        func isOpen(_ index: Int) -> Bool {
            items.indices.contains(index) && items[index].tail.isEmpty
        }

        // MARK: Groups

        func groups() -> [Group] {
            var found: [Group] = []
            var index = 0
            while index < items.count {
                if let group = group(at: index) {
                    found.append(group)
                    index = group.end + 1
                } else {
                    index += 1
                }
            }
            return found
        }

        /// The longest number that starts at `start`.
        func group(at start: Int) -> Group? {
            var total = 0
            var block = 0
            var hasHundred = false, hasTens = false, hasTeen = false, hasUnit = false
            var lastScale = Int.max
            var scales = 0
            var bareScaleStart = false
            var ordinal = false
            var end = start - 1
            var index = start
            var lastWasScale = false
            while let word = word(index), let found = RussianNumbers.lookUp(word) {
                let blockEmpty = !(hasHundred || hasTens || hasTeen || hasUnit)
                let groupEmpty = index == start
                var accepted = false
                switch found.kind {
                case .zero:
                    accepted = groupEmpty
                case .hundred:
                    accepted = blockEmpty
                case .tens, .teen:
                    accepted = !(hasTens || hasTeen || hasUnit)
                case .unit:
                    accepted = !(hasTeen || hasUnit)
                case .scale:
                    accepted = found.value < lastScale && (!blockEmpty || groupEmpty)
                }
                guard accepted else { break }
                switch found.kind {
                case .zero:
                    break
                case .hundred:
                    hasHundred = true
                    block += found.value
                case .tens:
                    hasTens = true
                    block += found.value
                case .teen:
                    hasTeen = true
                    block += found.value
                case .unit:
                    hasUnit = true
                    block += found.value
                case .scale:
                    if groupEmpty { bareScaleStart = true }
                    total += max(block, 1) * found.value
                    block = 0
                    hasHundred = false; hasTens = false; hasTeen = false; hasUnit = false
                    lastScale = found.value
                    scales += 1
                }
                lastWasScale = found.kind == .scale
                end = index
                if found.ordinal || found.kind == .zero || !isOpen(index) {
                    ordinal = found.ordinal
                    break
                }
                index += 1
            }
            guard end >= start else { return nil }
            let words = end - start + 1
            return Group(
                start: start,
                end: end,
                value: total + block,
                ordinal: ordinal,
                scales: scales,
                roundScale: lastWasScale && scales == 1 && !bareScaleStart && !ordinal,
                bareScaleStart: bareScaleStart,
                words: words
            )
        }

        // MARK: Decisions

        func replacements() -> [Replacement] {
            let found = groups()
            var decided: [Int: Replacement] = [:]  // keyed by group index
            var used = Set<Int>()

            // Phone numbers and dates, whose parts a pause may part.
            for index in found.indices where !used.contains(index) {
                guard let (last, replacement) = phone(found, at: index) ?? shortDate(found, at: index) else { continue }
                decided[index] = replacement
                used.formUnion(index...last)
            }

            // Runs of numbers with nothing between them: a time, a range, a code.
            var runStart = 0
            while runStart < found.count {
                if used.contains(runStart) {
                    runStart += 1
                    continue
                }
                var runEnd = runStart
                while runEnd + 1 < found.count, !used.contains(runEnd + 1),
                      found[runEnd + 1].start == found[runEnd].end + 1,
                      isOpen(found[runEnd].end) {
                    runEnd += 1
                }
                if runEnd > runStart {
                    let run = Array(found[runStart...runEnd])
                    if let replacement = readRun(run) {
                        decided[runStart] = replacement
                        for index in runStart...runEnd { used.insert(index) }
                    } else {
                        // Two numbers that are none of these stay as they were said.
                        for index in runStart...runEnd { used.insert(index) }
                    }
                }
                runStart = runEnd + 1
            }

            // Dates first, so a range of dates can follow them. "двадцатые
            // числа" is a decade of days, not a date.
            for (index, group) in found.enumerated() where !used.contains(index) && group.ordinal && !isDecade(group) {
                if let next = word(group.end + 1), isOpen(group.end),
                   RussianNumbers.months.contains(next) || next == "числа", (1...31).contains(group.value) {
                    decided[index] = Replacement(start: group.start, end: group.end, text: String(group.value))
                    used.insert(index)
                } else if let next = word(group.end + 1), isOpen(group.end), RussianNumbers.yearWords.contains(next),
                          (1000...2199).contains(group.value) {
                    decided[index] = Replacement(start: group.start, end: group.end, text: String(group.value))
                    used.insert(index)
                }
            }
            // "с пятнадцатого по тридцатое июля": the first day of a range.
            for (index, group) in found.enumerated() where !used.contains(index) && group.ordinal && !isDecade(group) {
                guard (1...31).contains(group.value), isOpen(group.end), index + 1 < found.count,
                      let connector = word(group.end + 1), ["по", "до", "и", "или"].contains(connector),
                      isOpen(group.end + 1), found[index + 1].start == group.end + 2,
                      decided[index + 1] != nil, found[index + 1].ordinal
                else { continue }
                decided[index] = Replacement(start: group.start, end: group.end, text: String(group.value))
                used.insert(index)
            }

            // A century, and every ordinal in a list that ends in one:
            // "одиннадцатый, двенадцатый и тринадцатый века".
            var centuries = Set<Int>()
            for index in found.indices.reversed() where found[index].ordinal && (1...30).contains(found[index].value) {
                let group = found[index]
                if isOpen(group.end), let next = word(group.end + 1), RussianNumbers.centuryWords.contains(next) {
                    centuries.insert(index)
                } else if centuries.contains(index + 1) {
                    let following = found[index + 1]
                    let comma = items[group.end].tail == "," && following.start == group.end + 1
                    let joined = isOpen(group.end) && isOpen(group.end + 1) && following.start == group.end + 2
                        && ["и", "или", "по", "до"].contains(word(group.end + 1) ?? "")
                    if comma || joined { centuries.insert(index) }
                }
            }
            // Any other ordinal from eleven on, and a century.
            for (index, group) in found.enumerated() where !used.contains(index) && group.ordinal {
                guard let text = ordinalText(group, century: centuries.contains(index)) else { continue }
                decided[index] = Replacement(start: group.start, end: group.end, text: text)
                used.insert(index)
            }

            // A number read as part of the one before it ("и шесть" in
            // "тридцать шесть и шесть") is not read again on its own.
            func covered(_ group: Group) -> Bool {
                decided.values.contains { $0.start <= group.start && group.end <= $0.end }
            }
            for (index, group) in found.enumerated() where !used.contains(index) && !group.ordinal {
                guard !covered(group) else { continue }
                if let replacement = readOne(group, at: index, in: found) {
                    decided[index] = replacement
                }
            }

            // A small number tied to one written in digits: "от пяти до 15".
            var changed = true
            while changed {
                changed = false
                for (index, group) in found.enumerated()
                where decided[index] == nil && !used.contains(index) && !group.ordinal && group.scales == 0
                    && (0...9).contains(group.value) && group.value != 1 && !covered(group) {
                    let before = index > 0 && decided[index - 1] != nil && joins(found[index - 1].end, group.start)
                    let after = index + 1 < found.count && decided[index + 1] != nil
                        && joins(group.end, found[index + 1].start)
                    if before || after {
                        decided[index] = plain(group)
                        changed = true
                    }
                }
            }

            var result = Array(decided.values)
            func overlaps(_ start: Int, _ end: Int) -> Bool {
                result.contains { $0.start <= end && start <= $0.end }
            }
            // "полтора процента", "полторы тысячи", "полтора километра".
            for index in items.indices where !items[index].locked && RussianNumbers.halves.contains(items[index].word) {
                guard isOpen(index), let next = word(index + 1), !overlaps(index, index + 1) else { continue }
                if RussianNumbers.percentWords.contains(next) {
                    result.append(Replacement(start: index, end: index + 1, text: "1,5%"))
                } else if let scale = RussianNumbers.cardinals[next], scale.kind == .scale {
                    result.append(Replacement(start: index, end: index + 1, text: "1,5 " + items[index + 1].core))
                } else if RussianNumbers.unitWords.contains(next) {
                    result.append(Replacement(start: index, end: index, text: "1,5"))
                }
            }
            // A number the recognizer already wrote, before a percent word.
            for index in items.indices {
                guard !items[index].locked, isOpen(index), let next = word(index + 1),
                      RussianNumbers.percentWords.contains(next), !overlaps(index, index + 1)
                else { continue }
                let core = items[index].core
                if !core.isEmpty, core.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == "," || $0 == ".") }),
                   core.first!.isNumber, core.last!.isNumber {
                    result.append(Replacement(start: index, end: index + 1, text: core + "%"))
                }
            }
            return result
        }

        /// "восемь девятьсот шестнадцать, сто двадцать три, сорок пять,
        /// шестьдесят семь" and "плюс семь девятьсот три …": eleven digits,
        /// whatever pauses parted them. "Ноль один" is "01" here, "ноль-ноль"
        /// is "00".
        private func phone(_ found: [Group], at index: Int) -> (last: Int, Replacement)? {
            let first = found[index]
            guard first.words == 1, !first.ordinal,
                  first.value == 8
                      || (first.value == 7 && isOpen(first.start - 1) && word(first.start - 1) == "плюс")
            else { return nil }
            var parts = [String(first.value)]
            var count: Int { parts.reduce(0) { $0 + $1.utf8.count } }
            var last = index, end = first.end
            var afterZero = false
            while count < 11, ["", ","].contains(items[end].tail) {
                if word(end + 1) == "ноль-ноль" {
                    parts.append("00")
                    end += 1
                    afterZero = false
                    continue
                }
                guard last + 1 < found.count, case let group = found[last + 1], group.start == end + 1, !group.ordinal,
                      group.scales == 0, group.value < 1_000 else { break }
                let isDigit = group.words == 1 && group.value < 10
                if afterZero, isDigit {
                    parts[parts.count - 1] += String(group.value)
                    afterZero = false
                } else {
                    parts.append(String(group.value))
                    afterZero = isDigit && group.value == 0
                }
                last += 1
                end = group.end
            }
            // "Семьсот тридцать три ноль восемь" is "700 33 08".
            if count == 9, parts.count > 2, parts[2].utf8.count == 3 {
                let rest = String(parts[2].dropFirst())
                if rest.hasPrefix("0") { return nil }
                parts[2] = parts[2].prefix(1) + "00"
                parts.insert(rest, at: 3)
            }
            guard count == 11, parts[1].utf8.count == 3, let code = parts[1].first, "3489".contains(code)
            else { return nil }
            return (last, Replacement(start: first.start, end: end, text: parts.joined(separator: " ")))
        }

        /// "семнадцатого ноль четвёртого двадцать шестого" is "17.04.26".
        private func shortDate(_ found: [Group], at index: Int) -> (last: Int, Replacement)? {
            func follows(_ at: Int) -> Group? {
                guard at < found.count, found[at].start == found[at - 1].end + 1, isOpen(found[at - 1].end)
                else { return nil }
                return found[at]
            }
            let day = found[index]
            guard day.ordinal, (1...31).contains(day.value), let zero = follows(index + 1), zero.value == 0,
                  zero.words == 1, let month = follows(index + 2), month.ordinal, (1...9).contains(month.value)
            else { return nil }
            var text = (day.value < 10 ? "0" : "") + "\(day.value).0\(month.value)"
            var last = index + 2
            if let year = follows(index + 3), year.ordinal,
               (10...99).contains(year.value) || (1_900..<2_100).contains(year.value) {
                text += ".\(year.value)"
                last += 1
            }
            return (last, Replacement(start: day.start, end: found[last].end, text: text))
        }

        /// A connector, and perhaps a sign, between two numbers: "пяти до
        /// 15", "минус пяти до плюс 10".
        func joins(_ end: Int, _ start: Int) -> Bool {
            guard isOpen(end), isOpen(end + 1), word(end + 1).map(RussianNumbers.connectors.contains) == true
            else { return false }
            return start == end + 2
                || (start == end + 3 && isOpen(end + 2) && word(end + 2).flatMap { RussianNumbers.signs[$0] } != nil)
        }

        /// "двадцатые", "в девяностых": a decade, never a day or a year.
        func isDecade(_ group: Group) -> Bool {
            guard let last = word(group.end) else { return false }
            return RussianNumbers.decadeEndings.contains { last.hasSuffix($0) }
        }

        /// "сорок втором" is "42-м", "девяностых" is "90-х", and before
        /// "век" or "тысячелетие" a Roman numeral: "XXI".
        func ordinalText(_ group: Group, century: Bool) -> String? {
            // "Людовик Четырнадцатый": a capital inside a sentence is a name.
            if group.start > 0, items[group.start].core.first?.isUppercase == true,
               !items[group.start - 1].tail.contains(where: { ".!?…".contains($0) }) {
                return nil
            }
            if century { return RussianNumbers.roman(group.value) }
            // "Людовик четырнадцатый", "при Людовике четырнадцатом": after a
            // name inside a sentence.
            if group.start > 1, items[group.start - 1].core.first?.isUppercase == true, isOpen(group.start - 1),
               !items[group.start - 2].tail.contains(where: { ".!?…".contains($0) }) {
                return nil
            }
            guard group.value >= 11, let last = word(group.end), let suffix = RussianNumbers.ordinalSuffix(last)
            else { return nil }
            // "в сотый раз", "тысячный": a round ordinal said as one word. Of
            // those only the decade "двухтысячные" is written.
            if group.words == 1, group.value >= 100, !isDecade(group) {
                return nil
            }
            return RussianNumbers.digits(group.value) + "-" + suffix
        }

        func plain(_ group: Group) -> Replacement {
            Replacement(start: group.start, end: group.end, text: RussianNumbers.digits(group.value))
        }

        /// A time, a range or a code: numbers said one after another.
        func readRun(_ run: [Group]) -> Replacement? {
            guard run.allSatisfy({ !$0.ordinal && $0.scales == 0 }) else { return nil }
            let first = run[0], last = run[run.count - 1]
            let before = word(first.start - 1)
            let beforeOpen = first.start > 0 && isOpen(first.start - 1)
            let after = isOpen(last.end) ? word(last.end + 1) : nil
            let counted = after.map(RussianNumbers.countedWords.contains) ?? false
            // "с 10 ноль ноль": the recognizer wrote the hour.
            if run.count == 2, first.value == 0, run.allSatisfy({ $0.words == 1 && $0.value < 10 }), beforeOpen,
               let hour = before, hour.utf8.count <= 2, let value = UInt8(hour), value < 24, isOpen(first.start - 2),
               let preposition = word(first.start - 2), RussianNumbers.timePrepositions.contains(preposition) {
                return Replacement(start: first.start - 1, end: last.end, text: "\(hour):0\(last.value)")
            }
            // "в четырнадцать тридцать", "на шестнадцать ноль ноль".
            if let before, beforeOpen, RussianNumbers.timePrepositions.contains(before), !counted,
               (0...23).contains(first.value) {
                if run.count == 2, (10...59).contains(run[1].value) {
                    return Replacement(start: first.start, end: last.end, text: "\(first.value):\(run[1].value)")
                }
                if run.count == 3, run[1].value == 0, run[1].words == 1, (0...9).contains(run[2].value),
                   run[2].words == 1 {
                    return Replacement(start: first.start, end: last.end, text: "\(first.value):0\(run[2].value)")
                }
            }
            // "питон три двенадцать" is 3.12, "порт восемьдесят восемьдесят"
            // is 8080.
            if run.count == 2, let before, beforeOpen, !counted {
                if first.value < 10, RussianNumbers.versionedNames.contains(before) {
                    return Replacement(start: first.start, end: last.end, text: "\(first.value).\(run[1].value)")
                }
                if RussianNumbers.portWords.contains(before), (10...99).contains(first.value),
                   (10...99).contains(run[1].value) {
                    return Replacement(start: first.start, end: last.end, text: "\(first.value)\(run[1].value)")
                }
            }
            // "десять пятнадцать минут".
            if run.count == 2, run[1].value > first.value, run[1].value >= 10, first.value >= 1,
               run[1].value <= 2 * first.value + 10 {
                return Replacement(
                    start: first.start, end: last.end,
                    text: RussianNumbers.digits(first.value) + "–" + RussianNumbers.digits(run[1].value)
                )
            }
            // "индекс сто двадцать три четыреста пятьдесят шесть": two numbers
            // from ten up that are not a range are a code, written as said.
            if run.count == 2, first.value >= 10, run[1].value >= 10 {
                return Replacement(
                    start: first.start, end: last.end,
                    text: String(first.value) + " " + String(run[1].value)
                )
            }
            // A phone number or a code.
            if run.count >= 3 {
                if run.allSatisfy({ $0.words == 1 && (0...9).contains($0.value) }) {
                    return Replacement(start: first.start, end: last.end, text: run.map { String($0.value) }.joined())
                }
                return Replacement(start: first.start, end: last.end, text: run.map { String($0.value) }.joined(separator: " "))
            }
            return nil
        }

        /// "с 10 тридцати до одиннадцати": the recognizer wrote half of a time.
        private func halfWrittenTime(_ group: Group, hour: String) -> Replacement? {
            guard !group.ordinal, (10...59).contains(group.value), hour.utf8.count <= 2, let value = UInt8(hour),
                  value < 24, isOpen(group.start - 2), let preposition = word(group.start - 2),
                  RussianNumbers.timePrepositions.contains(preposition) else { return nil }
            if isOpen(group.end) {
                guard let next = word(group.end + 1), ["до", "и", "утра", "вечера", "дня"].contains(next) else { return nil }
            }
            return Replacement(start: group.start - 1, end: group.end, text: "\(hour):\(group.value)")
        }

        /// One number on its own.
        func readOne(_ group: Group, at index: Int, in found: [Group]) -> Replacement? {
            let before = isOpen(group.start - 1) ? word(group.start - 1) : nil
            // "Опять двадцать пять" is a saying.
            if group.value == 25, before == "опять" { return nil }
            if let before, let time = halfWrittenTime(group, hour: before) { return time }
            if group.bareScaleStart && group.words == 1 { return nil }
            let first = word(group.start) ?? ""
            let next = isOpen(group.end) ? word(group.end + 1) : nil
            let nextIsUnit = next.map { RussianNumbers.unitWords.contains($0) } ?? false
            let nextIsPercent = next.map { RussianNumbers.percentWords.contains($0) } ?? false

            // "три целых четырнадцать сотых", "семь и четыре десятых".
            if let next, RussianNumbers.wholeWords.contains(next) || next == "и", isOpen(group.end + 1),
               index + 1 < found.count, found[index + 1].start == group.end + 2, !found[index + 1].ordinal,
               found[index + 1].scales == 0, isOpen(found[index + 1].end),
               let fraction = word(found[index + 1].end + 1), let places = RussianNumbers.fractionDigits(fraction),
               String(found[index + 1].value).count <= places, group.scales == 0 {
                let decimals = String(found[index + 1].value)
                let padded = String(repeating: "0", count: places - decimals.count) + decimals
                return withSuffix(
                    start: group.start, end: found[index + 1].end + 1,
                    number: "\(group.value),\(padded)", requireUnit: false
                )
            }
            // "три запятая пять": a decimal said with its comma.
            if next == "запятая", isOpen(group.end + 1), group.scales == 0, index + 1 < found.count,
               found[index + 1].start == group.end + 2, !found[index + 1].ordinal, found[index + 1].scales == 0,
               found[index + 1].value > 0 {
                return withSuffix(
                    start: group.start, end: found[index + 1].end,
                    number: "\(group.value),\(found[index + 1].value)", requireUnit: false
                )
            }
            // A fraction this stage does not read ("три четвёртых") keeps the
            // whole number in words rather than half of it in digits.
            if let next, RussianNumbers.wholeWords.contains(next) { return nil }
            // "тридцать шесть и шесть", "девяносто два и пять": a temperature
            // or a rate, said the short way. Only a number from ten up, then
            // one digit that ends the sentence or comes before a percent word,
            // both in the nominative.
            if next == "и", isOpen(group.end + 1), (10...999).contains(group.value), group.scales == 0,
               index + 1 < found.count, found[index + 1].start == group.end + 2, found[index + 1].words == 1,
               !found[index + 1].ordinal, (1...9).contains(found[index + 1].value),
               (group.start...found[index + 1].end).allSatisfy({ $0 == group.end + 1 || word($0).map(RussianNumbers.nominatives.contains) == true }),
               group.start == 0 || (isOpen(group.start - 1) && word(group.start - 1).map { $0 != "и" && !RussianNumbers.isNumberWord($0) } ?? true) {
                let tenth = found[index + 1]
                let after = isOpen(tenth.end) ? word(tenth.end + 1) : nil
                // The end of the sentence, so "страницы двенадцать и три, а
                // также пятнадцать" stays a list.
                let endsSentence = tenth.end == items.count - 1
                    || items[tenth.end].tail.first.map { ".!?…".contains($0) } == true
                if endsSentence || after.map(RussianNumbers.percentWords.contains) == true {
                    return withSuffix(start: group.start, end: tenth.end, number: "\(group.value),\(tenth.value)", requireUnit: false)
                }
            }
            // "два с половиной миллиона", "шестнадцать с половиной процентов".
            if next == "с", isOpen(group.end + 1), word(group.end + 2) == "половиной", group.scales == 0 {
                return withSuffix(
                    start: group.start, end: group.end + 2,
                    number: "\(group.value),5", requireUnit: group.value < 10
                )
            }
            // "версия два точка ноль".
            if next == "точка", isOpen(group.end + 1), index + 1 < found.count,
               found[index + 1].start == group.end + 2, !found[index + 1].ordinal, found[index + 1].scales == 0,
               group.scales == 0,
               (1...2).contains(where: { word(group.start - $0).map(RussianNumbers.versionWords.contains) == true }) {
                return Replacement(start: group.start, end: found[index + 1].end, text: "\(group.value).\(found[index + 1].value)")
            }

            if nextIsPercent {
                return Replacement(start: group.start, end: group.end + 1, text: RussianNumbers.digits(group.value) + "%")
            }
            // "в девять утра", "к семи вечера": an hour, written as one.
            if let next, RussianNumbers.partsOfDay.contains(next), (1...12).contains(group.value), group.scales == 0,
               let before = word(group.start - 1), isOpen(group.start - 1),
               RussianNumbers.timePrepositions.contains(before) {
                return plain(group)
            }
            // "подъезд три, квартира пять", "глава два и".
            if group.words == 1, group.value > 1, let before, RussianNumbers.numbered.contains(before),
               next == nil || ["и", "в", "на", "до"].contains(next) {
                return plain(group)
            }
            if group.value < 10 && !nextIsUnit { return nil }
            if group.words == 1 && !nextIsUnit {
                if first == "сорока", !(word(group.start - 1).map(RussianNumbers.amountPrepositions.contains) ?? false) {
                    return nil
                }
                if first == "сто", next == "раз" || next == "лет" || word(group.start - 1) == "все" { return nil }
            }
            if group.roundScale {
                let multiplier = group.value / RussianNumbers.cardinals[word(group.end)!]!.value
                return Replacement(
                    start: group.start, end: group.end,
                    text: RussianNumbers.digits(multiplier) + " " + items[group.end].core
                )
            }
            return plain(group)
        }

        /// A decimal, with a percent sign or a scale word after it when one
        /// was said: "1,5%", "2,5 миллиона".
        func withSuffix(start: Int, end: Int, number: String, requireUnit: Bool) -> Replacement? {
            let next = isOpen(end) ? word(end + 1) : nil
            if let next, RussianNumbers.percentWords.contains(next) {
                return Replacement(start: start, end: end + 1, text: number + "%")
            }
            if let next, let scale = RussianNumbers.cardinals[next], scale.kind == .scale {
                return Replacement(start: start, end: end + 1, text: number + " " + items[end + 1].core)
            }
            if requireUnit && !(next.map(RussianNumbers.unitWords.contains) ?? false) { return nil }
            return Replacement(start: start, end: end, text: number)
        }
    }
}
