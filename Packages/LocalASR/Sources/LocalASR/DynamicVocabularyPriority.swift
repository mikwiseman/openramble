import Foundation

/// Priority merger producing the ordered vocabulary list fed to `OreAdapter.setVocabulary(_:)`.
///
/// Order of precedence:
/// 1. Explicit personal WordBook entries (`userDictionary`)
/// 2. Active local repository/project context (`repoContext`)
/// 3. The window in front (`fieldContext`)
/// 4. Recent session terms (`recentTerms`)
public enum DynamicVocabularyPriority {
    /// Room for a project (80) and a window (100) beside the person's own
    /// words. Measured on English calls and read sentences with 364 names: 258
    /// right with 100 on the list, 254 with 300, and no slower.
    public static let defaultMaxTerms = 300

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
