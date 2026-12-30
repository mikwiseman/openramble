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
    private static let toneProfileFileName = "tone-profile.txt"
    private static let languagesFileName = "languages.txt"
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
        public var requiresHostDictation: Bool?
        public var appearance: String?

        public init(
            recentTakes: [RecentTake] = [],
            snippets: [Snippet] = [],
            isModelReady: Bool = false,
            showsRecentTakes: Bool? = nil,
            requiresHostDictation: Bool? = nil,
            appearance: String? = nil
        ) {
            self.recentTakes = recentTakes
            self.snippets = snippets
            self.isModelReady = isModelReady
            self.showsRecentTakes = showsRecentTakes
            self.requiresHostDictation = requiresHostDictation
            self.appearance = appearance
        }
    }

    public struct PendingInsertion: Codable, Sendable, Equatable {
        public let text: String
        public let createdAt: Date

        public let field: UUID?
        /// The take spoken into the keyboard that the words are of.
        public let take: UUID?

        public init(text: String, createdAt: Date = Date(), field: UUID? = nil, take: UUID? = nil) {
            self.text = text
            self.createdAt = createdAt
            self.field = field
            self.take = take
        }
    }

    private static func existingBridgeDirectory(container: URL? = nil) -> URL? {
        guard let root = container ?? FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: SharedImports.appGroupIdentifier
        ) else { return nil }
        let folder = root.appending(path: folderName, directoryHint: .isDirectory)
        return FileManager.default.fileExists(atPath: folder.path) ? folder : nil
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
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            // The file of before may say that everyone is heard. Without it the keyboard asks first.
            if snapshot.requiresHostDictation == true { try? FileManager.default.removeItem(at: url) }
        }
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

    /// Saves the keyboard's Quick Style choice (`casual`, `prose`, `literal`)
    /// in the shared container so it persists across host apps. Holds no text.
    public static func saveToneProfile(_ rawValue: String, container: URL? = nil) {
        guard let folder = bridgeDirectory(container: container) else { return }
        try? Data(rawValue.utf8).write(
            to: folder.appending(path: toneProfileFileName),
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }

    public static func loadToneProfile(container: URL? = nil) -> String? {
        guard let folder = bridgeDirectory(container: container),
              let data = FileManager.default.contents(atPath: folder.appending(path: toneProfileFileName).path),
              let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty
        else { return nil }
        return raw
    }

    /// Hands the keyboard the languages the person writes in, as codes such
    /// as "en" and "ru".
    public static func saveLanguages(_ codes: [String], container: URL? = nil) {
        guard let folder = bridgeDirectory(container: container) else { return }
        try? Data(codes.joined(separator: " ").utf8).write(
            to: folder.appending(path: languagesFileName),
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }

    /// Empty when the app never said.
    public static func loadLanguages(container: URL? = nil) -> [String] {
        guard let folder = bridgeDirectory(container: container),
              let data = FileManager.default.contents(atPath: folder.appending(path: languagesFileName).path)
        else { return [] }
        return String(decoding: data, as: UTF8.self).split(separator: " ").map(String.init)
    }

    // Carry only a random one-use request ID through the URL. The document
    // identifier stays in the private shared folder, even across a restart.
    private struct Request: Codable {
        let id: UUID
        let field: UUID
        let createdAt: Date
    }

    public static func requestURL(for field: UUID, now: Date = .now, container: URL? = nil) -> URL {
        let request = Request(id: UUID(), field: field, createdAt: now)
        guard let folder = bridgeDirectory(container: container),
              let data = try? JSONEncoder().encode(request) else { return keyboardDictateURL }
        do {
            try data.write(to: folder.appending(path: "request.json"),
                           options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch { return keyboardDictateURL }
        return keyboardDictateURL.appending(queryItems: [URLQueryItem(name: "request", value: request.id.uuidString)])
    }

    public static func requestedField(for url: URL, now: Date = .now, container: URL? = nil) -> UUID? {
        guard let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first(where: { $0.name == "request" })?.value,
              let file = bridgeDirectory(container: container)?.appending(path: "request.json"),
              let data = FileManager.default.contents(atPath: file.path),
              let request = try? JSONDecoder().decode(Request.self, from: data),
              request.id.uuidString == id, (0...300).contains(now.timeIntervalSince(request.createdAt))
        else { return nil }
        guard (try? FileManager.default.removeItem(at: file)) != nil else { return nil }
        return request.field
    }

    public static func writePendingInsertion(
        _ text: String, now: Date = Date(), container: URL? = nil, field: UUID? = nil, take: UUID? = nil
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let folder = bridgeDirectory(container: container) else { return }
        let url = folder.appending(path: pendingFileName)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(PendingInsertion(text: text, createdAt: now, field: field, take: take)) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// True when an unclaimed handoff file sits in the shared container,
    /// without consuming it or creating any directory.
    public static func hasPendingInsertion(container: URL? = nil) -> Bool {
        guard let folder = existingBridgeDirectory(container: container) else { return false }
        return FileManager.default.fileExists(atPath: folder.appending(path: pendingFileName).path)
    }

    /// Removes an unclaimed handoff file only when it belongs to `take`.
    public static func discardPendingInsertion(for take: UUID, container: URL? = nil) {
        guard let folder = existingBridgeDirectory(container: container) else { return }
        let url = folder.appending(path: pendingFileName)
        guard let data = FileManager.default.contents(atPath: url.path) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let pending = try? decoder.decode(PendingInsertion.self, from: data),
              pending.take == take else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Reads and clears any pending dictated text awaiting insertion into the
    /// active app. Ignores stale entries older than `maxAge`.
    public static func consumePendingInsertion(
        maxAge: TimeInterval = 300,
        now: Date = Date(),
        container: URL? = nil
    ) -> String? {
        claimPendingInsertion(maxAge: maxAge, now: now, container: container)?.text
    }

    public static func claimPendingInsertion(
        maxAge: TimeInterval = 300,
        now: Date = Date(),
        container: URL? = nil
    ) -> PendingInsertion? {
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
        let age = now.timeIntervalSince(pending.createdAt)
        guard age >= 0, age <= maxAge else { return nil }
        return pending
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
