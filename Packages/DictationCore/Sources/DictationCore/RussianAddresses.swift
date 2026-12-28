import Foundation

/// Writes an e-mail address, a link or a handle said in Russian the way it is
/// written.
///
/// Russian speakers say "собака" for @, "точка" for the dot, "слэш" and
/// "двоеточие", and say the names in Russian sounds. The recognizer writes
/// what it hears: "анна собака джимейл точка ком", "озон.ру", "локалхост
/// двоеточие 3000". This stage writes "anna@gmail.com", "ozon.ru",
/// "localhost:3000":
///
/// - An e-mail address: a name, "собака", and a domain that ends in a
///   top-level domain. The name may be said in parts with "точка",
///   "подчёркивание" or "дефис": "иван точка петров собака яндекс точка ру"
///   is "ivan.petrov@yandex.ru". A "собака" the recognizer joined to the
///   domain ("собакаяндекс.ру") counts too.
/// - A link: a domain said with "точка" or written in Russian letters ("озон
///   точка ру", "озон.ру"), "localhost", or an IP address, with a port
///   ("двоеточие 8080"), a path ("слэш api слэш users") or a scheme before
///   ("https двоеточие слэш слэш"). A domain in .рф keeps its Russian letters:
///   "президент точка рф" is "президент.рф".
/// - A handle: "собака" and one name at the end of a sentence about a
///   nickname, Telegram or the like: "мой ник в телеграме собака мик" is
///   "мой ник в телеграме @mik".
///
/// Known names are written the way their owners write them ("джимейл" is
/// gmail, "эйчар" is hr, "питон" is python); any other Russian name is
/// transliterated ("компания" is kompaniya). "Собака" with no domain after
/// it, "точка" before a word that is no top-level domain, "точка нет" outside
/// an e-mail address, a function word as the first label ("это точка ру") and
/// Ukrainian or Bulgarian text (`CyrillicLanguage`) stay words.
enum RussianAddresses {
    typealias Match = (start: Int, end: Int, text: String)

    static func write(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: CyrillicLanguage.isRussianLetter),
              !CyrillicLanguage.isNotRussian(text) else { return text }
        var pieces = WrittenForms.Pieces(text)
        var items = pieces.items
        var changed = false
        var index = 0
        while index < items.count {
            guard let found = Reader(items: items).match(at: index) else {
                index += 1
                continue
            }
            items[found.start].text = found.text + items[found.end].tail
            if found.end > found.start {
                items.removeSubrange((found.start + 1)...found.end)
            }
            changed = true
            index = found.start + 1
        }
        guard changed else { return text }
        pieces.items = items
        return pieces.rendered
    }

    // MARK: Words

    /// Top-level domains said in Russian, as they are written.
    static let topLevelDomains: [String: String] = [
        "ру": "ru", "ком": "com", "орг": "org", "рф": "рф", "су": "su", "ио": "io", "инфо": "info", "дев": "dev",
        "кз": "kz", "юа": "ua", "бай": "by",
    ]

    /// Top-level domains that are also common words, read only after "собака":
    /// "точка нет" is a full stop and a no anywhere else.
    static let mailTopLevelDomains: [String: String] = ["нет": "net", "ай": "ai", "ап": "app", "про": "pro"]

    /// Names written the way their owners write them, not letter by letter.
    static let knownNames: [String: String] = [
        "джимейл": "gmail", "джимэйл": "gmail", "гмейл": "gmail", "гмэйл": "gmail", "джмейл": "gmail",
        "яндекс": "yandex", "мейл": "mail", "мэйл": "mail", "гугл": "google", "эпл": "apple", "эппл": "apple",
        "гитхаб": "github", "гетхаб": "github", "гитлаб": "gitlab", "аутлук": "outlook", "хотмейл": "hotmail",
        "айклауд": "icloud", "яху": "yahoo", "рамблер": "rambler", "ютуб": "youtube", "фейсбук": "facebook",
        "твиттер": "twitter", "линкедин": "linkedin", "майкрософт": "microsoft", "телеграм": "telegram",
        "рамбл": "ramble", "опенрамбл": "openramble", "саппорт": "support", "инфо": "info", "админ": "admin",
        "хелп": "help", "сейлс": "sales", "эйчар": "hr", "контакт": "contact", "офис": "office", "хай": "hi",
        "хелло": "hello", "хеллоу": "hello", "тим": "team", "докс": "docs", "питон": "python",
        "пайтон": "python", "нореплай": "noreply", "ноуреплай": "noreply", "вебмастер": "webmaster",
        "пресс": "press", "джобс": "jobs", "биллинг": "billing", "билинг": "billing", "апи": "api",
        "вики": "wiki", "локалхост": "localhost", "локахост": "localhost", "майл": "mail", "хабр": "habr",
        "вайлдберриз": "wildberries", "вайлдберрис": "wildberries", "валдберриз": "wildberries", "сбер": "sber",
    ]

    /// Words that are never the first name of an address: "это точка ру",
    /// "на собака ру".
    static let notNames: Set<String> = [
        "в", "во", "на", "с", "со", "к", "ко", "у", "о", "об", "от", "до", "по", "за", "из", "без", "для", "про",
        "через", "и", "а", "но", "или", "не", "это", "эта", "этот", "эти", "то", "та", "тот", "вот", "там", "тут",
        "здесь", "мой", "моя", "моё", "мое", "мои", "наш", "наша", "ваш", "ваша", "его", "её", "ее", "их", "мне",
        "меня", "нам", "вам", "ему", "ей", "сайт", "сайте", "сайта", "адрес", "адресу", "почта", "почту",
        "почте", "ссылка", "ссылку", "домен", "ник", "логин", "страница", "страницу", "собака", "точка",
        "слэш", "слеш", "slash", "двоеточие", "подчёркивание", "подчеркивание", "дефис",
    ]

    /// Words that make "собака" and a name a handle: "мой ник в телеграме
    /// собака мик".
    static let handleWords: Set<String> = [
        "ник", "ника", "нику", "ником", "никнейм", "никнейма", "логин", "логина", "логином", "юзернейм",
        "юзернейма", "username", "телеграм", "телеграме", "телеграма", "телеграмм", "телеграмме",
        "телеграмма", "телеге", "телега", "telegram", "твиттер", "твиттере", "инстаграм", "инстаграме",
        "инсте", "канал", "канала", "аккаунт", "аккаунта", "аккаунте", "гитхаб", "гитхабе",
    ]

    static let slashes: Set<String> = ["слэш", "слеш", "slash"]
    static let localhost: Set<String> = ["localhost", "локалхост", "локахост"]

    /// Russian letters in Latin, the way people spell their addresses.
    static let latin: [Character: String] = [
        "а": "a", "б": "b", "в": "v", "г": "g", "д": "d", "е": "e", "ё": "yo", "ж": "zh", "з": "z", "и": "i",
        "й": "y", "к": "k", "л": "l", "м": "m", "н": "n", "о": "o", "п": "p", "р": "r", "с": "s", "т": "t",
        "у": "u", "ф": "f", "х": "kh", "ц": "ts", "ч": "ch", "ш": "sh", "щ": "shch", "ъ": "", "ы": "y", "ь": "",
        "э": "e", "ю": "yu", "я": "ya",
    ]

    static func isRussian(_ character: Character) -> Bool {
        character.unicodeScalars.count == 1 && CyrillicLanguage.isRussianLetter(character.unicodeScalars.first!)
    }

    static func isLatinOrDigit(_ character: Character) -> Bool {
        character.isASCII && (character.isLetter || character.isNumber)
    }

    /// One label of a name, lower case: Russian or Latin letters and digits,
    /// with a hyphen inside.
    static func isLabel(_ label: String) -> Bool {
        guard let first = label.first, let last = label.last, first != "-", last != "-" else { return false }
        return label.allSatisfy { isRussian($0) || isLatinOrDigit($0) || $0 == "-" }
    }

    /// A label in Latin: a known name as its owner writes it, otherwise letter
    /// by letter. Nil if nothing Latin is left.
    static func latinLabel(_ label: String) -> String? {
        if let known = knownNames[label] { return known }
        let written = label.map { isRussian($0) ? latin[$0] ?? "" : String($0) }.joined()
        return written.isEmpty || written.first == "-" || written.last == "-" ? nil : written
    }

    /// The labels of a domain written as one word: "озон.ру", "docs.python".
    static func labels(of core: String) -> [String]? {
        let labels = core.lowercased().split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        return labels.allSatisfy(isLabel) ? labels : nil
    }

    static func isTopLevel(_ label: String, inMail: Bool) -> Bool {
        topLevelDomains[label] != nil || (inMail && mailTopLevelDomains[label] != nil)
            || WrittenForms.topLevelDomains.contains(label)
    }

    static func isPort(_ core: String) -> Bool {
        (1...5).contains(core.count) && core.allSatisfy { $0.isASCII && $0.isNumber }
    }

    // MARK: Reading

    struct Reader {
        let items: [WrittenForms.Piece]

        func free(_ index: Int) -> Bool { items.indices.contains(index) && !items[index].locked }
        func bare(_ index: Int) -> Bool { free(index) && items[index].tail.isEmpty }
        func word(_ index: Int) -> String? { items.indices.contains(index) ? items[index].word : nil }

        func match(at index: Int) -> Match? {
            mail(at: index) ?? handle(at: index) ?? link(at: index)
        }

        // MARK: E-mail addresses

        /// The address whose "собака" is the word at `index`.
        func mail(at index: Int) -> Match? {
            let said = items.indices.contains(index) ? items[index].word : ""
            var hostStart = index + 1
            var first: String?
            if said == "собака" {
                guard bare(index) else { return nil }
            } else if said.hasPrefix("собака"), said.count > 6, free(index) {
                // "собакаяндекс.ру": the recognizer joined the word to the domain.
                first = String(items[index].core.dropFirst(6))
                hostStart = index
            } else {
                return nil
            }
            guard let name = mailbox(endingAt: index - 1),
                  let host = host(from: hostStart, first: first, inMail: true) else { return nil }
            return (name.start, host.end, name.text + "@" + host.text)
        }

        /// The name before "собака", said in parts or written as one word.
        func mailbox(endingAt end: Int) -> (start: Int, text: String)? {
            guard bare(end), let last = mailLabel(items[end].core) else { return nil }
            var start = end
            var text = last
            while let joiner = joiner(endingAt: start - 1), bare(joiner.start - 1),
                  let label = mailLabel(items[joiner.start - 1].core) {
                text = label + joiner.mark + text
                start = joiner.start - 1
            }
            return (start, text)
        }

        /// "точка", "подчёркивание", "нижнее подчёркивание" or "дефис" said
        /// inside a name.
        func joiner(endingAt index: Int) -> (start: Int, mark: String)? {
            guard bare(index), let said = word(index) else { return nil }
            switch said {
            case "точка": return (index, ".")
            case "дефис": return (index, "-")
            case "подчёркивание", "подчеркивание":
                return word(index - 1) == "нижнее" && bare(index - 1) ? (index - 1, "_") : (index, "_")
            default: return nil
            }
        }

        /// A name as written: labels joined by ".", "_" or "-", in Latin.
        func mailLabel(_ core: String) -> String? {
            let lower = core.lowercased()
            guard !lower.isEmpty, !notNames.contains(lower) else { return nil }
            var result = ""
            var label = ""
            for character in lower + "." {
                if ".-_".contains(character) {
                    guard isLabel(label), let written = latinLabel(label) else { return nil }
                    result += written + String(character)
                    label = ""
                } else {
                    label.append(character)
                }
            }
            return String(result.dropLast())
        }

        // MARK: Domains

        /// The domain starting at `start` (or at `first`, the rest of a word):
        /// one word ("озон.ру") or said with "точка" ("озон точка ру"),
        /// ending in a top-level domain. Where it ends, how it is written,
        /// and whether anything in it was Russian.
        func host(from start: Int, first: String? = nil, inMail: Bool) -> (end: Int, text: String, said: Bool)? {
            guard free(start), var labels = RussianAddresses.labels(of: first ?? items[start].core),
                  !notNames.contains(labels[0]) else { return nil }
            var end = start
            var spoken = false
            var found: (end: Int, labels: [String], spoken: Bool)?
            if labels.count >= 2, isTopLevel(labels.last!, inMail: inMail) { found = (end, labels, false) }
            while bare(end) {
                if word(end + 1) == "точка", bare(end + 1), free(end + 2),
                   let next = RussianAddresses.labels(of: items[end + 2].core) {
                    labels += next
                    end += 2
                    spoken = true
                } else if free(end + 1), items[end + 1].core.hasPrefix("."), items[end + 1].core.count > 1,
                          let next = RussianAddresses.labels(of: String(items[end + 1].core.dropFirst())) {
                    // "компания .ру"
                    labels += next
                    end += 1
                } else {
                    break
                }
                if isTopLevel(labels.last!, inMail: inMail) { found = (end, labels, spoken) }
            }
            guard let found, let text = written(found.labels) else { return nil }
            let russian = found.labels.contains { $0.contains(where: isRussian) }
            return (found.end, text, found.spoken || russian)
        }

        /// A domain's labels as written: Latin, except a domain in .рф.
        func written(_ labels: [String]) -> String? {
            if labels.last == "рф" { return labels.joined(separator: ".") }
            var written: [String] = []
            for (offset, label) in labels.enumerated() {
                if offset == labels.count - 1, let top = topLevelDomains[label] ?? mailTopLevelDomains[label] {
                    written.append(top)
                } else if let latin = latinLabel(label) {
                    written.append(latin)
                } else {
                    return nil
                }
            }
            return written.joined(separator: ".")
        }

        // MARK: Handles

        /// "собака" and a name at the end of a sentence about a nickname.
        func handle(at index: Int) -> Match? {
            guard word(index) == "собака", bare(index), free(index + 1) else { return nil }
            var end = index + 1
            guard let first = handleLabel(items[end].core) else { return nil }
            var name = first
            // "мик подчёркивание вайзман"
            while bare(end) {
                var next = end + 1
                if word(next) == "нижнее", bare(next) { next += 1 }
                guard let said = word(next), ["подчёркивание", "подчеркивание"].contains(said), bare(next),
                      free(next + 1), let label = handleLabel(items[next + 1].core) else { break }
                name += "_" + label
                end = next + 1
            }
            let closes = end == items.count - 1 || items[end].tail.contains(where: { ".!?…".contains($0) })
            guard closes, isAboutHandles(before: index) else { return nil }
            return (index, end, "@" + name)
        }

        func handleLabel(_ core: String) -> String? {
            let lower = core.lowercased()
            guard !lower.isEmpty, !notNames.contains(lower),
                  lower.allSatisfy({ isRussian($0) || isLatinOrDigit($0) || $0 == "_" }) else { return nil }
            return latinLabel(lower)
        }

        /// A word like "ник" or "телеграм" earlier in the same sentence.
        func isAboutHandles(before index: Int) -> Bool {
            var at = index - 1
            while at >= 0 {
                if items[at].tail.contains(where: { ".!?…".contains($0) }) { return false }
                if handleWords.contains(items[at].word) { return true }
                at -= 1
            }
            return false
        }

        // MARK: Links

        /// The link whose host starts at `index`, with a scheme before it and
        /// a port or a path after it.
        func link(at index: Int) -> Match? {
            guard free(index), let said = word(index) else { return nil }
            var hostEnd = index
            var host: String
            var spoken: Bool
            if localhost.contains(said) {
                host = "localhost"
                spoken = said != "localhost"
            } else if said == "local", bare(index), free(index + 1), word(index + 1) == "host" {
                // "локалхост" as the recognizer spells it in English.
                (hostEnd, host, spoken) = (index + 1, "localhost", true)
            } else if WrittenForms.isAddress(items[index].core) {
                host = items[index].core
                spoken = false
            } else if let found = self.host(from: index, inMail: false) {
                (hostEnd, host, spoken) = (found.end, found.text, found.said)
            } else {
                return nil
            }
            var start = index
            var link = host
            // "https двоеточие слэш слэш", or "https:" and two slashes.
            if index >= 3, let one = word(index - 1), let two = word(index - 2), slashes.contains(one),
               slashes.contains(two), bare(index - 1), bare(index - 2) {
                if index >= 4, word(index - 3) == "двоеточие", bare(index - 3), bare(index - 4),
                   let scheme = word(index - 4), ["http", "https"].contains(scheme) {
                    (start, link, spoken) = (index - 4, scheme + "://" + host, true)
                } else if free(index - 3), items[index - 3].tail == ":", let scheme = word(index - 3),
                          ["http", "https"].contains(scheme) {
                    (start, link, spoken) = (index - 3, scheme + "://" + host, true)
                }
            }
            var end = hostEnd
            // "двоеточие 8080", or "localhost:" and the port.
            if bare(end), word(end + 1) == "двоеточие", bare(end + 1), free(end + 2), isPort(items[end + 2].core) {
                link += ":" + items[end + 2].core
                end += 2
                spoken = true
            } else if free(end), items[end].tail == ":", spoken || host == "localhost" || WrittenForms.isAddress(host),
                      free(end + 1), isPort(items[end + 1].core) {
                link += ":" + items[end + 1].core
                end += 1
                spoken = true
            }
            // "слэш api слэш users"
            while bare(end), let slash = word(end + 1), slashes.contains(slash), bare(end + 1), free(end + 2),
                  let segment = segment(items[end + 2].core) {
                link += "/" + segment
                end += 2
                spoken = true
            }
            guard spoken, host != "localhost" || end > hostEnd else { return nil }
            return (start, end, link)
        }

        /// One segment of a path: Latin as it was written, Russian in Latin.
        func segment(_ core: String) -> String? {
            let lower = core.lowercased()
            guard !lower.isEmpty, !slashes.contains(lower),
                  lower.allSatisfy({ isRussian($0) || isLatinOrDigit($0) || "-_.~".contains($0) })
            else { return nil }
            return lower.contains(where: isRussian) ? latinLabel(lower) : core
        }
    }
}
