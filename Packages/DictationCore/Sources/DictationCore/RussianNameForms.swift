import Foundation

/// A Russian name in the other cases of the singular.
///
/// A message says "Росбанк", and the person answers "от Росбанка". With only the
/// first on the list, the list won over the ending that was heard: on Russian
/// calls and read sentences, all 7 names that came out wrong because of the
/// list were the right name in the wrong case. With its other cases beside
/// it the name keeps its spelling and the sentence keeps its ending.
///
/// Forms by the look of the word, for the recognizer's list alone: a form that
/// nobody uses costs nothing there, and none is ever shown or put into a text.
public enum RussianNameForms {
    public static func others(of name: String) -> [String] {
        let lower = name.lowercased()
        guard name.count >= 4, name.first?.isUppercase == true,
              lower.allSatisfy({ $0 == "-" || ("а"..."я").contains($0) || $0 == "ё" }), let last = lower.last else { return [] }
        let beforeLast = lower.dropLast().last ?? " "
        let hushing = "жчшщц".contains(beforeLast)

        func forms(dropping count: Int, _ endings: [String]) -> [String] {
            endings.map { String(name.dropLast(count)) + $0 }.filter { $0 != name }
        }
        if lower.hasSuffix("ский") || lower.hasSuffix("цкий") { return forms(dropping: 2, ["ого", "ому", "им", "ом"]) }
        if lower.hasSuffix("ая") { return forms(dropping: 2, ["ой", "ую"]) }
        if ["ов", "ев", "ёв", "ин", "ын"].contains(where: lower.hasSuffix) { return forms(dropping: 0, ["а", "у", "ым", "е", "ой"]) }
        if ["ова", "ева", "ёва", "ина", "ына"].contains(where: lower.hasSuffix) { return forms(dropping: 1, ["ой", "у", "ы", "е", ""]) }
        // "Договор у Чубаровой", and the answer is "Чубарова подписала".
        if ["овой", "евой", "ёвой", "иной", "ыной"].contains(where: lower.hasSuffix) { return forms(dropping: 2, ["а", "у", "ы", "е", ""]) }
        if lower.hasSuffix("ия") { return forms(dropping: 1, ["и", "ю", "ей"]) }
        switch last {
        case "я": return forms(dropping: 1, ["и", "е", "ю", "ей"])
        case "а":
            let hard = "гкхжчшщ".contains(beforeLast)
            return forms(dropping: 1, [hard ? "и" : "ы", "е", "у", hushing ? "ей" : "ой", ""])
        case "й": return forms(dropping: 1, ["я", "ю", "ем", "е"])
        case "ь": return forms(dropping: 1, ["я", "ю", "ем", "е", "и"])
        case "е", "ё", "и", "о", "у", "ы", "э", "ю", "-": return []
        default: return forms(dropping: 0, ["а", "у", "жчшщц".contains(last) ? "ем" : "ом", "е"])
        }
    }
}
