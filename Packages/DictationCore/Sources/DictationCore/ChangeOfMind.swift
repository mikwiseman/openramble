import Foundation

/// Keeps the last of two when a person corrects a day, a month or a number out
/// loud: "on Tuesday, no, on Wednesday" becomes "on Wednesday", "за два, нет,
/// за три" becomes "за три".
///
/// It only deletes, like `CleanVerbatim`, and only when nothing else can be
/// meant. The two values must be of one kind and stand on the two sides of a
/// word people correct themselves with, set apart the way the recognizer writes
/// it. The words around them stay.
///
/// **When in doubt, keep.** It leaves the text alone when:
///
/// - the value being replaced is denied ("not on Tuesday, no, on Wednesday"),
///   quoted ("he said Tuesday, no, Wednesday"), or part of a vote ("one, no,
///   two, yes");
/// - the second value says less than the first: "two thousand, no, three",
///   "$200, no, 300", "5 p.m., no, 6", "5:30, no, 45";
/// - one of the two is a part of something longer: "from 3 to 5, no, from 4 to
///   6", "at the end of March, no, in April";
/// - the second may be what a sum comes to: "20 times 3, no, 60";
/// - the words between them have another use: "on Friday, that is, tomorrow",
///   "press 1, wait, 5 seconds";
/// - the second value opens a sentence of its own: "he likes Monday, no,
///   Tuesday is better".
enum ChangeOfMind {
    enum Kind: Equatable { case weekday, relativeDay, month, number, ordinal }

    struct Value {
        let kind: Kind
        /// The last token of the value.
        var end: Int
        /// A currency sign, a percent, "p.m." or "тысяч": what the second
        /// value has to say again for the first one to go.
        var unit = false
        var scale = false
        var length = Length()
    }

    /// How many digits a number takes, and how many of its last ones are free
    /// for a smaller number: 150 is three and one.
    struct Length {
        private(set) var digits = 0
        private var free = 0
        /// The digits since the last "thousand": the next "hundred" or
        /// "thousand" makes these longer.
        private var group = 0

        init() {}

        /// Of "150", "5:30", "21st".
        init(figures word: String) {
            let figures = word.filter(isDigit).drop { $0 == "0" }
            digits = max(1, figures.count)
            group = digits
            free = figures.reversed().prefix { $0 == "0" }.count
            // 5:00 has room for "6" and none for "30".
            if word.contains(":") { free = min(free, 1) }
            // 15 is one word, so "15, no, 9" is not about its last digit.
            if digits == 2, figures.first == "1", !word.contains(where: { ".,:".contains($0) }) { free = 1 }
        }

        /// The next word of a number said in words.
        mutating func add(_ word: String) {
            if let zeros = scales[word] {
                group = max(group, 1) + zeros
                digits = max(digits, group)
                free += zeros
                if zeros > 2 { group = 0 }
                return
            }
            let size = ones.contains(word) ? 1 : hundreds.contains(word) ? 3 : 2
            if size > free {
                // It does not fit in the zeros: "thirty" in "five thirty".
                digits += size
                group += size
            } else if group == 0 {
                group = size
            }
            free = size - 1
        }

        /// "150, no, 60" may mean 160, "twenty-five, no, six" twenty-six.
        func mayEnd(in other: Length) -> Bool { other.digits < digits && free < other.digits }
    }

    struct Cue {
        let words: [String]
        /// It may stand with no comma after it: "I mean Tuesday".
        var loose = false
        /// It may stand with no comma on either side: "в среду вернее в четверг".
        var bare = false
        /// It may open the next sentence: "On Monday. No, on Tuesday."
        var opens = false
        /// It has another use, so the two must be of exactly one kind and never
        /// a number: "в 15, то есть в 3 часа", "press 1, wait, 5 seconds", "if
        /// it is 12, make that 14".
        var ambiguous = false
        /// It may make the first value more exact: "over 200, actually 230".
        var refines: Bool { loose && !["no", "нет", "sorry"].contains(words[0]) }
    }

    /// Longest first, so "no wait" is read before "no".
    static let cues: [Cue] = [
        Cue(words: ["wait", "no", "sorry"]),
        Cue(words: ["oh", "no", "sorry"]),
        Cue(words: ["no", "i", "mean"], loose: true, opens: true),
        Cue(words: ["sorry", "i", "mean"], loose: true, opens: true),
        Cue(words: ["no", "make", "that"], loose: true, opens: true),
        Cue(words: ["no", "make", "it"], loose: true, opens: true),
        Cue(words: ["no", "wait"], opens: true),
        Cue(words: ["wait", "no"], opens: true),
        Cue(words: ["oh", "no"]),
        Cue(words: ["no", "no"], opens: true),
        Cue(words: ["no", "sorry"], opens: true),
        Cue(words: ["sorry", "no"], opens: true),
        Cue(words: ["no", "actually"], loose: true, opens: true),
        Cue(words: ["or", "rather"], loose: true, bare: true),
        Cue(words: ["or", "actually"], loose: true, bare: true),
        Cue(words: ["i", "mean"], loose: true, opens: true),
        Cue(words: ["make", "that"], loose: true, ambiguous: true),
        Cue(words: ["no"], opens: true),
        Cue(words: ["sorry"], opens: true),
        Cue(words: ["oops"]),
        Cue(words: ["wait"], ambiguous: true),
        Cue(words: ["rather"]),
        Cue(words: ["actually"], loose: true),
        Cue(words: ["ой", "то", "есть"], loose: true),
        Cue(words: ["нет", "то", "есть"], loose: true, opens: true),
        Cue(words: ["то", "есть", "нет"]),
        Cue(words: ["хотя", "нет"], opens: true),
        Cue(words: ["нет", "нет"], opens: true),
        Cue(words: ["ой", "нет"], opens: true),
        Cue(words: ["а", "нет"], opens: true),
        Cue(words: ["нет", "извини"]),
        Cue(words: ["нет", "вернее"], loose: true, opens: true),
        Cue(words: ["нет", "точнее"], loose: true, opens: true),
        Cue(words: ["то", "есть"], loose: true, ambiguous: true),
        Cue(words: ["нет"], opens: true),
        Cue(words: ["ой"]),
        Cue(words: ["вернее"], loose: true, bare: true),
        Cue(words: ["точнее"], loose: true, bare: true),
        Cue(words: ["извини"]),
        Cue(words: ["извините"]),
        Cue(words: ["стоп"]),
        Cue(words: ["подожди"], ambiguous: true),
    ]

    static let weekdays: Set<String> = [
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "понедельник", "понедельника", "понедельнику", "вторник", "вторника", "вторнику",
        "среда", "среду", "среды", "среде", "четверг", "четверга", "четвергу",
        "пятница", "пятницу", "пятницы", "пятнице", "суббота", "субботу", "субботы", "субботе",
        "воскресенье", "воскресенья", "воскресенью",
    ]
    static let relativeDays: Set<String> = [
        "today", "tomorrow", "yesterday", "сегодня", "завтра", "послезавтра", "вчера", "позавчера",
    ]
    /// "May" and "March" are words too, so in English a month counts only with
    /// its capital.
    static let months: Set<String> = [
        "january", "february", "march", "april", "may", "june", "july", "august",
        "september", "october", "november", "december",
        "январь", "января", "январе", "январю", "февраль", "февраля", "феврале", "февралю",
        "март", "марта", "марте", "марту", "апрель", "апреля", "апреле", "апрелю",
        "май", "мая", "мае", "маю", "июнь", "июня", "июне", "июню", "июль", "июля", "июле", "июлю",
        "август", "августа", "августе", "августу", "сентябрь", "сентября", "сентябре", "сентябрю",
        "октябрь", "октября", "октябре", "октябрю", "ноябрь", "ноября", "ноябре", "ноябрю",
        "декабрь", "декабря", "декабре", "декабрю",
    ]
    static let ones: Set<String> = [
        "one", "two", "three", "four", "five", "six", "seven", "eight", "nine",
        "один", "одна", "одно", "одну", "одного", "два", "две", "двух", "двум", "три", "трёх", "трех", "трём", "трем",
        "четыре", "четырёх", "четырех", "пять", "пяти", "шесть", "шести", "семь", "семи",
        "восемь", "восьми", "девять", "девяти",
    ]
    static let teens: Set<String> = [
        "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen",
        "десять", "десяти", "одиннадцать", "одиннадцати", "двенадцать", "двенадцати", "тринадцать", "тринадцати",
        "четырнадцать", "четырнадцати", "пятнадцать", "пятнадцати", "шестнадцать", "шестнадцати",
        "семнадцать", "семнадцати", "восемнадцать", "восемнадцати", "девятнадцать", "девятнадцати",
    ]
    static let tens: Set<String> = [
        "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety",
        "двадцать", "двадцати", "тридцать", "тридцати", "сорок", "сорока", "пятьдесят", "пятидесяти",
        "шестьдесят", "шестидесяти", "семьдесят", "семидесяти", "восемьдесят", "восьмидесяти", "девяносто",
    ]
    static let hundreds: Set<String> = [
        "сто", "ста", "двести", "триста", "четыреста", "пятьсот", "шестьсот", "семьсот", "восемьсот", "девятьсот",
    ]
    /// With the zeros each one adds.
    static let scales: [String: Int] = [
        "hundred": 2, "thousand": 3, "million": 6, "billion": 9,
        "тысяча": 3, "тысячи": 3, "тысяч": 3, "тысячу": 3, "миллион": 6, "миллиона": 6, "миллионов": 6,
        "миллиард": 9, "миллиарда": 9, "миллиардов": 9,
    ]
    static let units: Set<String> = [
        "am", "pm", "a.m", "p.m", "o'clock", "o’clock", "percent", "dollars", "euros", "pounds",
        "утра", "вечера", "дня", "ночи", "процент", "процента", "процентов",
        "рублей", "рубля", "рубль", "долларов", "доллара", "евро",
    ]

    static let prepositions: Set<String> = [
        "on", "at", "in", "by", "for", "from", "to", "until", "till", "before", "after", "since", "around", "about",
        "within", "with", "under", "over",
        "в", "во", "на", "к", "ко", "до", "после", "с", "со", "от", "по", "за", "через", "около", "примерно",
    ]
    static let determiners: Set<String> = [
        "the", "next", "this", "last", "следующий", "следующую", "следующее", "следующей", "следующего",
        "этот", "эту", "это", "прошлый", "прошлую", "прошлое",
    ]
    /// Prepositions a day like "tomorrow" stands without.
    static let droppedBeforeRelativeDay: Set<String> = ["on", "next", "this", "last", "в", "во", "эту", "этот", "это"]

    /// Words that join a value to another, besides the prepositions.
    static let joiners: Set<String> = ["and", "or", "through", "x", "и", "или", "х"]
    /// "Over 200" stays true when the number turns out to be 230.
    static let approximate: Set<String> = [
        "over", "under", "about", "around", "almost", "nearly", "than",
        "около", "примерно", "почти", "больше", "меньше", "более", "менее", "свыше", "чем",
    ]

    /// A day that is taken is as good as denied: "closed on Sunday, sorry, Monday".
    static let negations: Set<String> = [
        "not", "never", "cannot", "without", "neither", "nor", "не", "ни", "нельзя", "без", "нет", "no",
        "closed", "busy", "full", "unlikely", "hardly", "doubt", "instead",
        "закрыт", "закрыта", "закрыто", "закрыты", "занят", "занята", "занято", "заняты", "вряд", "вместо",
    ]
    static let votes: Set<String> = ["yes", "yeah", "yep", "yup", "да", "ага", "угу"]
    /// An answer, when it stands alone after the second value.
    static let answers: Set<String> = ["maybe", "perhaps", "sure", "fine", "возможно", "наверное", "можно"]
    /// Words that give the second value a sentence of its own or add it to the
    /// first.
    static let verbsAfterValue: Set<String> = [
        "is", "isn't", "isn’t", "are", "aren't", "aren’t", "was", "wasn't", "were", "will", "won't", "won’t",
        "would", "works", "doesn't", "doesn’t", "does", "has", "can", "can't", "can’t", "might", "should", "sounds",
        "seems", "looks", "suits", "лучше", "удобнее", "подходит", "будет", "был", "была", "было", "не", "занят", "занята",
        "i", "we", "he", "she", "they", "you", "it", "there", "too", "also", "as",
        "я", "мы", "он", "она", "они", "ты", "вы", "мне", "нам", "меня", "нас", "могу", "смогу", "тоже", "также",
    ]
    /// What "one" follows when it is a number and not "the big one".
    static let beforeOne: Set<String> = [
        "me", "us", "need", "want", "take", "buy", "get", "have", "book", "add", "order", "send", "make", "bring",
        "number", "page", "chapter", "room", "step", "just", "only", "for", "at", "to", "in", "about", "around", "by",
        "мне", "нам", "нужен", "нужна", "нужно", "закажи", "возьми", "купи", "добавь", "дай", "номер", "страница",
        "глава", "на", "в", "за", "до", "к", "через", "около", "примерно",
    ]

    /// What stands between two numbers of a sum.
    static let signs: Set<String> = ["plus", "minus", "times", "плюс", "минус"]
    /// "Умножаем", "поделить", "divided".
    static let sumStems = [
        "умнож", "домнож", "перемнож", "дели", "делю", "делен", "делён", "подели", "поделю", "поделен",
        "поделён", "раздели", "разделю", "разделен", "разделён", "multipl", "divid",
    ]

    struct Token {
        var separator: String
        let text: String
        let word: String
        /// Punctuation after the word: "," in "Tuesday,".
        let trail: String
        let isProtected: Bool
        let isCapitalized: Bool
        /// No quote and no bracket around the word.
        let isPlain: Bool

        init(separator: String, text: String, isProtected: Bool) {
            self.separator = separator
            self.text = text
            self.isProtected = isProtected
            let opened = text.drop { CleanVerbatim.closers.contains($0) || "«“‘(".contains($0) }
            let body = String(opened.reversed().drop {
                CleanVerbatim.trailingPunctuation.contains($0) || CleanVerbatim.closers.contains($0)
            }.reversed())
            word = body.lowercased()
            trail = String(opened.dropFirst(body.count))
            isCapitalized = body.first?.isUppercase ?? false
            isPlain = opened.count == text.count && !trail.contains { CleanVerbatim.closers.contains($0) }
        }
    }

    static func apply(_ text: String) -> String {
        var tokens = split(text)
        var changed = false
        var index = 0
        while index + 2 < tokens.count {
            guard let removal = correction(endingAt: index, in: tokens) else {
                index += 1
                continue
            }
            remove(removal, from: &tokens)
            changed = true
            index = max(0, removal.lowerBound - 1)
        }
        guard changed else { return text }
        return tokens.map { $0.separator + $0.text }.joined()
    }

    /// The tokens to delete when the value ending at `end` is taken back by
    /// what follows it.
    private static func correction(endingAt end: Int, in tokens: [Token]) -> Range<Int>? {
        let closing = tokens[end].trail
        guard closing == "," || closing == "." || closing.isEmpty else { return nil }
        for cue in cues {
            let afterCue = end + 1 + cue.words.count
            guard afterCue < tokens.count, reads(cue, at: end + 1, in: tokens) else { continue }
            guard closing == "," || (closing.isEmpty && cue.bare) || (closing == "." && cue.opens) else { continue }
            guard let removal = correction(endingAt: end, cue: cue, afterCue: afterCue, in: tokens) else { continue }
            return removal
        }
        return nil
    }

    private static func reads(_ cue: Cue, at start: Int, in tokens: [Token]) -> Bool {
        for (offset, word) in cue.words.enumerated() {
            let token = tokens[start + offset]
            guard token.word == word, !token.isProtected else { return false }
            let isLast = offset == cue.words.count - 1
            guard token.trail == "," || (token.trail.isEmpty && (!isLast || cue.loose)) else { return false }
        }
        return true
    }

    private static func correction(
        endingAt end: Int, cue: Cue, afterCue: Int, in tokens: [Token]
    ) -> Range<Int>? {
        // "six people, no, eight people": the noun is said again.
        let shapes: [(noun: Bool, last: Int)] = end > 0 ? [(false, end), (true, end - 1)] : [(false, end)]
        for shape in shapes {
            guard !shape.noun || tokens[end - 1].trail.isEmpty else { continue }
            // The whole value or nothing: "двадцать пять, нет, шесть" is not
            // about "пять".
            var start = max(0, shape.last - 4)
            while start <= shape.last, value(at: start, in: tokens)?.end != shape.last { start += 1 }
            guard start <= shape.last, let old = value(at: start, in: tokens) else { continue }
            guard !shape.noun || old.kind == .number else { continue }
            if start > 0, !endsSentence(tokens[start - 1]), isOne(tokens[start].word),
               !beforeOne.contains(tokens[start - 1].word) { return nil }
            guard let match = replacement(for: old, at: start, afterCue: afterCue, cue: cue, in: tokens) else { continue }
            if shape.noun {
                guard match.value.end + 1 < tokens.count, tokens[match.value.end].trail.isEmpty,
                      sameNoun(tokens[end].word, tokens[match.value.end + 1].word) else { continue }
            }
            guard !isPart(old, at: start, from: match.from, new: match.value, in: tokens),
                  isSafe(old, at: start, from: match.from, new: match.value, end: end, cue: cue, in: tokens)
            else { return nil }
            return match.from..<match.keptFrom
        }
        return nil
    }

    /// The second value, where the deletion starts, and the first token kept.
    private static func replacement(
        for old: Value, at start: Int, afterCue: Int, cue: Cue, in tokens: [Token]
    ) -> (value: Value, from: Int, keptFrom: Int)? {
        // The words before the first value said again: "room five, no, room six".
        for count in stride(from: min(3, start), through: 1, by: -1) where afterCue + count < tokens.count {
            let said = (0..<count).allSatisfy { offset in
                let before = tokens[start - count + offset], again = tokens[afterCue + offset]
                return before.word == again.word && !before.word.isEmpty && before.trail.isEmpty && again.trail.isEmpty
            }
            if said, let new = value(at: afterCue + count, in: tokens), corrects(old, at: start, new, at: afterCue + count, cue, tokens) {
                return (new, start - count, afterCue)
            }
        }

        var lead = 0
        while lead < 3, afterCue + lead < tokens.count, isLead(tokens[afterCue + lead]) { lead += 1 }
        guard afterCue + lead < tokens.count, let new = value(at: afterCue + lead, in: tokens),
              corrects(old, at: start, new, at: afterCue + lead, cue, tokens) else { return nil }
        var before = 0
        while before < 3, start - before - 1 >= 0, isLead(tokens[start - before - 1]) { before += 1 }
        let earlier = (start - before)..<start

        guard lead > 0 else {
            guard before > 0 else { return (new, start, afterCue) }
            let last = tokens[start - 1].word
            // "The day after tomorrow, no, Friday" would leave "the day after Friday".
            if old.kind == .relativeDay, ["after", "before"].contains(last) { return nil }
            if new.kind == .relativeDay {
                if droppedBeforeRelativeDay.contains(last) { return (new, start - 1, afterCue) }
                // "С понедельника, нет, завтра" would leave "с завтра".
                return ["с", "со", "к", "ко", "the"].contains(last) ? nil : (new, start, afterCue)
            }
            // "во вторник, нет, среду" would leave "во среду".
            let next = tokens[afterCue].word
            if ["во", "со", "ко"].contains(last) || (last == "в" && next.hasPrefix("вт")) { return nil }
            return (new, start, afterCue)
        }
        let first = tokens[afterCue].word
        if let same = earlier.first(where: { sameLead(tokens[$0].word, first) }) { return (new, same, afterCue) }
        if prepositions.contains(first) {
            // Another preposition does not say how much goes with the first
            // value: "at the end of March, no, in April".
            let isAlone = before == 0 && (start == 0 || endsSentence(tokens[start - 1]) || old.kind == .relativeDay)
            return isAlone ? (new, start, afterCue) : nil
        }
        let determinersOnly = earlier.first { index in (index..<start).allSatisfy { determiners.contains(tokens[$0].word) } }
        return (new, determinersOnly ?? start, afterCue)
    }

    private static func corrects(
        _ old: Value, at start: Int, _ new: Value, at newStart: Int, _ cue: Cue, _ tokens: [Token]
    ) -> Bool {
        let days: [Kind] = [.weekday, .relativeDay]
        guard old.kind == new.kind || (days.contains(old.kind) && days.contains(new.kind) && !cue.ambiguous) else {
            return false
        }
        if cue.ambiguous { guard old.kind == .weekday || old.kind == .month else { return false } }
        // The same value again corrects nothing.
        let first = tokens[start...old.end].map(\.word), second = tokens[newStart...new.end].map(\.word)
        guard first != second else { return false }
        if old.unit, !new.unit { return false }
        if old.scale, !new.scale { return false }
        return !old.length.mayEnd(in: new.length)
    }

    /// Whether one of the two is a part of something longer: then it is not
    /// clear how much of it goes.
    private static func isPart(_ old: Value, at start: Int, from: Int, new: Value, in tokens: [Token]) -> Bool {
        // "3 to 5, no, 4 to 6": the second goes on.
        var next = new.end + 1
        while next < min(tokens.count, new.end + 4), tokens[next - 1].trail.isEmpty,
              isLead(tokens[next]) || joiners.contains(tokens[next].word) { next += 1 }
        if next < tokens.count, tokens[next - 1].trail.isEmpty, value(at: next, in: tokens)?.kind == new.kind { return true }

        // "Monday and Tuesday, no, Wednesday", "10 000, нет, 15 000".
        guard from > 0 else { return false }
        let isJoined = joiners.contains(tokens[from - 1].word) && tokens[from - 1].trail.isEmpty
        let previous = isJoined ? from - 2 : from - 1
        guard isJoined || from == start, previous >= 0, tokens[previous].trail.isEmpty, !isLead(tokens[previous]) else {
            return false
        }
        if value(at: previous, in: tokens)?.kind == old.kind { return true }
        guard old.kind == .number else { return false }
        // "тысяча пятьсот, нет, две тысячи"
        if isNumberWord(tokens[previous].word) { return true }
        // "1 hour 30, no, 2 hours": the unit is said again.
        let unit = new.unit ? new.end : new.end + 1
        return unit < tokens.count && tokens[previous].word.count >= 3
            && tokens[unit].word.hasPrefix(String(tokens[previous].word.prefix(3)))
    }

    private static func isSafe(
        _ old: Value, at start: Int, from: Int, new: Value, end: Int, cue: Cue, in tokens: [Token]
    ) -> Bool {
        guard !tokens[from...new.end].contains(where: \.isProtected) else { return false }
        // A bracket or a quote among them has its pair somewhere else.
        guard tokens[from...new.end].allSatisfy(\.isPlain) else { return false }
        // The second may be what a sum comes to: "0,08 умножу на 20. Нет, 1,6".
        if old.kind == .number, from == start, endsASum(before: start, in: tokens) { return false }
        // With no comma it may compare: "GPT 5 точнее 4".
        if tokens[end].trail.isEmpty, old.kind == .number, from == start { return false }
        // A correction in the next sentence has to be all of that sentence.
        if tokens[end].trail == "." {
            guard endsSentence(tokens[new.end]) else { return false }
        }
        var sentenceStart = from
        while sentenceStart > 0, !endsSentence(tokens[sentenceStart - 1]) { sentenceStart -= 1 }
        var sentenceEnd = new.end
        while sentenceEnd + 1 < tokens.count, !endsSentence(tokens[sentenceEnd]) { sentenceEnd += 1 }
        let before = tokens[sentenceStart..<from]
        guard !LiteralRequest.quoted(
            before: before, first: tokens[from], after: tokens[(new.end + 1)..<(sentenceEnd + 1)],
            correctingNumber: old.kind == .number, text: \.text, word: \.word
        ) else { return false }
        let number = old.kind == .number
        if number || old.kind == .weekday || old.kind == .relativeDay || old.kind == .month {
            guard !LiteralRequest.keepBoth(before.prefix(11).map(\.word), previous: false, number: number)
            else { return false }
            if !number || before.isEmpty, sentenceStart > 0, [".", "!"].contains(tokens[sentenceStart - 1].trail) {
                var previous = sentenceStart - 1
                while previous > 0, !endsSentence(tokens[previous - 1]) { previous -= 1 }
                let request = tokens[previous..<sentenceStart]
                if request.allSatisfy({ $0.isPlain && !$0.isProtected }),
                   LiteralRequest.keepBoth(request.prefix(11).map(\.word), previous: true, number: number) { return false }
            }
        }
        guard !tokens[sentenceStart...sentenceEnd].contains(where: { votes.contains($0.word) }) else { return false }
        // "На среду, нет, на четверг есть": what there is and what there is not.
        let says = (sentenceStart...sentenceEnd).contains { index in
            tokens[index].word == "есть" && (index == 0 || tokens[index - 1].word != "то")
        }
        guard !says else { return false }
        // "Question one, no, question two, no", "Monday, no, Tuesday, maybe".
        let isAnswered = (new.end + 1..<sentenceEnd + 1).contains { index in
            guard tokens[index - 1].trail == "," else { return false }
            return answers.contains(tokens[index].word)
                || (index == sentenceEnd && ["no", "нет"].contains(tokens[index].word))
        }
        guard !isAnswered else { return false }

        var clause = start - 1
        while clause >= sentenceStart, tokens[clause].trail.isEmpty {
            let word = tokens[clause].word
            if negations.contains(word) || word.hasSuffix("n't") || word.hasSuffix("n’t") { return false }
            clause -= 1
        }
        if from > sentenceStart, tokens[from - 1].trail.isEmpty || tokens[from - 1].trail == ":" {
            if CleanVerbatim.speechVerbs.contains(tokens[from - 1].word) { return false }
            if cue.refines, approximate.contains(tokens[from - 1].word) { return false }
        }
        if from > sentenceStart, tokens[new.end].trail.isEmpty, new.end + 1 < tokens.count {
            // "У меня врач" says whose day it is, as "I" does.
            let next = tokens[new.end + 1].word == "у" ? min(new.end + 2, tokens.count - 1) : new.end + 1
            let word = tokens[next].word
            // "I'm" counts as "I".
            let stem = String(word.prefix { $0 != "'" && $0 != "’" })
            if verbsAfterValue.contains(word) || verbsAfterValue.contains(stem) { return false }
        }
        return true
    }

    /// Whether a sum leads up to the number at `start`: "48 plus 12", "6 на 8",
    /// "умножу на 8". "С 3 на 5" moves something, and "минус 5" alone is a number
    /// with its sign.
    private static func endsASum(before start: Int, in tokens: [Token]) -> Bool {
        func before(_ back: Int) -> String {
            guard start >= back, tokens[start - back].trail.isEmpty,
                  !tokens[(start - back + 1)..<start].contains(where: endsSentence) else { return "" }
            return tokens[start - back].word
        }
        func isNumber(_ word: String) -> Bool { signedDigits(word) != nil || isNumberWord(word) }
        if signs.contains(before(1)) { return (2...3).contains { isNumber(before($0)) } }
        guard ["на", "by"].contains(before(1)) else { return false }
        // A bill or a team is being split, not a number.
        if before(1) == "на", ["счёт", "счет", "команду"].contains(before(2)) { return false }
        if before(1) == "by", before(2) == "bill" { return false }
        // A change can name the item too: "Переставьте задачу 12 на 5".
        if before(1) == "на", isNumber(before(2)),
           before(3) == "в" || changesNumber(before(3)) || changesNumber(before(4)) {
            return false
        }
        if isNumber(before(2)), !["с", "со", "от", "from"].contains(before(3)) { return true }
        return (2...4).contains { back in sumStems.contains { before(back).hasPrefix($0) } }
    }

    /// The imperative (also polite) or infinitive of a change, never just
    /// any imperative: "посчитайте 6 на 8" is still a sum.
    private static func changesNumber(_ word: String) -> Bool {
        let verb = word.hasSuffix("те") ? word.dropLast(2) : word[...]
        guard let ending = ["ить", "ять", "ти", "и", "яй", "ь"].first(where: { verb.hasSuffix($0) }) else {
            return false
        }
        let stem = String(verb.dropLast(ending.count))
        return ["замен", "измен", "помен", "исправ", "перенес", "перестав"].contains(stem)
    }

    // MARK: Values

    static func value(at index: Int, in tokens: [Token]) -> Value? {
        let token = tokens[index]
        guard !token.word.isEmpty else { return nil }
        if weekdays.contains(token.word) { return Value(kind: .weekday, end: index) }
        if relativeDays.contains(token.word) { return Value(kind: .relativeDay, end: index) }
        if months.contains(token.word), token.isCapitalized || !token.word.utf8.allSatisfy({ $0 < 128 }) {
            return Value(kind: .month, end: index)
        }
        if isDigitOrdinal(token.word) {
            return Value(kind: .ordinal, end: index, length: Length(figures: token.word))
        }
        return number(at: index, in: tokens)
    }

    private static func number(at index: Int, in tokens: [Token]) -> Value? {
        var result = Value(kind: .number, end: index)
        if let unit = signedDigits(tokens[index].word) {
            result.unit = unit
            result.length = Length(figures: tokens[index].word)
        } else {
            var end = index, words = 0
            while end < tokens.count, isNumberWord(tokens[end].word) {
                for part in tokens[end].word.split(separator: "-") {
                    result.length.add(String(part))
                    words += 1
                }
                if scales[tokens[end].word] != nil { result.scale = true }
                end += 1
                if !tokens[end - 1].trail.isEmpty { break }
            }
            guard words > 0, scales[tokens[index].word] == nil || words == 1 else { return nil }
            result.end = end - 1
        }
        if tokens[result.end].trail.isEmpty, result.end + 1 < tokens.count, scales[tokens[result.end + 1].word] != nil {
            result.end += 1
            result.scale = true
            result.length.add(tokens[result.end].word)
        }
        if tokens[result.end].trail.isEmpty, result.end + 1 < tokens.count, units.contains(tokens[result.end + 1].word) {
            result.end += 1
            result.unit = true
        }
        return result
    }

    private static func isNumberWord(_ word: String) -> Bool {
        !word.isEmpty && word.split(separator: "-", omittingEmptySubsequences: false).allSatisfy { part in
            let part = String(part)
            return ones.contains(part) || teens.contains(part) || tens.contains(part) || hundreds.contains(part)
                || scales[part] != nil
        }
    }

    /// "200", "$300", "5:30", "20%", "1,500": whether it carries a sign.
    private static func signedDigits(_ word: String) -> Bool? {
        var body = Substring(word)
        var unit = false
        if let first = body.first, "$€£₽".contains(first) { unit = true; body = body.dropFirst() }
        if let last = body.last, "%$€£₽".contains(last) { unit = true; body = body.dropLast() }
        guard let first = body.first, isDigit(first), let last = body.last, isDigit(last),
              body.allSatisfy({ isDigit($0) || $0 == "," || $0 == "." || $0 == ":" }) else { return nil }
        return unit
    }

    /// A range of characters would take the keycap 5️⃣ for a digit.
    private static func isDigit(_ character: Character) -> Bool { character.isASCII && character.isNumber }

    /// "5th", "22nd", "5-го".
    private static func isDigitOrdinal(_ word: String) -> Bool {
        let digits = word.prefix(while: isDigit)
        guard !digits.isEmpty else { return false }
        return ["st", "nd", "rd", "th", "-го", "-е", "-й", "-му", "-м", "-я", "-ю"].contains(String(word.dropFirst(digits.count)))
    }

    private static func isOne(_ word: String) -> Bool {
        ["one", "один", "одна", "одно", "одну", "одного"].contains(word)
    }

    private static func isLead(_ token: Token) -> Bool {
        token.trail.isEmpty && !token.isProtected
            && (prepositions.contains(token.word) || determiners.contains(token.word))
    }

    private static func sameLead(_ first: String, _ second: String) -> Bool {
        first == second || (first.count <= 2 && second.count <= 2 && first.first == second.first
            && Set([first, second]).isSubset(of: ["в", "во", "к", "ко", "с", "со"]))
    }

    /// "people" and "people", "варианта" and "вариантов".
    private static func sameNoun(_ first: String, _ second: String) -> Bool {
        guard first.count >= 3, second.count >= 3 else { return false }
        return first == second || (first.count >= 5 && second.count >= 5 && first.prefix(5) == second.prefix(5))
    }

    private static func endsSentence(_ token: Token) -> Bool {
        token.trail.contains { CleanVerbatim.sentenceEnding.contains($0) }
    }

    // MARK: Text

    private static func split(_ text: String) -> [Token] {
        let characters = Array(text)
        let spans = ProtectedSpanDetector.detect(in: text)
        var tokens: [Token] = []
        var separator = ""
        var index = 0
        while index < characters.count {
            if CleanVerbatim.isSpace(characters[index]) {
                separator.append(characters[index])
                index += 1
                continue
            }
            let start = index
            while index < characters.count, !CleanVerbatim.isSpace(characters[index]) { index += 1 }
            let isProtected = spans.contains { $0.range.lowerBound < index && $0.range.upperBound > start }
            tokens.append(Token(separator: separator, text: String(characters[start..<index]), isProtected: isProtected))
            separator = ""
        }
        if !separator.isEmpty { tokens.append(Token(separator: separator, text: "", isProtected: false)) }
        return tokens
    }

    private static func remove(_ range: Range<Int>, from tokens: inout [Token]) {
        let first = tokens[range.lowerBound]
        tokens.removeSubrange(range)
        var next = tokens[range.lowerBound]
        // What opened the sentence was a capital: the word that opens it now gets it.
        let opensSentence = range.lowerBound == 0 || endsSentence(tokens[range.lowerBound - 1])
        if opensSentence, first.isCapitalized, let letter = next.text.first, letter.isLowercase {
            next = Token(
                separator: next.separator, text: letter.uppercased() + next.text.dropFirst(), isProtected: next.isProtected
            )
        }
        next.separator = first.separator
        tokens[range.lowerBound] = next
    }
}
