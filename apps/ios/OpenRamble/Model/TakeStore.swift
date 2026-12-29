import DictationCore
import Foundation
import LocalASR
import Observation
import os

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
    var takes: [Take] { list.takes }
    private var list = SavedTakes()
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

    /// Sounds that cannot be packed. They are not tried again before the next launch.
    @ObservationIgnored private var soundsLeftAlone: Set<String> = []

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
        list.take(id)
    }

    func audioURL(for take: Take) -> URL? {
        guard let name = take.audioFileName else { return nil }
        // The second name for a take from before its sound was packed, or for
        // one whose packed sound is gone while the plain one is here.
        for name in SoundPacking.names(for: name) {
            let url = audioFolder.appending(path: name)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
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

    func insert(_ take: Take) { insert([take]) }

    /// Several at once are one save, here and below.
    func insert(_ more: [Take]) {
        guard !more.isEmpty else { return }
        list.insert(more)
        save()
    }

    func update(_ take: Take) { update([take]) }

    func update(_ changed: [Take]) {
        // After a failure the same take again is a reason to save.
        let isSaved = saveFailure == nil && !isUnread
        var isChanged = false
        for take in changed {
            guard let before = list.take(take.id) else { continue }
            let take = Self.withoutOldShape(take, was: before)
            if isSaved, list.holds(take) { continue }
            list.replace(take)
            isChanged = true
        }
        if isChanged { save() }
    }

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
        guard let before = list.take(take.id) else { throw CocoaError(.fileNoSuchFile) }
        var updated = list
        updated.replace(Self.withoutOldShape(take, was: before))
        if let part { updated.insert([part]) }
        try persist(updated)
        list = updated
        onChange?()
    }

    func delete(_ id: Take.ID) { delete([id]) }

    func delete(_ ids: Set<Take.ID>) {
        let gone = ids.compactMap { list.take($0) }
        guard !gone.isEmpty else { return }
        for take in gone { removeFiles(for: take) }
        list.remove(ids)
        save()
        guard names(in: root).contains(where: { $0.hasPrefix(Self.asidePrefix) }) else { return }
        for take in gone {
            ListSetAside.forget(id: take.id, audio: take.audioFileName, in: root, prefix: Self.asidePrefix)
        }
    }

    /// Nothing a person said is here, not even what no list names.
    /// Never reports empty for a folder it could not read.
    var isEmpty: Bool { isEmpty(except: nil) }

    func isEmpty(except kept: Take.ID?) -> Bool {
        if takes.contains(where: { $0.id != kept }) { return false }
        let stay = kept.flatMap { list.take($0) }
        let keptSounds = Set(
            [stay?.audioFileName, stay?.pendingContinuation?.audioFileName]
                .compactMap { $0 }
                .flatMap(SoundPacking.names(for:))
        )
        let keptTime = stay.map { "\($0.id.uuidString).json" }
        guard let audio = contentsIfExists(of: audioFolder),
              !audio.contains(where: { !keptSounds.contains($0) }),
              let times = contentsIfExists(of: timesFolder),
              !times.contains(where: { $0 != keptTime }),
              let rootNames = contentsIfExists(of: root),
              !rootNames.contains(where: { $0.hasPrefix(Self.asidePrefix) })
        else { return false }
        return true
    }

    /// Removes every take and every sound and time from this device, also
    /// those no list names any more: they are the person's all the same.
    /// `kept` is an open recording still being spoken, which stays untouched.
    /// `protectedSounds` are files still needed by an in-flight delivery when
    /// moving them to temporary storage failed; the delivery removes them.
    /// Returns `false` if any folder could not be read or any file stayed.
    @discardableResult
    func deleteAll(except kept: Take.ID? = nil, keepingSounds protectedSounds: Set<String> = []) -> Bool {
        if isUnread { load() }
        let stay = kept.flatMap { list.take($0) }
        let keptSounds = Set(
            [stay?.audioFileName, stay?.pendingContinuation?.audioFileName]
                .compactMap { $0 }
                .flatMap(SoundPacking.names(for:))
        ).union(protectedSounds)
        let keptTime = stay.map { "\($0.id.uuidString).json" }
        var failure: (any Error)?
        do {
            try removeEntries(in: audioFolder, keeping: keptSounds)
        } catch {
            if failure == nil { failure = error }
        }
        do {
            try removeEntries(in: timesFolder, keeping: keptTime.map { [$0] } ?? [])
        } catch {
            if failure == nil { failure = error }
        }
        do {
            try removeAsideThrowing()
        } catch {
            if failure == nil { failure = error }
        }
        list = SavedTakes()
        if let stay { list.insert([stay]) }
        save()
        if failure != nil {
            if saveFailure == nil {
                saveFailure = L10n.tr("Couldn’t delete your dictations.")
            }
            return false
        }
        return saveFailure == nil
    }

    /// A damaged list that was set aside holds words too. Its copy keeps the
    /// time of the last one.
    func removeAside(olderThan cutoff: Date = .distantFuture) {
        try? removeAsideThrowing(olderThan: cutoff)
    }

    private func contentsIfExists(of folder: URL) -> [String]? {
        let manager = FileManager.default
        guard manager.fileExists(atPath: folder.path) else { return [] }
        return try? manager.contentsOfDirectory(atPath: folder.path)
    }

    private func removeEntries(in folder: URL, keeping kept: Set<String>) throws {
        let manager = FileManager.default
        guard manager.fileExists(atPath: folder.path) else { return }
        let entries = try manager.contentsOfDirectory(atPath: folder.path)
        var failure: (any Error)?
        for name in entries where !kept.contains(name) {
            do {
                try manager.removeItem(at: folder.appending(path: name))
            } catch {
                if failure == nil { failure = error }
            }
        }
        if let failure { throw failure }
    }

    private func removeAsideThrowing(olderThan cutoff: Date = .distantFuture) throws {
        let manager = FileManager.default
        guard manager.fileExists(atPath: root.path) else { return }
        let entries = try manager.contentsOfDirectory(atPath: root.path)
        var failure: (any Error)?
        for name in entries where name.hasPrefix(Self.asidePrefix) {
            let copy = root.appending(path: name)
            let written = (try? manager.attributesOfItem(atPath: copy.path))?[.modificationDate] as? Date
            if cutoff == .distantFuture || (written.map { $0 < cutoff } ?? false) {
                do {
                    try manager.removeItem(at: copy)
                } catch {
                    if failure == nil { failure = error }
                }
            }
        }
        if let failure { throw failure }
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
        list.removeEvery(expiredIDs)
        save()
        return expiredIDs
    }

    private func removeFiles(for take: Take) {
        if let name = take.audioFileName {
            for name in SoundPacking.names(for: name) { removeSound(name) }
        }
        if let pending = take.pendingContinuation?.audioFileName {
            try? FileManager.default.removeItem(at: audioFolder.appending(path: pending))
        }
        try? FileManager.default.removeItem(at: timesURL(for: take.id))
    }

    private func removeSound(_ name: String) {
        try? FileManager.default.removeItem(at: audioFolder.appending(path: name))
    }

    // MARK: - Less space for the same sound

    /// Every dictation stays, so from the day after its sound is stored in
    /// less than half the space, sample for sample the same. The old file goes
    /// once the list names the new one. It ends early when `mayGoOn` says so.
    func packSounds(now: Date = .now, while mayGoOn: () -> Bool = { true }) async {
        await settleLeftovers()
        let cutoff = now.addingTimeInterval(-86_400)
        var waiting = takes.filter { Self.isAtRest($0) && $0.agesFrom < cutoff }.compactMap(\.audioFileName)
            .filter { $0.hasSuffix(".wav") && !soundsLeftAlone.contains($0) }
        let folder = audioFolder
        while !waiting.isEmpty, !Task.isCancelled, mayGoOn(), !isUnread {
            // The list is written once for each lot.
            let lot = Array(waiting.prefix(16))
            waiting.removeFirst(lot.count)
            let packed = await Task.detached(priority: .utility) {
                Set(lot.filter { name in
                    let file = folder.appending(path: SoundPacking.name(for: name))
                    guard (try? SoundPacking.pack(folder.appending(path: name), to: file)) != nil else { return false }
                    try? FileManager.default.setAttributes([
                        .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication,
                    ], ofItemAtPath: file.path)
                    return true
                })
            }.value
            soundsLeftAlone.formUnion(lot.filter { !packed.contains($0) })
            adopt(packed: packed)
        }
    }

    /// One that is being written again, or continued, keeps the file it has.
    private static func isAtRest(_ take: Take) -> Bool {
        take.state != .writing && take.pendingContinuation == nil
    }

    private func adopt(packed names: Set<String>) {
        update(takes.compactMap { take in
            guard let name = take.audioFileName, names.contains(name), Self.isAtRest(take) else { return nil }
            var take = take
            take.audioFileName = SoundPacking.name(for: name)
            return take
        })
        // A list that could not be saved still names the old files.
        guard saveFailure == nil else { return }
        let named = Set(takes.compactMap(\.audioFileName))
        for name in names.flatMap({ [$0, SoundPacking.name(for: $0)] }) where !named.contains(name) { removeSound(name) }
    }

    /// Clears up what is left when the app ends in the middle of packing. An
    /// old file goes only when the packed one holds every sample of it. When
    /// that one is missing or damaged, the list names the old one again.
    private func settleLeftovers() async {
        guard !isUnread, saveFailure == nil else { return }
        let here = Set(names(in: audioFolder)), folder = audioFolder
        for name in here where name.hasSuffix(SoundPacking.draftSuffix) { removeSound(name) }
        let plain = takes.compactMap(\.audioFileName).filter { $0.hasSuffix(SoundPacking.suffix) }
            .flatMap { SoundPacking.names(for: $0).dropFirst() }.filter(here.contains)
        guard !plain.isEmpty else { return }
        let leftovers = await Task.detached(priority: .utility) {
            Dictionary(plain.map { name in
                (name, SoundPacking.leftover(
                    folder.appending(path: name), beside: folder.appending(path: SoundPacking.name(for: name))
                ))
            }, uniquingKeysWith: { first, _ in first })
        }.value

        let again = Dictionary(leftovers.filter { $0.value == .needed }.keys.map { (SoundPacking.name(for: $0), $0) },
                               uniquingKeysWith: { first, _ in first })
        update(takes.compactMap { take in
            guard let name = take.audioFileName, let plain = again[name], Self.isAtRest(take) else { return nil }
            var take = take
            take.audioFileName = plain
            return take
        })
        guard saveFailure == nil else { return }
        let named = Set(takes.compactMap(\.audioFileName))
        for (name, leftover) in leftovers {
            if let gone = SoundPacking.surplus(name, leftover, named: named) { removeSound(gone) }
        }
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
        if let read = SavedTakes.read(data) { return list.join(read.takes, json: read.json) }
        do {
            list.join(try JSONDecoder.takes.decode([Take].self, from: data))
        } catch {
            // A copy of an index that cannot be read is set aside before
            // anything is written over it.
            // What can still be read in it stays, and every sound it no longer
            // names is written again.
            let aside = root.appending(path: "\(Self.asidePrefix)\(Int(Date.now.timeIntervalSince1970)).json")
            isUnread = (try? FileManager.default.copyItem(at: indexURL, to: aside)) == nil
            if !isUnread {
                list.join((try? JSONDecoder.takes.decode([Readable].self, from: data))?.compactMap(\.take) ?? [])
                let sounds = unnamedSounds()
                found.formUnion(sounds.map(\.id))
                list.join(sounds)
                try? persist(list)
            }
            saveFailure = String(localized: "The list of dictations could not be read and was set aside.")
        }
    }

    /// One take of a damaged list, if that one can be read.
    private struct Readable: Decodable {
        let take: Take?
        init(from decoder: any Decoder) throws { take = try? Take(from: decoder) }
    }

    /// The sounds no take in the list names. Every file name ends in an
    /// identifier: the take's, or that of the addition or of the joined sound.
    private func unnamedSounds() -> [Take] {
        var named = Set(takes.flatMap { [$0.audioFileName, $0.pendingContinuation?.audioFileName] }.compactMap { $0 }
            .map(SoundPacking.name(for:)))
        // One that is here in both forms is one dictation, and the plain file,
        // which comes first in this order, is what was recorded.
        return names(in: audioFolder).sorted(by: >).filter { named.insert(SoundPacking.name(for: $0)).inserted }.compactMap { name in
            let file = audioFolder.appending(path: name)
            guard let id = UUID(uuidString: String(file.deletingPathExtension().lastPathComponent.suffix(36))) else { return nil }
            let made = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.creationDate] as? Date
            return Take(
                id: id, recordedAt: made ?? .now, duration: 0, audioFileName: name,
                // A dictation from the watch is AAC, an older one is packed,
                // and Voice Lock counts for both.
                source: ["wav", "aac", "flac"].contains(file.pathExtension) ? .microphone : .file
            )
        }
    }

    private func persist(_ updated: SavedTakes) throws {
        // A list that could not be read is not an empty one: never write over it.
        guard !isUnread else { throw CocoaError(.fileReadNoPermission) }
        let data = try updated.file()
        try data.write(to: indexURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        saveFailure = nil
    }

    private func save() {
        if isUnread { load() }
        do {
            try persist(list)
        } catch {
            saveFailure = String(localized: "Your dictations could not be saved: \(error.localizedDescription)")
        }
        onChange?()
    }
}

/// The takes in memory, and each one's JSON as it is in the file.
///
/// Only a take that changed is encoded again. The others go back letter for
/// letter, with whatever a newer version wrote there. The takes, their JSON
/// and their places change together, and nothing outside can change one alone.
@MainActor
private struct SavedTakes {
    private(set) var takes: [Take] = []
    /// `nil` for a take that cannot be encoded.
    private var json: [Data?] = []
    /// Where each id is. A file can name one twice, and then the first counts.
    private var places: [Take.ID: Int] = [:]

    func take(_ id: Take.ID) -> Take? {
        places[id].map { takes[$0] }
    }

    /// Whether this take is here already, letter for letter: Swift calls texts
    /// equal that are written with different letters.
    func holds(_ take: Take) -> Bool {
        guard let place = places[take.id], takes[place] == take else { return false }
        return json[place] == Self.encode(take)
    }

    mutating func replace(_ take: Take) {
        guard let place = places[take.id] else { return }
        takes[place] = take
        json[place] = Self.encode(take)
    }

    mutating func insert(_ more: [Take]) {
        add(more, json: more.map { Self.encode($0) })
    }

    /// What was in the file joins what is here, which is newer.
    mutating func join(_ listed: [Take], json: [Data]? = nil) {
        let new = listed.indices.filter { places[listed[$0].id] == nil }
        add(new.map { listed[$0] }, json: new.map { json?[$0] ?? Self.encode(listed[$0]) })
    }

    /// The first take with each of these ids.
    mutating func remove(_ ids: Set<Take.ID>) {
        let gone = Set(ids.compactMap { places[$0] })
        keep(takes.indices.filter { !gone.contains($0) })
    }

    mutating func removeEvery(_ ids: Set<Take.ID>) {
        keep(takes.indices.filter { !ids.contains(takes[$0].id) })
    }

    /// Oldest first, and those of the same moment as they came.
    private mutating func add(_ more: [Take], json new: [Data?]) {
        let before = takes.count
        takes += more
        json += new
        if takes.indices.dropFirst().contains(where: { takes[$0].recordedAt < takes[$0 - 1].recordedAt }) {
            keep(takes.indices.sorted { takes[$0].recordedAt < takes[$1].recordedAt })
        } else {
            for place in before..<takes.count where places[takes[place].id] == nil { places[takes[place].id] = place }
        }
    }

    /// What was at these places, in this order, and nothing else.
    private mutating func keep(_ order: [Int]) {
        takes = order.map { takes[$0] }
        json = order.map { json[$0] }
        places = Dictionary(zip(takes.map(\.id), takes.indices), uniquingKeysWith: { first, _ in first })
    }

    // MARK: The file

    /// Byte for byte what encoding the whole array gives.
    func file() throws -> Data {
        var file = Data(capacity: json.reduce(2) { $0 + ($1?.count ?? 0) + 1 })
        file.append(UInt8(ascii: "["))
        for place in json.indices {
            if place > 0 { file.append(UInt8(ascii: ",")) }
            // One that could not be encoded is tried again, to say why.
            file.append(try json[place] ?? JSONEncoder.takes.encode(takes[place]))
        }
        file.append(UInt8(ascii: "]"))
        return file
    }

    private static func encode(_ take: Take) -> Data? {
        Drawn.count("take encoded")
        return try? JSONEncoder.takes.encode(take)
    }

    /// The takes of a file, read on several cores at once, and the JSON of
    /// each. `nil` if anything at all is not as expected: then the file is
    /// read as one, which also knows what to do with a damaged one.
    nonisolated static func read(_ file: Data) -> (takes: [Take], json: [Data])? {
        guard let parts = parts(of: file) else { return nil }
        let size = 64
        let count = (parts.count + size - 1) / size
        let read = OSAllocatedUnfairLock(initialState: [[Take]](repeating: [], count: count))
        DispatchQueue.concurrentPerform(iterations: count) { index in
            let mine = parts[index * size..<min((index + 1) * size, parts.count)]
            guard let first = mine.first, let last = mine.last else { return }
            let list = Data("[".utf8) + file[first.lowerBound..<last.upperBound] + Data("]".utf8)
            guard let takes = try? JSONDecoder.takes.decode([Take].self, from: list) else { return }
            read.withLock { $0[index] = takes }
        }
        let takes = read.withLock { $0 }.flatMap { $0 }
        return takes.count == parts.count ? (takes, parts.map { file[$0] }) : nil
    }

    /// Where each object of a JSON array begins and ends, or `nil` if it is
    /// not a plain array of objects. Whether they are good JSON is for the
    /// decoder to say.
    nonisolated private static func parts(of file: Data) -> [Range<Data.Index>]? {
        file.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> [Range<Data.Index>]? in
            var parts: [Range<Data.Index>] = []
            var at = 0
            func next() -> UInt8? {
                while at < bytes.count {
                    let byte = bytes[at]
                    at += 1
                    switch byte {
                    case 0x20, 0x09, 0x0A, 0x0D: continue
                    default: return byte
                    }
                }
                return nil
            }
            guard next() == UInt8(ascii: "[") else { return nil }
            var byte = next()
            if byte == UInt8(ascii: "]") { return next() == nil ? [] : nil }
            while byte == UInt8(ascii: "{") {
                let start = at - 1
                var depth = 1
                while depth > 0 {
                    guard at < bytes.count, depth < 100 else { return nil }
                    let byte = bytes[at]
                    at += 1
                    switch byte {
                    case UInt8(ascii: "\""):
                        guard let end = endOfText(in: bytes, from: at) else { return nil }
                        at = end
                    case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
                    case UInt8(ascii: "}"), UInt8(ascii: "]"): depth -= 1
                    default: break
                    }
                }
                parts.append(file.startIndex + start..<file.startIndex + at)
                byte = next()
                if byte == UInt8(ascii: "]") { return next() == nil ? parts : nil }
                guard byte == UInt8(ascii: ",") else { return nil }
                byte = next()
            }
            return nil
        }
    }

    /// The place after the quote that ends a text: one that no backslash, or
    /// an even number of them, stands before.
    nonisolated private static func endOfText(in bytes: UnsafeRawBufferPointer, from start: Int) -> Int? {
        guard let base = bytes.baseAddress else { return nil }
        var at = start
        while at < bytes.count, let quote = memchr(base + at, 0x22, bytes.count - at) {
            let place = UnsafeRawPointer(quote) - base
            var before = place
            while before > start, bytes[before - 1] == UInt8(ascii: "\\") { before -= 1 }
            if (place - before) % 2 == 0 { return place + 1 }
            at = place + 1
        }
        return nil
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
