/// Keep quoted words intact when checking a restart, correction or Return.
enum LiteralRequest {
    private static func request(_ words: [String]) -> ArraySlice<String> {
        switch words.first {
        case "please", "пожалуйста", "можешь": return words.dropFirst()
        case "can", "could": return words.dropFirst().first == "you" ? words.dropFirst(2) : words[...]
        default: return words[...]
        }
    }

    private static let direct = [
        "write verbatim", "transcribe verbatim", "repeat verbatim", "copy verbatim",
        "write word for word", "transcribe word for word", "repeat word for word",
        "скажи дословно", "повтори дословно", "запиши дословно",
        "скажи слово в слово", "повтори слово в слово", "запиши слово в слово"
    ].map { $0.split(separator: " ").map(String.init) }

    private static let introductions = [
        "quote this", "copy this phrase exactly", "copy this phrase", "copy the phrase", "preserve the words",
        "keep the exact words", "keep the exact wording", "transcribe exactly", "use this quotation",
        "the exact wording was", "the transcript must stay", "here is the literal text",
        "скопируй фразу", "сохрани фразу", "оставь слова", "сохрани точную формулировку",
        "приведи цитату", "привести цитату", "впиши цитату", "буквальный текст", "вот точная формулировка"
    ].map { $0.split(separator: " ").map(String.init) }

    /// A stand-alone instruction at the start applies to the whole take.
    /// "Quote this price" and a quote inside a sentence are ordinary dictation.
    static func wholeDraft(_ text: String) -> Bool {
        guard let stop = text.firstIndex(where: { CleanVerbatim.sentenceEnding.contains($0) || $0 == ParagraphBreaks.marker }),
              text[text.index(after: stop)...].contains(where: { !$0.isWhitespace }) else { return false }
        let words = text[..<stop].split(maxSplits: 9) { $0.isWhitespace || $0 == "," }.map { $0.lowercased() }
        let lead = Array(request(words))
        if lead == ["quote", "this"] { return true }
        return direct.contains { opening in
            guard lead.starts(with: opening) else { return false }
            let rest = Array(lead.dropFirst(opening.count))
            return rest.isEmpty || rest == ["the", "following", "words"] || rest == ["следующие", "слова"]
        }
    }

    // A stop inside an unfinished quotation does not authorize Return.
    // Check before cleanup, which can fold smart quotes into straight ones.
    static func includesEnding(_ prefix: String) -> Bool {
        var closes: [Character] = []
        var afterWord = false
        for i in prefix.indices {
            let c = prefix[i]
            defer { afterWord = c.isLetter || c.isNumber }
            if (c == "'" || c == "’") && afterWord {
                let next = prefix.index(after: i)
                if next < prefix.endIndex, prefix[next].isLetter { continue }  // don't, it’s
            }
            if closes.last == c {
                closes.removeLast()
                continue
            }
            switch c {
            case "«": closes.append("»")
            case "„": closes.append("“")
            case "“": closes.append("”")
            case "‘": closes.append("’")
            case "'", "\"":
                if !afterWord { closes.append(c) }  // James' report, 27" monitor
            default: break
            }
        }
        if !closes.isEmpty { return true }

        // A recognizer may put a stop after “Quote this”. Require the
        // whole previous sentence so “Quote this price” still works.
        let last = prefix.split(whereSeparator: CleanVerbatim.sentenceEnding.contains)
            .last { !$0.allSatisfy(\.isWhitespace) } ?? ""
        let words = last.lowercased().split { $0.isWhitespace || $0 == "," }.map(String.init)
        let lead = Array(request(words))
        return direct.contains(lead) || introductions.contains(lead)
    }

    static func quoted<T>(
        before: ArraySlice<T>, first: T, after: ArraySlice<T>, correctingNumber: Bool = false,
        text: (T) -> String, word: (T) -> String
    ) -> Bool {
        func mark(_ c: Character) -> Bool { "\"«»“”".contains(c) }
        // A finished quotation must not protect the correction that follows it.
        if let left = before.last(where: { text($0).contains(where: mark) }) {
            let close: Character
            switch text(left).first {
            case "\"": close = "\""
            case "«": close = "»"
            case "“": close = "”"
            default: return false
            }
            guard !text(left).dropFirst().contains(where: mark),
                  let right = after.first(where: { text($0).contains(where: mark) }) else { return false }
            return text(right).reversed().first(where: { !CleanVerbatim.trailingPunctuation.contains($0) }) == close
        }
        let lead = request(before.prefix(8).map(word))
        let explicit = direct.first(where: { lead.starts(with: $0) })
        if explicit == nil && (lead.first == "скажи" || lead.first == "запиши") {
            return after.suffix(3).map(word) == ["именно", "как", "написано"]
        }
        // "Quote this price" asks for a price. Require a colon or a fresh clause.
        guard let intro = explicit ?? introductions.first(where: { lead.starts(with: $0) }) else { return false }
        let i = before.startIndex + lead.startIndex + intro.count
        let opening = i < before.endIndex ? before[i] : first
        if text(before[i - 1]).hasSuffix(":") { return true }
        // "Copy the phrase Lunch costs five..." introduces a sentence.
        // "Copy the phrase to the report..." names a destination. A bare
        // number can also select a phrase or say how many copies to make.
        let attachment = [
            "in", "to", "from", "of", "at", "for", "on", "onto", "into", "by", "number", "page", "line",
            "в", "во", "из", "к", "для", "на", "с", "со", "до", "по", "номер", "строка"
        ]
        if attachment.contains(word(opening)) {
            // “В комнате пять, нет, семь книг” is a sentence. “В файл
            // пять, нет, семь раз” specifies a copy count. Expect a noun
            // after the number and a capitalized location before it.
            guard correctingNumber,
                  explicit != nil || lead.first == "copy" || lead.first == "скопируй",
                  text(opening).first?.isUppercase == true,
                  before.endIndex - i >= 2,
                  let next = after.first, word(next).count >= 3,
                  word(next).allSatisfy({ $0.isLetter }),
                  !["times", "copies", "раз", "раза", "копий", "копии"].contains(word(next))
            else { return false }
            switch word(opening) {
            case "в", "во", "на": return true
            case "in", "at", "on":
                return before[i...].contains { ["is", "are", "were", "was", "have", "has", "had", "saw"].contains(word($0)) }
            default: return false
            }
        }
        if explicit != nil {
            // “Transcribe verbatim from page five” describes the source.
            // “Repeat verbatim three times” describes the task.
            let selector = [
                "page", "line", "chapter", "section", "paragraph", "slide", "number",
                "страницу", "страницы", "строку", "строки", "главу", "главы", "раздел", "абзац", "слайд", "номер"
            ]
            if selector.contains(word(first)) || (i < before.endIndex && selector.contains(word(before[before.endIndex - 1]))) {
                return false
            }
            if before.endIndex - i <= 1, let unit = after.first, ["times", "раз", "раза"].contains(word(unit)) {
                return false
            }
            return true
        }
        if i < before.endIndex, text(opening).first?.isUppercase == true {
            let next = i + 1 < before.endIndex ? before[i + 1] : first
            if lead.first == "copy" || lead.first == "скопируй" {
                // A named phrase can still have a copy count or a destination.
                if let unit = after.first, ["times", "раз", "раза"].contains(word(unit)) { return false }
                // “Good morning to five, no, seven people” corrects the recipient count.
                if correctingNumber, let last = before.last, ["to", "into"].contains(word(last)) { return false }
                let tail = before[(i + 1)...].dropLast()
                if tail.contains(where: { attachment.contains(word($0)) }) { return false }
                if !attachment.contains(word(next)) { return true }
            } else if ["the", "a", "an", "my", "our", "your"].contains(word(next)) {
                return true
            }
        }
        // Count "we'll" and "we’re" as clause openers, just like "we".
        let stem = word(opening).prefix { $0 != "'" && $0 != "’" }
        return [
            "i", "we", "you", "he", "she", "they", "it", "let", "please", "can", "could",
            "the", "why", "when", "how", "who", "where", "what", "would", "will", "do", "did",
            "я", "мы", "вы", "ты", "он", "она", "они", "мне", "нам", "тебе", "вам", "им",
            "можно", "можешь", "можете", "давай", "давайте", "когда", "как", "что", "где", "кто"
        ].contains(String(stem))
    }

    /// Protect only the pair requested. An earlier price cannot block a date correction.
    static func keepBoth(_ words: [String], previous: Bool, number: Bool) -> Bool {
        let lead = request(words)
        let noun: ArraySlice<String>
        if lead.starts(with: ["i", "need"]) || lead.starts(with: ["мне", "нужны"]) {
            noun = lead.dropFirst(2)
        } else if ["keep", "retain", "оставь", "сохрани"].contains(lead.first ?? "")
            || (number && ["record", "запиши"].contains(lead.first ?? "")) {
            noun = lead.dropFirst()
        } else {
            return false
        }
        if number {
            guard noun.count == 2, let label = noun.last else { return false }
            switch noun.first {
            case "both": return ["prices", "amounts", "numbers", "values"].contains(label)
            case "обе": return ["цены", "суммы"].contains(label)
            case "оба": return ["числа", "значения"].contains(label)
            default: return false
            }
        }
        guard noun.starts(with: ["both", "dates"]) || noun.starts(with: ["both", "days"])
            || noun.starts(with: ["обе", "даты"]) || noun.starts(with: ["оба", "дня"]) else { return false }
        let rest = Array(noun.dropFirst(2))
        if previous {
            if rest.isEmpty { return true }
            if rest.count == 2 { return rest[0] == "в" && ["записи", "тексте", "примере"].contains(rest[1]) }
            guard rest.count == 3 else { return false }
            return (["on", "in"].contains(rest[0]) && ["this", "the"].contains(rest[1])
                && ["line", "record", "sentence", "example"].contains(rest[2]))
                || (rest.starts(with: ["в", "этой"]) && ["строке", "строчке", "записи"].contains(rest[2]))
        }
        return rest.starts(with: ["в", "примере"])
            || (rest.count >= 2 && rest[0] == "in" && ["we", "i", "you", "they"].contains(rest[1]))
    }
}
