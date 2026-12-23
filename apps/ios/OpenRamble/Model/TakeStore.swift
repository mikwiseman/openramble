import DictationCore
import Foundation
import Observation

/// Every take, on this iPhone only.
///
/// One small JSON index, plus one audio file and one file of word times per
/// take, in Application Support. The folder is excluded from iCloud Backup, and
/// its files are readable after the first unlock, so a take recorded on the
/// Lock Screen can be written while the iPhone stays locked. Takes stay until
/// the person deletes them; README's privacy section says so.
@MainActor
@Observable
final class TakeStore {
    private(set) var takes: [Take] = []
    /// Told after every change to `takes`, whoever made it.
    @ObservationIgnored var onChange: (() -> Void)?
    /// The last failure to save, shown to the person rather than swallowed.
    private(set) var saveFailure: String?
    /// The list is on the disk and could not be read: the app was started
    /// before the person unlocked the iPhone for the first time.
    private(set) var isUnread = false
    /// Dictations whose sound was found after the list was damaged. They are
    /// written again, and take no part in what the person is doing now.
    private(set) var found: Set<Take.ID> = []

    private static let asidePrefix = "takes-unreadable-"

    let root: URL
    private let indexURL: URL
    let audioFolder: URL
    /// When each word of each take was spoken: one file a take, read only
    /// when the take is played, so a long take does not weigh on the index.
    let timesFolder: URL

    init(root: URL) {
        self.root = root
        indexURL = root.appending(path: "takes.json")
        audioFolder = root.appending(path: "audio", directoryHint: .isDirectory)
        timesFolder = root.appending(path: "times", directoryHint: .isDirectory)
        prepareFolders()
        load()
    }

    /// The store the app uses: Application Support/Takes.
    static func standard() -> TakeStore {
        let support = (try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )) ?? URL.temporaryDirectory
        return TakeStore(root: support.appending(path: "Takes", directoryHint: .isDirectory))
    }

    // MARK: - Reading

    func take(_ id: Take.ID) -> Take? {
        takes.first { $0.id == id }
    }

    func audioURL(for take: Take) -> URL? {
        guard let name = take.audioFileName else { return nil }
        let url = audioFolder.appending(path: name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func pendingAudioURL(for take: Take) -> URL? {
        guard let name = take.pendingContinuation?.audioFileName else { return nil }
        let url = audioFolder.appending(path: name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// The words the engine heard in a take, with their times. Empty for a
    /// take written before times were kept, or by an engine that gives none.
    func times(for id: Take.ID) -> [TimedWord] {
        guard let data = FileManager.default.contents(atPath: timesURL(for: id).path) else { return [] }
        return (try? JSONDecoder().decode([TimedWord].self, from: data)) ?? []
    }

    /// The newest take that has words: what "Copy last take" copies.
    var latestWritten: Take? {
        takes.last { $0.hasWords && $0.voiceLockSuppressed != true }
    }

    /// Takes whose writing never finished: recorded, then the app was closed
    /// or the system ended it before the words arrived, or a continuation that
    /// still has an unmerged segment on disk.
    var unfinished: [Take] {
        takes.filter { $0.state == .writing || $0.pendingContinuation != nil }
    }

    /// Where a new take's audio goes.
    func newAudioURL(for id: Take.ID, extension ext: String = "wav") -> URL {
        audioFolder.appending(path: "\(id.uuidString).\(ext)")
    }

    /// Reads a list again that was locked away when the app was started. What
    /// was recorded meanwhile joins it. True when the list has now been read.
    @discardableResult
    func readAgain() -> Bool {
        guard isUnread else { return false }
        save()
        return !isUnread
    }

    // MARK: - Writing

    func insert(_ take: Take) {
        takes.append(take)
        takes.sort { $0.recordedAt < $1.recordedAt }
        save()
    }

    func update(_ take: Take) {
        guard let index = takes.firstIndex(where: { $0.id == take.id }) else { return }
        takes[index] = Self.withoutOldShape(take, was: takes[index])
        save()
    }

    /// Several at once.
    func insert(_ more: [Take]) { for take in more { insert(take) } }
    func update(_ changed: [Take]) { for take in changed { update(take) } }
    func delete(_ ids: Set<Take.ID>) { for id in ids { delete(id) } }

    /// A shape is made of the words as they were then. When the words change
    /// it goes, unless a new one came with them: the page and Copy would show
    /// the old text and hide the new.
    private static func withoutOldShape(_ take: Take, was before: Take) -> Take {
        guard take.text != before.text, take.shapedText == before.shapedText else { return take }
        var take = take
        take.shapedText = nil
        take.shapeRecipeID = nil
        return take
    }

    /// Publish the merged take only when its index entry is durable.
    ///
    /// `part` is an addition that became a recording of its own. Both change
    /// in one save, so the addition's sound always belongs to one of them.
    func commitContinuation(_ take: Take, separating part: Take? = nil) throws {
        if isUnread { load() }
        guard let index = takes.firstIndex(where: { $0.id == take.id }) else { throw CocoaError(.fileNoSuchFile) }
        var updated = takes
        updated[index] = Self.withoutOldShape(take, was: takes[index])
        if let part {
            updated.append(part)
            updated.sort { $0.recordedAt < $1.recordedAt }
        }
        try persist(updated)
        takes = updated
        onChange?()
    }

    func delete(_ id: Take.ID) {
        guard let index = takes.firstIndex(where: { $0.id == id }) else { return }
        let take = takes.remove(at: index)
        removeFiles(for: take)
        save()
        ListSetAside.forget(id: id, audio: take.audioFileName, in: root, prefix: Self.asidePrefix)
    }

    /// Nothing a person said is here, not even what no list names.
    var isEmpty: Bool {
        takes.isEmpty && names(in: audioFolder).isEmpty && names(in: timesFolder).isEmpty
            && !names(in: root).contains { $0.hasPrefix(Self.asidePrefix) }
    }

    /// Removes every take and every sound and time from this device, also
    /// those no list names any more: they are the person's all the same.
    func deleteAll() {
        if isUnread { load() }
        for folder in [audioFolder, timesFolder] {
            for name in names(in: folder) { try? FileManager.default.removeItem(at: folder.appending(path: name)) }
        }
        removeAside()
        takes = []
        save()
    }

    /// A damaged list that was set aside holds words too. Its copy keeps the
    /// time of the last one.
    func removeAside(olderThan cutoff: Date = .distantFuture) {
        for name in names(in: root) where name.hasPrefix(Self.asidePrefix) {
            let copy = root.appending(path: name)
            let written = (try? FileManager.default.attributesOfItem(atPath: copy.path))?[.modificationDate] as? Date
            if let written, written < cutoff { try? FileManager.default.removeItem(at: copy) }
        }
    }

    /// Removes completed takes older than `maxAge` relative to `now`, and says
    /// which ones they were. One with an addition that is not written yet is
    /// not completed: the addition may be a minute old.
    @discardableResult
    func prune(olderThan maxAge: TimeInterval, now: Date = .now) -> Set<Take.ID> {
        let cutoff = now.addingTimeInterval(-maxAge)
        removeAside(olderThan: cutoff)
        let expired = takes.filter {
            $0.state != .writing && $0.pendingContinuation == nil && $0.agesFrom < cutoff
        }
        guard !expired.isEmpty else { return [] }
        let expiredIDs = Set(expired.map(\.id))
        for take in expired { removeFiles(for: take) }
        takes.removeAll { expiredIDs.contains($0.id) }
        save()
        return expiredIDs
    }

    private func removeFiles(for take: Take) {
        if let name = take.audioFileName {
            try? FileManager.default.removeItem(at: audioFolder.appending(path: name))
        }
        if let pending = take.pendingContinuation?.audioFileName {
            try? FileManager.default.removeItem(at: audioFolder.appending(path: pending))
        }
        try? FileManager.default.removeItem(at: timesURL(for: take.id))
    }

    /// Keeps when each word of a take was spoken, replacing what was kept.
    func setTimes(_ words: [TimedWord], for id: Take.ID) {
        let url = timesURL(for: id)
        guard !words.isEmpty, let data = try? JSONEncoder().encode(words) else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        // Playback works without them, so a failure here costs the take nothing.
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func timesURL(for id: Take.ID) -> URL {
        timesFolder.appending(path: "\(id.uuidString).json")
    }

    // MARK: - Disk

    private func names(in folder: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    }

    private func prepareFolders() {
        let manager = FileManager.default
        for folder in [audioFolder, timesFolder] {
            try? manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [
                .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication,
            ])
        }
        // Excluded from iCloud Backup: nothing the person says leaves the iPhone.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var folder = root
        try? folder.setResourceValues(values)
    }

    private func load() {
        isUnread = FileManager.default.fileExists(atPath: indexURL.path)
        guard isUnread, let data = FileManager.default.contents(atPath: indexURL.path) else { return }
        isUnread = false
        do {
            join(try JSONDecoder.takes.decode([Take].self, from: data))
        } catch {
            // A copy of an index that cannot be read is set aside before
            // anything is written over it.
            // What can still be read in it stays, and every sound it no longer
            // names is written again.
            let aside = root.appending(path: "\(Self.asidePrefix)\(Int(Date.now.timeIntervalSince1970)).json")
            isUnread = (try? FileManager.default.copyItem(at: indexURL, to: aside)) == nil
            if !isUnread {
                join((try? JSONDecoder.takes.decode([Readable].self, from: data))?.compactMap(\.take) ?? [])
                let sounds = unnamedSounds()
                found.formUnion(sounds.map(\.id))
                join(sounds)
                try? persist(takes)
            }
            saveFailure = String(localized: "The list of dictations could not be read and was set aside.")
        }
    }

    private func join(_ listed: [Take]) {
        let here = Set(takes.map(\.id))
        takes = (takes + listed.filter { !here.contains($0.id) }).sorted { $0.recordedAt < $1.recordedAt }
    }

    /// One take of a damaged list, if that one can be read.
    private struct Readable: Decodable {
        let take: Take?
        init(from decoder: any Decoder) throws { take = try? Take(from: decoder) }
    }

    /// The sounds no take in the list names. Every file name ends in an
    /// identifier: the take's, or that of the addition or of the joined sound.
    private func unnamedSounds() -> [Take] {
        let named = Set(takes.flatMap { [$0.audioFileName, $0.pendingContinuation?.audioFileName] }.compactMap { $0 })
        return names(in: audioFolder).filter { !named.contains($0) }.compactMap { name in
            let file = audioFolder.appending(path: name)
            guard let id = UUID(uuidString: String(file.deletingPathExtension().lastPathComponent.suffix(36))) else { return nil }
            let made = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.creationDate] as? Date
            return Take(
                id: id, recordedAt: made ?? .now, duration: 0, audioFileName: name,
                // A dictation from the watch is AAC, and Voice Lock counts for it.
                source: ["wav", "aac"].contains(file.pathExtension) ? .microphone : .file
            )
        }
    }

    private func persist(_ updated: [Take]) throws {
        // A list that could not be read is not an empty one: never write over it.
        guard !isUnread else { throw CocoaError(.fileReadNoPermission) }
        for _ in updated { Drawn.note("take encoded") }
        let data = try JSONEncoder.takes.encode(updated)
        try data.write(to: indexURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        saveFailure = nil
    }

    private func save() {
        if isUnread { load() }
        do {
            try persist(takes)
        } catch {
            saveFailure = String(localized: "Your dictations could not be saved: \(error.localizedDescription)")
        }
        onChange?()
    }
}

extension JSONEncoder {
    static var takes: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

extension JSONDecoder {
    static var takes: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
