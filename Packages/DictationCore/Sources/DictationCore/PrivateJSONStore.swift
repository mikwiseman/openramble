import Foundation

/// A small JSON file with something learned about a person or a device: only
/// this account can read it, and no backup takes it along. What an older version
/// kept under a key of `UserDefaults` moves into it once.
public struct PrivateJSONStore<Value: Codable> {
    public let fileURL: URL
    private let olderKey: String?
    private let defaults: UserDefaults?

    public init(fileURL: URL, olderKey: String? = nil, in defaults: UserDefaults? = nil) {
        self.fileURL = fileURL
        self.olderKey = olderKey
        self.defaults = defaults
    }

    /// What is known, or nil if nothing is or nobody can read it.
    ///
    /// A key that is there although the file is too comes from an older version
    /// that ran in between, so it is the newer of the two. It goes only when the
    /// file holds what it said.
    public func load() -> Value? {
        guard let defaults, let olderKey, defaults.object(forKey: olderKey) != nil else { return inFile() }
        guard let data = defaults.data(forKey: olderKey), let value = try? JSONDecoder().decode(Value.self, from: data) else {
            defaults.removeObject(forKey: olderKey)
            return inFile()
        }
        try? save(value)
        return value
    }

    private func inFile() -> Value? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        LocalFile.hardenPrivateFile(at: fileURL)
        guard let data = try? LocalFile.read(fileURL) else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    public func save(_ value: Value) throws {
        let folder = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try LocalFile.writeOutOfBackup(encoder.encode(value), to: fileURL)
        forgetOlderKey()
    }

    /// The file goes, what a killed writer left beside it, and an older version's key.
    public func clear() throws {
        forgetOlderKey()
        try LocalFile.removeWithLeftovers(at: fileURL)
    }

    private func forgetOlderKey() {
        if let olderKey { defaults?.removeObject(forKey: olderKey) }
    }
}

/// `usual-voices.json`: how like his sample the person sounds, for each microphone.
public struct UsualVoiceStore {
    public static let fileName = "usual-voices.json"
    public static let olderKey = "usualVoices"

    private let backing: PrivateJSONStore<[String: UsualVoice]>

    public var fileURL: URL { backing.fileURL }

    public init(fileURL: URL, defaults: UserDefaults? = nil) {
        backing = PrivateJSONStore(fileURL: fileURL, olderKey: Self.olderKey, in: defaults)
    }

    public func load() -> [String: UsualVoice] { backing.load() ?? [:] }

    public func save(_ voices: [String: UsualVoice]) throws {
        if voices.isEmpty { try backing.clear() } else { try backing.save(voices) }
    }
}

/// `voice-offer-state.json`: when the voice and whisper lessons were offered.
public struct VoiceOfferStateStore {
    public static let fileName = "voice-offer-state.json"
    public static let olderKey = "voiceOfferState"

    private let backing: PrivateJSONStore<VoiceOfferState>

    public var fileURL: URL { backing.fileURL }

    public init(fileURL: URL, defaults: UserDefaults? = nil) {
        backing = PrivateJSONStore(fileURL: fileURL, olderKey: Self.olderKey, in: defaults)
    }

    public func load() -> VoiceOfferState { backing.load() ?? VoiceOfferState() }

    public func save(_ state: VoiceOfferState) throws {
        if state == VoiceOfferState() { try backing.clear() } else { try backing.save(state) }
    }
}
