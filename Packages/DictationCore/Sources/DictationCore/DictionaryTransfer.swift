import Foundation

/// Moving the personal dictionary between Macs as a file.
///
/// The file is a versioned JSON envelope, deliberately independent of the
/// on-disk store: no internal ids leak out, absent flags mean their defaults,
/// and a hand-edited file with just `spoken`/`written` pairs imports cleanly.
public enum DictionaryTransfer {
    /// Format marker and version. The marker keeps a random JSON file from
    /// silently importing as an empty dictionary; the version lets a future
    /// format refuse politely instead of misreading.
    public static let currentVersion = 1

    public enum TransferError: Error, LocalizedError, Equatable {
        case notADictionaryFile
        case newerFormat(Int)
        case damaged(String)

        public var errorDescription: String? {
            switch self {
            case .notADictionaryFile:
                return L10n.tr("This file is not an OpenRamble dictionary.")
            case let .newerFormat(version):
                return L10n.tr("This dictionary file needs a newer version of OpenRamble (format %@).", String(describing: version))
            case let .damaged(detail):
                return L10n.tr("The dictionary file couldn't be read: %@", String(describing: detail))
            }
        }
    }

    private struct Envelope: Codable {
        var openRambleDictionary: Int
        var replacements: [Entry]
        var snippets: [SnippetEntry]?
    }

    private struct SnippetEntry: Codable {
        var trigger: String
        var expansion: String

        init(_ snippet: VoiceSnippet) {
            trigger = snippet.trigger
            expansion = snippet.expansion
        }

        var snippet: VoiceSnippet? {
            let trigger = trigger.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trigger.isEmpty, !expansion.isEmpty else { return nil }
            return VoiceSnippet(trigger: trigger, expansion: expansion)
        }
    }

    public struct BundleContent: Equatable {
        public let replacements: [DictionaryReplacement]
        public let snippets: [VoiceSnippet]

        public init(replacements: [DictionaryReplacement], snippets: [VoiceSnippet] = []) {
            self.replacements = replacements
            self.snippets = snippets
        }
    }

    public struct SnippetsMergeResult: Equatable {
        public let snippets: [VoiceSnippet]
        public let added: Int
        public let updated: Int
    }

    /// A portable entry: flags appear only when they differ from defaults,
    /// so exported files stay short and human-editable.
    private struct Entry: Codable {
        var spoken: String
        var written: String
        var inflects: Bool?
        var noAcousticBoost: Bool?
        var allowsPhoneticMatching: Bool?

        init(_ replacement: DictionaryReplacement) {
            spoken = replacement.spoken
            written = replacement.written
            inflects = replacement.inflects ? nil : false
            noAcousticBoost = replacement.noAcousticBoost ? true : nil
            allowsPhoneticMatching = replacement.allowsPhoneticMatching ? nil : false
        }

        var replacement: DictionaryReplacement? {
            let spoken = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
            let written = written.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !spoken.isEmpty, !written.isEmpty else { return nil }
            return DictionaryReplacement(
                spoken: spoken,
                written: written,
                inflects: inflects ?? true,
                noAcousticBoost: noAcousticBoost ?? false,
                allowsPhoneticMatching: allowsPhoneticMatching ?? true
            )
        }
    }

    public static func export(
        _ replacements: [DictionaryReplacement],
        snippets: [VoiceSnippet] = []
    ) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(
            Envelope(
                openRambleDictionary: currentVersion,
                replacements: replacements.map(Entry.init),
                snippets: snippets.isEmpty ? nil : snippets.map(SnippetEntry.init)
            )
        )
    }

    /// Parses a file into fresh replacements. Entries that are empty after
    /// trimming are dropped silently — they carry no phrase to import.
    public static func read(_ data: Data) throws -> [DictionaryReplacement] {
        try readBundle(data).replacements
    }

    /// Parses both dictionary replacements and optional voice snippets from a file.
    public static func readBundle(_ data: Data) throws -> BundleContent {
        let envelope: Envelope
        do {
            envelope = try JSONDecoder().decode(Envelope.self, from: data)
        } catch {
            // Valid JSON without our marker is someone else's file, not damage.
            if (try? JSONSerialization.jsonObject(with: data)) != nil {
                throw TransferError.notADictionaryFile
            }
            throw TransferError.damaged(error.localizedDescription)
        }
        guard envelope.openRambleDictionary <= currentVersion else {
            throw TransferError.newerFormat(envelope.openRambleDictionary)
        }
        return BundleContent(
            replacements: envelope.replacements.compactMap(\.replacement),
            snippets: (envelope.snippets ?? []).compactMap(\.snippet)
        )
    }

    public static func mergeSnippets(
        existing: [VoiceSnippet],
        imported: [VoiceSnippet]
    ) -> SnippetsMergeResult {
        var result = existing
        var indexByTrigger: [String: Int] = [:]
        for (index, snippet) in existing.enumerated() {
            indexByTrigger[key(snippet.trigger)] = index
        }

        var added = 0
        var updated = 0
        for incoming in imported {
            let triggerKey = key(incoming.trigger)
            if let index = indexByTrigger[triggerKey] {
                let current = result[index]
                let replaced = VoiceSnippet(
                    id: current.id,
                    trigger: incoming.trigger,
                    expansion: incoming.expansion
                )
                guard replaced != current else { continue }
                result[index] = replaced
                updated += 1
            } else {
                result.append(incoming)
                indexByTrigger[triggerKey] = result.count - 1
                added += 1
            }
        }
        return SnippetsMergeResult(snippets: result, added: added, updated: updated)
    }

    public struct MergeResult: Equatable {
        public let replacements: [DictionaryReplacement]
        public let added: Int
        public let updated: Int

        public init(replacements: [DictionaryReplacement], added: Int, updated: Int) {
            self.replacements = replacements
            self.added = added
            self.updated = updated
        }
    }

    /// Imports never destroy: existing entries keep their place and identity,
    /// an imported entry with the same spoken phrase (case-insensitively)
    /// updates it, everything else is appended in file order. Entries that
    /// change nothing are not counted — "0 new, 0 updated" means the file and
    /// the dictionary already agree.
    public static func merge(
        existing: [DictionaryReplacement],
        imported: [DictionaryReplacement]
    ) -> MergeResult {
        var result = existing
        var indexBySpoken: [String: Int] = [:]
        for (index, replacement) in existing.enumerated() {
            indexBySpoken[key(replacement.spoken)] = index
        }

        var added = 0
        var updated = 0
        for incoming in imported {
            if let index = indexBySpoken[key(incoming.spoken)] {
                let current = result[index]
                // The row keeps its identity: an update is an edit, not a
                // delete-and-recreate that would reshuffle the list.
                let replaced = DictionaryReplacement(
                    id: current.id,
                    spoken: incoming.spoken,
                    written: incoming.written,
                    inflects: incoming.inflects,
                    noAcousticBoost: incoming.noAcousticBoost,
                    allowsPhoneticMatching: incoming.allowsPhoneticMatching
                )
                guard replaced != current else { continue }
                result[index] = replaced
                updated += 1
            } else {
                result.append(incoming)
                indexBySpoken[key(incoming.spoken)] = result.count - 1
                added += 1
            }
        }
        return MergeResult(replacements: result, added: added, updated: updated)
    }

    private static func key(_ spoken: String) -> String {
        spoken.lowercased()
    }
}
