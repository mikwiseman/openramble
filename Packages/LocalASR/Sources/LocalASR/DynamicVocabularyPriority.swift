import Foundation

/// Priority merger producing the ordered vocabulary list fed to `OreAdapter.setVocabulary(_:)`.
///
/// Order of precedence:
/// 1. Explicit personal WordBook entries (`userDictionary`)
/// 2. Active local repository/project context (`repoContext`)
/// 3. Active text-field cursor context (`fieldContext`)
/// 4. Recent session terms (`recentTerms`)
public enum DynamicVocabularyPriority {
    public static let defaultMaxTerms = 120

    public static func merge(
        userDictionary: [String],
        repoContext: [String] = [],
        fieldContext: [String] = [],
        recentTerms: [String] = [],
        maxTerms: Int = defaultMaxTerms
    ) -> [String] {
        guard maxTerms > 0 else { return [] }
        var seen = Set<String>()
        var result: [String] = []
        result.reserveCapacity(min(maxTerms, userDictionary.count + repoContext.count + fieldContext.count + recentTerms.count))

        let tiers = [userDictionary, repoContext, fieldContext, recentTerms]
        for tier in tiers {
            for raw in tier {
                if result.count >= maxTerms { return result }
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let key = trimmed.lowercased()
                if seen.insert(key).inserted {
                    result.append(trimmed)
                }
            }
        }
        return result
    }
}
