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
///   "$200, no, 300", "5 p.m., no, 6", "twenty-five, no, six";
/// - "that is" may be an explanation: "on Friday, that is, tomorrow";
/// - the second value opens a sentence of its own: "he likes Monday, no,
///   Tuesday is better".
enum ChangeOfMind {
    enum Kind: Equatable { case weekday, relativeDay, month, number, ordinal }

    struct Value {
        let kind: Kind
        /// The last token of the value.
        let end: Int
        /// A currency sign, a percent, "p.m." or "тысяч": what the second
        /// value has to say again for the first one to go.
        var unit = false
        var scale = false
        /// "twenty-five" or 25: a number whose last digit alone can be corrected.
        var hasOnes = false
        /// Below ten, said alone.
        var isOnes = false
    }

    struct Cue {
        let words: [String]
        /// It may stand with no comma after it: "I mean Tuesday".
        var loose = false
        /// It may stand with no comma on either side: "в среду вернее в четверг".
        var bare = false
        /// It may open the next sentence: "On Monday. No, on Tuesday."
        var opens = false
        /// It also explains, so the two must be of exactly one kind and never
        /// a number: "в 15, то есть в 3 часа".
        var explains = false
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
        Cue(words: ["make", "that"], loose: true),
        Cue(words: ["no"], opens: true),
        Cue(words: ["sorry"], opens: true),
        Cue(words: ["oops"]),
        Cue(words: ["wait"]),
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
        Cue(words: ["то", "есть"], loose: true, explains: true),
        Cue(words: ["нет"], opens: true),
        Cue(words: ["ой"]),
        Cue(words: ["вернее"], loose: true, bare: true),
        Cue(words: ["точнее"], loose: true, bare: true),
        Cue(words: ["извини"]),
        Cue(words: ["извините"]),
        Cue(words: ["стоп"]),
        Cue(words: ["подожди"]),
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
        "сто", "ста", "двести", "триста", "четыреста", "пятьсот", "шестьсот", "семьсот", "восемьсот", "девятьсот",
    ]
    static let scales: Set<String> = [
        "hundred", "thousand", "million", "billion",
        "тысяча", "тысячи", "тысяч", "тысячу", "миллион", "миллиона", "миллионов", "миллиард", "миллиарда", "миллиардов",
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

    static let negations: Set<String> = [
        "not", "never", "cannot", "without", "neither", "nor", "не", "ни", "нельзя", "без", "нет", "no",
    ]
    static let votes: Set<String> = ["yes", "yeah", "yep", "yup", "да", "ага", "угу"]
    /// Words that make the second value the subject of its own sentence.
    static let verbsAfterValue: Set<String> = [
        "is", "isn't", "isn’t", "are", "aren't", "aren’t", "was", "wasn't", "were", "will", "won't", "won’t",
        "would", "works", "doesn't", "doesn’t", "does", "has", "can", "can't", "can’t", "might", "should", "sounds",
        "seems", "looks", "suits", "лучше", "удобнее", "подходит", "будет", "был", "была", "было", "не", "занят", "занята",
    ]
    /// What "one" follows when it is a number and not "the big one".
    static let beforeOne: Set<String> = [
        "me", "us", "need", "want", "take", "buy", "get", "have", "book", "add", "order", "send", "make", "bring",
        "number", "page", "chapter", "room", "step", "just", "only", "for", "at", "to", "in", "about", "around", "by",
        "мне", "нам", "нужен", "нужна", "нужно", "закажи", "возьми", "купи", "добавь", "дай", "номер", "страница",
        "глава", "на", "в", "за", "до", "к", "через", "около", "примерно",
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
            guard isSafe(from: match.from, new: match.value, end: end, in: tokens) else { return nil }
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
            if new.kind == .relativeDay {
                return (new, droppedBeforeRelativeDay.contains(last) ? start - 1 : start, afterCue)
            }
            // "во вторник, нет, среду" would leave "во среду".
            let next = tokens[afterCue].word
            if ["во", "со", "ко"].contains(last) || (last == "в" && next.hasPrefix("вт")) { return nil }
            return (new, start, afterCue)
        }
        let first = tokens[afterCue].word
        if let same = earlier.first(where: { sameLead(tokens[$0].word, first) }) { return (new, same, afterCue) }
        if prepositions.contains(first) { return (new, earlier.lowerBound, afterCue) }
        let determinersOnly = earlier.first { index in (index..<start).allSatisfy { determiners.contains(tokens[$0].word) } }
        return (new, determinersOnly ?? start, afterCue)
    }

    private static func corrects(
        _ old: Value, at start: Int, _ new: Value, at newStart: Int, _ cue: Cue, _ tokens: [Token]
    ) -> Bool {
        let days: [Kind] = [.weekday, .relativeDay]
        guard old.kind == new.kind || (days.contains(old.kind) && days.contains(new.kind) && !cue.explains) else {
            return false
        }
        if cue.explains { guard old.kind == .weekday || old.kind == .month else { return false } }
        // The same value again corrects nothing.
        let first = tokens[start...old.end].map(\.word), second = tokens[newStart...new.end].map(\.word)
        guard first != second else { return false }
        if old.unit, !new.unit { return false }
        if old.scale, !new.scale { return false }
        if old.hasOnes, new.isOnes { return false }
        return true
    }

    private static func isSafe(from: Int, new: Value, end: Int, in tokens: [Token]) -> Bool {
        guard !tokens[from...new.end].contains(where: \.isProtected) else { return false }
        // A bracket or a quote among them has its pair somewhere else.
        guard tokens[from...new.end].allSatisfy(\.isPlain) else { return false }
        // A correction in the next sentence has to be all of that sentence.
        if tokens[end].trail == "." {
            guard endsSentence(tokens[new.end]) else { return false }
        }
        var sentenceStart = from
        while sentenceStart > 0, !endsSentence(tokens[sentenceStart - 1]) { sentenceStart -= 1 }
        var sentenceEnd = new.end
        while sentenceEnd + 1 < tokens.count, !endsSentence(tokens[sentenceEnd]) { sentenceEnd += 1 }
        guard !tokens[sentenceStart...sentenceEnd].contains(where: { votes.contains($0.word) }) else { return false }
        // "На среду, нет, на четверг есть": what there is and what there is not.
        let says = (sentenceStart...sentenceEnd).contains { index in
            tokens[index].word == "есть" && (index == 0 || tokens[index - 1].word != "то")
        }
        guard !says else { return false }

        var clause = from - 1
        while clause >= sentenceStart, tokens[clause].trail.isEmpty {
            let word = tokens[clause].word
            if negations.contains(word) || word.hasSuffix("n't") || word.hasSuffix("n’t") { return false }
            clause -= 1
        }
        if from > sentenceStart, tokens[from - 1].trail.isEmpty || tokens[from - 1].trail == ":" {
            if CleanVerbatim.speechVerbs.contains(tokens[from - 1].word) { return false }
        }
        if from > sentenceStart, tokens[new.end].trail.isEmpty, new.end + 1 < tokens.count,
           verbsAfterValue.contains(tokens[new.end + 1].word) {
            return false
        }
        return true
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
        if isDigitOrdinal(token.word) { return Value(kind: .ordinal, end: index) }
        return number(at: index, in: tokens)
    }

    private static func number(at index: Int, in tokens: [Token]) -> Value? {
        var end = index
        var result = Value(kind: .number, end: index)
        if let digits = digits(tokens[index].word) {
            result.unit = digits.unit
            result.hasOnes = digits.plain > 20 && digits.plain % 10 != 0
            result.isOnes = digits.plain >= 0 && digits.plain < 10
        } else {
            var words = 0
            var last = ""
            while end < tokens.count, isNumberWord(tokens[end].word) {
                last = tokens[end].word
                words += last.split(separator: "-").count
                if scales.contains(last) { result.scale = true }
                end += 1
                if !tokens[end - 1].trail.isEmpty { break }
            }
            guard words > 0, !scales.contains(tokens[index].word) || words == 1 else { return nil }
            end -= 1
            let final = last.split(separator: "-").last.map(String.init) ?? last
            result.isOnes = words == 1 && ones.contains(final)
            result.hasOnes = words > 1 && ones.contains(final)
        }
        if tokens[end].trail.isEmpty, end + 1 < tokens.count, scales.contains(tokens[end + 1].word) {
            end += 1
            result.scale = true
            result.isOnes = false
        }
        if tokens[end].trail.isEmpty, end + 1 < tokens.count, units.contains(tokens[end + 1].word) {
            end += 1
            result.unit = true
        }
        return Value(
            kind: .number, end: end, unit: result.unit, scale: result.scale,
            hasOnes: result.hasOnes, isOnes: result.isOnes && !result.scale
        )
    }

    private static func isNumberWord(_ word: String) -> Bool {
        !word.isEmpty && word.split(separator: "-", omittingEmptySubsequences: false).allSatisfy { part in
            let part = String(part)
            return ones.contains(part) || teens.contains(part) || tens.contains(part) || scales.contains(part)
        }
    }

    /// "200", "$300", "5:30", "20%", "1,500".
    private static func digits(_ word: String) -> (plain: Int, unit: Bool)? {
        var body = Substring(word)
        var unit = false
        if let first = body.first, "$€£₽".contains(first) { unit = true; body = body.dropFirst() }
        if let last = body.last, "%$€£₽".contains(last) { unit = true; body = body.dropLast() }
        guard let first = body.first, isDigit(first), let last = body.last, isDigit(last),
              body.allSatisfy({ isDigit($0) || $0 == "," || $0 == "." || $0 == ":" }) else { return nil }
        return (body.allSatisfy(isDigit) ? Int(body) ?? -1 : -1, unit)
    }

    private static func isDigit(_ character: Character) -> Bool { ("0"..."9").contains(character) }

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
