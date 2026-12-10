import Foundation

/// A single entry from the built-in AI and developer term pack (`dev-pack.tsv`).
public struct TermPackEntry: Sendable, Equatable {
    /// Canonical written form (for example `"Qwen"`, `"TestFlight"`, `"PostgreSQL"`).
    public let written: String
    /// Topic cluster identifier (`"ai"`, `"dev"`, `"audio"`, `"cloud"`, `"web"`, `"data"`, `"product"`, `"lang"`).
    public let cluster: String
    /// Eligible for the small always-on acoustic boost list.
    public let boostEligible: Bool
    /// Collides with an ordinary English or Russian word/phrase and must be context-gated.
    public let colliding: Bool
    /// Whether Russian spoken forms may take Russian case endings.
    public let inflectsRu: Bool
    /// Known English spoken aliases / sound-alikes (lowercased).
    public let enSpoken: [String]
    /// Known Russian Cyrillic spoken forms (lowercased).
    public let ruSpoken: [String]
    /// High-signal term-specific context keywords (lowercased).
    public let keywords: [String]
}

/// English phonetic near-miss key for offline ASR candidate retrieval.
///
/// Maps English sound-alike spellings (`"Quen"`, `"Kwen"`, `"Quinn"`, `"Gwen"`,
/// `"Queen"` -> `"KWN"`; `"codecs"`, `"Codex"` -> `"KDKS"`; `"cloud"`, `"clawed"`,
/// `"Claude"` -> `"KLD"`) to one consonant skeleton so candidates can be proposed
/// and verified through the context gate without touching ordinary speech.
public enum EnglishPhonetic {
    private static let numberWords: [String: String] = [
        "0": "zero", "1": "one", "2": "two", "3": "three", "4": "four", "5": "five", "6": "six",
        "7": "seven", "8": "eight", "9": "nine", "10": "ten", "11": "eleven", "12": "twelve",
        "13": "thirteen", "14": "fourteen", "15": "fifteen", "16": "sixteen", "17": "seventeen",
        "18": "eighteen", "19": "nineteen", "20": "twenty",
    ]

    /// Compact ASCII letters/digits with small numbers expanded to words.
    public static func compacted(_ text: String) -> String {
        var result = ""
        var digits = ""
        func flushDigits() {
            guard !digits.isEmpty else { return }
            result += numberWords[digits] ?? digits
            digits = ""
        }
        for ch in text {
            if ch >= "0" && ch <= "9" {
                digits.append(ch)
                continue
            }
            flushDigits()
            if ch.isASCII && ch.isLetter {
                result += ch.lowercased()
            }
        }
        flushDigits()
        return result
    }

    /// Phonetic skeleton of an ASCII English word or short phrase.
    public static func key(of text: String) -> String {
        let letters = Array(compacted(text))
        guard !letters.isEmpty else { return "" }

        var out: [Character] = []
        out.reserveCapacity(letters.count)

        func push(_ ch: Character) {
            if out.last != ch {
                out.append(ch)
            }
        }

        func isVowel(_ ch: Character) -> Bool {
            ch == "a" || ch == "e" || ch == "i" || ch == "o" || ch == "u" || ch == "y"
        }

        var i = 0
        let n = letters.count
        // Leading vowel marker keeps "apple" apart from "pull" and "opus" apart from "pus".
        if isVowel(letters[0]) {
            out.append("A")
        }

        // Silent English word-initial consonant pairs.
        if n >= 2 {
            let p0 = letters[0], p1 = letters[1]
            if (p0 == "k" && p1 == "n") || (p0 == "g" && p1 == "n")
                || (p0 == "p" && p1 == "n") || (p0 == "w" && p1 == "r")
                || (p0 == "p" && p1 == "s") {
                i = 1
            }
        }

        while i < n {
            let c = letters[i]
            let next: Character? = (i + 1 < n) ? letters[i + 1] : nil
            let next2: Character? = (i + 2 < n) ? letters[i + 2] : nil

            if isVowel(c) {
                // Silent 'w' after a vowel ("clawed", "cloud", "bow", "new").
                if next == "w" && (c == "a" || c == "e" || c == "o") {
                    i += 2
                } else {
                    i += 1
                }
                continue
            }

            // Labiovelar cluster: Qwen / Quen / Kwen / Quinn / Queen / Gwen -> KW
            if (c == "q" || c == "k" || c == "g") && (next == "u" || next == "w") {
                push("K")
                push("W")
                i += 2
                continue
            }
            if c == "q" {
                push("K")
                i += 1
                continue
            }
            if c == "p" && next == "h" {
                push("F")
                i += 2
                continue
            }
            if c == "g" && next == "h" {
                if i == 0 || (next2.map(isVowel) ?? false) {
                    push("G")
                }
                i += 2
                continue
            }
            if c == "t" && next == "c" && next2 == "h" {
                push("X")
                i += 3
                continue
            }
            if (c == "s" || c == "c") && next == "h" {
                push("X")
                i += 2
                continue
            }
            if c == "t" && next == "h" {
                push("T")
                i += 2
                continue
            }
            if c == "c" && next == "k" {
                push("K")
                i += 2
                continue
            }
            if c == "x" {
                push("K")
                push("S")
                i += 1
                continue
            }
            if c == "c" {
                if let next, next == "e" || next == "i" || next == "y" {
                    push("S")
                } else {
                    push("K")
                }
                i += 1
                continue
            }
            if c == "z" {
                push("S")
                i += 1
                continue
            }
            if c == "h" {
                // Keep initial 'h' ("hugging", "hyper"), drop medial silent 'h'.
                if i == 0 {
                    push("H")
                }
                i += 1
                continue
            }
            if c >= "a" && c <= "z" {
                push(Character(c.uppercased()))
            } else if c >= "0" && c <= "9" {
                push(c)
            }
            i += 1
        }

        return String(out)
    }

    /// Levenshtein edit distance between two short strings.
    public static func editDistance(_ lhs: String, _ rhs: String) -> Int {
        let a = Array(lhs)
        let b = Array(rhs)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        var curr = Array(repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            curr[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
            }
            swap(&prev, &curr)
        }
        return prev[b.count]
    }
}

/// Built-in offline AI & developer term pack loaded from `Resources/dev-pack.tsv`.
public final class DevTermPack: @unchecked Sendable {
    public static let shared: DevTermPack = {
        guard let url = Bundle.module.url(forResource: "dev-pack", withExtension: "tsv"),
              let data = try? LocalFile.read(url),
              let text = String(data: data, encoding: .utf8) else {
            return DevTermPack(tsv: "")
        }
        return DevTermPack(tsv: text)
    }()

    public let entries: [TermPackEntry]
    public let clusterKeywords: [String: Set<String>]
    public let commonWords: Set<String>
    public let acousticBoostTerms: [String]

    // Prebuilt lookup indices (immutable after init).
    let byWrittenLower: [String: Int]
    let byExactEn: [String: Int]
    let bySqueezed: [String: Int]
    let byEnPhonetic: [String: [Int]]
    let byExactRu: [String: Int]
    let byRuPhonetic: [String: Int]
    let byRuPhoneticInflected: [String: Int]
    /// Non-colliding written terms that act as unambiguous co-occurrence anchors.
    let anchorLower: [String: String]
    /// Capitalized written terms (including colliding brands like "Gemini", "Claude")
    /// that act as co-occurrence anchors when the recognizer wrote them capitalized.
    let capitalizedAnchor: [String: String]

    public init(tsv: String) {
        var parsedEntries: [TermPackEntry] = []
        var clusters: [String: Set<String>] = [:]
        var common: Set<String> = []

        for rawLine in tsv.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            if cols[0] == "@cluster", cols.count >= 3 {
                let kws = cols[2].split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                clusters[cols[1], default: []].formUnion(kws)
                continue
            }
            if cols[0] == "@common", cols.count >= 2 {
                let words = cols[1].split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                common.formUnion(words)
                continue
            }
            guard cols.count >= 2 else { continue }
            let written = cols[0]
            let cluster = cols[1]
            let flags = cols.count > 2 ? cols[2] : ""
            let enCol = cols.count > 3 ? cols[3] : ""
            let ruCol = cols.count > 4 ? cols[4] : ""
            let kwCol = cols.count > 5 ? cols[5] : ""

            let enSpoken = enCol.isEmpty ? [] : enCol.split(separator: "|").map(String.init)
            let ruSpoken = ruCol.isEmpty ? [] : ruCol.split(separator: "|").map(String.init)
            let keywords = kwCol.isEmpty ? [] : kwCol.split(separator: "|").map(String.init)

            parsedEntries.append(TermPackEntry(
                written: written,
                cluster: cluster,
                boostEligible: flags.contains("B"),
                colliding: flags.contains("C"),
                inflectsRu: flags.contains("I"),
                enSpoken: enSpoken,
                ruSpoken: ruSpoken,
                keywords: keywords
            ))
        }

        self.entries = parsedEntries
        self.clusterKeywords = clusters
        self.commonWords = common
        self.acousticBoostTerms = parsedEntries
            .filter { $0.boostEligible && !$0.colliding }
            .map(\.written)

        var byWrittenLower: [String: Int] = [:]
        var byExactEn: [String: Int] = [:]
        var ambiguousEn: Set<String> = []
        var bySqueezed: [String: Int] = [:]
        var ambiguousSqueezed: Set<String> = []
        var byEnPhonetic: [String: [Int]] = [:]
        var byExactRu: [String: Int] = [:]
        var ambiguousRu: Set<String> = []
        var byRuPhonetic: [String: Int] = [:]
        var ambiguousRuPhon: Set<String> = []
        var byRuPhoneticInflected: [String: Int] = [:]
        var ambiguousRuPhonInfl: Set<String> = []
        var anchorLower: [String: String] = [:]
        var capitalizedAnchor: [String: String] = [:]

        for (idx, entry) in parsedEntries.enumerated() {
            let low = entry.written.lowercased()
            if byWrittenLower[low] == nil {
                byWrittenLower[low] = idx
            }
            if !entry.colliding && !common.contains(low) {
                anchorLower[low] = entry.cluster
            }
            if entry.written.contains(where: { $0.isASCII && $0.isUppercase }) {
                capitalizedAnchor[entry.written] = entry.cluster
            }

            // Index written form + explicit English spoken forms.
            let enForms = [low] + entry.enSpoken
            for form in enForms {
                if let existing = byExactEn[form], existing != idx {
                    // Curated/earlier entry wins if exact written matches; otherwise mark ambiguous.
                    if parsedEntries[existing].written.lowercased() != form {
                        ambiguousEn.insert(form)
                    }
                } else {
                    byExactEn[form] = idx
                }
            }

            if Self.isSqueezableName(entry.written) {
                let sq = EnglishPhonetic.compacted(entry.written)
                if !sq.isEmpty {
                    if let existing = bySqueezed[sq], existing != idx {
                        ambiguousSqueezed.insert(sq)
                    } else {
                        bySqueezed[sq] = idx
                    }
                }
                // Index English phonetic key only for curated high-signal entries
                // (never long-tail npm/Wikidata slugs) so ordinary English words
                // cannot drift into obscure package names.
                if entry.boostEligible || !entry.keywords.isEmpty {
                    let pk = EnglishPhonetic.key(of: entry.written)
                    if pk.count >= 3, sq.count >= 4 {
                        byEnPhonetic[pk, default: []].append(idx)
                    }
                }
            }

            // Index Russian Cyrillic spoken forms (exact + curated PhoneticKey).
            let curated = entry.boostEligible || !entry.keywords.isEmpty
            for ru in entry.ruSpoken {
                let ruLow = ru.lowercased()
                if let existing = byExactRu[ruLow], existing != idx {
                    ambiguousRu.insert(ruLow)
                } else {
                    byExactRu[ruLow] = idx
                }
                if curated && !entry.colliding && !common.contains(ruLow) && anchorLower[ruLow] == nil {
                    anchorLower[ruLow] = entry.cluster
                }
                if curated {
                    let compactedRu = ruLow.filter { $0 != " " && $0 != "-" }
                    if compactedRu.count >= PhoneticMatching.minimumLetters,
                       compactedRu.unicodeScalars.allSatisfy({ (0x0400...0x04FF).contains($0.value) }) {
                        let pk = PhoneticKey.of(compactedRu)
                        if let existing = byRuPhonetic[pk], existing != idx {
                            ambiguousRuPhon.insert(pk)
                        } else {
                            byRuPhonetic[pk] = idx
                        }
                        if entry.inflectsRu {
                            if let existing = byRuPhoneticInflected[pk], existing != idx {
                                ambiguousRuPhonInfl.insert(pk)
                            } else {
                                byRuPhoneticInflected[pk] = idx
                            }
                        }
                    }
                }
            }
        }

        for k in ambiguousEn { byExactEn.removeValue(forKey: k) }
        for k in ambiguousSqueezed { bySqueezed.removeValue(forKey: k) }
        for k in ambiguousRu { byExactRu.removeValue(forKey: k) }
        for k in ambiguousRuPhon { byRuPhonetic.removeValue(forKey: k) }
        for k in ambiguousRuPhonInfl { byRuPhoneticInflected.removeValue(forKey: k) }

        self.byWrittenLower = byWrittenLower
        self.byExactEn = byExactEn
        self.bySqueezed = bySqueezed
        self.byEnPhonetic = byEnPhonetic
        self.byExactRu = byExactRu
        self.byRuPhonetic = byRuPhonetic
        self.byRuPhoneticInflected = byRuPhoneticInflected
        self.anchorLower = anchorLower
        self.capitalizedAnchor = capitalizedAnchor
    }

    static func isSqueezableName(_ written: String) -> Bool {
        guard let first = written.first, let last = written.last,
              first.isASCII && (first.isLetter || first.isNumber),
              last.isASCII && (last.isLetter || last.isNumber) else { return false }
        guard written.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == " " || $0 == "-") }) else {
            return false
        }
        return written.contains { $0.isASCII && $0.isUppercase }
    }
}
