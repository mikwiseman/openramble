import Foundation

/// Priority merger producing the ordered vocabulary list fed to `OreAdapter.setVocabulary(_:)`.
///
/// Order of precedence:
/// 1. Explicit personal WordBook entries (`userDictionary`)
/// 2. Active local repository/project context (`repoContext`)
/// 3. Active text-field cursor context (`fieldContext`)
/// 4. Recent session terms (`recentTerms`)
public enum DynamicVocabularyPriority {
    // The old budget fits 80 repo terms and 40 from the field. Keep that
    // limit for suggestions. Only personal entries can use the extra room.
    public static let defaultMaxTerms = 256
    private static let contextLimit = 120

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
        for (position, tier) in tiers.enumerated() {
            let limit = position == 0 ? maxTerms : min(maxTerms, contextLimit)
            for raw in tier {
                if result.count >= limit { return result }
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
