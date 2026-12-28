import Foundation

/// Takes back a full stop the recognizer wrote for a pause.
///
/// After two or three seconds of quiet in the middle of a sentence the
/// recognizer often ends it: "similar setups were made. which were viewed".
/// In about six of ten such places it writes the next word small, because it
/// still hears one sentence, and there the stop goes. A real sentence end has
/// a capital after it, so a stop before a capital is never touched.
///
/// It stays after a shortened word ("etc.", "тыс."), a single letter and a
/// short number, before a name that is written small ("npm"), before a spoken
/// command, a correction or a hesitation ("scratch that", "no, Wednesday"),
/// whose rules need the stop, before the items of a list ("first, milk"), in
/// code, and in a take without a capital at its start, which says nothing about
/// its small letters. A paragraph mark goes with the stop it followed.
///
/// Where Russian always writes a comma ("но", "который", "чтобы"), the stop
/// becomes one. The recognizer often repeats the last word after such a pause
/// ("views on all matters. matters of science"); it is written once.
///
/// Mirrors `core/ramble-text/src/false_stops.rs`.
enum FalseStops {
    /// Shortened words that keep their dot, in the languages the model writes.
    static let shortened: Set<String> = [
        "mr", "mrs", "ms", "dr", "st", "sr", "jr", "prof", "etc", "inc", "ltd", "co", "corp", "vs", "al", "no", "vol",
        "approx", "min", "max", "fig", "dept", "viz", "bros", "aka", "sq", "est", "ext", "tel", "resp", "incl", "misc", "ave", "rd", "ft", "oz", "lb",
        "ул", "стр", "рис", "руб", "коп", "тыс", "млн", "млрд", "им", "см", "др", "пр", "напр", "тел", "мин", "макс",
        "jan", "feb", "apr", "aug", "sept", "oct", "nov", "dec", "эл", "рт", "ст", "шк", "род", "англ", "соц",
        "сек", "час", "гг", "вв", "проф", "доп", "экз", "шт", "кв", "корп", "просп", "пер", "пос", "обл", "мес", "ред",
        "ca", "bzw", "usw", "evtl", "ggf", "inkl", "zzgl", "vgl", "nr", "np", "tj", "itd", "itp", "tzn", "tzw", "ok",
        "atd", "apod", "napr", "např", "aprox", "ej", "env", "enz", "bijv", "osv", "bl", "ecc", "ex", "pl", "kb", "stb",
    ]

    /// Names written small wherever they stand, so one can open a sentence.
    static let smallNames: Set<String> = [
        "npm", "npx", "pnpm", "yarn", "pip", "uv", "git", "curl", "ssh", "sudo", "cargo", "brew", "kubectl", "nginx",
        "bash", "zsh", "vim", "tmux", "ffmpeg", "pytest", "eslint", "webpack", "localhost",
    ]

    /// Spoken commands: the steps after this one obey them by the stop before them.
    static let commands: Set<String> = [
        "scratch that", "new line", "new paragraph", "new bullet", "bullet point", "send it", "press enter",
        "отмени последнее", "удали последнее", "сотри последнее", "забудь это", "новая строка", "с новой строки",
        "новый абзац", "новый пункт",
    ]

    /// Corrections, hesitations, one-word commands and the names of a list's
    /// items, which are read by the stop before them too.
    static let openers: Set<String> = [
        "no", "nope", "sorry", "wait", "actually", "oops", "hold on", "i mean", "rather", "or rather", "make that",
        "you know", "um", "uh", "uhh", "uhm", "umm", "er", "erm", "hm", "hmm", "mm", "mmm", "ah", "oh", "ok", "okay",
        "number", "step", "item", "нет", "ой", "ох", "ах", "то есть", "точнее", "вернее", "стоп", "подожди", "погоди",
        "прости", "простите", "извини", "извините", "сорри", "ладно", "ну", "э", "ээ", "эээ", "эм", "эмм", "мм", "ммм",
        "отправь", "отправить", "энтер", "буллет", "булет", "пункт", "номер", "шаг",
    ]

    /// Words that open a sentence when a comma follows them: "first, milk".
    static let openersWithAComma: Set<String> = [
        "first", "second", "third", "fourth", "fifth", "next", "then", "finally", "last", "so", "well", "yes", "yeah",
        "right", "anyway", "however", "also", "во-первых", "во-вторых", "в-третьих", "первое", "второе", "третье", "четвертое",
        "потом", "затем", "наконец", "да", "итак", "короче", "значит", "кстати", "так", "слушай",
    ]

    /// Russian words with a comma before them wherever they stand in a sentence.
    static let afterComma: Set<String> = [
        "но", "а", "что", "чтобы", "потому", "поскольку", "если", "хотя", "где", "когда", "который", "которая", "которое",
        "которые", "которого", "которой", "которую", "которых", "которому", "которым", "которыми", "котором",
    ]

    /// Words that such a word follows without a comma: "потому что", "в котором".
    static let noCommaAfter: Set<String> = [
        "но", "или", "потому", "так", "то", "даже", "только", "лишь", "не", "ни", "вот", "если", "как", "что", "на", "из",
        "за", "для", "от", "до", "по", "при", "об", "под", "над", "без", "про", "через", "между", "среди", "со", "во", "ко",
    ]

    /// Long words that people do say twice.
    static let saidTwice: Set<String> = ["really", "очень", "never", "again", "always"]

    /// Join what a pause broke in two. A list is made in prose only, so only
    /// there its items keep the stops before them.
    static func join(_ text: String, mode: PromptMode = .prose) -> String {
        guard text.first(where: \.isLetter)?.isUppercase == true, text.contains(".") else { return text }
        let chars = Array(text)
        let stops = chars.indices.dropFirst().filter { chars[$0] == "." && isFalse(chars, at: $0) }
        guard !stops.isEmpty else { return text }

        let spans = ProtectedSpanDetector.detect(in: text)
        let items = (mode == .prose ? SpokenLists.cues(in: text, protecting: spans) : [])
            .compactMap { Range($0, in: text).map { text.distance(from: text.startIndex, to: $0.lowerBound) } }
        var result = ""
        var copied = 0
        for stop in stops where !spans.contains(where: { $0.range.contains(stop) }) && !items.contains(stop + 1) {
            result += String(chars[copied..<stop])
            copied = afterGap(chars, from: stop + 1)
            let last = String(wordBefore(chars, stop)).lowercased()
            let next = String(wordAfter(chars, copied))
            if last == next, next.count >= 5, !saidTwice.contains(next) {
                copied += next.count
                continue
            }
            result += wantsAComma(between: last, and: next) ? ", " : " "
        }
        return result + String(chars[copied...])
    }

    /// Whether the full stop at `stop` stands between two halves of one sentence.
    private static func isFalse(_ chars: [Character], at stop: Int) -> Bool {
        let next = afterGap(chars, from: stop + 1)
        return next > stop + 1 && continues(chars, from: next) && canEnd(chars, before: stop)
    }

    /// The first character after the spaces and paragraph marks from `index` on.
    private static func afterGap(_ chars: [Character], from index: Int) -> Int {
        chars[index...].firstIndex { $0 != " " && $0 != ParagraphBreaks.marker } ?? chars.count
    }

    /// The word that starts at `start`, without the marks after it.
    private static func wordAfter(_ chars: [Character], _ start: Int) -> ArraySlice<Character> {
        var word = chars[start...].prefix { !$0.isWhitespace }
        while let last = word.last, !last.isLetter, !last.isNumber { word.removeLast() }
        return word
    }

    /// The word that ends at `stop`, without the marks before it.
    private static func wordBefore(_ chars: [Character], _ stop: Int) -> ArraySlice<Character> {
        let start = chars[..<stop].lastIndex(where: \.isWhitespace).map { $0 + 1 } ?? 0
        return chars[start..<stop].drop { !$0.isLetter && !$0.isNumber }
    }

    /// The first one, two and three of `words` in small letters, and whether a
    /// mark or the end of the text comes after them.
    private static func openings(_ words: [Substring]) -> [(said: String, ends: Bool)] {
        var parts: [String] = []
        return words.prefix(3).enumerated().map { index, word in
            var bare = word
            while let last = bare.last, !last.isLetter, !last.isNumber { bare.removeLast() }
            parts.append(bare.lowercased())
            return (parts.joined(separator: " "), bare.count < word.count || index + 1 == words.count)
        }
    }

    /// Whether `words` begin with a spoken command and nothing else is said
    /// with it: "scratch that.", not "send it a request".
    static func opensACommand(_ words: [Substring]) -> Bool {
        openings(words).contains { $0.ends && commands.contains($0.said) }
    }

    /// Whether what `words` begin is no second half of a sentence: a command or
    /// one of the openers.
    static func opensItsOwnSentence(_ words: [Substring]) -> Bool {
        if let first = words.first, first.last == ",", openersWithAComma.contains(first.dropLast().lowercased()) {
            return true
        }
        return openings(words).contains { commands.contains($0.said) || openers.contains($0.said) }
    }

    /// An ordinary word in small letters, and not a name that is always small.
    private static func continues(_ chars: [Character], from start: Int) -> Bool {
        let word = wordAfter(chars, start)
        // The Latin spellings are commands only in Russian context.
        if word.elementsEqual(TrailingCommand.latinEnter),
           chars[(start + word.count)...].allSatisfy({ ".!?,;: ".contains($0) }),
           chars[..<start].contains(where: { $0.unicodeScalars.contains(where: CyrillicLanguage.isRussianLetter) }) {
            return false
        }
        if word.elementsEqual("bullet"), SpokenLists.opensLatinBullet(String(chars[start...])) { return false }
        return word.first?.isLowercase == true
            && word.allSatisfy { $0.isLowercase || isJoiner($0) }
            && !smallNames.contains(String(word))
            && !opensItsOwnSentence(String(chars[start...].prefix(60)).split(whereSeparator: \.isWhitespace))
    }

    /// Whether "new paragraph" or "scratch that" stands right before the stop.
    private static func endsACommand(_ chars: [Character], before stop: Int) -> Bool {
        endsWithACommand(String(chars[max(0, stop - 40)..<stop]).split(whereSeparator: \.isWhitespace))
    }

    /// Whether the last two or three of `words` are a spoken command.
    static func endsWithACommand(_ words: [Substring]) -> Bool {
        (2...3).contains { count in
            words.count >= count && commands.contains(words.suffix(count).joined(separator: " ").lowercased())
        }
    }

    /// Whether Russian writes a comma between two words of one sentence.
    static func wantsAComma(between last: String, and next: String) -> Bool {
        afterComma.contains(next.lowercased()) && !noCommaAfter.contains(last.lowercased())
    }

    /// Whether the word before the stop is a whole word, or a number of three
    /// digits or more: "1. buy milk" is a list.
    private static func canEnd(_ chars: [Character], before stop: Int) -> Bool {
        let word = wordBefore(chars, stop)
        if word.allSatisfy({ $0.isASCII && $0.isNumber }) { return word.count >= 3 }
        if endsACommand(chars, before: stop) { return false }
        return word.count >= 2
            && word.allSatisfy { $0.isLetter || isJoiner($0) }
            && !shortened.contains(String(word).lowercased())
    }

    private static func isJoiner(_ character: Character) -> Bool {
        character == "-" || character == "'" || character == "’"
    }
}
