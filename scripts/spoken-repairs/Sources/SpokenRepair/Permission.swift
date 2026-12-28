#if SWIFT_PACKAGE && !RAMBLE_CLEANUP_TRIAL
import Foundation

/// Recognize a narrow conditional permission. A draft needs an explicit currency repair,
/// one positive whole amount, identical repeated terms, and no unexplained words.
struct Permission {
    private let words: [String]
    private var index = 0

    static func read(_ words: [String]) -> String? {
        var p = Permission(words: words)
        let draft = words.contains("можешь") || words.contains("разрешаю") ? p.russian() : p.english()
        return p.index == words.count ? draft : nil
    }

    @discardableResult private mutating func take(_ choices: String...) -> String? {
        for phrase in choices {
            let tokens = phrase.components(separatedBy: " ")
            if words[index...].starts(with: tokens) {
                index += tokens.count
                return phrase
            }
        }
        return nil
    }

    private mutating func amount() -> String? {
        guard index < words.count else { return nil }
        let number = words[index]
        guard (1...6).contains(number.count), number.first != "0",
              number.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        index += 1
        return number
    }

    private mutating func englishAmount() -> (String, String)? {
        guard index < words.count else { return nil }
        let units = ["€": "euros", "$": "dollars", "£": "pounds"]
        let value = words[index]
        if let unit = units[String(value.prefix(1))] {
            let number = value.dropFirst()
            guard (1...6).contains(number.count), number.first != "0",
                  number.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            index += 1
            _ = take(unit)
            return (value, unit)
        }
        guard let number = amount(), let unit = take("euros", "dollars", "pounds"),
              let symbol = units.first(where: { $0.value == unit })?.key else { return nil }
        return (symbol + number, unit)
    }

    private mutating func english() -> String? {
        _ = take("so okay", "so ok", "okay", "ok", "well", "so", "all right")
        let reason = take("because")
        let time = take("now")
        if take("i'm signing off", "i'm heading out", "i'm leaving") != nil {
            _ = take("so")
        } else if take("i'm going to", "i will go to", "i'll go to") != nil {
            guard take("bed", "sleep") != nil else { return nil }
            _ = take("so")
        } else if reason != nil || time != nil {
            return nil
        }
        guard let authority = take("you may", "you can", "i give you permission to",
                                   "i give you the possibility to"),
              let action = take("increase", "raise"), take("the") != nil,
              let object = take("budget", "limit", "spending cap", "cap"),
              let prep = take("by", "on more") else { return nil }
        let qualifier = prep == "by" ? take("another", "one extra", "an extra", "more") : "more"
        guard let (value, unit) = englishAmount() else { return nil }
        // A second amount is a restart only if both terms agree. No addition or recurring period.
        if let qualifier, take(qualifier) != nil {
            guard let repeated = englishAmount(), repeated.0 == value else { return nil }
        } else if index < words.count, words[index].contains(where: \.isNumber) {
            guard let repeated = englishAmount(), repeated.0 == value else { return nil }
        }
        guard take("sorry", "i mean") != nil, take("not") != nil,
              let rejected = take("euros", "dollars", "pounds"),
              rejected != unit, take(unit) != nil else { return nil }
        _ = take("and", "but")
        guard take("only if", "if it if") != nil else { return nil }
        _ = take("it is", "it's")
        guard let degree = take("really", "absolutely", "genuinely", "truly"),
              let condition = take("necessary", "needed") else { return nil }
        _ = take("yeah", "okay", "ok")
        let modal = authority == "you can" ? "can" : "may"
        return "You \(modal) \(action) the \(object) by one extra \(value) only if \(degree) \(condition)"
    }

    private mutating func russian() -> String? {
        _ = take("ладно", "хорошо", "так")
        if take("я ухожу", "я заканчиваю", "я иду спать") != nil { _ = take("так что") }
        guard take("можешь", "разрешаю тебе") != nil, let action = take("поднять", "увеличить"),
              let object = take("бюджет", "лимит"),
              let prep = take("ещё на", "еще на", "на"), let value = amount(),
              let unit = take("евро", "доллар", "доллара", "долларов", "фунт", "фунта", "фунтов") else {
            return nil
        }
        _ = take(unit)
        if take(prep) != nil {
            guard take(value) != nil, take(unit) != nil else { return nil }
        } else if take(value) != nil {
            guard take(unit) != nil else { return nil }
        }
        guard take("извини", "извините", "точнее") != nil, take("не") != nil,
              let rejected = take("евро", "долларов", "доллары", "фунтов", "фунты"),
              rejected.prefix(3) != unit.prefix(3), take(unit) != nil else { return nil }
        _ = take("и", "но")
        guard take("только если") != nil else { return nil }
        _ = take("это")
        guard let degree = take("правда", "действительно", "совсем", "очень"),
              let condition = take("нужно", "необходимо") else { return nil }
        return "Можешь один раз \(action) \(object) на \(value) \(unit), только если \(degree) \(condition)"
    }
}
#endif
