import DictationCore
import Foundation

/// Versioned, quarantine-safe storage for voice snippets in `UserDefaults`.
///
/// Follows the exact safety rule of `ReplacementsStore`: unreadable data or data
/// written by a newer version is never overwritten.
public struct SnippetsStore {
    static let currentVersion = 1

    struct Load: Equatable {
        var snippets: [VoiceSnippet]
        var problem: ReplacementsStore.Problem?
    }

    private struct Envelope: Codable {
        let version: Int
        let items: [VoiceSnippet]
    }

    private struct VersionProbe: Codable {
        let version: Int
    }

    private let defaults: UserDefaults
    private let key: String
    private let now: () -> Date

    init(defaults: UserDefaults, key: String, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.key = key
        self.now = now
    }

    func load() -> Load {
        guard let data = defaults.data(forKey: key) else {
            return Load(snippets: [], problem: nil)
        }
        if let probe = try? JSONDecoder().decode(VersionProbe.self, from: data) {
            guard probe.version >= 1 else {
                return Load(snippets: [], problem: .unreadable(quarantineKey: quarantine(data)))
            }
            guard probe.version <= Self.currentVersion else {
                return Load(snippets: [], problem: .writtenByNewerVersion(probe.version))
            }
            guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data) else {
                return Load(snippets: [], problem: .unreadable(quarantineKey: quarantine(data)))
            }
            return Load(snippets: envelope.items, problem: nil)
        }
        return Load(snippets: [], problem: .unreadable(quarantineKey: quarantine(data)))
    }

    func save(_ snippets: [VoiceSnippet]) throws {
        let data = try JSONEncoder().encode(
            Envelope(version: Self.currentVersion, items: snippets)
        )
        defaults.set(data, forKey: key)
    }

    private func quarantine(_ data: Data) -> String {
        let formatter = ISO8601DateFormatter()
        let quarantineKey = "\(key).unreadable.\(formatter.string(from: now()))"
        defaults.set(data, forKey: quarantineKey)
        return quarantineKey
    }
}
