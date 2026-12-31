/// Missing marks in short Russian dictations. Read the words before adding
/// anything. A new capital is never evidence for a comma, and a new comma
/// never turns a statement into a question.
enum RussianMarks {
    static func apply(_ text: String, source: String, replacements: [DictionaryReplacement]) -> String {
        let russian = CyrillicLanguage.isRussianLetter
        guard let first = source.unicodeScalars.first, russian(first),
              (2...8).contains(source.split(maxSplits: 8, whereSeparator: \.isWhitespace).count),
              source.unicodeScalars.allSatisfy({ russian($0) || " ,.!?-".unicodeScalars.contains($0) }),
              !CyrillicLanguage.isNotRussian(source) else { return text }

        var pieces = WrittenForms.Pieces(text)
        let items = pieces.items
        guard (2...8).contains(items.count), items.allSatisfy({ piece in
            !piece.locked && piece.core.split(separator: "-", omittingEmptySubsequences: false)
                .allSatisfy { !$0.isEmpty && $0.unicodeScalars.allSatisfy(russian) }
        }) else { return text }

        let words = items.map(\.word)
        if !replacements.isEmpty {
            let taught = YoRestoration.taughtWords(from: replacements)
            if words.contains(where: { taught.contains(YoRestoration.fold($0)) }) { return text }
        }

        // Never infer a clause across a surviving sentence break.
        let last = items.count - 1
        guard items[..<last].allSatisfy({ $0.tail.isEmpty || $0.tail == "," }) else { return text }

        let address = vocative(words)
        let start = address.map { $0 + 1 } ?? 0
        let question = start < last && items[start..<last].allSatisfy { $0.tail.isEmpty }
            && isQuestion(words[start...])
        for i in items.indices {
            let word = words[i]
            if names.contains(word) || otherCases.contains(word)
                || (address == i && ["катя", "маша", "коля", "женя", "юля", "паша"].contains(word)) {
                if let initial = items[i].text.first, initial.isLowercase {
                    pieces.items[i].text = initial.uppercased() + items[i].text.dropFirst()
                }
            }
            if i < last, items[i].tail.isEmpty,
               address == i + 1 || (items[i + 1].text.first?.isUppercase != true && comma(words, after: i, address: address)) {
                pieces.items[i].text += ","
            }
        }
        if question, items[last].tail.isEmpty || items[last].tail == ".",
           !FalseStops.shortened.contains(words[last]) {
            pieces.items[last].text = pieces.items[last].core + "?"
        }
        return pieces.rendered
    }

    // The addressee must follow a greeting or open the take before a request.
    // In particular “Оля уже пришла” and “позвони Оле” have no address.
    private static func vocative(_ w: [String]) -> Int? {
        let i: Int
        if ["привет", "здравствуйте", "здравствуй", "спасибо"].contains(w[0]) {
            i = 1
        } else if twoWordGreeting(w[0], w[1]) {
            i = 2
        } else {
            i = 0
        }
        guard i < w.count, names.contains(w[i]) || addressWords.contains(w[i]) else { return nil }
        guard i + 1 < w.count else { return i > 0 ? i : nil }
        let next = w[i + 1]
        if toListener.contains(next) || (i > 0 && ["очень", "все", "всё", "уже"].contains(next)) { return i }
        guard i + 2 < w.count else { return nil }
        let after = w[i + 2]
        let direct = (next == "как" && ["дела", "ты", "вы"].contains(after))
            || twoWordGreeting(next, after) || (next == "мне" && ["нужно", "надо"].contains(after))
        return direct ? i : nil
    }

    private static func twoWordGreeting(_ first: String, _ second: String) -> Bool {
        (first == "добрый" && (second == "день" || second == "вечер"))
            || (first == "доброе" && second == "утро")
    }

    private static func comma(_ w: [String], after i: Int, address: Int?) -> Bool {
        let left = w[i], right = w[i + 1]
        if address == i { return true }
        if left == "пожалуйста" || right == "пожалуйста" {
            // The particle can be the word being discussed, or part of a reply.
            let at = left == "пожалуйста" ? i : i + 1
            return at == 0 || (w[at - 1].count > 1
                && !["слово", "слова", "вот", "ну", "всегда", "и"].contains(w[at - 1]))
        }
        if right == "спасибо", i == 0, responses.contains(left) { return true }
        if left == "спасибо", i == 0 || (i == 1 && responses.contains(w[0])) {
            return afterThanks.contains(right) || (right == "до" && i + 2 < w.count && w[i + 2] == "свидания")
        }
        // “Знаешь что, давай завтра” opens a proposal: nobody is asked what they know.
        if ["знаешь", "знаете"].contains(left), right == "что", i == 0 || !["ты", "вы", "не"].contains(w[i - 1]) {
            return false
        }
        // A question word on its own is not enough. “Ты когда приедешь?”
        // has no subordinate clause, and “скажи что угодно” is an idiom.
        return predicates.contains(left)
            && ["если", "что", "когда", "сколько", "почему", "кто", "где", "куда"].contains(right)
            && i + 2 < w.count && !["ли", "угодно", "попало", "ни"].contains(w[i + 2])
    }

    // Direct questions only. “Не знаю, когда ...” and “когда придёшь,
    // позвони” can both contain a question word without asking anything.
    private static func isQuestion(_ words: ArraySlice<String>) -> Bool {
        let w = words.first == "а" ? words.dropFirst() : words
        guard w.count >= 2, !w.contains(where: {
            ["то", "тогда", "тот", "того", "тому", "тем", "ни", "если", "но"].contains($0)
        }), !answers(w) else { return false }
        let first = w[w.startIndex], next = w[w.startIndex + 1]
        if next == "ли" { return questionLi.contains(first) }
        switch first {
        case "во":
            return next == "сколько"
        case "как":
            return (w.count == 2 && ["дела", "здоровье", "самочувствие"].contains(next))
                || ["работает", "добраться", "записаться"].contains(next)
        case "сколько":
            return ["стоит", "стоят", "дней", "ехать", "ждать", "нужно", "осталось", "выйдет"].contains(next)
        case "что":
            return (w.count == 2 && next == "делать")
                || ["значит", "лучше", "случилось", "нового", "посоветуете"].contains(next)
        case "когда":
            return ["будет", "будут", "лучше", "можно", "откроется", "приедет", "придет", "придёт"].contains(next)
                && !w.dropFirst(2).contains { word in
                    toListener.contains(word) || predicates.contains(word) || word.hasSuffix("ите") || word.hasSuffix("йте")
                }
        case "почему", "зачем", "откуда", "где", "куда", "кто":
            return !w.contains("там") && !["бы", "уж", "ж", "как", "кого", "куда", "где"].contains(next)
        default:
            return false
        }
    }

    // “Куда он делся, не знаю” and “кто придёт, напишите мне” begin like a
    // question and tell or ask for something else.
    private static func answers(_ w: ArraySlice<String>) -> Bool {
        w.dropFirst().contains(where: tellers.contains)
            || zip(w, w.dropFirst()).contains { $0 == "не" && unknowns.contains($1) }
    }

    // Only exact forms. Avoid ordinary words such as “вера”, “света”,
    // “семена” and “кости”, even next to a capitalized name.
    private static let names: Set<String> = [
        "александр", "алексей", "андрей", "анна", "антон", "аня", "артём", "борис", "валентин",
        "виктор", "владимир", "глеб", "дарья", "даша", "денис", "дима", "дмитрий", "егор",
        "екатерина", "елена", "иван", "игорь", "илья", "ирина", "кирилл", "ксения", "лена",
        "максим", "мария", "михаил", "миша", "наталья", "наташа", "никита", "николай", "олег",
        "ольга", "оля", "павел", "петр", "пётр", "петя", "саша", "сергей", "татьяна", "юлия",
    ]

    private static let otherCases: Set<String> = [
        "александра", "александру", "александром", "алексея", "алексею", "алексеем", "андрея",
        "андрею", "андреем", "анны", "анне", "анну", "анной", "антона", "антону", "антоном", "ани",
        "ане", "аню", "аней", "артёма", "артёму", "артёмом", "димы", "диме", "диму", "димой",
        "дмитрия", "дмитрию", "дмитрием", "екатерины", "екатерине", "екатерину", "екатериной",
        "елены", "елене", "елену", "еленой", "ивана", "ивану", "иваном", "игоря", "игорю", "игорем",
        "ирины", "ирине", "ирину", "ириной", "кирилла", "кириллу", "кириллом", "максиму",
        "максимом", "марии", "марию", "марией", "михаила", "михаилу", "михаилом", "натальи",
        "наталье", "наталью", "натальей", "ольги", "ольге", "ольгу", "ольгой", "павла", "павлу",
        "павлом", "пети", "пете", "петю", "петей", "саши", "сашу", "сашей", "сергея", "сергею",
        "сергеем",
    ]

    private static let addressWords: Set<String> = [
        "доктор", "коллеги", "ребята", "друзья", "девушка", "мама", "папа", "мам", "пап", "ребят",
        "коллега", "катя", "маша", "коля", "женя", "юля", "паша",
    ]

    private static let toListener: Set<String> = [
        "я", "мы", "ты", "вы", "привет", "здравствуйте", "здравствуй", "спасибо", "пожалуйста",
        "извини", "извините", "можно", "можешь", "можете", "сможешь", "сможете", "будешь", "будете",
        "давай", "давайте", "проверь", "проверьте", "пришлите", "посмотри", "посмотрите", "скинь",
        "скиньте", "подскажи", "подскажите", "скажи", "скажите", "напиши", "напишите", "позвони",
        "позвоните", "отправь", "отправьте", "помоги", "помогите", "передай", "передайте",
        "объясни", "объясните", "сделай", "сделайте", "уточни", "уточните", "напомни", "напомните",
        "перезвони", "перезвоните",
    ]

    private static let responses: Set<String> = [
        "да", "нет", "хорошо", "ладно", "понял", "поняла", "понятно", "отлично", "ок", "окей",
        "ясно", "готово",
    ]

    private static let afterThanks: Set<String> = [
        "что", "я", "мы", "все", "всё", "это", "этот", "теперь", "уже", "дальше", "больше", "буду",
        "будем", "понял", "поняла", "получилось", "получил", "получила", "помогло", "помогли",
        "принято", "договорились", "хватит",
    ]

    private static let predicates: Set<String> = [
        "сказать", "скажи", "скажите", "сказал", "сказала", "сказали", "говорю", "говорят", "думаю",
        "думаем", "думал", "думала", "считаю", "знаю", "знаем", "знаешь", "знаете", "понял",
        "поняла", "понимаю", "вижу", "видишь", "видим", "помню", "помнишь", "слышал", "слышала",
        "слышу", "хочу", "хотим", "надеюсь", "надеемся", "уверен", "уверена", "кажется", "значит",
        "боюсь", "напиши", "напишите", "написал", "написала", "объясни", "объясните", "уточни",
        "уточните", "подскажи", "подскажите", "проверь", "проверьте", "позвони", "позвоните",
        "сообщи", "сообщите", "напомни", "напомните", "покажи", "покажите", "посмотри",
        "посмотрите", "спроси", "спросите", "спросил", "спросила", "расскажи", "расскажите",
    ]

    private static let tellers: Set<String> = [
        "непонятно", "неизвестно", "неясно", "скажи", "скажите", "напиши", "напишите", "подскажи",
        "подскажите", "расскажи", "расскажите", "объясни", "объясните", "покажи", "покажите",
        "уточни", "уточните", "напомни", "напомните", "проверь", "проверьте", "расскажу", "напишу",
        "покажу", "узнаю", "уточню", "проверю", "посмотрю", "решим", "решу", "посмотрим",
    ]

    private static let unknowns: Set<String> = [
        "знаю", "знаем", "помню", "помним", "понимаю", "понимаем", "понял", "поняла", "скажу",
        "уверен", "уверена", "известно", "понятно", "ясно",
    ]

    private static let questionLi: Set<String> = [
        "можно", "нужно", "надо", "есть", "будет", "будут", "стоит", "возможно", "нужен", "нужна",
        "нужны", "готов", "готова", "готово", "готовы", "получится", "подходит", "подойдет",
        "подойдёт", "успеем", "могу", "можем", "можете", "можешь", "смогу", "сможем", "сможете",
        "сможешь", "работает", "работают", "действует", "правильно", "правда", "важно",
        "обязательно",
    ]
}
