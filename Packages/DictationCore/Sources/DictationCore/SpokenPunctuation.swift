import Foundation

/// Turns Russian punctuation said aloud into the marks themselves.
///
/// People dictate punctuation: "привет запятая как дела вопросительный знак"
/// is "Привет, как дела?". The recognizer writes the words, and often adds a
/// mark of its own around them ("Привет, запятая, как дела? Вопросительный
/// знак."), so a said mark replaces the recognizer's mark next to it.
///
/// - "запятая" `,`, "точка с запятой" `;`, "двоеточие" `:`, "многоточие" `…`,
///   "вопросительный знак" `?`, "восклицательный знак" `!`: after the word
///   before them; after `?` and `!` the next word gets a capital.
/// - "точка" `.` only where a sentence plainly ends there: at the end, before a
///   capital, or before "новая строка" or "новый абзац". "Точка зрения",
///   "яндекс точка ру" and "два точка ноль" stay words.
/// - "открыть скобку" `(`, "закрыть скобку" `)`, "открыть кавычки" `«`,
///   "закрыть кавычки" `»`, with "открой", "открываем" and "скобка
///   открывается" and the like; "тире" ` — `.
/// - "новая строка" and "с новой строки" a line break, "новый абзац" a blank
///   line, in prose apps only, as "новый абзац" works in Clean Verbatim. The
///   same words at the very end are the trailing new-line command.
///
/// A word that is being talked about stays a word: "здесь нужна запятая",
/// "эта точка", "конечная точка", "поставь вопросительный знак", "запятая
/// перед что". So does
/// a comma between two numbers ("три запятая пять"), which the number reader
/// writes as a decimal, a mark with nothing to stand next to, and anything in
/// a terminal or a code editor, where a said mark is more likely code being
/// discussed, and Ukrainian or Bulgarian text (`CyrillicLanguage`), where
/// "точка" and "кома" belong to another language's rules. Protected spans are
/// never touched.
enum SpokenPunctuation {
    enum Placement {
        /// Joins the word before: "привет,".
        case closing
        /// Joins the word after: "(смотри".
        case opening
        /// Stands between spaces: "Москва — столица".
        case standalone
        /// A line break before the word after, in prose only.
        case lineBreak
    }

    struct Command {
        let words: [String]
        let mark: String
        let placement: Placement
        var endsSentence = false
        /// One noun that can be talked about: "эта запятая".
        var isNoun = false
    }

    /// Longest first, so "точка с запятой" is read before "точка".
    static let commands: [Command] = [
        Command(words: ["точка", "с", "запятой"], mark: ";", placement: .closing),
        Command(words: ["вопросительный", "знак"], mark: "?", placement: .closing, endsSentence: true),
        Command(words: ["восклицательный", "знак"], mark: "!", placement: .closing, endsSentence: true),
        Command(words: ["открыть", "скобку"], mark: "(", placement: .opening),
        Command(words: ["открой", "скобку"], mark: "(", placement: .opening),
        Command(words: ["открываем", "скобку"], mark: "(", placement: .opening),
        Command(words: ["скобка", "открывается"], mark: "(", placement: .opening),
        Command(words: ["открывающая", "скобка"], mark: "(", placement: .opening),
        Command(words: ["закрыть", "скобку"], mark: ")", placement: .closing),
        Command(words: ["закрой", "скобку"], mark: ")", placement: .closing),
        Command(words: ["закрываем", "скобку"], mark: ")", placement: .closing),
        Command(words: ["скобка", "закрывается"], mark: ")", placement: .closing),
        Command(words: ["закрывающая", "скобка"], mark: ")", placement: .closing),
        Command(words: ["открыть", "кавычки"], mark: "«", placement: .opening),
        Command(words: ["открой", "кавычки"], mark: "«", placement: .opening),
        Command(words: ["открываем", "кавычки"], mark: "«", placement: .opening),
        Command(words: ["кавычки", "открываются"], mark: "«", placement: .opening),
        Command(words: ["закрыть", "кавычки"], mark: "»", placement: .closing),
        Command(words: ["закрой", "кавычки"], mark: "»", placement: .closing),
        Command(words: ["закрываем", "кавычки"], mark: "»", placement: .closing),
        Command(words: ["кавычки", "закрываются"], mark: "»", placement: .closing),
        Command(words: ["с", "новой", "строки"], mark: "\n", placement: .lineBreak),
        Command(words: ["новая", "строка"], mark: "\n", placement: .lineBreak),
        Command(words: ["новый", "абзац"], mark: "\n\n", placement: .lineBreak),
        Command(words: ["запятая"], mark: ",", placement: .closing, isNoun: true),
        Command(words: ["двоеточие"], mark: ":", placement: .closing, isNoun: true),
        Command(words: ["многоточие"], mark: "…", placement: .closing, isNoun: true),
        Command(words: ["тире"], mark: "—", placement: .standalone, isNoun: true),
        Command(words: ["точка"], mark: ".", placement: .closing, endsSentence: true, isNoun: true),
    ]

    /// Words before a mark that make it a thing talked about: "нужна
    /// запятая", "эта точка", "поставь вопросительный знак", "без запятой".
    static let aboutBefore: Set<String> = [
        "эта", "эту", "этой", "та", "ту", "той", "одна", "одну", "какая", "какую", "каждая", "каждую", "лишняя",
        "лишний", "лишнюю", "нужна", "нужен", "нужно", "нужны", "ставится", "ставим", "ставить", "ставь",
        "поставь", "поставить", "поставьте", "поставил", "поставила", "убери", "убрать", "уберите", "удали",
        "удалить", "стоит", "стоять", "есть", "нет", "без", "с", "со", "после", "перед", "между", "это",
        "вот", "где", "ли", "и", "моя", "твоя", "такая", "такой", "этот", "тот", "один", "какой", "каждый",
        "знак", "слово", "буква", "символ", "запятой", "точкой", "через", "в", "во", "на", "до", "от", "по",
        "под", "над", "из", "у", "о", "об", "про", "для", "к", "ко", "не", "или", "ни",
    ]

    /// Words after a mark that make it a thing talked about, or a word that
    /// is not a mark at all: "запятая перед что", "точка зрения", "точка ру".
    static let aboutAfter: Set<String> = [
        "перед", "после", "не", "нужна", "нужен", "здесь", "тут", "стоит", "ставится", "лишняя", "лишний",
        "была", "был", "будет", "есть", "это", "означает", "зрения", "опоры", "отсчёта", "отсчета",
        "доступа", "кипения", "росы", "невозврата", "сборки", "продаж", "входа", "роста", "ру", "рф", "ком",
        "орг", "нет", "су", "бай", "кз", "юа", "ио", "ай", "ап", "дев",
    ]

    static func apply(_ text: String, mode: PromptMode, appCategory: ContextAppCategory = .general) -> String {
        guard appCategory != .terminal, appCategory != .codeEditor else { return text }
        let lower = text.lowercased()
        guard triggers.contains(where: { lower.contains($0) }), !CyrillicLanguage.isNotRussian(text) else { return text }
        var pieces = WrittenForms.Pieces(text)
        var items = pieces.items
        var changed = false
        var index = 0
        while index < items.count {
            guard let command = match(at: index, in: items, mode: mode) else {
                index += 1
                continue
            }
            let last = index + command.words.count - 1
            switch command.placement {
            case .closing:
                var core = items[index - 1].core
                // The recognizer's own quote marks give way to the said ones.
                if command.mark == "»" { while let last = core.last, quoteMarks.contains(last) { core.removeLast() } }
                items[index - 1].text = core + command.mark
                let recognizerEnded = items[last].tail.contains { ".!?…".contains($0) }
                items.removeSubrange(index...last)
                if command.endsSentence, index < items.count {
                    capitalize(&items[index])
                } else if recognizerEnded, index < items.count, functionWords.contains(items[index].word) {
                    // "Привет, запятая. Как дела": the capital was the
                    // recognizer's full stop, not a name.
                    lowercase(&items[index])
                }
            case .opening:
                let separator = items[index].separator
                items.removeSubrange(index...last)
                items[index].separator = separator
                var text = Substring(items[index].text)
                if command.mark == "«" { while let first = text.first, quoteMarks.contains(first) { text.removeFirst() } }
                items[index].text = command.mark + text
                index += 1
            case .standalone:
                items[index].text = command.mark
                if last > index { items.removeSubrange((index + 1)...last) }
                index += 1
            case .lineBreak:
                let sentenceEnded = items[index - 1].text.last.map { ".!?…".contains($0) } ?? false
                items.removeSubrange(index...last)
                items[index].separator = command.mark
                if sentenceEnded { capitalize(&items[index]) }
            }
            changed = true
        }
        guard changed else { return text }
        pieces.items = items
        return pieces.rendered
    }

    static let quoteMarks: Set<Character> = ["\"", "“", "”", "„", "«", "»"]

    /// A word every command contains, to skip text with none quickly.
    static let triggers = ["запят", "точк", "знак", "скобк", "кавычк", "строк", "абзац", "двоеточ", "многоточ", "тире"]

    static func match(at index: Int, in items: [WrittenForms.Piece], mode: PromptMode) -> Command? {
        for command in commands {
            let last = index + command.words.count - 1
            guard last < items.count else { continue }
            let span = items[index...last]
            guard span.allSatisfy({ !$0.locked }),
                  span.map(\.word) == command.words,
                  span.dropLast().allSatisfy({ $0.tail.isEmpty })
            else { continue }
            let hasBefore = index > 0 && !items[index - 1].locked && !items[index - 1].core.isEmpty
            let hasAfter = last + 1 < items.count && !items[last + 1].locked
            let before = index > 0 ? items[index - 1].word : nil
            let after = hasAfter ? items[last + 1].word : nil
            switch command.placement {
            case .closing:
                guard hasBefore else { continue }
            case .opening:
                guard hasAfter else { continue }
            case .standalone:
                guard hasBefore, hasAfter else { continue }
            case .lineBreak:
                guard mode == .prose, hasBefore, hasAfter else { continue }
            }
            let betweenNumbers = command.isNoun && (command.mark == "," || command.mark == ".")
                && before.map(isNumber) == true && after.map(isNumber) == true
                && items[index - 1].tail.isEmpty && items[last].tail.isEmpty
            if betweenNumbers {
                // "три запятая пять" is a decimal, for the number reader, and so
                // is any "точка" between numbers; "один запятая два запятая
                // три" is a list.
                let chain = command.mark == ","
                    && ((index >= 2 && (items[index - 2].word == "запятая" || items[index - 2].tail.hasSuffix(",")))
                        || (last + 2 < items.count && items[last + 2].word == "запятая"))
                if !chain { continue }
            } else {
                if command.isNoun || command.endsSentence, let before, items[index - 1].tail.isEmpty,
                   aboutBefore.contains(before) || isAgreeingAdjective(before, with: command) {
                    continue
                }
                if command.isNoun, let after, aboutAfter.contains(after), items[last].tail.isEmpty { continue }
            }
            if command.mark == ".", !endsHere(after: last, in: items) { continue }
            if command.mark == ":", items[index - 1].tail.isEmpty, items[last].tail.isEmpty,
               let before, let after,
               WrittenForms.isDomain(before) || WrittenForms.isAddress(before) || before == "localhost",
               RussianAddresses.isPort(after) {
                continue
            }
            // A bracket or a quote is written only as a pair, so a misheard
            // "закрыть кавышки" leaves both halves as words.
            if let partner = partners[command.mark] {
                if command.placement == .opening {
                    guard hasCommand(writing: partner, in: items, from: last + 1) else { continue }
                } else {
                    guard items[..<index].contains(where: { $0.text.contains(partner) }) else { continue }
                }
            }
            return command
        }
        return nil
    }

    static let partners: [String: Character] = ["(": ")", ")": "(", "«": "»", "»": "«"]

    static func hasCommand(writing mark: Character, in items: [WrittenForms.Piece], from start: Int) -> Bool {
        let words = items[min(start, items.count)...].map { $0.locked ? "" : $0.word }
        return commands.contains { command in
            command.mark == String(mark) && words.indices.contains { offset in
                words[offset...].prefix(command.words.count).elementsEqual(command.words)
            }
        }
    }

    /// A sentence plainly ends after `last`: the text ends, the recognizer
    /// closed it, the next word has a capital (unless "собака" or "точка"
    /// follows it, as in an address), or a line break follows.
    static func endsHere(after last: Int, in items: [WrittenForms.Piece]) -> Bool {
        guard last + 1 < items.count else { return true }
        if items[last].tail.contains(where: { ".!?…".contains($0) }) { return true }
        let next = items[last + 1]
        // "иван точка Петров собака яндекс точка ру" is an address.
        if items[last].tail.isEmpty, next.tail.isEmpty, last + 2 < items.count,
           ["собака", "точка"].contains(items[last + 2].word) {
            return false
        }
        if next.core.first?.isUppercase == true { return true }
        let words = items[(last + 1)...].prefix(3).map(\.word)
        return words.starts(with: ["новая", "строка"]) || words.starts(with: ["с", "новой", "строки"])
            || words.starts(with: ["новый", "абзац"])
    }

    /// An adjective that agrees with the mark as a noun: "последняя точка",
    /// "лишнее двоеточие", "важный вопросительный знак".
    static func isAgreeingAdjective(_ word: String, with command: Command) -> Bool {
        guard word.count > 3 else { return false }
        if command.isNoun { return ["ая", "яя", "ое", "ее"].contains { word.hasSuffix($0) } }
        if command.words.last == "знак" { return ["ый", "ий", "ой"].contains { word.hasSuffix($0) } }
        return false
    }

    static func isNumber(_ word: String) -> Bool {
        RussianNumbers.isNumberWord(word) || (!word.isEmpty && word.allSatisfy { $0.isASCII && $0.isNumber })
    }

    /// Words that are never names, so a capital on them after a comma is
    /// only the recognizer's guess at a new sentence.
    static let functionWords: Set<String> = [
        "как", "что", "где", "когда", "куда", "откуда", "почему", "зачем", "кто", "какой", "какая", "какое",
        "какие", "я", "ты", "он", "она", "оно", "мы", "вы", "они", "это", "этот", "эта", "эти", "и", "а", "но",
        "или", "не", "ни", "да", "нет", "в", "на", "с", "по", "к", "у", "о", "от", "до", "за", "из", "так",
        "там", "тут", "здесь", "все", "всё", "ещё", "еще", "уже", "только", "потом", "если", "чтобы", "то",
        "мне", "тебе", "нам", "вам", "их", "его", "её", "ее", "пожалуйста", "спасибо", "привет",
    ]

    static func lowercase(_ piece: inout WrittenForms.Piece) {
        guard !piece.locked, let first = piece.text.first, first.isUppercase else { return }
        piece.text = first.lowercased() + piece.text.dropFirst()
    }

    static func capitalize(_ piece: inout WrittenForms.Piece) {
        guard !piece.locked, let first = piece.text.first, first.isLowercase else { return }
        piece.text = first.uppercased() + piece.text.dropFirst()
    }
}
