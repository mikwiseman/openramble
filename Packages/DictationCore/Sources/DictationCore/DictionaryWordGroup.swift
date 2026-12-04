import Foundation

/// A visual grouping of dictionary rules that all write the same word.
///
/// OpenRamble stores both taught words (`spoken == written`, boosted during
/// recognition) and mishearing replacements (`spoken != written`) in the same
/// flat `DictionaryReplacement` list. Grouping by `written` lets Settings show
/// each word once — without confusing `Word → Word` arrows — and keeps
/// multiple pronunciation variants tidy under a single entry.
public struct DictionaryWordGroup: Equatable, Identifiable, Sendable {
    public let written: String
    public let entries: [DictionaryReplacement]

    public init(written: String, entries: [DictionaryReplacement]) {
        self.written = written
        self.entries = entries
    }

    public var id: String { written }

    /// Spoken mishearings that differ from `written` (case-insensitively).
    /// Empty for pure taught words (`spoken == written`).
    public var variants: [DictionaryReplacement] {
        entries.filter {
            $0.spoken.compare(written, options: .caseInsensitive) != .orderedSame
        }
    }

    /// True when every rule in this group stays out of acoustic boosting.
    public var isTextOnly: Bool {
        !entries.isEmpty && entries.allSatisfy(\.noAcousticBoost)
    }

    /// Groups entries by their exact `written` spelling, preserving first-seen order.
    public static func group(_ replacements: [DictionaryReplacement]) -> [DictionaryWordGroup] {
        var order: [String] = []
        var buckets: [String: [DictionaryReplacement]] = [:]
        for item in replacements {
            if buckets[item.written] == nil {
                order.append(item.written)
            }
            buckets[item.written, default: []].append(item)
        }
        return order.compactMap { written in
            guard let items = buckets[written] else { return nil }
            return DictionaryWordGroup(written: written, entries: items)
        }
    }
}
