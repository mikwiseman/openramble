import Foundation

/// Local-only bridge between OpenRamble and its iOS Dictation Keyboard
/// Extension via the shared App Group container (`group.is.waiwai.dictation`).
///
/// Nothing here touches the network or iCloud Backup. All files are excluded
/// from backup and protected after first unlock.
public enum KeyboardBridge {
    public static let keyboardDictateURL = URL(string: "openramble://keyboard-dictate")!
    public static let handoffActivityType = "is.waiwai.dictation.take"

    private static let folderName = "KeyboardBridge"
    private static let snapshotFileName = "snapshot.json"
    private static let pendingFileName = "pending.json"
    private static let wordsFileName = "words.json"
    private static let arrivedFileName = "keyboard-arrived"

    public struct RecentTake: Codable, Sendable, Equatable, Identifiable {
        public let id: UUID
        public let text: String
        public let recordedAt: Date

        public init(id: UUID, text: String, recordedAt: Date) {
            self.id = id
            self.text = text
            self.recordedAt = recordedAt
        }
    }

    public struct Snippet: Codable, Sendable, Equatable, Identifiable {
        public let id: UUID
        public let trigger: String
        public let expansion: String

        public init(id: UUID, trigger: String, expansion: String) {
            self.id = id
            self.trigger = trigger
            self.expansion = expansion
        }
    }

    public struct Snapshot: Codable, Sendable, Equatable {
        public var recentTakes: [RecentTake]
        public var snippets: [Snippet]
        public var isModelReady: Bool
        public var showsRecentTakes: Bool?

        public init(
            recentTakes: [RecentTake] = [],
            snippets: [Snippet] = [],
            isModelReady: Bool = false,
            showsRecentTakes: Bool? = nil
        ) {
            self.recentTakes = recentTakes
            self.snippets = snippets
            self.isModelReady = isModelReady
            self.showsRecentTakes = showsRecentTakes
        }
    }

    public struct PendingInsertion: Codable, Sendable, Equatable {
        public let text: String
        public let createdAt: Date

        public init(text: String, createdAt: Date = Date()) {
            self.text = text
            self.createdAt = createdAt
        }
    }

    public static func bridgeDirectory(container: URL? = nil) -> URL? {
        guard let root = container ?? FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: SharedImports.appGroupIdentifier
        ) else { return nil }
        var folder = root.appending(path: folderName, directoryHint: .isDirectory)
        let manager = FileManager.default
        if !manager.fileExists(atPath: folder.path) {
            try? manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [
                .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication,
            ])
        }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        return folder
    }

    public static func saveSnapshot(_ snapshot: Snapshot, container: URL? = nil) {
        guard let folder = bridgeDirectory(container: container) else { return }
        let url = folder.appending(path: snapshotFileName)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(snapshot) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    public static func loadSnapshot(container: URL? = nil) -> Snapshot {
        guard let folder = bridgeDirectory(container: container) else { return Snapshot() }
        let url = folder.appending(path: snapshotFileName)
        guard let data = FileManager.default.contents(atPath: url.path) else { return Snapshot() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(Snapshot.self, from: data)) ?? Snapshot()
    }

    /// Hands the keyboard the person's dictionary and snippets, in the file
    /// format the app keeps them in, so words spoken into the keyboard are
    /// cleaned up and spelled as the app would.
    public static func saveWords(_ file: Data, container: URL? = nil) {
        guard let folder = bridgeDirectory(container: container) else { return }
        try? file.write(
            to: folder.appending(path: wordsFileName),
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }

    public static func loadWords(container: URL? = nil) -> Data? {
        guard let folder = bridgeDirectory(container: container) else { return nil }
        return FileManager.default.contents(atPath: folder.appending(path: wordsFileName).path)
    }

    public static func writePendingInsertion(_ text: String, now: Date = Date(), container: URL? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let folder = bridgeDirectory(container: container) else { return }
        let url = folder.appending(path: pendingFileName)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(PendingInsertion(text: text, createdAt: now)) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Reads and clears any pending dictated text awaiting insertion into the
    /// active app. Ignores stale entries older than `maxAge`.
    public static func consumePendingInsertion(
        maxAge: TimeInterval = 300,
        now: Date = Date(),
        container: URL? = nil
    ) -> String? {
        guard let folder = bridgeDirectory(container: container) else { return nil }
        let url = folder.appending(path: pendingFileName)
        // One reader claims this version. A second reader cannot insert
        // it again, and a new pending take cannot be erased by the first.
        let claimed = folder.appending(path: "reading-\(UUID().uuidString).json")
        do {
            try FileManager.default.moveItem(at: url, to: claimed)
        } catch {
            return nil
        }
        defer { try? FileManager.default.removeItem(at: claimed) }
        guard let data = FileManager.default.contents(atPath: claimed.path) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let pending = try? decoder.decode(PendingInsertion.self, from: data) else { return nil }
        guard now.timeIntervalSince(pending.createdAt) <= maxAge else { return nil }
        return pending.text
    }

    /// The keyboard leaves this behind the first time it opens with Full
    /// Access, the only way it can reach this folder at all. The app's first
    /// run reads it to tell the person that the keyboard works. It holds
    /// nothing: no words, no time.
    public static func noteKeyboardArrived(container: URL? = nil) {
        guard let folder = bridgeDirectory(container: container) else { return }
        let url = folder.appending(path: arrivedFileName)
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        try? Data().write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    public static func hasKeyboardArrived(container: URL? = nil) -> Bool {
        guard let folder = bridgeDirectory(container: container) else { return false }
        return FileManager.default.fileExists(atPath: folder.appending(path: arrivedFileName).path)
    }
}
