import Foundation
import OpenRambleKit

/// Takes spoken into the dictation keyboard, waiting in the shared App Group
/// container until the app next opens and moves them into its own takes.
///
/// The keyboard writes a take's audio as it is heard, into `<id>.wav`, and
/// when the words are written it leaves a note beside it, `<id>.json`. A
/// recording without a note is one the keyboard could not finish: the app
/// writes it, like any take whose writing was interrupted. A note without a
/// recording came too late, and is removed. So what is said
/// into the keyboard is kept exactly as what is said into the app, and
/// nothing is lost when the keyboard is closed in the middle of a sentence.
/// The folder is out of iCloud Backup and readable after the first unlock.
enum KeyboardTakes {
    /// What the keyboard wrote down about a take.
    struct Note: Codable, Equatable, Sendable {
        let id: UUID
        let recordedAt: Date
        var duration: TimeInterval
        /// The words as the person got them. Empty when nothing was said.
        var text: String
        /// What the engine heard, word by word, with times.
        var heard: [TimedWord]
        /// Seconds from the end of the recording to the words.
        var writtenIn: TimeInterval?
        /// True once the words stand in a text field.
        var landed: Bool?
    }

    /// A take ready for the app: its recording, and its note if it has one.
    struct Waiting: Equatable, Sendable {
        let id: UUID
        let audio: URL
        let note: Note?
        /// When the recording was started.
        let recordedAt: Date
        /// When the recording file was last written (when recording stopped).
        let modifiedAt: Date
        let fileSize: Int64
    }

    /// Size and last-modified time of an unsettled keyboard recording seen when
    /// "Delete all" ran, so later scans tell a genuinely open recording from
    /// one whose recording had already stopped before deletion.
    struct AudioMark: Codable, Equatable, Sendable {
        let modifiedAt: TimeInterval
        let size: Int64

        init(modifiedAt: Date, size: Int64) {
            self.modifiedAt = modifiedAt.timeIntervalSinceReferenceDate
            self.size = size
        }

        func grew(modifiedAt newerModifiedAt: Date, size newerSize: Int64) -> Bool {
            newerSize > size || newerModifiedAt.timeIntervalSinceReferenceDate > modifiedAt
        }
    }

    static let folderName = "KeyboardTakes"
    /// A recording nothing has been added to for this long is over. One that
    /// is still being spoken grows several times a second.
    static let settled: TimeInterval = 5

    /// The keyboard inbox folder if it already exists on disk (never creates it).
    static func existingFolder(container: URL? = nil) -> URL? {
        guard let root = container ?? FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: SharedImports.appGroupIdentifier
        ) else { return nil }
        let folder = root.appending(path: folderName, directoryHint: .isDirectory)
        return FileManager.default.fileExists(atPath: folder.path) ? folder : nil
    }

    static func folder(container: URL? = nil) -> URL? {
        guard let root = container ?? FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: SharedImports.appGroupIdentifier
        ) else { return nil }
        var folder = root.appending(path: folderName, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [
            .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication,
        ])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        return folder
    }

    static func audioURL(for id: UUID, in folder: URL) -> URL {
        folder.appending(path: "\(id.uuidString).wav")
    }

    private static func noteURL(for id: UUID, in folder: URL) -> URL {
        folder.appending(path: "\(id.uuidString).json")
    }

    static func save(_ note: Note, in folder: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(note).write(
            to: noteURL(for: note.id, in: folder),
            options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
    }

    private static func note(for id: UUID, in folder: URL) -> Note? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return FileManager.default.contents(atPath: noteURL(for: id, in: folder).path)
            .flatMap { try? decoder.decode(Note.self, from: $0) }
    }

    /// Notes that the words were put in. A note that is gone stays gone: the
    /// app has the take.
    static func markLanded(_ id: UUID, in folder: URL) {
        guard var note = note(for: id, in: folder) else { return }
        note.landed = true
        try? save(note, in: folder)
    }

    /// Every take that is over, oldest first: one with a note, or one whose
    /// recording has lain untouched for `settled`.
    static func waiting(in folder: URL, now: Date = .now) -> [Waiting] {
        let manager = FileManager.default
        let keys: [URLResourceKey] = [.creationDateKey, .contentModificationDateKey, .fileSizeKey]
        let files = (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
        return files.compactMap { audio -> Waiting? in
            guard audio.pathExtension == "wav",
                  let id = UUID(uuidString: audio.deletingPathExtension().lastPathComponent) else { return nil }
            let values = try? audio.resourceValues(forKeys: Set(keys))
            let note = note(for: id, in: folder)
            let touched = values?.contentModificationDate ?? .distantPast
            let size = Int64(values?.fileSize ?? 0)
            guard note != nil || now.timeIntervalSince(touched) >= settled else { return nil }
            return Waiting(
                id: id, audio: audio, note: note,
                recordedAt: note?.recordedAt ?? values?.creationDate ?? touched,
                modifiedAt: touched,
                fileSize: size
            )
        }
        .sorted { $0.recordedAt < $1.recordedAt }
    }

    /// Where the notes of the takes that are here would be, oldest first, for
    /// `RecentRow`. Nothing is read: a recording's file is made when the take
    /// starts, so the dates of the files put the takes in order.
    static func notes(in folder: URL) -> [URL] {
        let key = URLResourceKey.creationDateKey
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [key])) ?? []
        return files
            .filter { $0.pathExtension == "wav" }
            .map { audio -> (started: Date, note: URL) in
                let started = (try? audio.resourceValues(forKeys: [key]))?.creationDate ?? .distantPast
                return (started, audio.deletingPathExtension().appendingPathExtension("json"))
            }
            .sorted { $0.started < $1.started }
            .map(\.note)
    }

    static func hasUnfinishedAudio(in folder: URL) -> Bool {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return files.contains { $0.hasSuffix(".wav") }
    }

    /// Removes notes whose recording has gone. The keyboard can be put to
    /// sleep in the middle of writing a take, and wake to finish its note
    /// after the app took the recording and wrote the take itself.
    static func removeLateNotes(in folder: URL) {
        let manager = FileManager.default
        let files = (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for note in files where note.pathExtension == "json" {
            let audio = note.deletingPathExtension().appendingPathExtension("wav")
            if !manager.fileExists(atPath: audio.path) { try? manager.removeItem(at: note) }
        }
    }

    /// Removes what is left of a take once the app has it, or it is thrown away.
    static func remove(_ id: UUID, in folder: URL) {
        try? FileManager.default.removeItem(at: audioURL(for: id, in: folder))
        try? FileManager.default.removeItem(at: noteURL(for: id, in: folder))
    }

    /// True when the inbox holds any file not already marked for deletion, or
    /// when the folder cannot be read.
    static func hasPending(in folder: URL, ignoring ignored: Set<UUID> = []) -> Bool {
        let manager = FileManager.default
        guard manager.fileExists(atPath: folder.path) else { return false }
        guard let files = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else {
            return true
        }
        for file in files {
            if file.pathExtension == "wav",
               let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
               ignored.contains(id) {
                continue
            }
            return true
        }
        return false
    }

    /// Deletes every completed or settled take and every note in `folder`.
    /// Recent `.wav` files without a note may still be recording in the
    /// keyboard extension; returns their size and modification time so later
    /// scans delete any whose recording had already stopped before deletion.
    static func deleteAll(in folder: URL, now: Date = .now) throws -> [UUID: AudioMark] {
        let manager = FileManager.default
        guard manager.fileExists(atPath: folder.path) else { return [:] }
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        let files = try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)
        let notedIDs = Set(files.compactMap { file -> UUID? in
            guard file.pathExtension == "json" else { return nil }
            return UUID(uuidString: file.deletingPathExtension().lastPathComponent)
        })
        var unsettled: [UUID: AudioMark] = [:]
        var failure: (any Error)?
        for file in files {
            if file.pathExtension == "wav",
               let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
               !notedIDs.contains(id) {
                let values = try? file.resourceValues(forKeys: Set(keys))
                let touched = values?.contentModificationDate ?? .distantPast
                let size = Int64(values?.fileSize ?? 0)
                if now.timeIntervalSince(touched) < settled {
                    unsettled[id] = AudioMark(modifiedAt: touched, size: size)
                    continue
                }
            }
            do {
                try manager.removeItem(at: file)
            } catch {
                if failure == nil { failure = error }
            }
        }
        if let failure { throw failure }
        return unsettled
    }
}

/// The recent takes over the keys, newest first: those spoken here that the
/// app has not filed yet, then the last ones it has.
///
/// Whoever dictates only into the keyboard leaves thousands here, and their
/// notes hold the time of every word. So the notes are read a page at a time,
/// when the row comes to them.
struct RecentRow {
    /// More than a phone's width holds, even of takes that say only "OK".
    static let page = 12

    /// The notes not read yet, oldest first.
    private(set) var notes: [URL] = []
    /// What the app has filed. It comes after the last of the notes.
    private(set) var filed: [KeyboardBridge.RecentTake] = []

    /// The next takes that have words. Empty when there are no more.
    mutating func next() -> [KeyboardBridge.RecentTake] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var takes: [KeyboardBridge.RecentTake] = []
        while takes.count < Self.page, let note = notes.popLast() {
            // A note says what a chip needs under the same names. The words'
            // times are left where they are.
            guard let data = FileManager.default.contents(atPath: note.path),
                  let take = try? decoder.decode(KeyboardBridge.RecentTake.self, from: data),
                  !take.text.isEmpty else { continue }
            takes.append(take)
        }
        if notes.isEmpty {
            takes += filed
            filed = []
        }
        return takes
    }
}
