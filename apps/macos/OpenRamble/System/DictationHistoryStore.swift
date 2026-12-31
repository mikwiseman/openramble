import DictationCore
import Foundation
import LocalASR

/// One finished dictation, kept so it can be heard and reused.
public struct HistoryEntry: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public let date: Date
    public let text: String
    /// The take's audio, if it is still on disk. A file can go missing — the
    /// person may have deleted it, or a crash may have left the record without
    /// it — and an entry whose text is intact is still worth showing.
    public fileprivate(set) var audioFileName: String?
    /// Kept regardless of the retention limit.
    ///
    /// Decoded with a default rather than required, so histories written by
    /// earlier versions still load. A store that refused its own older files
    /// would lose the very dictations this flag exists to protect.
    public var isKept: Bool
    /// When something was last added to it, for a dictation that was continued.
    public var continuedAt: Date?
    /// What "Keep dictations" counts from: words added today stay as long as a
    /// dictation of today.
    var agesFrom: Date { max(date, continuedAt ?? date) }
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
    /// The language of the words (e.g. "en", "ru", "he"), when known. Older
    /// entries have the language of the keyboard that was on.
    public let language: String?
    /// Display name of the frontmost app receiving the take (e.g. "Cursor"), when known.
    public let appName: String?
    /// The microphone this take was recorded on, when Voice Lock left words
    /// out of it. The recording still holds those words, so recognizing it
    /// again keeps to the same voice whatever the switch says by then.
    public let voiceLockDeviceKey: String?

    /// Set for a take without words in which Voice Lock compared a voice, and it wasn't the
    /// person's. Without it nobody knows more than that nothing was recognized.
    public let isVoiceRefused: Bool?

    /// Per-word timestamps, only where the entry itself holds them: written by
    /// an earlier version, or for a take with no sound to put them beside.
    /// `DictationHistoryStore.words(for:)` finds them wherever they are.
    public let words: [WordTimestamp]?

    /// Set while nobody has written this take down yet: Ramble was closed in
    /// the middle of it, or could not finish it. Its sound is all there is.
    public let isUnfinished: Bool?

    /// Set when `otherVoiceWaits` / `DraftHoldRule` kept this take from being pasted, because
    /// it was probably somebody else's. Stays in History for explicit retrieval, never
    /// published to live `listen`.
    public let isOtherVoice: Bool?

    /// Specific reason why `DraftHoldRule` kept this draft from being pasted,
    /// when known. Decoded optionally so older histories load untouched.
    public let holdReason: DraftHoldReason?

    var unconfirmedWords: UnconfirmedWords?

    /// True when this dictation was left out of the text on purpose.
    public var isHeldForReview: Bool {
        isOtherVoice == true || holdReason != nil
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
        isVoiceRefused: Bool? = nil,
        words: [WordTimestamp]? = nil,
        isUnfinished: Bool? = nil,
        isOtherVoice: Bool? = nil,
        holdReason: DraftHoldReason? = nil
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
        self.isVoiceRefused = isVoiceRefused
        self.words = words
        self.isUnfinished = isUnfinished
        self.isOtherVoice = (isOtherVoice == true || holdReason != nil) ? true : nil
        self.holdReason = holdReason
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        date = try container.decode(Date.self, forKey: .date)
        text = try container.decode(String.self, forKey: .text)
        audioFileName = try container.decodeIfPresent(String.self, forKey: .audioFileName)
        isKept = try container.decodeIfPresent(Bool.self, forKey: .isKept) ?? false
        continuedAt = try container.decodeIfPresent(Date.self, forKey: .continuedAt)
        appCategory = (try? container.decodeIfPresent(ApplicationCategory.self, forKey: .appCategory)) ?? nil
        durationSeconds = try container.decodeIfPresent(Double.self, forKey: .durationSeconds)
        language = try container.decodeIfPresent(String.self, forKey: .language)
        appName = try container.decodeIfPresent(String.self, forKey: .appName)
        voiceLockDeviceKey = try container.decodeIfPresent(String.self, forKey: .voiceLockDeviceKey)
        isVoiceRefused = try container.decodeIfPresent(Bool.self, forKey: .isVoiceRefused)
        words = try container.decodeIfPresent([WordTimestamp].self, forKey: .words)
        isUnfinished = try container.decodeIfPresent(Bool.self, forKey: .isUnfinished)
        unconfirmedWords = try container.decodeIfPresent(UnconfirmedWords.self, forKey: .unconfirmedWords)
        isOtherVoice = try container.decodeIfPresent(Bool.self, forKey: .isOtherVoice)
        holdReason = (try? container.decodeIfPresent(DraftHoldReason.self, forKey: .holdReason)) ?? nil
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
    private let lastSeen = LastSeen()

    public init(directory: URL) {
        self.directory = directory
    }

    /// The list as it was last read or written here, and the file it was.
    ///
    /// Every take changes the list, and reading it back from the file first
    /// cost more than writing it. A file that is still the same one holds what
    /// is known already; any other is read.
    private final class LastSeen: @unchecked Sendable {
        private let lock = NSLock()
        private var file: FileStamp?
        private var entries: [HistoryEntry] = []

        func list(in file: FileStamp?) -> [HistoryEntry]? {
            lock.withLock { file != nil && file == self.file ? entries : nil }
        }

        func remember(_ entries: [HistoryEntry], in file: FileStamp?) {
            lock.withLock {
                self.file = file
                self.entries = file == nil ? [] : entries
            }
        }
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
        // The second name for an entry from before its sound was packed, or
        // for one whose packed sound is gone while the plain one is here.
        return SoundPacking.names(for: name).lazy
            .map { directory.appending(path: $0, directoryHint: .notDirectory) }
            .first { fileManager.fileExists(atPath: $0.path) }
    }

    /// When each word was said.
    ///
    /// Kept beside the take's sound, in a file of its own, and not in the list
    /// of takes. That list is read and written whole at every take, and word
    /// times are ten times the size of the words: with thousands of takes kept
    /// for ever, the list has to stay small.
    public func words(for entry: HistoryEntry) -> [WordTimestamp]? {
        if let words = entry.words { return words }
        guard let url = wordsURL(besideAudio: entry.audioFileName),
              let data = fileManager.contents(atPath: url.path) else { return nil }
        return try? JSONDecoder().decode([WordTimestamp].self, from: data)
    }

    private static let wordsSuffix = ".words.json"

    private func wordsURL(besideAudio name: String?) -> URL? {
        guard let name else { return nil }
        return directory.appending(
            path: (name as NSString).deletingPathExtension + Self.wordsSuffix,
            directoryHint: .notDirectory
        )
    }

    /// Puts `words` beside the sound, and returns what is left for the entry
    /// itself to hold: nothing, or all of them when there is no such place.
    private func store(_ words: [WordTimestamp]?, besideAudio name: String?) -> [WordTimestamp]? {
        guard let words, let url = wordsURL(besideAudio: name) else { return words }
        do {
            try JSONEncoder().encode(words).write(to: url, options: .atomic)
            return nil
        } catch {
            return words
        }
    }

    public func load() -> [HistoryEntry] {
        // `contents(atPath:)` rather than `Data(contentsOf:)`: the latter also
        // fetches remote URLs, so it cannot be told apart from a network read
        // by anything auditing this code — including our own network gate,
        // which rightly refused it.
        guard let data = fileManager.contents(atPath: indexURL.path) else { return [] }
        // A corrupt index is not worth failing the app over: whatever can
        // still be read in it is shown.
        return entries(in: data).entries
    }

    /// The list at launch, and whether it was damaged. It is mended here and
    /// not at the next take, so that nobody looks for a dictation that seems
    /// to be gone.
    public func loadAtLaunch() -> (entries: [HistoryEntry], wasDamaged: Bool) {
        // The app ended before it could do this itself.
        forgetDeleted()
        if let found = try? readToChange() { return found }
        let isDamaged = fileManager.contents(atPath: indexURL.path).map { !entries(in: $0).isWhole } ?? false
        return (load(), isDamaged)
    }

    /// One entry of a damaged list, if that one can be read.
    private struct Readable: Decodable {
        let entry: HistoryEntry?
        init(from decoder: any Decoder) throws { entry = try? HistoryEntry(from: decoder) }
    }

    private func entries(in data: Data) -> (entries: [HistoryEntry], isWhole: Bool) {
        if let whole = try? JSONDecoder().decode([HistoryEntry].self, from: data) { return (whole, true) }
        return ((try? JSONDecoder().decode([Readable].self, from: data))?.compactMap(\.entry) ?? [], false)
    }

    /// The list, for a change that writes it back.
    ///
    /// A file that is there and cannot be read is not an empty list: the
    /// change is refused, and the person told, rather than written over every
    /// take there is. Of one that can be read only in part a copy is set aside
    /// first, and what could be read becomes the list, with the sound of the
    /// others: they can be recognized again.
    private func loadToChange() throws -> [HistoryEntry] { try readToChange().entries }

    private func readToChange() throws -> (entries: [HistoryEntry], wasDamaged: Bool) {
        guard fileManager.fileExists(atPath: indexURL.path) else { return ([], false) }
        // Before the list that is remembered: that one would hide it.
        guard fileManager.isReadableFile(atPath: indexURL.path) else { throw CocoaError(.fileReadNoPermission) }
        // Asked before the file is read: one that changes meanwhile is another.
        let file = FileStamp(indexURL)
        if let known = lastSeen.list(in: file) { return (known, false) }
        guard let data = fileManager.contents(atPath: indexURL.path) else { throw CocoaError(.fileReadNoPermission) }
        let list = entries(in: data)
        if !list.isWhole {
            let name = "\(Self.asidePrefix)\(Int(Date().timeIntervalSince1970)).json"
            try fileManager.copyItem(at: indexURL, to: directory.appending(path: name, directoryHint: .notDirectory))
            let mended = (list.entries + soundWithoutEntry(in: list.entries)).sorted { $0.date > $1.date }
            try write(mended)
            return (mended, true)
        }
        lastSeen.remember(list.entries, in: file)
        return (list.entries, false)
    }

    /// Recordings here that no entry names, as takes without words. The list
    /// is damaged, so nobody can say which microphone Voice Lock knew them by.
    private func soundWithoutEntry(in entries: [HistoryEntry]) -> [HistoryEntry] {
        var named = Set(entries.compactMap(\.audioFileName).map(SoundPacking.name(for:)))
        // One that is here in both forms is one dictation, and the plain file,
        // which comes first in this order, is what was recorded.
        return ((try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []).filter(Self.isSound).sorted(by: >)
            .compactMap { name in
                let file = directory.appending(path: name, directoryHint: .notDirectory)
                guard !named.contains(SoundPacking.name(for: name)),
                      let seconds = Self.wavDurationSeconds(at: file) ?? SoundPacking.seconds(of: file)
                else { return nil }
                named.insert(SoundPacking.name(for: name))
                let made = (try? fileManager.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
                return HistoryEntry(date: made ?? Date(), text: "", audioFileName: name, durationSeconds: seconds)
            }
    }

    private static let asidePrefix = "history-unreadable-"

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
        isVoiceRefused: Bool = false,
        words: [WordTimestamp]? = nil,
        isOtherVoice: Bool = false,
        holdReason: DraftHoldReason? = nil,
        unconfirmedWords: UnconfirmedWords? = nil,
        onAudioFailure: (() -> Void)? = nil
    ) throws -> [HistoryEntry] {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty || audio != nil else { return load() }

        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        var entries = try loadToChange()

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
            } catch {
                // A failed copy can leave a partial file with no History owner.
                try? fileManager.removeItem(at: destination)
                if trimmedText.isEmpty { throw error }
                // Keep the text. The caller can see that audioFileName is nil.
            }
        }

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
                isVoiceRefused: isVoiceRefused ? true : nil,
                words: store(words, besideAudio: storedName),
                isOtherVoice: (isOtherVoice || holdReason != nil) ? true : nil,
                holdReason: holdReason
            ),
            at: 0
        )
        entries[0].unconfirmedWords = unconfirmedWords
        let kept = trimmed(entries, to: limit)
        do {
            try write(kept)
        } catch {
            if let storedName { removeAudio(named: storedName) }
            throw error
        }
        removeAudio(of: entries, except: kept)
        if audio != nil, storedName == nil { onAudioFailure?() }
        return kept
    }

    /// Take up the sound of a dictation that never got its words, at its place
    /// by date. The file itself stays where it is.
    ///
    /// It keeps its name here. So a second look at the same file finds that it
    /// is in the list already, should the app have ended before the file was
    /// gone from where it waited.
    ///
    /// Under a limit nothing here gives way to it. Without room for it this
    /// throws, for once it is taken up the file that waited is deleted.
    @discardableResult
    public func takeUp(_ sound: URL, limit: Int) throws -> [HistoryEntry] {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let entries = try loadToChange()
        let name = sound.lastPathComponent
        guard !entries.contains(where: { $0.audioFileName == name }) else { return entries }
        guard limit <= Self.keepAll || entries.count(where: { !$0.isKept && $0.text.isEmpty }) < limit else {
            throw NoRoom()
        }
        guard let seconds = Self.wavDurationSeconds(at: sound) else { throw CocoaError(.fileReadCorruptFile) }

        // A copy no entry names is one that was not finished.
        removeAudio(named: name)
        try fileManager.copyItem(at: sound, to: directory.appending(path: name, directoryHint: .notDirectory))
        // Made when the person began to speak. Mending the file after a crash
        // changes when it was last written.
        let file = try? fileManager.attributesOfItem(atPath: sound.path)
        let began = (file?[.creationDate] ?? file?[.modificationDate]) as? Date ?? Date()
        let take = HistoryEntry(
            date: began, text: "", audioFileName: name, durationSeconds: seconds, isUnfinished: true
        )
        var all = entries
        all.insert(take, at: all.firstIndex { $0.date < take.date } ?? all.endIndex)
        do {
            try write(all)
        } catch {
            removeAudio(named: name)
            throw error
        }
        return all
    }

    /// The list is as long as the person wants it.
    private struct NoRoom: Error {}

    /// Add takes made elsewhere, each at its place by date. Returns the list
    /// and which of them it took.
    ///
    /// Nothing already here gives way to them. Under a limit they fill only
    /// what is still free, the newest first, and one older than `maxAge` would
    /// be gone at the next take, so it does not come in at all.
    public func merge(
        _ incoming: [HistoryEntry],
        limit: Int,
        maxAge: TimeInterval? = nil,
        now: Date = Date()
    ) throws -> (entries: [HistoryEntry], added: Set<UUID>) {
        var entries = try loadToChange()
        let known = Set(entries.map(\.id))
        var fresh = incoming
            .filter { !$0.text.isEmpty && !known.contains($0.id) }
            .sorted { $0.date > $1.date }
        if let maxAge {
            let cutoff = now.addingTimeInterval(-maxAge)
            fresh.removeAll { $0.agesFrom < cutoff }
        }
        if limit > Self.keepAll {
            let taken = entries.filter { !$0.isKept && !$0.text.isEmpty }.count
            fresh = Array(fresh.prefix(max(0, limit - taken)))
        }
        guard !fresh.isEmpty else { return (entries, []) }
        for take in fresh {
            entries.insert(take, at: entries.firstIndex { $0.date < take.date } ?? entries.endIndex)
        }
        try write(entries)
        return (entries, Set(fresh.map(\.id)))
    }

    /// Reads the duration of a local PCM WAV file from its 44-byte header and
    /// its size, without loading the audio payload into memory.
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
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.uint64Value,
              size > 44
        else { return nil }
        // A recording that was cut off can say nothing yet, or more than its
        // file holds.
        var dataBytes = size - 44
        if String(decoding: header[36..<40], as: UTF8.self) == "data", headerDataBytes > 0 {
            dataBytes = min(dataBytes, UInt64(headerDataBytes))
        }
        return Double(dataBytes) / Double(byteRate)
    }

    /// Trim an already-stored history to a new limit, deleting evicted audio.
    @discardableResult
    public func applyLimit(_ limit: Int) throws -> [HistoryEntry] {
        let entries = try loadToChange()
        let kept = trimmed(entries, to: limit)
        guard kept.count != entries.count else { return entries }
        try write(kept)
        removeAudio(of: entries, except: kept)
        return kept
    }

    /// Drop unpinned entries older than `maxAge` relative to `now`, deleting their audio.
    /// `sweeping` also goes through the folder for files that no entry names,
    /// which takes the longer the more there is.
    @discardableResult
    public func prune(
        olderThan maxAge: TimeInterval, now: Date = Date(), sweeping: Bool = true
    ) throws -> [HistoryEntry] {
        let entries = try loadToChange()
        let cutoff = now.addingTimeInterval(-maxAge)
        if sweeping { sweep(besides: entries, writtenBefore: cutoff) }
        let kept = entries.filter { $0.isKept || $0.agesFrom >= cutoff }
        guard kept.count != entries.count else { return entries }
        try write(kept)
        removeAudio(of: entries, except: kept)
        return kept
    }

    private func sweep(besides entries: [HistoryEntry], writtenBefore cutoff: Date) {
        // A damaged list set aside holds words too, and so does what no list
        // names any more. Each keeps the time it was last written.
        let named = Set(entries.flatMap(files))
        for name in (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
        where name.hasPrefix(Self.asidePrefix)
            || (!named.contains(name) && (Self.isSound(name) || name.hasSuffix(Self.wordsSuffix))) {
            let file = directory.appending(path: name, directoryHint: .notDirectory)
            let written = try? fileManager.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
            if let written, written < cutoff { try? fileManager.removeItem(at: file) }
        }
    }

    /// `entries` within `limit`. The limit counts ordinary dictations. A starred one is a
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
        return entries.filter { entry in
            if entry.isKept { return true }
            let wordless = entry.text.isEmpty
            guard budget[wordless, default: 0] > 0 else { return false }
            budget[wordless, default: 0] -= 1
            return true
        }
    }

    /// Put new text on an entry, leaving its audio, star and app kind alone.
    ///
    /// Trimmed exactly as `record` trims, so recognizing a take again stores
    /// what the take itself would have stored. Pass `language` to update (or
    /// clear) the entry's language label from the new words, and pass
    /// `clearVoiceLock: true` when the person explicitly wrote a locked wordless
    /// take down without the Lock. A word correction is tied to the exact
    /// text the person clicked. Refuse it if that text changed or disappeared.
    @discardableResult
    public func replaceText(
        _ text: String,
        for entry: HistoryEntry,
        language: String?? = nil,
        clearVoiceLock: Bool = false,
        requiringUnchangedText: Bool = false
    ) throws -> [HistoryEntry] {
        var entries = try loadToChange()
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else {
            if requiringUnchangedText { throw CocoaError(.fileNoSuchFile) }
            return entries
        }
        let existing = entries[index]
        if requiringUnchangedText && existing.text != entry.text { throw CocoaError(.fileWriteUnknown) }
        let resolvedLanguage: String? = switch language {
        case let .some(updated): updated
        case .none: existing.language
        }
        entries[index] = HistoryEntry(
            id: existing.id,
            date: existing.date,
            text: text.trimmingCharacters(in: .whitespacesAndNewlines),
            audioFileName: existing.audioFileName,
            isKept: existing.isKept,
            appCategory: existing.appCategory,
            durationSeconds: existing.durationSeconds,
            language: resolvedLanguage,
            appName: existing.appName,
            voiceLockDeviceKey: clearVoiceLock ? nil : existing.voiceLockDeviceKey,
            isVoiceRefused: clearVoiceLock ? nil : existing.isVoiceRefused,
            words: existing.words,
            isOtherVoice: existing.isOtherVoice,
            holdReason: existing.holdReason
        )
        entries[index].unconfirmedWords = existing.unconfirmedWords
        entries[index].continuedAt = existing.continuedAt
        try write(entries)
        return entries
    }

    /// Add a further part to a take: its words and its sound together, so the
    /// whole take can be played and recognized again.
    ///
    /// The joined sound is a new file. The old one goes only after the index
    /// names the new one, so a failure anywhere leaves the take as it was.
    /// `text` is the whole text, `words` count from the start of the new part.
    @discardableResult
    public func append(
        text: String,
        audio: URL,
        words: [WordTimestamp],
        voiceLockDeviceKey: String? = nil,
        to entry: HistoryEntry,
        now: Date = Date()
    ) throws -> [HistoryEntry] {
        var entries = try loadToChange()
        guard let index = entries.firstIndex(where: { $0.id == entry.id }),
              let old = entries[index].audioFileName
        else { throw CocoaError(.fileNoSuchFile) }
        let existing = entries[index]
        let name = "\(UUID().uuidString).wav"
        let joined = directory.appending(path: name, directoryHint: .notDirectory)
        var before = directory.appending(path: old, directoryHint: .notDirectory)
        let unpacked = directory.appending(path: "\(UUID().uuidString)\(SoundPacking.draftSuffix)", directoryHint: .notDirectory)
        defer { try? fileManager.removeItem(at: unpacked) }
        let base: Double
        do {
            if old.hasSuffix(SoundPacking.suffix) {
                try SoundPacking.unpack(before, to: unpacked)
                before = unpacked
            }
            base = try WAVJoin.join(before, audio, into: joined)
            entries[index] = HistoryEntry(
                id: existing.id,
                date: existing.date,
                text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                audioFileName: name,
                isKept: existing.isKept,
                appCategory: existing.appCategory,
                durationSeconds: Self.wavDurationSeconds(at: joined),
                language: existing.language,
                appName: existing.appName,
                voiceLockDeviceKey: existing.voiceLockDeviceKey ?? voiceLockDeviceKey,
                isVoiceRefused: existing.isVoiceRefused,
                words: store(self.words(for: existing).map { known in
                    known + words.map {
                        WordTimestamp(text: $0.text, start: $0.start + base, end: $0.end + base)
                    }
                }, besideAudio: name),
                isOtherVoice: existing.isOtherVoice,
                holdReason: existing.holdReason
            )
            entries[index].unconfirmedWords = existing.unconfirmedWords
            entries[index].continuedAt = now
            try write(entries)
        } catch {
            removeAudio(named: name)
            throw error
        }
        removeAudio(named: old)
        return entries
    }

    /// Star or unstar one entry.
    @discardableResult
    public func setKept(_ isKept: Bool, for entry: HistoryEntry) throws -> [HistoryEntry] {
        var entries = try loadToChange()
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return entries }
        entries[index].isKept = isKept
        try write(entries)
        return entries
    }

    /// A file kept outside `directory` (such as a recovery WAV) that was moved
    /// into `Deleted` during Undo and returns to `original` on `putBack`.
    public struct LaidAsideFile: Equatable, Sendable {
        public let original: URL
        public let staged: URL

        public init(original: URL, staged: URL) {
            self.original = original
            self.staged = staged
        }
    }

    @discardableResult
    public func delete(_ entry: HistoryEntry) throws -> [HistoryEntry] {
        try delete([entry])
    }

    /// Deletes several at once. The list is written once, however many go.
    ///
    /// With `canComeBack` their sound is only laid aside, until `putBack` or
    /// `forgetDeleted`. The list is without them all the same, so whatever ends
    /// the app meanwhile, deleted they stay.
    @discardableResult
    public func delete(_ gone: [HistoryEntry], canComeBack: Bool = false) throws -> [HistoryEntry] {
        try delete(gone, canComeBack: canComeBack, extraFiles: { [] }).entries
    }

    /// Deletes several at once, staging any external files owned by `gone` into
    /// `Deleted` alongside the shortened list so a crash during Undo leaves
    /// nothing recoverable behind.
    public func delete(
        _ gone: [HistoryEntry],
        canComeBack: Bool,
        extraFiles: () throws -> [URL]
    ) throws -> (entries: [HistoryEntry], laidAside: [LaidAsideFile]) {
        let ids = Set(gone.map(\.id))
        let remaining = try loadToChange().filter { !ids.contains($0.id) }
        let staged = canComeBack ? try layAsideExtra(from: extraFiles) : []
        // The list first: a take that could not be deleted keeps its sound.
        do {
            try write(remaining)
        } catch {
            restoreExtra(staged)
            throw error
        }
        // A damaged list set aside is rare, and the look for one reads the
        // whole folder, so it is not repeated for every take.
        let hasOneAside = ((try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? [])
            .contains { $0.hasPrefix(Self.asidePrefix) }
        for entry in gone {
            if canComeBack { layAside(entry) }
            removeAudio(of: entry)
            guard hasOneAside else { continue }
            ListSetAside.forget(id: entry.id, audio: entry.audioFileName, in: directory, prefix: Self.asidePrefix)
        }
        return (remaining, staged)
    }

    /// The sound of what was deleted a moment ago. A folder of its own: nothing
    /// that looks for takes here looks into it.
    private var deletedURL: URL { directory.appending(path: "Deleted", directoryHint: .isDirectory) }

    /// The files of a take: its sound, packed or not, and the word times
    /// beside it.
    private func files(of entry: HistoryEntry) -> [String] {
        (entry.audioFileName.map(SoundPacking.names(for:)) ?? [])
            + [wordsURL(besideAudio: entry.audioFileName)?.lastPathComponent].compactMap { $0 }
    }

    private func layAside(_ entry: HistoryEntry) {
        try? fileManager.createDirectory(at: deletedURL, withIntermediateDirectories: true)
        for name in files(of: entry) {
            try? fileManager.moveItem(at: directory.appending(path: name), to: deletedURL.appending(path: name))
        }
    }

    private func layAsideExtra(from lookup: () throws -> [URL]) throws -> [LaidAsideFile] {
        var staged: [LaidAsideFile] = []
        var seen: Set<String> = []
        for attempt in 0..<2 {
            let candidates: [URL]
            do {
                candidates = try lookup().filter { seen.insert($0.standardizedFileURL.path).inserted }
            } catch {
                restoreExtra(staged)
                throw error
            }
            if candidates.isEmpty { break }
            do {
                try fileManager.createDirectory(at: deletedURL, withIntermediateDirectories: true)
            } catch {
                restoreExtra(staged)
                throw error
            }
            var vanished = false
            for original in candidates {
                guard fileManager.fileExists(atPath: original.path) else {
                    vanished = true
                    continue
                }
                let destination = deletedURL.appending(
                    path: "recovery-\(UUID().uuidString)-\(original.lastPathComponent)",
                    directoryHint: .notDirectory
                )
                do {
                    try fileManager.moveItem(at: original, to: destination)
                    staged.append(LaidAsideFile(original: original, staged: destination))
                } catch {
                    if !fileManager.fileExists(atPath: original.path) {
                        // Recovery maintenance may have moved the file mid-delete; rescan once.
                        vanished = true
                        continue
                    }
                    restoreExtra(staged)
                    throw error
                }
            }
            if !vanished || attempt == 1 { break }
        }
        return staged
    }

    private func restoreExtra(_ files: [LaidAsideFile]) {
        for file in files where fileManager.fileExists(atPath: file.staged.path) {
            try? fileManager.createDirectory(
                at: file.original.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? fileManager.moveItem(at: file.staged, to: file.original)
        }
        if (try? fileManager.contentsOfDirectory(atPath: deletedURL.path).isEmpty) == true {
            try? fileManager.removeItem(at: deletedURL)
        }
    }

    /// Takes deleted with `canComeBack` stand in the list again, each at its
    /// place by date.
    public func putBack(_ gone: [HistoryEntry], extraFiles: [LaidAsideFile] = []) throws -> [HistoryEntry] {
        var entries = try loadToChange()
        let known = Set(entries.map(\.id))
        let back = gone.filter { !known.contains($0.id) }
        for take in back {
            entries.insert(take, at: entries.firstIndex { $0.date < take.date } ?? entries.endIndex)
        }
        // The files first: a list that names a sound which is not there yet
        // would show a take without its voice.
        for name in back.flatMap(files) {
            try? fileManager.moveItem(at: deletedURL.appending(path: name), to: directory.appending(path: name))
        }
        var restored: [LaidAsideFile] = []
        for file in extraFiles where fileManager.fileExists(atPath: file.staged.path) {
            try? fileManager.createDirectory(
                at: file.original.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            if (try? fileManager.moveItem(at: file.staged, to: file.original)) != nil {
                restored.append(file)
            }
        }
        do {
            try write(entries)
        } catch {
            back.forEach(layAside)
            for file in restored where fileManager.fileExists(atPath: file.original.path) {
                try? fileManager.createDirectory(at: deletedURL, withIntermediateDirectories: true)
                try? fileManager.moveItem(at: file.original, to: file.staged)
            }
            throw error
        }
        return entries
    }

    /// Nothing that was deleted can come back after this.
    public func forgetDeleted() {
        try? fileManager.removeItem(at: deletedURL)
    }

    /// The takes that were in the list before and are not in it now.
    static func gone(from before: [HistoryEntry], to now: [HistoryEntry]) -> [HistoryEntry.ID] {
        let here = Set(now.map(\.id))
        return before.lazy.map(\.id).filter { !here.contains($0) }
    }

    /// Whether something of the person's is here besides the list: a damaged
    /// list set aside, or words and sound no list names.
    var holdsMoreThanItsList: Bool {
        do {
            let names = try fileManager.contentsOfDirectory(atPath: directory.path)
            if names.contains(deletedURL.lastPathComponent),
               try !fileManager.contentsOfDirectory(atPath: deletedURL.path).isEmpty { return true }
            return names.contains {
                $0.hasPrefix(Self.asidePrefix) || $0.hasSuffix(Self.wordsSuffix)
                    || Self.isSound($0) || $0.hasSuffix(SoundPacking.draftSuffix)
            }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return false }
        catch { return true }
    }

    /// Remove every entry and its audio.
    public func deleteAll() throws {
        guard fileManager.fileExists(atPath: directory.path) else { return }
        let entries = load()
        // The list first and never quietly: one that stayed behind would bring
        // every word back at the next launch.
        for name in try fileManager.contentsOfDirectory(atPath: directory.path)
        where name == indexURL.lastPathComponent || name.hasPrefix(Self.asidePrefix) {
            try fileManager.removeItem(at: directory.appending(path: name, directoryHint: .notDirectory))
        }
        for entry in entries { removeAudio(of: entry) }
        forgetDeleted()
        // Words and sound no list names any more are the person's all the same.
        for name in (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
        where name.hasSuffix(Self.wordsSuffix) || Self.isSound(name) || name.hasSuffix(SoundPacking.draftSuffix) {
            try? fileManager.removeItem(at: directory.appending(path: name, directoryHint: .notDirectory))
        }
        if holdsMoreThanItsList { throw CocoaError(.fileWriteUnknown) }
    }

    /// The files "Delete all" means at this moment, the list first.
    func everyFile() -> [URL] {
        let names = ((try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []).filter {
            $0.hasPrefix(Self.asidePrefix) || $0.hasSuffix(Self.wordsSuffix)
                || Self.isSound($0) || $0.hasSuffix(SoundPacking.draftSuffix)
        }
        let laidAside = (try? fileManager.contentsOfDirectory(atPath: deletedURL.path)) ?? []
        return [indexURL] + names.map { directory.appending(path: $0, directoryHint: .notDirectory) }
            + laidAside.map { deletedURL.appending(path: $0, directoryHint: .notDirectory) }
    }

    /// Only once the list is written without them: until then the list still
    /// names their sound.
    private func removeAudio(of entries: [HistoryEntry], except kept: [HistoryEntry]) {
        let keptIDs = Set(kept.map(\.id))
        for entry in entries where !keptIDs.contains(entry.id) { removeAudio(of: entry) }
    }

    private func removeAudio(of entry: HistoryEntry) {
        guard let name = entry.audioFileName else { return }
        removeAudio(named: name)
    }

    /// A take's sound, packed or not, and the word times beside it.
    private func removeAudio(named name: String) {
        if let words = wordsURL(besideAudio: name) { try? fileManager.removeItem(at: words) }
        for name in SoundPacking.names(for: name) { removeFile(name) }
    }

    private func removeFile(_ name: String) {
        try? fileManager.removeItem(at: directory.appending(path: name, directoryHint: .notDirectory))
    }

    private static func isSound(_ name: String) -> Bool {
        name.hasSuffix(".wav") || name.hasSuffix(SoundPacking.suffix)
    }

    // MARK: - Less space for the same sound

    /// The sounds that wait to be packed: of dictations to which nobody has
    /// added anything since `cutoff`.
    static func unpacked(in entries: [HistoryEntry], before cutoff: Date) -> [String] {
        entries.filter { $0.agesFrom < cutoff }.compactMap(\.audioFileName).filter { $0.hasSuffix(".wav") }
    }

    /// Writes the packed form beside each of these sounds, and returns those
    /// where it is the very same sound. The list still names the old files.
    ///
    /// Slow, so never on the main actor. `adopt` is the part that is not.
    func pack(_ names: [String]) -> Set<String> {
        Set(names.filter { name in
            let sound = directory.appending(path: name, directoryHint: .notDirectory)
            return (try? SoundPacking.pack(sound, to: directory.appending(path: SoundPacking.name(for: name)))) != nil
        })
    }

    /// The list names the packed sounds, and then the old files go. Whatever
    /// was deleted or continued meanwhile stays as the person left it.
    func adopt(packed names: Set<String>) throws -> [HistoryEntry] {
        let before = try loadToChange()
        var entries = before
        for index in entries.indices {
            guard let name = entries[index].audioFileName, names.contains(name) else { continue }
            entries[index].audioFileName = SoundPacking.name(for: name)
        }
        func clear(besides list: [HistoryEntry]) {
            let named = Set(list.compactMap(\.audioFileName))
            for name in names.flatMap({ [$0, SoundPacking.name(for: $0)] }) where !named.contains(name) { removeFile(name) }
        }
        do {
            if entries != before { try write(entries) }
        } catch {
            clear(besides: before)
            throw error
        }
        clear(besides: entries)
        return entries
    }

    /// The old files that still lie beside the packed ones the list names,
    /// and which of the two to believe. Slow, like `pack`.
    func packingLeftovers(in entries: [HistoryEntry]) -> [String: SoundPacking.Leftover] {
        var found: [String: SoundPacking.Leftover] = [:]
        for packed in entries.compactMap(\.audioFileName) where packed.hasSuffix(SoundPacking.suffix) {
            for name in SoundPacking.names(for: packed).dropFirst() {
                let sound = directory.appending(path: name, directoryHint: .notDirectory)
                guard fileManager.fileExists(atPath: sound.path) else { continue }
                found[name] = SoundPacking.leftover(
                    sound, beside: directory.appending(path: packed, directoryHint: .notDirectory)
                )
            }
        }
        return found
    }

    /// Clears up what is left when Ramble ends in the middle of packing. An
    /// old file goes only when the packed one holds every sample of it. When
    /// that one is missing or damaged, the list names the old one again.
    func settle(_ leftovers: [String: SoundPacking.Leftover]) throws -> [HistoryEntry] {
        for name in (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
        where name.hasSuffix(SoundPacking.draftSuffix) { removeFile(name) }
        guard !leftovers.isEmpty else { return try loadToChange() }

        let before = try loadToChange()
        var entries = before
        for (name, leftover) in leftovers {
            let packed = SoundPacking.name(for: name)
            guard leftover == .needed, let index = entries.firstIndex(where: { $0.audioFileName == packed }) else { continue }
            entries[index].audioFileName = name
        }
        if entries != before { try write(entries) }
        let named = Set(entries.compactMap(\.audioFileName))
        for (name, leftover) in leftovers {
            if let gone = SoundPacking.surplus(name, leftover, named: named) { removeFile(gone) }
        }
        return entries
    }

    private func write(_ entries: [HistoryEntry]) throws {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        // Without spaces and an order that nobody reads: the whole list is
        // written after every dictation, and the next one waits for it.
        let encoder = JSONEncoder()
        // Deliberately the default date strategy, matching `load()`. An
        // encoder configured for ISO-8601 against a plain decoder writes a
        // history that reads back as empty — every entry silently lost at the
        // next launch, with no error anywhere.
        try encoder.encode(entries).write(to: indexURL, options: .atomic)
        lastSeen.remember(entries, in: FileStamp(indexURL))
    }
}

/// Two plain PCM recordings of one format, one after the other in a new file.
enum WAVJoin {
    enum Failure: Error { case notPlainPCM, differentFormats, tooLong }

    private static let headerBytes = 44
    /// Room between the parts, so the last word of one and the first of the
    /// next do not run into each other when the take is recognized again.
    private static let seamSeconds = 0.4

    /// Returns where the second part begins, in seconds.
    static func join(_ first: URL, _ second: URL, into destination: URL) throws -> Double {
        let a = try FileHandle(forReadingFrom: first), b = try FileHandle(forReadingFrom: second)
        defer { try? a.close(); try? b.close() }
        let headA = try header(of: a), headB = try header(of: b)
        guard headA.data[20..<36] == headB.data[20..<36] else { throw Failure.differentFormats }
        let bytesPerSecond = Int(number(headA.data, at: 28)), block = Int(headA.data[32])
        guard bytesPerSecond > 0, block > 0 else { throw Failure.notPlainPCM }
        let seam = Int(seamSeconds * Double(bytesPerSecond)) / block * block
        let total = headA.bytes + seam + headB.bytes
        guard total <= Int(UInt32.max) - headerBytes else { throw Failure.tooLong }

        var head = headA.data
        put(UInt32(total + headerBytes - 8), into: &head, at: 4)
        put(UInt32(total), into: &head, at: 40)
        guard FileManager.default.createFile(atPath: destination.path, contents: head) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let out = try FileHandle(forWritingTo: destination)
        defer { try? out.close() }
        try out.seekToEnd()
        try copy(headA.bytes, from: a, to: out)
        try out.write(contentsOf: Data(count: seam))
        try copy(headB.bytes, from: b, to: out)
        try out.synchronize()
        return Double(headA.bytes + seam) / Double(bytesPerSecond)
    }

    /// The header and how much sound really follows it: a file that was never
    /// closed properly can say less in its header than it holds.
    private static func header(of file: FileHandle) throws -> (data: Data, bytes: Int) {
        let size = Int(try file.seekToEnd())
        try file.seek(toOffset: 0)
        guard let data = try file.read(upToCount: headerBytes), data.count == headerBytes,
              data[0..<4] == Data("RIFF".utf8), data[8..<12] == Data("WAVE".utf8),
              data[36..<40] == Data("data".utf8), data[20] == 1, data[21] == 0
        else { throw Failure.notPlainPCM }
        let block = max(1, Int(data[32]))
        return (data, (size - headerBytes) / block * block)
    }

    private static func copy(_ count: Int, from input: FileHandle, to output: FileHandle) throws {
        var left = count
        while left > 0 {
            guard let part = try input.read(upToCount: min(left, 1 << 20)), !part.isEmpty else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try output.write(contentsOf: part)
            left -= part.count
        }
    }

    private static func number(_ data: Data, at offset: Int) -> UInt32 {
        (0..<4).reduce(0) { $0 | UInt32(data[offset + $1]) << (8 * $1) }
    }

    private static func put(_ value: UInt32, into data: inout Data, at offset: Int) {
        for i in 0..<4 { data[offset + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
    }
}
