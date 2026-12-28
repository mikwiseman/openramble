import DictationCore
import LocalASR
import XCTest
@testable import OpenRamble

@MainActor
final class TakeStoreTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = URL.temporaryDirectory.appending(path: "takes-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testTakesSurviveARelaunch() throws {
        let store = TakeStore(root: root)
        let earlier = Take(recordedAt: .now.addingTimeInterval(-60), duration: 4, text: "First.", state: .written)
        let later = Take(recordedAt: .now, duration: 2, state: .writing, audioFileName: "b.wav")
        store.insert(later)
        store.insert(earlier)

        let reopened = TakeStore(root: root)
        XCTAssertEqual(reopened.takes.map(\.id), [earlier.id, later.id], "oldest first")
        XCTAssertEqual(reopened.takes.first?.text, "First.")
        XCTAssertEqual(reopened.unfinished.map(\.id), [later.id], "a take whose writing never finished is found again")
    }

    func testDeletingATakeRemovesItsRecording() throws {
        let store = TakeStore(root: root)
        let take = Take(duration: 1, audioFileName: "x.wav")
        let audio = store.audioFolder.appending(path: "x.wav")
        try Data([1, 2, 3]).write(to: audio)
        store.insert(take)
        XCTAssertNotNil(store.audioURL(for: take))

        store.delete(take.id)

        XCTAssertFalse(FileManager.default.fileExists(atPath: audio.path))
        XCTAssertTrue(TakeStore(root: root).takes.isEmpty)
    }

    // MARK: - Less space for the same sound

    /// A second of a tone, as the recorder writes it.
    private func record(_ id: UUID, in store: TakeStore) throws -> String {
        let url = store.newAudioURL(for: id)
        let writer = try WaveFileWriter(url: url)
        try writer.append((0..<16_000).map { Int16(8_000 * sin(Double($0) / 9)) })
        try writer.finish()
        return url.lastPathComponent
    }

    /// Every dictation stays, so from the day after its sound takes less than
    /// half the space. What is new, or still being written, waits.
    func testSoundsAreStoredSmallerFromTheDayAfter() async throws {
        let store = TakeStore(root: root)
        let old = Date.now.addingTimeInterval(-100_000)
        var takes = [
            Take(recordedAt: old, duration: 1, text: "old", state: .written),
            Take(recordedAt: old, duration: 1, state: .writing),
            Take(recordedAt: .now, duration: 1, text: "new", state: .written),
        ]
        for index in takes.indices { takes[index].audioFileName = try record(takes[index].id, in: store) }
        store.insert(takes)
        let before = try XCTUnwrap(store.audioURL(for: takes[0]))
        let size = try Data(contentsOf: before).count
        try Data("half".utf8).write(to: store.audioFolder.appending(path: "x" + SoundPacking.draftSuffix))

        await store.packSounds()

        let reopened = TakeStore(root: root)
        let kinds = takes.map { reopened.take($0.id).flatMap { reopened.audioURL(for: $0) }?.pathExtension }
        XCTAssertEqual(kinds, ["flac", "wav", "wav"])
        let packed = try XCTUnwrap(reopened.take(takes[0].id).flatMap { reopened.audioURL(for: $0) })
        XCTAssertLessThan(try Data(contentsOf: packed).count * 2, size)
        XCTAssertEqual(store.audioURL(for: takes[0]), packed, "a page that knew it from before finds it too")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.audioFolder.path).count, 3)

        store.delete(takes[0].id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: packed.path))
    }

    /// The list names a packed sound that is missing or damaged, and the old
    /// file is still here: it is the dictation, whatever the list says.
    func testAnOldSoundIsUsedAgainWhenThePackedOneIsNotWhole() async throws {
        let damages: [(Data) -> Data?] = [
            { _ in nil }, { _ in Data() }, { _ in Data("no sound".utf8) }, { _ in Data(repeating: 9, count: 5_000) },
            { $0.prefix($0.count / 2) },
        ]
        for damage in damages {
            let store = TakeStore(root: root)
            var take = Take(recordedAt: .now.addingTimeInterval(-100_000), duration: 1, text: "old", state: .written)
            take.audioFileName = try record(take.id, in: store)
            store.insert(take)
            let plain = store.newAudioURL(for: take.id), old = try Data(contentsOf: plain)
            await store.packSounds()
            let packed = try XCTUnwrap(store.audioURL(for: take))
            XCTAssertEqual(packed.pathExtension, "flac")

            let left = damage(try Data(contentsOf: packed))
            try old.write(to: plain)
            try FileManager.default.removeItem(at: packed)
            if let left { try left.write(to: packed) }
            // Not past the clearing up: nothing is packed anew.
            await store.packSounds(while: { false })
            let reopened = TakeStore(root: root)
            XCTAssertEqual(reopened.take(take.id)?.audioFileName, plain.lastPathComponent)
            XCTAssertEqual(try Data(contentsOf: plain), old)
            XCTAssertFalse(FileManager.default.fileExists(atPath: packed.path))

            await store.packSounds()
            XCTAssertEqual(store.audioURL(for: take), packed, "and it is packed again")
            store.delete(take.id)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.audioFolder.path), [])
        }
    }

    /// The old file is the damaged one: the list goes on naming the packed
    /// sound, and nothing is deleted.
    func testAPackedSoundStaysWhenTheOldOneIsDamaged() async throws {
        let store = TakeStore(root: root)
        var take = Take(recordedAt: .now.addingTimeInterval(-100_000), duration: 1, text: "old", state: .written)
        take.audioFileName = try record(take.id, in: store)
        store.insert(take)
        let plain = store.newAudioURL(for: take.id), old = try Data(contentsOf: plain)
        await store.packSounds()
        let packed = try XCTUnwrap(store.audioURL(for: take)), whole = try Data(contentsOf: packed)
        for damaged in [Data(), Data("no sound".utf8), old.prefix(old.count / 2)] {
            try damaged.write(to: plain)
            await store.packSounds()
            XCTAssertEqual(TakeStore(root: root).take(take.id)?.audioFileName, packed.lastPathComponent)
            XCTAssertEqual(try Data(contentsOf: packed), whole)
            XCTAssertTrue(FileManager.default.fileExists(atPath: plain.path))
        }
    }

    /// The app ended between the list and the old file, and the list was
    /// damaged on top of it: one dictation comes back once.
    func testADamagedListBringsAPackedDictationBackOnce() async throws {
        let store = TakeStore(root: root)
        var take = Take(recordedAt: .now.addingTimeInterval(-100_000), duration: 1, text: "old", state: .written)
        take.audioFileName = try record(take.id, in: store)
        store.insert(take)
        let plain = try Data(contentsOf: XCTUnwrap(store.audioURL(for: take)))
        await store.packSounds()
        try plain.write(to: store.newAudioURL(for: take.id))
        try Data("not json".utf8).write(to: root.appending(path: "takes.json"))

        let mended = TakeStore(root: root)
        XCTAssertEqual(mended.takes.map(\.id), [take.id])
        XCTAssertNotNil(mended.takes.first.flatMap { mended.audioURL(for: $0) })
    }

    func testTheFolderIsKeptOutOfICloudBackup() throws {
        _ = TakeStore(root: root)
        let values = try root.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true)
    }

    func testAnUnreadableIndexIsSetAsideNotOverwritten() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: root.appending(path: "takes.json"))

        let store = TakeStore(root: root)

        XCTAssertTrue(store.takes.isEmpty)
        XCTAssertNotNil(store.saveFailure, "the person is told")
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
        XCTAssertTrue(names.contains { $0.hasPrefix("takes-unreadable-") }, "the old index is kept for recovery")

        store.deleteAll()
        let left = try FileManager.default.contentsOfDirectory(atPath: root.path)
        XCTAssertFalse(left.contains { $0.hasPrefix("takes-unreadable-") }, "it holds the words of what is deleted")
    }

    func testADamagedListKeepsWhatItStillSaysAndTheSoundOfTheRest() async throws {
        let store = TakeStore(root: root)
        let whole = Take(recordedAt: .now.addingTimeInterval(-60), duration: 2, text: "Whole", state: .written, audioFileName: "a.wav")
        let id = UUID()
        let broken = Take(id: id, duration: 2, text: "Broken", state: .written, audioFileName: "\(id.uuidString).wav")
        for take in [whole, broken] {
            try writeTone(to: store.audioFolder.appending(path: try XCTUnwrap(take.audioFileName)), seconds: 2)
            store.insert(take)
        }
        let index = root.appending(path: "takes.json")
        var list = try XCTUnwrap(JSONSerialization.jsonObject(with: LocalFile.read(index)) as? [[String: Any]])
        list[1]["duration"] = "two seconds"
        try JSONSerialization.data(withJSONObject: list).write(to: index)

        let reopened = TakeStore(root: root)
        XCTAssertNotNil(reopened.saveFailure)
        XCTAssertEqual(reopened.take(whole.id)?.text, "Whole")
        let again = try XCTUnwrap(reopened.take(id))
        XCTAssertEqual(again.state, .writing)
        XCTAssertNotNil(reopened.audioURL(for: again))
        XCTAssertEqual(TakeStore(root: root).takes.count, 2, "and it is on the disk")

        var copied: [String] = []
        let app = Dictation(
            store: reopened, writer: Writer(transcriber: LocalTranscriber(engine: FakeEngine())), recorder: FakeRecorder(),
            liveActivity: nil, defaults: try XCTUnwrap(UserDefaults(suiteName: "damaged-\(id.uuidString)")),
            keyboardContainer: root.appending(path: "group"), autoCopy: { copied.append($0) }
        )
        await app.modelBecameReady(at: root)
        XCTAssertEqual(reopened.take(id)?.state, .written)
        XCTAssertEqual(copied, [], "what is on the clipboard now stays")
        XCTAssertEqual(
            app.notice, .message(String(localized: "The list of dictations could not be read and was set aside.")),
            "the person is told, although the list has been saved since"
        )
    }

    /// iOS can start the app before the iPhone is unlocked for the first time
    /// after a restart: the list is there and cannot be read yet.
    func testALockedListIsReadAgainAndNeverWrittenOver() throws {
        let before = Take(recordedAt: .now.addingTimeInterval(-60), duration: 2, text: "Yesterday", state: .written)
        TakeStore(root: root).insert(before)
        let index = root.appending(path: "takes.json")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: index.path)

        let store = TakeStore(root: root)
        XCTAssertTrue(store.isUnread)
        let now = Take(duration: 1, text: "Today", state: .written)
        store.insert(now)
        XCTAssertNotNil(store.saveFailure, "the person is told while it cannot be saved")
        XCTAssertFalse(store.readAgain())

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: index.path)
        XCTAssertEqual(TakeStore(root: root).takes.map(\.id), [before.id], "the old list is as it was")
        XCTAssertTrue(store.readAgain())
        XCTAssertNil(store.saveFailure)
        XCTAssertEqual(store.takes.map(\.id), [before.id, now.id])
        XCTAssertEqual(TakeStore(root: root).takes.map(\.id), [before.id, now.id])
        XCTAssertFalse(store.readAgain(), "once")
    }

    func testLatestWrittenSkipsTakesWithoutWords() {
        let store = TakeStore(root: root)
        let written = Take(recordedAt: .now.addingTimeInterval(-10), duration: 1, text: "Hello.", state: .written)
        let silent = Take(recordedAt: .now, duration: 1, state: .silent)
        store.insert(written)
        store.insert(silent)
        XCTAssertEqual(store.latestWritten?.id, written.id)
    }

    func testWordTimesAreKeptBesideATakeAndGoWithIt() throws {
        let store = TakeStore(root: root)
        let take = Take(duration: 2, text: "Hello there.", state: .written)
        store.insert(take)
        let words = [TimedWord(text: "hello", start: 0.2, end: 0.6), TimedWord(text: "there", start: 0.7, end: 1.1)]

        store.setTimes(words, for: take.id)

        XCTAssertEqual(TakeStore(root: root).times(for: take.id), words, "they survive a relaunch")
        XCTAssertEqual(store.times(for: UUID()), [], "a take without times has none")

        store.delete(take.id)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.timesFolder.path), [])
    }

    func testWritingATakeAgainWithoutTimesForgetsTheOldOnes() {
        let store = TakeStore(root: root)
        let take = Take(duration: 2, text: "Hello.", state: .written)
        store.insert(take)
        store.setTimes([TimedWord(text: "hello", start: 0, end: 1)], for: take.id)

        store.setTimes([], for: take.id)

        XCTAssertEqual(store.times(for: take.id), [])
    }

    func testPruneOlderThanRemovesExpiredTakesAndKeepsFreshOnes() {
        let store = TakeStore(root: root)
        let now = Date(timeIntervalSince1970: 100_000)
        let oldTake = Take(recordedAt: now.addingTimeInterval(-90_000), duration: 2, text: "Old", state: .written)
        let freshTake = Take(recordedAt: now.addingTimeInterval(-1_000), duration: 2, text: "Fresh", state: .written)
        store.insert(oldTake)
        store.insert(freshTake)

        store.prune(olderThan: 86_400, now: now)

        XCTAssertEqual(store.takes.map(\.id), [freshTake.id])
    }

    func testDeleteAllClearsEveryTake() {
        let store = TakeStore(root: root)
        store.insert(Take(duration: 2, text: "One", state: .written))
        store.insert(Take(duration: 2, text: "Two", state: .written))

        store.deleteAll()

        XCTAssertTrue(store.takes.isEmpty)
    }

    func testDeleteAllReportsFailureForUnreadableFolder() throws {
        let store = TakeStore(root: root)
        let take = Take(duration: 1, audioFileName: "locked.wav")
        try Data([1, 2, 3]).write(to: store.audioFolder.appending(path: "locked.wav"))
        store.insert(take)

        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: store.audioFolder.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: store.audioFolder.path)
        }

        XCTAssertFalse(store.isEmpty, "never reports empty for an unreadable folder")
        XCTAssertFalse(store.deleteAll())
        XCTAssertNotNil(store.saveFailure)

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: store.audioFolder.path)
        XCTAssertTrue(store.deleteAll())
        XCTAssertNil(store.saveFailure)
        XCTAssertTrue(store.isEmpty)
    }

    /// Deleting a dictation means its words in a damaged list as well.
    func testDeletingADictationTakesItOutOfADamagedListToo() throws {
        let store = TakeStore(root: root)
        let first = Take(recordedAt: .now.addingTimeInterval(-60), duration: 1, text: "first words", state: .written)
        let second = Take(duration: 1, text: "second words", state: .written)
        let broken = Take(duration: 1, text: "third words", state: .written)
        for take in [first, second, broken] { store.insert(take) }
        let index = root.appending(path: "takes.json")
        var list = try XCTUnwrap(JSONSerialization.jsonObject(with: LocalFile.read(index)) as? [[String: Any]])
        let place = try XCTUnwrap(list.firstIndex { $0["text"] as? String == "third words" })
        list[place]["duration"] = "one second"
        try JSONSerialization.data(withJSONObject: list).write(to: index)

        TakeStore(root: root).delete(first.id)
        let name = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: root.path).first { $0.hasPrefix("takes-unreadable-") })
        let left = String(decoding: try LocalFile.read(root.appending(path: name)), as: UTF8.self)
        XCTAssertFalse(left.contains("first words"))
        XCTAssertTrue(left.contains("second words") && left.contains("third words"))
    }

    /// A damaged list set aside holds words, and under "Never" none are kept.
    func testNeverTakesADamagedListWithIt() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: root.appending(path: "takes.json"))
        let app = Dictation(
            store: TakeStore(root: root), writer: Writer(transcriber: LocalTranscriber(engine: FakeEngine())),
            recorder: FakeRecorder(), liveActivity: nil,
            defaults: try XCTUnwrap(UserDefaults(suiteName: "aside-\(UUID().uuidString)")),
            keyboardContainer: root.appending(path: "group"), autoCopy: { _ in }
        )
        func aside() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix("takes-unreadable-") }
        }
        XCTAssertEqual(try aside().count, 1)
        app.keepDictations = .never
        XCTAssertEqual(try aside(), [])
    }

    /// After a damaged list only the file says where a sound came from. The
    /// watch records AAC, and Voice Lock counts for it as for the iPhone.
    func testASoundFromTheWatchIsStillADictationAfterADamagedList() throws {
        let store = TakeStore(root: root)
        let watch = UUID(), file = UUID()
        try Data([1]).write(to: store.newAudioURL(for: watch, extension: "aac"))
        try Data([1]).write(to: store.newAudioURL(for: file, extension: "m4a"))
        try Data("not json".utf8).write(to: root.appending(path: "takes.json"))
        let again = TakeStore(root: root)
        XCTAssertEqual(again.take(watch)?.source, .microphone)
        XCTAssertEqual(again.take(file)?.source, .file)
    }
}
