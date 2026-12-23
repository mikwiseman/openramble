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
/// short number, before a name that is written small ("npm"), in code, and in
/// a take without a capital at its start, which says nothing about its small
/// letters. A paragraph mark goes with the stop it followed.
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

    /// Join what a pause broke in two.
    static func join(_ text: String) -> String {
        guard text.first(where: \.isLetter)?.isUppercase == true, text.contains(".") else { return text }
        let chars = Array(text)
        let stops = chars.indices.dropFirst().filter { chars[$0] == "." && isFalse(chars, at: $0) }
        guard !stops.isEmpty else { return text }

        let spans = ProtectedSpanDetector.detect(in: text)
        var result = ""
        var copied = 0
        for stop in stops where !spans.contains(where: { $0.range.contains(stop) }) {
            result += String(chars[copied..<stop])
            copied = afterGap(chars, from: stop + 1)
            let last = String(wordBefore(chars, stop)).lowercased()
            let next = String(wordAfter(chars, copied))
            if last == next, next.count >= 5, !saidTwice.contains(next) {
                copied += next.count
                continue
            }
            result += afterComma.contains(next) && !noCommaAfter.contains(last) ? ", " : " "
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

    /// An ordinary word in small letters, and not a name that is always small.
    private static func continues(_ chars: [Character], from start: Int) -> Bool {
        let word = wordAfter(chars, start)
        return word.first?.isLowercase == true
            && word.allSatisfy { $0.isLowercase || isJoiner($0) }
            && !smallNames.contains(String(word))
    }

    /// Whether the word before the stop is a whole word, or a number of three
    /// digits or more: "1. buy milk" is a list.
    private static func canEnd(_ chars: [Character], before stop: Int) -> Bool {
        let word = wordBefore(chars, stop)
        if word.allSatisfy({ $0.isASCII && $0.isNumber }) { return word.count >= 3 }
        return word.count >= 2
            && word.allSatisfy { $0.isLetter || isJoiner($0) }
            && !shortened.contains(String(word).lowercased())
    }

    private static func isJoiner(_ character: Character) -> Bool {
        character == "-" || character == "'" || character == "’"
    }
}
