import Foundation

/// Very short words and common English and Russian function words need
/// evidence from the sentence before a spelling correction can apply.
enum LittleWords {
    static func isLittle(_ spoken: String) -> Bool {
        let trimmed = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return false }
        return (trimmed.allSatisfy(\.isLetter) && trimmed.count <= 2) || isListed(trimmed)
    }

    static func isListed(_ word: String) -> Bool {
        let key = fold(word)
        return listed.contains(key)
    }

    /// A learned rule can include unchanged neighbours. Check the word it
    /// changes, wherever that word occurs in the phrase.
    static func guardedPositions(spoken: String, written: String) -> [Int] {
        if isLittle(spoken) { return [0] }
        guard spoken.contains(where: \.isWhitespace) else { return [] }
        let before = spoken.split(whereSeparator: \.isWhitespace)
        let after = written.split(whereSeparator: \.isWhitespace)
        if before.count == after.count {
            // A whole name such as "The The" or "Hmm Labs" has no unchanged
            // neighbour. An acronym can still change "I" even in "The AI".
            let hasContext = zip(before, after).contains { $0 == $1 }
            return before.indices.filter {
                before[$0] != after[$0] && (hasContext || after[$0].dropFirst().contains(where: \.isUppercase))
                    && isLittle(String(before[$0]))
            }
        }
        // One little word may expand into several. A whole phrase that
        // contracts to a name ("open a" → "OpenAI") has no such slot.
        guard after.count > before.count else { return [] }
        let index = zip(before, after).prefix { $0 == $1 }.count
        guard index < before.count, isLittle(String(before[index])) else { return [] }
        let rest = before.dropFirst(index + 1)
        return after.suffix(rest.count).elementsEqual(rest) ? [index] : []
    }

    /// True only when local grammar excludes the ordinary reading. In doubt, `false`.
    static func allowsMatch(spoken: String, written: String, in text: String, range: Range<String.Index>) -> Bool {
        guard !touchesJoining(in: text, range: range) else { return false }
        let key = fold(spoken.trimmingCharacters(in: .whitespacesAndNewlines))
        let prevRange = neighborRange(before: true, of: range, in: text)
        let nextRange = neighborRange(before: false, of: range, in: text)
        let prev = prevRange.map { fold(String(text[$0])) }
        let next = nextRange.map { fold(String(text[$0])) }
        let next2Range = nextRange.flatMap { neighborRange(before: false, of: $0, in: text) }
        let next2 = next2Range.map { fold(String(text[$0])) }
        // Do not strand punctuation. The cleanup pass handles pauses between commas.
        if written.isEmpty, hesitations.contains(key) {
            guard prev != nil || next != nil,
                  prev != nil || range.lowerBound == text.startIndex,
                  next != nil || range.upperBound == text.endIndex
            else { return false }
            return key != "ну" || (prev != "да" && prev != "и" && (next != "и" || next2 != "ну"))
        }
        if prev == key { return false }

        let listed = isListed(key)
        if !listed, key.count == 2 {
            if written.isEmpty { return true }
            if prev == nil, next == nil, !hasVowel(key),
               text.trimmingCharacters(in: .whitespacesAndNewlines).count == text[range].count { return true }
            if isASCII(key), let prev, isCyrillic(prev), next.map(isCyrillic) ?? true { return true }
        }
        if key == "i", let next, next == "assistant" || next == "assistants", prev != "am", prev != "was" { return true }
        if let prev, englishDeterminers.contains(prev), (!listed && key.count == 2) || englishTargets.contains(key) {
            if key == "i", let next {
                if next == "in" || englishFirstPersonVerbs.contains(next) || englishSymbolNouns.contains(next) { return false }
                if prev == "the", englishLocativePrepositions.contains(next) { return false }
                if prev == "the", next == "and", let next2, isEnglishLetterOrRoman(next2) { return false }
                // "Remove the I from IT" and "the I of API" name the letter.
                if next == "of" || next == "from", let whole = next2Range,
                   text[whole].count >= 2, text[whole].contains("I"), text[whole].allSatisfy(\.isUppercase) {
                    if next == "of" { return false }
                    if let prevRange, let verb = neighborRange(before: true, of: prevRange, in: text),
                       englishRemovals.contains(fold(String(text[verb]))) { return false }
                }
            }
            if key == "it", let next, englishStartsItClause(next) { return false }
            if key == "us", let next, englishStartsUsPhrase(next, next2: next2) { return false }
            if key == "or", let next, englishNamesOrKeyword(next) { return false }
            return true
        }
        if englishCrossScript.contains(key), let prev, let next, isCyrillic(prev), isCyrillic(next) {
            if key == "i", isRussianNumberedNoun(prev) { return false }
            return true
        }
        if key == "по", let prev, russianOblique.contains(prev) || russianNeuter.contains(prev) {
            return next.map { !russianPoGoverns($0) } ?? true
        }
        if russianPrepositions.contains(key), let prev {
            return russianOblique.contains(prev) || (next == nil && russianNeuter.contains(prev))
        }
        return false
    }

    static func touchesJoining(in text: String, range: Range<String.Index>, deleting: Bool = false) -> Bool {
        if range.lowerBound > text.startIndex {
            var left = text.index(before: range.lowerBound)
            if "'’-/".contains(text[left]) { return true }
            if text[left] == "." {
                // A deletion may follow a pause. Keep ".actually", "file..actually"
                // and "/...actually" intact. Spelling rules keep their old boundaries.
                guard deleting else { return true }
                let last = left
                while left > text.startIndex, text[text.index(before: left)] == "." {
                    left = text.index(before: left)
                }
                if left == last || (left > text.startIndex && !text[text.index(before: left)].isWhitespace) {
                    return true
                }
            }
        }
        guard range.upperBound < text.endIndex else { return false }
        let after = text[range.upperBound]
        if "'’-/".contains(after) { return true }
        if after == "." {
            var next = text.index(after: range.upperBound)
            if next < text.endIndex, text[next].isLetter || text[next].isNumber { return true }
            // A single letter followed by a stop and more lowercase text is being spelled.
            guard text.index(after: range.lowerBound) == range.upperBound else { return false }
            while next < text.endIndex, text[next] == " " || text[next] == "\t" { next = text.index(after: next) }
            return next < text.endIndex && text[next].isLowercase
        }
        return false
    }

    private static func neighborRange(before: Bool, of range: Range<String.Index>, in text: String) -> Range<String.Index>? {
        var cursor = before ? range.lowerBound : range.upperBound, sawSpace = false
        while before ? cursor > text.startIndex : cursor < text.endIndex {
            let step = before ? text.index(before: cursor) : cursor
            guard text[step] == " " || text[step] == "\t" else { break }
            sawSpace = true
            cursor = before ? step : text.index(after: cursor)
        }
        guard sawSpace else { return nil }
        let edge = cursor
        while before ? cursor > text.startIndex : cursor < text.endIndex {
            let step = before ? text.index(before: cursor) : cursor
            guard text[step].isLetter || text[step].isNumber else { break }
            cursor = before ? step : text.index(after: cursor)
        }
        let slice = before ? cursor..<edge : edge..<cursor
        return slice.isEmpty ? nil : slice
    }

    private static func isEnglishLetterOrRoman(_ word: String) -> Bool {
        (word.count == 1 && isASCII(word)) || ["ii", "iii", "iv", "vi", "vii", "viii", "ix"].contains(word)
    }

    private static func englishStartsItClause(_ word: String) -> Bool {
        if englishAuxiliaries.contains(word) || englishClauseAdverbs.contains(word) || englishIrregularPastVerbs.contains(word) {
            return true
        }
        if word.count >= 5, word.hasSuffix("ly"), !englishNonClauseLy.contains(word) { return true }
        if word.count >= 4, word.hasSuffix("ed"), !word.hasSuffix("eed"), word != "shed", word != "sled" { return true }
        if word.count >= 3, word.hasSuffix("s"), !isEnglishPluralNounAfterIT(word) { return true }
        return false
    }

    private static func isEnglishPluralNounAfterIT(_ word: String) -> Bool {
        if englishItPluralNouns.contains(word) { return true }
        return englishPluralNounSuffixes.contains { word.hasSuffix($0) }
    }

    private static func englishStartsUsPhrase(_ next: String, next2: String?) -> Bool {
        if englishUsFocusAdverbs.contains(next) { return true }
        if ["versus", "vs", "against", "or", "and"].contains(next), let next2, englishUsOpponents.contains(next2) {
            return true
        }
        return (next == "versus" || next == "vs") && next2 == nil
    }

    private static func englishNamesOrKeyword(_ next: String) -> Bool {
        isListed(next) || englishOrKeywordNouns.contains(next)
    }

    private static func russianPoGoverns(_ word: String) -> Bool {
        guard isCyrillic(word), word.count >= 2, !russianPoUngoverned.contains(word) else { return false }
        if word.hasSuffix("ое") { return false }
        if word.hasSuffix("ее") { return ["аллее", "батарее", "галерее", "идее", "колее", "шее"].contains(word) }
        if word.hasSuffix("ли") { return russianPoLiNouns.contains(word) }
        return russianPoCaseSuffixes.contains { word.hasSuffix($0) }
    }

    static func isRussianNumberedNoun(_ word: String) -> Bool {
        func has(_ stems: [String], _ endings: [String]) -> Bool {
            stems.contains { stem in
                word.hasPrefix(stem) && endings.contains(String(word.dropFirst(stem.count)))
            }
        }
        if has(russianNumberedMasc, ["", "а", "у", "е", "ом"]) { return true }
        if has(["том"], ["", "а", "е", "ом"]) { return true }
        if has(russianNumberedFemA, ["а", "ы", "и", "е", "у", "ой", "ей"]) { return true }
        if has(russianNumberedFemIya, ["я", "и", "ю", "ей"]) { return true }
        if has(russianNumberedFemSoft, ["ь", "и", "ью"]) { return true }
        if has(["приложени"], ["е", "я", "ю", "и", "ем"]) { return true }
        if has(["правил"], ["о", "а", "у", "е", "ом"]) { return true }
        if has(["стать"], ["я", "и", "е", "ю", "ей"]) { return true }
        if has(["уров"], ["ень", "ня", "ню", "не", "нем"]) { return true }
        if has(["рисун"], ["ок", "ка", "ку", "ке", "ком"]) { return true }
        if has(["столб"], ["ец", "ца", "цу", "це", "цом"]) { return true }
        return has(["римск"], ["ая", "ой", "ую", "ий", "ого", "ое"])
    }

    private static func fold(_ word: String) -> String { word.lowercased().replacing("ё", with: "е").replacing("’", with: "'") }
    private static func isASCII(_ s: String) -> Bool { !s.isEmpty && s.unicodeScalars.allSatisfy { (0x61...0x7A).contains($0.value) } }
    private static func isCyrillic(_ s: String) -> Bool { !s.isEmpty && s.unicodeScalars.allSatisfy { (0x0430...0x044F).contains($0.value) } }
    private static func hasVowel(_ s: String) -> Bool { s.contains { "aeiouyаеиоуыэюя".contains($0) } }
    private static let hesitations: Set<String> = ["hm", "uh", "ну", "хм", "э", "эм", "ээ"]
    private static let englishRemovals: Set<String> = [
        "cut", "delete", "deleted", "deleting", "drop", "dropped", "dropping", "erase", "erased", "omit", "omitted", "remove",
        "removed", "removes", "removing", "strip", "stripped", "take", "took",
    ]
    private static let englishDeterminers: Set<String> = ["a", "an", "every", "its", "my", "our", "the", "their", "your"]
    private static let englishTargets: Set<String> = ["he", "him", "i", "it", "me", "or", "she", "them", "they", "us", "we", "you"]
    private static let englishCrossScript: Set<String> = ["i", "it", "us"]
    private static let englishFirstPersonVerbs: Set<String> = [
        "ain", "am", "believe", "can", "could", "couldn", "did", "didn", "do", "don", "feel", "got", "had", "hadn",
        "have", "haven", "hope", "know", "like", "love", "made", "may", "mean", "might", "must", "need", "said",
        "see", "shall", "should", "shouldn", "think", "told", "want", "was", "went", "will", "wish", "won", "would", "wouldn",
    ]
    private static let englishLocativePrepositions: Set<String> = [
        "above", "after", "at", "before", "behind", "below", "beneath", "beside", "between",
        "in", "inside", "near", "next", "on", "outside", "over", "under", "underneath",
    ]
    private static let englishSymbolNouns: Set<String> = [
        "axes", "axis", "beam", "beams", "button", "buttons", "channel", "channels", "character", "characters",
        "column", "columns", "coordinate", "coordinates", "current", "currents", "curve", "curves",
        "glyph", "glyphs", "key", "keys", "letter", "letters", "matrices", "matrix", "numeral", "numerals",
        "pin", "pins", "row", "rows", "serif", "stroke", "subscript", "superscript", "symbol", "symbols",
        "tensor", "value", "values", "variable", "variables", "vector", "vectors", "vowel", "vowels",
    ]
    private static let englishAuxiliaries: Set<String> = [
        "ain", "can", "could", "couldn", "did", "didn", "does", "doesn", "had", "hadn", "has", "hasn",
        "is", "isn", "may", "might", "must", "should", "shouldn", "was", "wasn", "will", "won", "would", "wouldn",
    ]
    private static let englishClauseAdverbs: Set<String> = [
        "almost", "already", "also", "always", "barely", "even", "ever", "hardly", "just", "maybe", "nearly",
        "never", "not", "often", "only", "rarely", "really", "seldom", "soon", "still", "too", "usually",
    ]
    private static let englishNonClauseLy: Set<String> = [
        "anomaly", "assembly", "daily", "early", "family", "friendly", "hourly", "monthly",
        "quarterly", "rally", "reply", "supply", "timely", "weekly", "yearly",
    ]
    private static let englishIrregularPastVerbs: Set<String> = [
        "became", "began", "blew", "bought", "broke", "brought", "built", "came", "caught", "chose", "drew", "drove",
        "fell", "felt", "flew", "forgot", "found", "froze", "gave", "got", "grew", "heard", "held", "hid", "kept",
        "knew", "left", "lost", "made", "meant", "met", "paid", "ran", "rode", "rose", "said", "sang", "sank", "sat",
        "saw", "sent", "shook", "shot", "slept", "sold", "spent", "spoke", "stood", "stole", "struck", "stuck",
        "swore", "taught", "thought", "threw", "told", "took", "understood", "went", "woke", "won", "wore", "wrote",
    ]
    private static let englishPluralNounSuffixes: [String] = [
        "ss", "us", "is", "ions", "ments", "ics", "ices", "ities", "cies", "ries", "gies", "nies", "isms", "ships", "nesses", "ists", "tors", "eers",
    ]
    private static let englishItPluralNouns: Set<String> = [
        "accounts", "admins", "advisors", "alerts", "apps", "assets", "audits", "backups", "bills", "browsers",
        "budgets", "bugs", "changes", "clients", "clusters", "computers", "containers", "controls", "costs",
        "customers", "days", "desks", "developers", "devs", "docs", "drivers", "fees", "folders", "folks",
        "goals", "groups", "guidelines", "guys", "headers", "hours", "incidents", "issues", "items", "jobs",
        "laptops", "leaders", "leads", "logs", "managers", "members", "months", "networks", "officers", "ops",
        "owners", "partners", "plans", "printers", "problems", "procedures", "projects", "providers", "rates",
        "reports", "reps", "requests", "resources", "risks", "roles", "rooms", "routers", "rules", "servers",
        "specs", "stages", "standards", "stats", "steps", "systems", "tasks", "teams", "tests", "tickets",
        "tiers", "tools", "updates", "users", "vendors", "weeks", "workers", "years",
    ]
    private static let englishUsFocusAdverbs: Set<String> = ["alone", "first", "not", "only", "together", "too"]
    private static let englishUsOpponents: Set<String> = [
        "all", "everybody", "everyone", "her", "him", "me", "nobody", "others", "them", "they", "world", "you",
    ]
    private static let englishOrKeywordNouns: Set<String> = [
        "block", "blocks", "branch", "branches", "button", "buttons", "case", "cases", "check", "checks",
        "clause", "clauses", "condition", "conditions", "conjunction", "conjunctions", "expression", "expressions",
        "filter", "filters", "gate", "gates", "key", "keys", "keyword", "keywords", "logic", "operator", "operators",
        "option", "options", "part", "parts", "path", "paths", "query", "queries", "rule", "rules", "side", "sides",
        "sign", "signs", "statement", "statements", "symbol", "symbols", "syntax", "test", "tests", "token", "tokens", "word", "words",
    ]
    private static let russianPrepositions: Set<String> = ["без", "в", "для", "за", "из", "к", "на", "над", "от", "по", "под", "при", "про", "с", "у", "через"]
    private static let russianOblique: Set<String> = [
        "вашего", "вашем", "вашему", "вашим", "локального", "моего", "моем", "моему", "моим", "нашего", "нашем", "нашему", "нашим",
        "нового", "новом", "новому", "новым", "облачного", "отечественного", "планового", "российского", "свободного", "своего", "своем", "своему",
    ]
    private static let russianNeuter: Set<String> = ["ваше", "локальное", "мое", "наше", "новое", "облачное", "отечественное", "плановое", "российское", "свое"]
    private static let russianPoCaseSuffixes: [String] = ["у", "ю", "е", "и", "ам", "ям", "ым", "им", "ем", "ум", "ой", "ей"]
    private static let russianPoUngoverned: Set<String> = [
        "более", "больше", "будем", "буду", "были", "вместе", "вообще", "все", "выше", "где", "даже", "далее",
        "если", "еще", "же", "и", "или", "иначе", "кроме", "ли", "лучше", "между", "меньше", "мой", "не", "ни",
        "ниже", "ну", "позже", "после", "потому", "почему", "почти", "при", "проще", "раньше", "свой", "среди",
        "также", "там", "твой", "тоже", "у", "уже", "хуже", "чаще", "чем",
    ]
    private static let russianPoLiNouns: Set<String> = [
        "боли", "вертикали", "горизонтали", "детали", "диагонали", "магистрали", "мебели", "медали",
        "модели", "морали", "мысли", "отрасли", "панели", "параллели", "печали", "постели", "прибыли",
        "пыли", "роли", "соли", "спирали", "цели",
    ]
    private static let russianNumberedMasc: [String] = [
        "акт", "блок", "вариант", "зал", "знак", "индекс", "канал", "класс", "номер", "параграф", "план",
        "подпункт", "пункт", "раздел", "ряд", "символ", "тип", "ток", "тур", "цикл", "шаг", "эпизод", "этап",
    ]
    private static let russianNumberedFemA: [String] = [
        "балк", "букв", "глав", "групп", "зон", "клавиш", "кнопк", "колонк", "матриц", "строк", "схем", "таблиц", "фаз", "форм", "цифр",
    ]
    private static let russianNumberedFemIya: [String] = ["верси", "категори", "лини", "секци", "сери", "стади"]
    private static let russianNumberedFemSoft: [String] = ["степен", "ступен", "част"]

    private static let listed: Set<String> = {
        guard let url = Bundle.module.url(forResource: "little-words", withExtension: "txt"),
              let data = try? LocalFile.read(url) else { return [] }
        return Set(String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init))
    }()
}
