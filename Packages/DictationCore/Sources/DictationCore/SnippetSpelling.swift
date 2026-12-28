import Foundation

/// A trigger may already be in Latin letters when it reaches the text
/// pipeline. Accept known spellings only. A sound-alike guess here could
/// insert a person's address where they never asked for it.
enum SnippetSpelling {
    private static let latin: [String: String] = {
        guard let url = Bundle.module.url(forResource: "snippet-spellings", withExtension: "tsv"),
              let data = try? LocalFile.read(url),
              let table = String(data: data, encoding: .utf8) else { return [:] }
        var result: [String: String] = [:]
        for line in table.split(whereSeparator: \.isNewline) {
            let words = line.split(separator: "\t")
            for spoken in words.dropFirst() { result[String(spoken)] = String(words[0]) }
        }
        return result
    }()

    /// Product names which look like code when written with the usual capitals.
    static func isProductName(_ spans: [ProtectedSpan]) -> Bool {
        spans.count == 1 && spans[0].kind == .identifier
            && ["LinkedIn", "GitHub", "GitLab", "WhatsApp", "YouTube"].contains(spans[0].text)
    }

    /// Only add an alias for a word that stands on its own. Short paths
    /// and addresses need not be protected spans. If the word also occurs
    /// in one of those, a global alias could replace it in both places.
    private static func safeWords(in text: String) -> Set<String> {
        let edges = CharacterSet(charactersIn: ".,!?;:…()«»“”\"")
        var words = Set<String>(), embedded = Set<String>()
        for token in text.lowercased().split(whereSeparator: \.isWhitespace) {
            let word = String(token).trimmingCharacters(in: edges)
            let parts = word.split { !$0.isASCII || !$0.isLetter }
            if parts.count == 1, parts[0] == word {
                words.insert(word)
            } else {
                embedded.formUnion(parts.map(String.init))
            }
        }
        return words.subtracting(embedded)
    }

    /// Add aliases before the ordinary longest-first, protected-span match.
    /// An explicit trigger always wins. Two possible expansions give no alias.
    static func includingAliases(_ active: [VoiceSnippet], in text: String) -> [VoiceSnippet] {
        guard text.utf8.contains(where: { (65...90).contains($0) || (97...122).contains($0) }) else {
            return active
        }
        let input = safeWords(in: text)
        // A word like "link" in English prose needs an explicit trigger.
        let allowSingle = text.unicodeScalars.contains(where: CyrillicLanguage.isRussianLetter)
            || text.split(maxSplits: 1, whereSeparator: \.isWhitespace).count == 1
        var taken = Set<String>()
        var aliases: [VoiceSnippet] = []
        var seen: [String: String] = [:]
        for snippet in active {
            let words = snippet.trigger.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
            taken.insert(words.joined(separator: " "))
            let alternate = words.map { word in
                if let spelling = latin[word], input.contains(spelling) { return spelling }
                return word
            }
            if alternate != words, allowSingle || words.count > 1 {
                let trigger = alternate.joined(separator: " ")
                if let previous = seen[trigger] {
                    if !previous.utf8.elementsEqual(snippet.expansion.utf8) { taken.insert(trigger) }
                    continue
                }
                seen[trigger] = snippet.expansion
                aliases.append(VoiceSnippet(id: snippet.id, trigger: trigger, expansion: snippet.expansion))
            }
        }
        return active + aliases.filter { !taken.contains($0.trigger) }
    }
}
