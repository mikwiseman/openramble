import DictationCore
import Foundation

/// One finished dictation, kept so it can be heard and reused.
public struct HistoryEntry: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public let date: Date
    public let text: String
    /// The take's audio, if it is still on disk. A file can go missing — the
    /// person may have deleted it, or a crash may have left the record without
    /// it — and an entry whose text is intact is still worth showing.
    public let audioFileName: String?
    /// Kept regardless of the retention limit.
    ///
    /// Decoded with a default rather than required, so histories written by
    /// earlier versions still load. A store that refused its own older files
    /// would lose the very dictations this flag exists to protect.
    public var isKept: Bool
    /// The kind of app the take went to, so recognizing it again shapes the
    /// text the same way: paragraphs where it went to prose, "Send it." left
    /// off where it went to a terminal.
    ///
    /// Absent on entries written before it was kept, and on a kind a later
    /// version added; those are recognized again verbatim, as they always
    /// were, rather than failing the whole history.
    public let appCategory: ApplicationCategory?
    /// Spoken audio duration in seconds, when known. Decoded optionally so
    /// histories written by earlier builds still load cleanly.
    public let durationSeconds: Double?
    /// Active keyboard / dictation language code (e.g. "en", "ru", "he"), when known.
    public let language: String?
    /// Display name of the frontmost app receiving the take (e.g. "Cursor"), when known.
    public let appName: String?
    /// The microphone this take was recorded on, when Voice Lock left words
    /// out of it. The recording still holds those words, so recognizing it
    /// again keeps to the same voice whatever the switch says by then.
    public let voiceLockDeviceKey: String?

    /// Per-word timestamps from recognition, when kept. Optional for older histories.
    public let words: [WordTimestamp]?

    /// What stands where the words would be when the take has none.
    public var wordlessTitle: String {
        voiceLockDeviceKey == nil ? L10n.tr("Nothing recognized") : L10n.tr("Your voice wasn’t heard")
    }

    public init(
        id: UUID = UUID(),
        date: Date,
        text: String,
        audioFileName: String?,
        isKept: Bool = false,
        appCategory: ApplicationCategory? = nil,
        durationSeconds: Double? = nil,
        language: String? = nil,
        appName: String? = nil,
        voiceLockDeviceKey: String? = nil,
        words: [WordTimestamp]? = nil
    ) {
        self.id = id
        self.date = date
        self.text = text
        self.audioFileName = audioFileName
        self.isKept = isKept
        self.appCategory = appCategory
        self.durationSeconds = durationSeconds
        self.language = language
        self.appName = appName
        self.voiceLockDeviceKey = voiceLockDeviceKey
        self.words = words
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        date = try container.decode(Date.self, forKey: .date)
        text = try container.decode(String.self, forKey: .text)
        audioFileName = try container.decodeIfPresent(String.self, forKey: .audioFileName)
        isKept = try container.decodeIfPresent(Bool.self, forKey: .isKept) ?? false
        appCategory = (try? container.decodeIfPresent(ApplicationCategory.self, forKey: .appCategory)) ?? nil
        durationSeconds = try container.decodeIfPresent(Double.self, forKey: .durationSeconds)
        language = try container.decodeIfPresent(String.self, forKey: .language)
        appName = try container.decodeIfPresent(String.self, forKey: .appName)
        voiceLockDeviceKey = try container.decodeIfPresent(String.self, forKey: .voiceLockDeviceKey)
        words = try container.decodeIfPresent([WordTimestamp].self, forKey: .words)
    }
}

/// Dictations, on disk, with their audio.
///
/// This replaces a recovery mechanism that only surfaced takes which had
/// *failed*: tickets, deletion-intent receipts, file leases and session
/// tombstones, about 1,900 lines, whose entire purpose was to hand back words
/// the app could not insert. A visible history does that job and more — every
/// take can be replayed, copied or re-inserted, not only the broken ones — and
/// it does it with a list and a retention count.
///
/// **This is a deliberate change to what the product persists.** Until now
/// recognized text lived in memory and was gone at quit. Keeping it, with the
/// audio, is what makes the feature useful, and it is why the privacy section
/// of the README had to be rewritten rather than quietly left alone. Nothing
/// leaves the Mac; the trade is that something now stays on it.
public struct DictationHistoryStore: Sendable {
    /// No count at all: every take stays until the person deletes it or the
    /// time setting ("Keep dictations") lets it go. With that set to Forever,
    /// nothing is ever deleted for them.
    public static let keepAll = 0
    /// How many takes to keep when nobody chose a number: all of them. It was
    /// five, and five quietly overruled "Forever".
    public static let defaultLimit = keepAll
    public static let limitKey = "historyLimit"
    /// The widest a chosen number goes. A number is a promise that the count
    /// is finite and the person chose it.
    public static let maximumLimit = 50

    private let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// `FileManager.default` is documented thread-safe for these operations and
    /// is reached per call rather than stored, because holding one would make
    /// this type non-Sendable for no benefit.
    private var fileManager: FileManager { .default }

    /// The stored limit, clamped. Absent, zero or nonsensical reads as
    /// `keepAll`; a number someone chose stays, up to `maximumLimit`.
    public static func storedLimit(in defaults: UserDefaults) -> Int {
        guard defaults.object(forKey: limitKey) != nil else { return defaultLimit }
        let stored = defaults.integer(forKey: limitKey)
        guard stored > 0 else { return keepAll }
        return min(stored, maximumLimit)
    }

    private var indexURL: URL {
        directory.appending(path: "history.json", directoryHint: .notDirectory)
    }

    public func audioURL(for entry: HistoryEntry) -> URL? {
        guard let name = entry.audioFileName else { return nil }
        let url = directory.appending(path: name, directoryHint: .notDirectory)
        return fileManager.fileExists(atPath: url.path) ? url : nil
    }

    public func load() -> [HistoryEntry] {
        // `contents(atPath:)` rather than `Data(contentsOf:)`: the latter also
        // fetches remote URLs, so it cannot be told apart from a network read
        // by anything auditing this code — including our own network gate,
        // which rightly refused it.
        guard let data = fileManager.contents(atPath: indexURL.path) else { return [] }
        // A corrupt index is not worth failing the app over, and it is not
        // worth silently deleting either: returning nothing leaves the file in
        // place for anyone who wants to look at it.
        return (try? JSONDecoder().decode([HistoryEntry].self, from: data)) ?? []
    }

    /// Record a take, trim to `limit`, and delete the audio of what fell off.
    ///
    /// Returns the list as it now stands. Audio for evicted entries is removed
    /// here rather than by a sweep: the moment an entry leaves the list is the
    /// only moment its file is provably unreferenced.
    ///
    /// Empty text is a take the model found no words in. It is kept for its
    /// audio, to be played and recognized again, so without the audio there
    /// is nothing to keep, and an audio copy that fails is thrown rather than
    /// quietly kept as nothing.
    @discardableResult
    public func record(
        text: String,
        audio: URL?,
        limit: Int,
        date: Date = Date(),
        appCategory: ApplicationCategory? = nil,
        durationSeconds: Double? = nil,
        language: String? = nil,
        appName: String? = nil,
        voiceLockDeviceKey: String? = nil,
        words: [WordTimestamp]? = nil
    ) throws -> [HistoryEntry] {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty || audio != nil else { return load() }

        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

        var storedName: String?
        var resolvedDuration = durationSeconds
        if let audio {
            let name = "\(UUID().uuidString).wav"
            let destination = directory.appending(path: name, directoryHint: .notDirectory)
            do {
                try fileManager.copyItem(at: audio, to: destination)
                storedName = name
                if resolvedDuration == nil {
                    resolvedDuration = Self.wavDurationSeconds(at: destination)
                }
            } catch where !trimmedText.isEmpty {
                // A missing or unreadable take must not cost the person the text.
            }
        }

        var entries = load()
        entries.insert(
            HistoryEntry(
                date: date,
                text: trimmedText,
                audioFileName: storedName,
                appCategory: appCategory,
                durationSeconds: resolvedDuration,
                language: language,
                appName: appName,
                voiceLockDeviceKey: voiceLockDeviceKey,
                words: words
            ),
            at: 0
        )
        let kept = trimmed(entries, to: limit)
        try write(kept)
        return kept
    }

    /// Reads the duration of a local PCM WAV file from its 44-byte header without
    /// loading the audio payload into memory.
    public static func wavDurationSeconds(at url: URL) -> Double? {
        guard url.isFileURL, let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 44), header.count == 44 else { return nil }
        guard String(decoding: header[0..<4], as: UTF8.self) == "RIFF",
              String(decoding: header[8..<12], as: UTF8.self) == "WAVE"
        else { return nil }
        let byteRate = UInt32(header[28])
            | (UInt32(header[29]) << 8)
            | (UInt32(header[30]) << 16)
            | (UInt32(header[31]) << 24)
        guard byteRate > 0 else { return nil }
        let headerDataBytes = UInt32(header[40])
            | (UInt32(header[41]) << 8)
            | (UInt32(header[42]) << 16)
            | (UInt32(header[43]) << 24)
        let dataBytes: UInt64
        if String(decoding: header[36..<40], as: UTF8.self) == "data", headerDataBytes > 0 {
            dataBytes = UInt64(headerDataBytes)
        } else if let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.uint64Value,
                  size > 44 {
            dataBytes = size - 44
        } else {
            return nil
        }
        return Double(dataBytes) / Double(byteRate)
    }

    /// Trim an already-stored history to a new limit, deleting evicted audio.
    @discardableResult
    public func applyLimit(_ limit: Int) throws -> [HistoryEntry] {
        let entries = load()
        let kept = trimmed(entries, to: limit)
        guard kept.count != entries.count else { return entries }
        try write(kept)
        return kept
    }

    /// Drop unpinned entries older than `maxAge` relative to `now`, deleting their audio.
    @discardableResult
    public func prune(olderThan maxAge: TimeInterval, now: Date = Date()) throws -> [HistoryEntry] {
        let entries = load()
        let cutoff = now.addingTimeInterval(-maxAge)
        let kept = entries.filter { $0.isKept || $0.date >= cutoff }
        guard kept.count != entries.count else { return entries }
        let keptIDs = Set(kept.map(\.id))
        for evicted in entries where !keptIDs.contains(evicted.id) {
            removeAudio(of: evicted)
        }
        try write(kept)
        return kept
    }

    /// `entries` within `limit`, with the audio of every evicted entry
    /// deleted. The limit counts ordinary dictations. A starred one is a
    /// promise that it stays, and a promise that the next dictation can break
    /// is not one, so starred entries neither count against the limit nor
    /// fall out of it. A take with no words is kept to be heard again, beside
    /// the dictations rather than instead of one: takes with no words count
    /// against the same limit among themselves, so they never push a
    /// dictation out. Order is untouched, so the list still reads by date.
    private func trimmed(_ entries: [HistoryEntry], to limit: Int) -> [HistoryEntry] {
        guard limit > Self.keepAll else { return entries }
        // Keyed by "has no words".
        var budget = [false: max(1, limit), true: max(1, limit)]
        let kept = entries.filter { entry in
            if entry.isKept { return true }
            let wordless = entry.text.isEmpty
            guard budget[wordless, default: 0] > 0 else { return false }
            budget[wordless, default: 0] -= 1
            return true
        }
        let keptIDs = Set(kept.map(\.id))
        for evicted in entries where !keptIDs.contains(evicted.id) {
            removeAudio(of: evicted)
        }
        return kept
    }

    /// Put new text on an entry, leaving its audio, star and app kind alone.
    ///
    /// Trimmed exactly as `record` trims, so recognizing a take again stores
    /// what the take itself would have stored.
    @discardableResult
    public func replaceText(_ text: String, for entry: HistoryEntry) throws -> [HistoryEntry] {
        var entries = load()
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return entries }
        let existing = entries[index]
        entries[index] = HistoryEntry(
            id: existing.id,
            date: existing.date,
            text: text.trimmingCharacters(in: .whitespacesAndNewlines),
            audioFileName: existing.audioFileName,
            isKept: existing.isKept,
            appCategory: existing.appCategory,
            durationSeconds: existing.durationSeconds,
            language: existing.language,
            appName: existing.appName,
            voiceLockDeviceKey: existing.voiceLockDeviceKey,
            words: existing.words
        )
        try write(entries)
        return entries
    }

    /// Star or unstar one entry.
    @discardableResult
    public func setKept(_ isKept: Bool, for entry: HistoryEntry) throws -> [HistoryEntry] {
        var entries = load()
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return entries }
        entries[index].isKept = isKept
        try write(entries)
        return entries
    }

    @discardableResult
    public func delete(_ entry: HistoryEntry) throws -> [HistoryEntry] {
        let remaining = load().filter { $0.id != entry.id }
        removeAudio(of: entry)
        try write(remaining)
        return remaining
    }

    /// Remove every entry and its audio.
    public func deleteAll() throws {
        for entry in load() { removeAudio(of: entry) }
        try? fileManager.removeItem(at: indexURL)
    }

    private func removeAudio(of entry: HistoryEntry) {
        guard let name = entry.audioFileName else { return }
        try? fileManager.removeItem(
            at: directory.appending(path: name, directoryHint: .notDirectory)
        )
    }

    private func write(_ entries: [HistoryEntry]) throws {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        // Deliberately the default date strategy, matching `load()`. An
        // encoder configured for ISO-8601 against a plain decoder writes a
        // history that reads back as empty — every entry silently lost at the
        // next launch, with no error anywhere.
        try encoder.encode(entries).write(to: indexURL, options: .atomic)
    }
}
