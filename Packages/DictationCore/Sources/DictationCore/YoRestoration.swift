import Foundation

/// Writes ё back where a Russian word is never spelled without it.
///
/// The recognizer's vocabulary has no ё, so it writes "еще", "ее", "идет",
/// "пришел", "Артем". This stage puts ё back only in words where е would be a
/// misspelling, from the "safe" dictionary of eyo-kernel (Denis Seleznev,
/// MIT; `Resources/yo-safe.txt`, see `YO-ATTRIBUTION.md`): "ещё", "её",
/// "идёт", "пришёл", "Артём". A word that is another word with е, such as
/// "все" and "всё", "небо" and "нёбо", "берет" and "берёт", is in the
/// dictionary's other list, which this stage does not use, so it stays as the
/// recognizer wrote it. Checked against the FLEURS Russian test sentences with
/// their ё removed, every word it changed was a correct spelling with ё.
///
/// A capitalised entry is a name ("Семён") and changes only a capitalised
/// word. The case of each letter is kept: "ЕЩЕ" becomes "ЕЩЁ". A word that
/// already has a ё, a word the person taught in their dictionary (in any of
/// its case forms), and text in backticks, a path or a link stay as they are.
/// So does Ukrainian and Bulgarian text (`CyrillicLanguage`), where "третій"
/// holds "трет" and "черен" is black.
enum YoRestoration {
    static func restore(_ text: String, taught: Set<String> = []) -> String {
        guard text.contains(where: { $0 == "е" || $0 == "Е" }), !CyrillicLanguage.isNotRussian(text) else { return text }
        var pieces = WrittenForms.Pieces(text)
        var changed = false
        for index in pieces.items.indices where !pieces.items[index].locked {
            let original = pieces.items[index].text
            let restored = restoreWords(in: original, taught: taught)
            if restored != original {
                pieces.items[index].text = restored
                changed = true
            }
        }
        return changed ? pieces.rendered : text
    }

    /// The words of the person's dictionary entries, in lower case with е for
    /// ё: what they taught is written the way they taught it.
    static func taughtWords(from replacements: [DictionaryReplacement]) -> Set<String> {
        var words = Set<String>()
        for replacement in replacements {
            for word in cyrillicWords(in: replacement.written) {
                words.insert(fold(word.lowercased()))
            }
        }
        return words
    }

    // MARK: Words

    static func isCyrillicLetter(_ character: Character) -> Bool {
        guard character.unicodeScalars.count == 1, let scalar = character.unicodeScalars.first else { return false }
        return (0x0410...0x044F).contains(scalar.value) || scalar.value == 0x0401 || scalar.value == 0x0451
    }

    static func cyrillicWords(in text: String) -> [String] {
        text.split(whereSeparator: { !isCyrillicLetter($0) }).map(String.init)
    }

    static func fold(_ text: String) -> String {
        String(text.map { $0 == "ё" ? "е" : $0 == "Ё" ? "Е" : $0 })
    }

    /// Every run of Cyrillic letters in `piece`, each looked up on its own, so
    /// "клено-желтые" and "(поделенное" are read as words.
    static func restoreWords(in piece: String, taught: Set<String>) -> String {
        var result = ""
        var word = ""
        for character in piece {
            if isCyrillicLetter(character) {
                word.append(character)
            } else {
                result += restoreWord(word, taught: taught)
                word = ""
                result.append(character)
            }
        }
        return result + restoreWord(word, taught: taught)
    }

    /// A taught word, or one with up to three more letters after a taught
    /// word of four letters or more: "Семенову" after "Семенов".
    static func isTaught(_ lower: String, taught: Set<String>) -> Bool {
        guard !taught.isEmpty else { return false }
        if taught.contains(lower) { return true }
        return (1...3).contains { extra in
            lower.count - extra >= 4 && taught.contains(String(lower.dropLast(extra)))
        }
    }

    static func restoreWord(_ word: String, taught: Set<String>) -> String {
        let lower = word.lowercased()
        guard lower.contains("е"), !lower.contains("ё"), !isTaught(lower, taught: taught),
              let form = Table.shared.form(of: lower)
        else { return word }
        if form.capitalised && !(word.first?.isUppercase ?? false) { return word }
        guard form.text.count == word.count else { return word }
        var result = ""
        for (character, target) in zip(word, form.text) {
            if target == "ё" || target == "Ё" {
                result.append(character == "Е" ? "Ё" : "ё")
            } else {
                result.append(character)
            }
        }
        return result
    }

    // MARK: Dictionary

    /// The dictionary as it is written, one line a word family:
    /// "пришёл(|ся)", "Семён(|е|ов|ом|у|ы)", "ещё". Lines are found by their
    /// stem in lower case with е for ё, and read only when a word starts with
    /// that stem, so the whole list is never expanded in memory.
    struct Table: Sendable {
        static let shared: Table = {
            guard let url = Bundle.module.url(forResource: "yo-safe", withExtension: "txt"),
                  let data = try? LocalFile.read(url),
                  let text = String(data: data, encoding: .utf8)
            else { return Table("") }
            return Table(text)
        }()

        let lines: [String: [Substring]]

        init(_ text: String) {
            var lines: [String: [Substring]] = [:]
            for raw in text.split(whereSeparator: \.isNewline) {
                let line = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
                    .trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty, !line.hasPrefix("_") else { continue }
                let stem = line.split(separator: "(", maxSplits: 1, omittingEmptySubsequences: false)[0]
                lines[YoRestoration.fold(stem.lowercased()), default: []].append(Substring(line))
            }
            self.lines = lines
        }

        /// The word spelled with ё, and whether the entry is a name.
        func form(of lower: String) -> (text: String, capitalised: Bool)? {
            let characters = Array(lower)
            for split in stride(from: characters.count, through: 1, by: -1) {
                guard let candidates = lines[String(characters[..<split])] else { continue }
                let ending = String(characters[split...])
                for line in candidates {
                    let parts = line.split(separator: "(", maxSplits: 1, omittingEmptySubsequences: false)
                    let stem = String(parts[0])
                    let endings = parts.count > 1
                        ? parts[1].dropLast().split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                        : [""]
                    for candidate in endings where YoRestoration.fold(candidate.lowercased()) == ending {
                        return (stem + candidate, stem.first?.isUppercase ?? false)
                    }
                }
            }
            return nil
        }
    }
}
