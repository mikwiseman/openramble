import Foundation

/// The words a question is built with and that say nothing about what is
/// looked for: "what did we decide about the lease" is a search for "decide"
/// and "lease".
///
/// The lists are in `recall-stop-words.tsv`, which every platform reads. One
/// leaves out a word that is a thing in another language the same person may
/// speak: German "war" and "die", French "son".
enum RecallStopWords {
    /// Which of these words to ignore. The language whose list explains most
    /// of them decides; when several do equally well, only what they agree on
    /// is ignored.
    static func ignored(in words: [String]) -> Set<String> {
        let typed = Set(words)
        let known = lists.values.map(typed.intersection)
        let most = known.map(\.count).max() ?? 0
        let best = known.filter { $0.count == most }
        return best.dropFirst().reduce(best.first ?? []) { $0.intersection($1) }
    }

    /// Every word of every list.
    static let all: Set<String> = lists.values.reduce(into: []) { $0.formUnion($1) }

    static let lists: [String: Set<String>] = {
        guard let url = Bundle.module.url(forResource: "recall-stop-words", withExtension: "tsv"),
              let data = try? LocalFile.read(url),
              let text = String(data: data, encoding: .utf8)
        else {
            assertionFailure("recall-stop-words.tsv is missing from the DictationCore bundle")
            return [:]
        }
        var lists: [String: Set<String>] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "\t")
            guard parts.count == 2 else { continue }
            lists[String(parts[0])] = Set(parts[1].split(separator: " ").map { LocalRambleRecallIndex.fold(String($0)) })
        }
        return lists
    }()
}
