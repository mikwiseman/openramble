#if SWIFT_PACKAGE || RAMBLE_CLEANUP_TRIAL
import Foundation

/// A read-only comparison. No draft overwrites the original, executes a command or sends text.
public struct RepairPreview: Codable, Equatable, Sendable {
    public enum Operation: String, Codable, Sendable {
        case disabled, unchanged, weekday
        #if !RAMBLE_CLEANUP_TRIAL
        case permission, restart, repeatPrefix
        #endif
    }
    public let original: String
    public let proposal: String?
    public let operation: Operation
}

public enum SpokenRepair {
    /// Opt in only for a single prose sentence. The caller retains the exact original for review.
    public static func preview(
        _ original: String, enabled: Bool = false, reviewingSavedText: Bool = false
    ) -> RepairPreview {
        let unchanged = RepairPreview(original: original, proposal: nil, operation: enabled ? .unchanged : .disabled)
        guard enabled, original.utf8.prefix(2049).count <= 2048 else { return unchanged }
        let line = original.trimmingCharacters(in: CharacterSet(charactersIn: " "))
        let end = line.last.map { ".?!".contains($0) ? String($0) : "" } ?? ""
        let body = String(line.dropLast(end.count))
        // Reject quotations, commands in other sentences, code, markup, links, decimals and apostrophe quotes.
        guard !body.isEmpty, !body.contains("  "),
              body.range(of: #"\A[\p{L}0-9€$£]+(?:[’'][\p{L}]+)?(?:,? [\p{L}0-9€$£]+(?:[’'][\p{L}]+)?)*\z"#,
                         options: .regularExpression) != nil else { return unchanged }
        let canonical = body.replacingOccurrences(of: "’", with: "'")
        let words = canonical.lowercased().replacingOccurrences(of: ",", with: "").components(separatedBy: " ")
        if words.contains(where: { $0.contains(where: \.isNumber) || ["€", "$", "£"].contains($0) }) {
            #if RAMBLE_CLEANUP_TRIAL
            return unchanged
            #else
            guard end != "?", end != "!", let line = Permission.read(words) else { return unchanged }
            return RepairPreview(original: original, proposal: line + ".", operation: .permission)
            #endif
        }
        #if !RAMBLE_CLEANUP_TRIAL
        // The existing prose pass can already have removed part of the restart.
        // Only the raw comparison earned its target on the public question set.
        if !reviewingSavedText, end == "?", let question = restartedQuestion(body, words) {
            return RepairPreview(original: original, proposal: question + end, operation: .restart)
        }
        #endif
        let blocked: Set<String> = [
            "not", "no", "never", "unless", "if", "except", "or", "nor", "but", "and", "only", "quote",
            "write", "say", "verbatim", "literally", "exactly", "scratch", "instead", "ignore", "cancel",
            "не", "нельзя", "нет", "вместо", "без", "если", "пока", "кроме", "или", "но", "и", "только", "именно",
            "дословно", "отмени", "цитата", "скажи", "запиши", "игнорируй",
        ]
        // The one exception is the explicit marker “no, sorry” inside a day-of-week repair.
        let markerFree = canonical.lowercased()
            .replacingOccurrences(of: #"\bno,? sorry\b"#, with: "sorry", options: .regularExpression)
            .replacingOccurrences(of: #"\bнет,? извини\b"#, with: "извини", options: .regularExpression)
        guard markerFree.split(whereSeparator: { $0 == "," || $0 == " " })
            .allSatisfy({ !blocked.contains(String($0)) && !$0.hasSuffix("n't") }) else { return unchanged }
        if let day = weekday(body) {
            return RepairPreview(original: original, proposal: day + end, operation: .weekday)
        }
        #if RAMBLE_CLEANUP_TRIAL
        // The history sheet offers only explicit weekday corrections.
        return unchanged
        #else
        // Punctuation is a clue, not a prerequisite. If the recognizer emitted no comma,
        // accept only a unique break after a short incomplete introduction or a copied prefix.
        let split = body.components(separatedBy: ", ")
        let boundaries: [(String, String)]
        if split.count == 2 {
            boundaries = [(split[0], split[1])]
        } else if split.count == 1, words.count >= 5 {
            let fields = body.components(separatedBy: " ")
            boundaries = (2...min(7, fields.count - 3)).map {
                (fields[..<$0].joined(separator: " "), fields[$0...].joined(separator: " "))
            }
        } else {
            return unchanged
        }
        var answer: RepairPreview?
        for (left, right) in boundaries where !left.dropFirst().contains(where: \.isUppercase)
                && !right.dropFirst().contains(where: \.isUppercase) {
            guard right.first?.isUppercase != true || right.hasPrefix("I ") else { continue }
            let first = left.lowercased().replacingOccurrences(of: "’", with: "'")
            let second = right.lowercased().replacingOccurrences(of: "’", with: "'")
            let operation: RepairPreview.Operation
            if abandoned(first, second) {
                operation = .restart
            } else if repeated(first, second) {
                operation = .repeatPrefix
            } else {
                continue
            }
            guard answer == nil else { return unchanged }
            let draft = right.prefix(1).uppercased() + right.dropFirst() + end
            answer = RepairPreview(original: original, proposal: draft, operation: operation)
        }
        return answer ?? unchanged
        #endif
    }

    #if !RAMBLE_CLEANUP_TRIAL
    /// Only a short, unfinished question frame can be removed. Keep names, meaningful
    /// conditions and whole first questions even if a restart cue comes right after them.
    private static func restartedQuestion(_ body: String, _ words: [String]) -> String? {
        guard words.count >= 7 else { return nil }
        let en: Set<String> = ["what", "who", "whose", "whom", "when", "where", "which", "why", "how"]
        let ru: Set<String> = ["что", "где", "куда", "когда", "как", "кто", "кого", "чей", "зачем", "какой", "сколько"]
        let english = en.contains(words[0])
        guard english || ru.contains(words[0]) else { return nil }
        let openings = english ? en : ru
        let frame: Set<String> = english
            ? ["is", "was", "were", "are", "can", "could", "may", "might", "has", "will", "would",
               "does", "did", "do", "have", "shall", "should", "many", "much", "long", "often",
               "far", "old", "big", "kind", "year", "type", "types", "a", "an", "the", "of", "be"]
            : ["был", "была", "было", "были", "будет", "будут", "можно", "может", "могут"]
        let cues: Set<String> = english
            ? ["sorry", "no sorry", "i mean", "i meant", "no i mean", "or rather", "no rather",
               "no wait", "uh", "er", "um", "umm", "wait no", "oops", "correction", "or uh"]
            : ["точнее", "вернее", "ой", "извини", "простите", "нет точнее", "поправка"]
        let stop: Set<String> = [
            "not", "never", "if", "unless", "no", "only", "neither", "say", "spell", "quote",
            "exactly", "example", "sorry", "mean", "meant", "er", "uh", "um",
            "не", "нет", "нельзя", "если", "скажи", "дословно", "напиши", "пример",
        ]
        let parts = body.components(separatedBy: " ")
        for end in 2...min(4, words.count - 5) where words[1..<end].allSatisfy(frame.contains) {
            for start in (end + 1)...min(end + 3, words.count - 4) {
                guard openings.contains(words[start]),
                      cues.contains(words[end..<start].joined(separator: " ")),
                      parts[1..<start].allSatisfy({ $0.first?.isUppercase == false || $0 == "I" }),
                      words[start...].allSatisfy({ !stop.contains($0) && !$0.hasSuffix("n't") }) else { continue }
                let rest = parts[start...].joined(separator: " ")
                return rest.prefix(1).uppercased() + rest.dropFirst()
            }
        }
        return nil
    }

    private static func abandoned(_ lead: String, _ rest: String) -> Bool {
        let alternatives: [String]
        switch lead {
        case "i wanted to", "i was going to", "i was about to", "i'd like to":
            alternatives = ["i want to", "i need to", "i would like to", "i have to"]
        case "we wanted to", "we were going to", "we were about to":
            alternatives = ["we want to", "we need to", "we would like to", "we have to"]
        case "could we", "can we", "should we": alternatives = ["let's", "we should"]
        case "я хотел", "я хотела", "я собирался", "я собиралась":
            alternatives = ["я хочу", "мне нужно", "мне надо"]
        case "мы хотели", "мы собирались": alternatives = ["мы хотим", "нам нужно", "нам надо"]
        case "мы могли бы", "можем мы": alternatives = ["давай", "давайте"]
        default: return false
        }
        // An incomplete modal followed by another incomplete phrase isn't enough.
        return alternatives.contains { prefix in
            rest.hasPrefix(prefix + " ") && rest.dropFirst(prefix.count + 1).contains(" ")
        }
    }

    private static func repeated(_ lead: String, _ rest: String) -> Bool {
        let phrase = lead.split(separator: " ")
        guard (3...7).contains(phrase.count), let last = phrase.last, rest.hasPrefix(lead + " "),
              ["the", "a", "an", "at", "on", "through", "этот", "эту", "эти", "это", "на", "все", "всем"]
                .contains(last) else { return false }
        // “Мы обсуждали это” can already be a complete clause.
        if ["это", "все", "всем"].contains(last),
           let first = phrase.first, ["я", "ты", "он", "она", "мы", "вы", "они"].contains(first) {
            return false
        }
        return !rest.dropFirst(lead.count + 1).hasPrefix(lead + " ")
    }
    #endif

    /// The whole prefix must itself be a simple proposal or a schedule.
    /// A quote, a refusal and a report can contain the exact same pair of days.
    private static func scheduling(_ prefix: String, inEnglish: Bool) -> Bool {
        let phrase = prefix.lowercased().replacingOccurrences(of: "’", with: "'")
        let action: String, plan: String
        if inEnglish {
            let lead = #"(?:(?:please|could you|can you|can we|could we|let's|we|i|we'll|i'll) )?"#
            let object = #"(?: (?:it|this|(?:(?:the|our|my|a) )?(?:meeting|delivery|call|review|booking|workshop|session|class|trip|appointment|flight|event|launch|interview|reservation)))?"#
            action = lead + #"(?:move|reschedule|book|schedule|start|finish|meet|call|arrive|leave|begin|visit|launch|fly|return|travel)"# + object
            plan = #"(?:the|my|our) (?:meeting|delivery|call|release|train|flight|class|event|workshop) (?:is|leaves|arrives|starts|begins|ends)"#
        } else {
            let lead = #"(?:(?:давай|давайте|можешь|можно|мы|я) )?"#
            let object = #"(?: (?:встречу|занятие|поездку|событие|звонок|доставку|урок|интервью|бронь|начало))?"#
            action = lead + #"(?:перенеси|перенесите|перенес[её]м|перенести|назначим|назначь|встретимся|встречаемся|увидимся|позвони|позвоню|улетаю|увижусь|начн[её]м|начни|начинаем|вылетаем|уезжаю)"# + object
            plan = #"(?:поезд|самол[её]т|рейс|встреча|урок|занятие) (?:уходит|приезжает|прилетает|вылетает|начинается|будет)"#
        }
        return phrase.range(of: #"\A(?:\#(action)|\#(plan))\z"#, options: .regularExpression) != nil
    }

    private static func weekday(_ body: String) -> String? {
        // Restrict both sides to calendar expressions with a matching preposition, e.g. “on”,
        // “to” or “в/во”. No free-text correction such as a person's name is accepted.
        let english = "monday|tuesday|wednesday|thursday|friday|saturday|sunday"
        let russian = "понедельник|вторник|среду|четверг|пятницу|субботу|воскресенье"
        let days = english + "|" + russian
        let markers = "sorry|no,? sorry|i mean|correction|точнее|вернее|поправка|нет,? извини"
        let form = #"\A(.{1,120}?) (on|to|на|в|во) (\#(days)),? (?:\#(markers)),? (?:(on|to|на|в|во) )?(\#(days))((?:,? (?:at|after|before|in|у|после|до|в) [\p{L} ]{1,48})?)\z"#
        guard let pattern = try? NSRegularExpression(pattern: form, options: .caseInsensitive),
              let match = pattern.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)) else { return nil }
        func field(_ index: Int) -> String {
            Range(match.range(at: index), in: body).map { String(body[$0]) } ?? ""
        }
        let prefix = field(1), left = field(2).lowercased(), right = field(4).lowercased(), tail = field(6)
        let before = field(3).lowercased(), after = field(5).lowercased()
        let isEnglish = english.components(separatedBy: "|").contains(before)
        let modifiers = tail.lowercased().split(whereSeparator: { $0 == "," || $0 == " " })
        guard scheduling(prefix, inEnglish: isEnglish),
              modifiers.isEmpty || modifiers.count == 2 || (modifiers.count == 3 && modifiers[1] == "the"),
              !prefix.contains(","), !prefix.dropFirst().contains(where: \.isUppercase),
              !tail.contains(where: \.isUppercase), before != after,
              !modifiers.contains(where: { days.components(separatedBy: "|").contains(String($0)) }),
              english.components(separatedBy: "|").contains(after) == isEnglish,
              ["on", "to"].contains(left) == isEnglish,
              right.isEmpty || right == left || (["в", "во"].contains(right) && ["в", "во"].contains(left)) else {
            return nil
        }
        let preposition = right.isEmpty ? left : right
        guard !["в", "во"].contains(preposition) || (preposition == "во") == (after == "вторник") else { return nil }
        return "\(prefix) \(preposition) \(field(5))\(tail)"
    }
}
#endif
