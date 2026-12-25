import Foundation

/// Whose second recognizer a person is offered: the languages they dictate in.
///
/// Nobody is asked. What they said lately tells it, and where nothing is kept,
/// the languages of their Mac and its keyboards do.
public enum SecondEarOffer {
    /// Fewer dictations than this in a language are no habit.
    static let fewest = 5

    /// - Parameter dictations: the texts of the last ones.
    public static func spoken(
        in dictations: some Sequence<String>, isEnglish: (String) -> Bool
    ) -> Set<SecondEar.Language> {
        var counts: [SecondEar.Language: Int] = [:]
        for text in dictations {
            guard let language = SecondEar.language(of: text, isEnglish: isEnglish) else { continue }
            counts[language, default: 0] += 1
        }
        return Set(counts.filter { $0.value >= fewest }.keys)
    }

    /// - Parameter codes: such as "ru-RU" or "en", of the Mac and its keyboards.
    public static func known(from codes: [String]) -> Set<SecondEar.Language> {
        Set(codes.compactMap { code in
            switch code.lowercased().prefix(while: { $0 != "-" && $0 != "_" }) {
            case "ru": .russian
            case "en": .english
            default: nil
            }
        })
    }
}
