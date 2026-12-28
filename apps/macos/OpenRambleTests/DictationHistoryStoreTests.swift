import DictationAudio
import DictationCore
import LocalASR
import XCTest

/// The history is the first thing in this product that keeps dictated text
/// after quit. It has to survive a relaunch, stay bounded, and take its audio
/// with it when an entry goes.
final class DictationHistoryStoreTests: XCTestCase {
    private var directory: URL!
    private var store: DictationHistoryStore!

    override func setUpWithError() throws {
        directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "history-\(UUID().uuidString)", directoryHint: .isDirectory)
        store = DictationHistoryStore(directory: directory)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeAudio(_ name: String) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: name, directoryHint: .notDirectory)
        try Data("fake wav".utf8).write(to: url)
        return url
    }

    // MARK: - Persistence

    /// The point of the feature: it is still there after quit.
    ///
    /// This also catches a mismatch between how entries are written and how
    /// they are read — an encoder and decoder that disagree about dates lose
    /// the entire history at the next launch, silently and with no error.
    func testEntriesSurviveAReload() throws {
        _ = try store.record(text: "first take", audio: nil, limit: 5)
        _ = try store.record(text: "second take", audio: nil, limit: 5)

        let reopened = DictationHistoryStore(directory: directory).load()
        XCTAssertEqual(reopened.map(\.text), ["second take", "first take"])
        XCTAssertNotNil(reopened.first?.date)
    }

    /// What the store remembers of the list must never win over the file: a
    /// second store, a restored backup or a person's own edit is the truth.
    func testAListChangedByAnotherIsReadAgain() throws {
        _ = try store.record(text: "one", audio: nil, limit: 0)
        let other = DictationHistoryStore(directory: directory)
        let two = try other.record(text: "two", audio: nil, limit: 0)
        XCTAssertEqual(two.map(\.text), ["two", "one"])

        XCTAssertEqual(try store.record(text: "three", audio: nil, limit: 0).map(\.text), ["three", "two", "one"])
        XCTAssertEqual(try other.delete(two[0]).map(\.text), ["three", "one"])
        XCTAssertEqual(try store.setKept(true, for: two[1]).map(\.isKept), [false, true])

        try store.deleteAll()
        XCTAssertEqual(try other.record(text: "four", audio: nil, limit: 0).map(\.text), ["four"])
    }

    /// A list that cannot be read is refused also by a store that knew it.
    func testAListThatWentBadIsNotWrittenOverFromMemory() throws {
        _ = try store.record(text: "one", audio: nil, limit: 0)
        let list = directory.appending(path: "history.json")
        try Data("not a list".utf8).write(to: list)
        _ = try store.record(text: "two", audio: nil, limit: 0)
        let aside = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasPrefix("history-unreadable-") }
        XCTAssertEqual(aside.count, 1, "the damaged list is set aside first")
    }

    /// Deleted by mistake, a dictation comes back as it was, at its place.
    func testADeletedDictationCanComeBackWithItsSound() throws {
        let audio = try makeAudio("take.tmp")
        _ = try store.record(text: "one", audio: nil, limit: 0)
        _ = try store.record(text: "two", audio: audio, limit: 0, words: [WordTimestamp(text: "two", start: 0, end: 1)])
        let all = try store.record(text: "three", audio: nil, limit: 0)
        let two = all[1]

        XCTAssertEqual(try store.delete([two], canComeBack: true).map(\.text), ["three", "one"])
        XCTAssertNil(store.audioURL(for: two))
        XCTAssertEqual(try store.putBack([two]), all)
        XCTAssertNotNil(store.audioURL(for: two))
        XCTAssertEqual(store.words(for: two)?.map(\.text), ["two"])
        XCTAssertEqual(try store.putBack([two]), all, "and once is enough")
    }

    /// Whatever ends the app, what was deleted is gone at the next start.
    func testWhatWasDeletedIsErasedAtTheNextStart() throws {
        let audio = try makeAudio("take.tmp")
        let one = try store.record(text: "one", audio: audio, limit: 0)[0]
        _ = try store.delete([one], canComeBack: true)
        let name = try XCTUnwrap(one.audioFileName)
        let aside = directory.appending(path: "Deleted/\(name)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: aside.path))

        XCTAssertEqual(DictationHistoryStore(directory: directory).loadAtLaunch().entries, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: aside.path))
    }

    func testExtraLaidAsideFilesSurviveUndoAndAreErasedAtNextLaunch() throws {
        let one = try store.record(text: "one", audio: nil, limit: 0)[0]
        let externalDir = directory.deletingLastPathComponent()
            .appending(path: "external-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: externalDir) }
        try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)
        let recovery = externalDir.appending(path: "take-1.wav", directoryHint: .notDirectory)
        try Data("wav-bytes".utf8).write(to: recovery)

        let deleted = try store.delete([one], canComeBack: true) { [recovery] }
        XCTAssertTrue(deleted.entries.isEmpty)
        XCTAssertEqual(deleted.laidAside.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: recovery.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: deleted.laidAside[0].staged.path))

        let restored = try store.putBack([one], extraFiles: deleted.laidAside)
        XCTAssertEqual(restored.map(\.id), [one.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: recovery.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: deleted.laidAside[0].staged.path))

        let deletedAgain = try store.delete([one], canComeBack: true) { [recovery] }
        XCTAssertFalse(FileManager.default.fileExists(atPath: recovery.path))
        XCTAssertEqual(DictationHistoryStore(directory: directory).loadAtLaunch().entries, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: deletedAgain.laidAside[0].staged.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: recovery.path))
    }

    func testNewestEntryComesFirst() throws {
        _ = try store.record(text: "older", audio: nil, limit: 5)
        let entries = try store.record(text: "newer", audio: nil, limit: 5)
        XCTAssertEqual(entries.first?.text, "newer")
    }

    /// Empty text is kept only together with its audio: a row with neither
    /// words nor a recording would be a blank row and nothing else.
    func testBlankTextIsNotRecorded() throws {
        let entries = try store.record(text: "   \n ", audio: nil, limit: 5)
        XCTAssertTrue(entries.isEmpty)
    }

    /// A take with sound in which the model found no words is not nothing: it
    /// is kept with its audio, so it can be played and recognized again.
    func testATakeWithAudioButNoWordsIsKept() throws {
        let audio = try makeAudio("unrecognized.wav")
        let entries = try store.record(text: "", audio: audio, limit: 5)

        XCTAssertEqual(entries.map(\.text), [""])
        let entry = try XCTUnwrap(entries.first)
        XCTAssertNotNil(store.audioURL(for: entry))
    }

    /// Without its audio a wordless take is nothing at all, and is not kept.
    /// When the copy fails the store says so: the take was handed over to be
    /// kept, and quietly keeping nothing would look exactly like keeping it.
    func testATakeWithNoWordsWhoseAudioIsGoneIsNotKept() throws {
        let missing = directory.appending(path: "gone.wav", directoryHint: .notDirectory)
        XCTAssertThrowsError(try store.record(text: "", audio: missing, limit: 5))
        XCTAssertTrue(store.load().isEmpty)
        XCTAssertTrue(try store.record(text: "", audio: nil, limit: 5).isEmpty)
    }

    // MARK: - Retention

    /// "Forever" means every dictation stays, with its audio. A count that
    /// nobody chose used to keep only the last five.
    func testWithoutAChosenLimitEveryDictationStaysWithItsAudio() throws {
        for index in 0..<60 {
            let audio = try makeAudio("source-\(index).wav")
            _ = try store.record(text: "take \(index)", audio: audio, limit: DictationHistoryStore.keepAll)
        }
        let entries = store.load()
        XCTAssertEqual(entries.count, 60)
        XCTAssertTrue(entries.allSatisfy { store.audioURL(for: $0) != nil })
        XCTAssertEqual(try store.applyLimit(DictationHistoryStore.keepAll).count, 60)
    }

    func testTheListIsTrimmedToTheLimit() throws {
        for index in 0..<8 {
            _ = try store.record(text: "take \(index)", audio: nil, limit: 5)
        }
        XCTAssertEqual(store.load().count, 5)
        XCTAssertEqual(store.load().first?.text, "take 7")
    }

    /// Audio is the expensive part. An entry that falls off the end must not
    /// leave its recording behind, or the folder grows without bound while the
    /// list looks correctly short.
    func testEvictedEntriesTakeTheirAudioWithThem() throws {
        let first = try makeAudio("first-source.wav")
        _ = try store.record(text: "oldest", audio: first, limit: 1)
        let storedName = try XCTUnwrap(store.load().first?.audioFileName)
        let storedURL = directory.appending(path: storedName, directoryHint: .notDirectory)
        XCTAssertTrue(FileManager.default.fileExists(atPath: storedURL.path))

        _ = try store.record(text: "newest", audio: nil, limit: 1)

        XCTAssertEqual(store.load().map(\.text), ["newest"])
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: storedURL.path),
            "the evicted take's audio is still on disk"
        )
    }

    /// A take with no words is kept to be heard again, not instead of a
    /// dictation. A fiddly microphone giving three of them in a row must not
    /// cost three transcripts and their audio.
    func testTakesWithNoWordsNeverPushADictationOut() throws {
        for index in 0..<5 {
            _ = try store.record(text: "dictation \(index)", audio: try makeAudio("d\(index).wav"), limit: 5)
        }
        for index in 0..<3 {
            _ = try store.record(text: "", audio: try makeAudio("w\(index).wav"), limit: 5)
        }

        let entries = store.load()
        XCTAssertEqual(
            entries.filter { !$0.text.isEmpty }.map(\.text),
            ["dictation 4", "dictation 3", "dictation 2", "dictation 1", "dictation 0"]
        )
        XCTAssertEqual(entries.filter(\.text.isEmpty).count, 3)
        XCTAssertTrue(entries.allSatisfy { store.audioURL(for: $0) != nil }, "a kept entry lost its audio")
    }

    /// They are still bounded: by the same limit, counted among themselves,
    /// and the ones that fall off take their audio with them.
    func testTakesWithNoWordsAreLimitedAmongThemselves() throws {
        _ = try store.record(text: "dictation", audio: nil, limit: 5)
        for index in 0..<7 {
            _ = try store.record(text: "", audio: try makeAudio("w\(index).wav"), limit: 5)
        }

        let entries = store.load()
        XCTAssertEqual(entries.filter(\.text.isEmpty).count, 5)
        XCTAssertEqual(entries.filter { !$0.text.isEmpty }.map(\.text), ["dictation"])
        let stored = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { UUID(uuidString: ($0 as NSString).deletingPathExtension) != nil }
        XCTAssertEqual(stored.count, 5, "evicted audio is still on disk")
    }

    /// Lowering the setting has to take effect on what is already stored, not
    /// only on what arrives next.
    func testLoweringTheLimitTrimsWhatIsAlreadyThere() throws {
        for index in 0..<6 {
            _ = try store.record(text: "take \(index)", audio: nil, limit: 10)
        }
        let trimmed = try store.applyLimit(2)
        XCTAssertEqual(trimmed.count, 2)
        XCTAssertEqual(store.load().map(\.text), ["take 5", "take 4"])
    }

    // MARK: - Deleting

    func testDeletingAnEntryRemovesItAndItsAudio() throws {
        let audio = try makeAudio("source.wav")
        _ = try store.record(text: "keep", audio: nil, limit: 5)
        _ = try store.record(text: "remove", audio: audio, limit: 5)

        let target = try XCTUnwrap(store.load().first { $0.text == "remove" })
        let storedURL = try XCTUnwrap(store.audioURL(for: target))

        let remaining = try store.delete(target)
        XCTAssertEqual(remaining.map(\.text), ["keep"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: storedURL.path))
    }

    func testDeletingSeveralTakesTheirSoundAndTheirWords() throws {
        let words = [WordTimestamp(text: "take", start: 0, end: 0.3)]
        for index in 0..<4 {
            _ = try store.record(text: "take \(index)", audio: try makeAudio("\(index).wav"), limit: 0, words: words)
        }
        let all = store.load()
        let gone = all.filter { ["take 0", "take 2"].contains($0.text) }
        let sounds = gone.compactMap { store.audioURL(for: $0) }
        XCTAssertEqual(sounds.count, 2)

        let left = try store.delete(gone)

        XCTAssertEqual(left.map(\.text), ["take 3", "take 1"])
        XCTAssertEqual(DictationHistoryStore(directory: directory).load(), left, "and so it is on the disk")
        XCTAssertFalse(sounds.contains { FileManager.default.fileExists(atPath: $0.path) })
        XCTAssertTrue(gone.allSatisfy { store.words(for: $0) == nil })
        XCTAssertEqual(left.compactMap { store.audioURL(for: $0) }.count, 2, "the others keep their sound")
        XCTAssertEqual(wordFiles.count, 2)
    }

    /// Whichever way a take left, by a delete, its age or the limit, it is the
    /// lists that say so.
    func testWhatIsGoneIsWhatTheListNoLongerHolds() throws {
        for index in 0..<4 { _ = try store.record(text: "take \(index)", audio: nil, limit: 0) }
        let before = store.load()
        XCTAssertEqual(DictationHistoryStore.gone(from: before, to: before), [])
        XCTAssertEqual(DictationHistoryStore.gone(from: [], to: before), [])
        XCTAssertEqual(DictationHistoryStore.gone(from: before, to: []), before.map(\.id))

        // Another text is still the same take.
        let reworded = try store.replaceText("reworded", for: before[1])
        XCTAssertEqual(DictationHistoryStore.gone(from: before, to: reworded), [])

        // A new take over the limit pushes the oldest out.
        let next = try store.record(text: "take 4", audio: nil, limit: 3)
        XCTAssertEqual(DictationHistoryStore.gone(from: reworded, to: next), [before[2].id, before[3].id])
    }

    func testDeleteAllChecksSoundInTheUndoFolderAfterRemovalFails() throws {
        let entry = try XCTUnwrap(store.record(text: "one", audio: makeAudio("source.tmp"), limit: 0).first)
        try store.delete([entry], canComeBack: true)
        let sound = directory.appending(path: "Deleted").appending(path: try XCTUnwrap(entry.audioFileName))
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: sound.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: sound.path) }
        XCTAssertTrue(store.holdsMoreThanItsList)
        _ = try store.record(text: "two", audio: nil, limit: 0)
        XCTAssertThrowsError(try store.deleteAll())
        XCTAssertTrue(store.holdsMoreThanItsList)
        try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: sound.path)
        try store.deleteAll()
        XCTAssertFalse(store.holdsMoreThanItsList)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sound.path))
    }

    func testDeletingEverythingLeavesNothingBehind() throws {
        let audio = try makeAudio("source.wav")
        _ = try store.record(text: "one", audio: audio, limit: 5)
        _ = try store.record(text: "two", audio: nil, limit: 5)

        try store.deleteAll()
        XCTAssertTrue(store.load().isEmpty)
        let leftover = try FileManager.default
            .contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasSuffix(".wav") && $0 != "source.wav" }
        XCTAssertTrue(leftover.isEmpty, "audio left behind: \(leftover)")
    }

    // MARK: - Audio that is not there

    /// A record whose file has gone is still worth showing: the text is the
    /// part people came for.
    func testAnEntryWithoutAudioStillLoads() throws {
        _ = try store.record(text: "text only", audio: nil, limit: 5)
        let entry = try XCTUnwrap(store.load().first)
        XCTAssertNil(store.audioURL(for: entry))
        XCTAssertEqual(entry.text, "text only")
    }

    func testAMissingAudioFileIsReportedAsAbsent() throws {
        let audio = try makeAudio("source.wav")
        _ = try store.record(text: "with audio", audio: audio, limit: 5)
        let entry = try XCTUnwrap(store.load().first)
        try FileManager.default.removeItem(at: try XCTUnwrap(store.audioURL(for: entry)))
        XCTAssertNil(store.audioURL(for: entry))
    }

    // MARK: - The setting

    func testTheStoredLimitFallsBackToTheDefault() throws {
        let suite = "is.waiwai.dictation.tests.history-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(
            DictationHistoryStore.storedLimit(in: defaults),
            DictationHistoryStore.keepAll,
            "nobody chose a number, so nothing is counted out"
        )

        defaults.set(0, forKey: DictationHistoryStore.limitKey)
        XCTAssertEqual(DictationHistoryStore.storedLimit(in: defaults), DictationHistoryStore.keepAll)

        defaults.set(-3, forKey: DictationHistoryStore.limitKey)
        XCTAssertEqual(DictationHistoryStore.storedLimit(in: defaults), DictationHistoryStore.keepAll)

        defaults.set(5, forKey: DictationHistoryStore.limitKey)
        XCTAssertEqual(DictationHistoryStore.storedLimit(in: defaults), 5, "a number someone chose stays")

        defaults.set(20, forKey: DictationHistoryStore.limitKey)
        XCTAssertEqual(DictationHistoryStore.storedLimit(in: defaults), 20)

        defaults.set(10_000, forKey: DictationHistoryStore.limitKey)
        XCTAssertEqual(
            DictationHistoryStore.storedLimit(in: defaults),
            DictationHistoryStore.maximumLimit,
            "the number has to stay finite"
        )
    }

    /// A list that cannot be written, as on a full disk, still names every
    /// take in it, so none of them may have lost its sound.
    func testNothingLosesItsSoundWhenTheListCannotBeWritten() throws {
        for index in 0..<3 {
            _ = try store.record(
                text: "take \(index)", audio: makeAudio("\(index).wav"), limit: 0, date: Date(timeIntervalSince1970: Double(index))
            )
        }
        let entry = try XCTUnwrap(store.load().first)
        let index = directory.appending(path: "history.json", directoryHint: .notDirectory)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: index.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: index.path) }
        XCTAssertThrowsError(try store.applyLimit(1))
        XCTAssertThrowsError(try store.prune(olderThan: 60))
        XCTAssertThrowsError(try store.delete(entry))
        XCTAssertThrowsError(try store.delete(store.load()))
        XCTAssertEqual(store.load().compactMap { store.audioURL(for: $0) }.count, 3)
    }

    // MARK: - Less space for the same sound

    /// Half a second of a voice, more or less: a sum of tones that swells.
    private func voice(_ name: String, seconds: Double = 0.5) throws -> URL {
        let url = directory.appending(path: "waiting/\(name)", directoryHint: .notDirectory)
        let writer = WAVWriter(url: url)
        try writer.open()
        try writer.append((0..<Int(seconds * 16_000)).map { frame in
            let t = Float(frame) / 16_000
            return (sin(t * 1_100) + sin(t * 2_300) / 2 + sin(t * 7_000) / 7) * 0.4 * sin(t * 6)
        })
        return try writer.close()
    }

    private var files: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { $0.hasSuffix(".wav") || $0.contains(".flac") }.sorted()
    }

    /// The whole point: smaller, and every sample is still there.
    func testAPackedSoundIsTheSameSound() throws {
        let sound = try voice("long.wav", seconds: 20)
        let original = try Data(contentsOf: sound)
        let entry = try XCTUnwrap(store.record(text: "said", audio: sound, limit: 0).first)
        let name = try XCTUnwrap(entry.audioFileName)

        let packed = store.pack([name])
        XCTAssertEqual(packed, [name])
        let list = try store.adopt(packed: packed)

        XCTAssertEqual(files, [SoundPacking.name(for: name)], "one file, and the list names it")
        XCTAssertEqual(list.map(\.audioFileName), [SoundPacking.name(for: name)])
        XCTAssertEqual(DictationHistoryStore(directory: directory).load(), list)
        let file = try XCTUnwrap(store.audioURL(for: list[0]))
        XCTAssertLessThan(try Data(contentsOf: file).count, original.count)
        XCTAssertEqual(try XCTUnwrap(SoundPacking.seconds(of: file)), 20, accuracy: 0.001)
        XCTAssertEqual(store.audioURL(for: entry), file, "an entry from before finds it too")

        let again = directory.appending(path: "again.wav", directoryHint: .notDirectory)
        try SoundPacking.unpack(file, to: again)
        XCTAssertEqual(try Data(contentsOf: again), original, "to the last bit, header and all")
    }

    /// A file that cannot be packed whole stays what it is.
    func testWhatIsNotPlainSoundIsLeftAlone() throws {
        let noSound = try makeAudio("noise.tmp")
        let cut = try voice("cut.wav")
        // Its header says less than it holds, as after a crash.
        let handle = try FileHandle(forWritingTo: cut)
        try handle.seek(toOffset: 40)
        try handle.write(contentsOf: Data([100, 0, 0, 0]))
        try handle.close()
        for sound in [noSound, cut, try voice("blink.wav", seconds: 0.25)] {
            let entry = try XCTUnwrap(store.record(text: "said", audio: sound, limit: 0).first)
            XCTAssertEqual(store.pack([try XCTUnwrap(entry.audioFileName)]), [])
            XCTAssertNotNil(store.audioURL(for: entry))
        }
        XCTAssertEqual(files.filter { $0.contains(".flac") }, [])
    }

    /// Deleted while it was being packed, it stays deleted, and Undo still
    /// brings back a dictation that can be heard.
    func testADictationDeletedMeanwhileStaysDeletedAndCanComeBack() throws {
        let entry = try XCTUnwrap(store.record(text: "said", audio: voice("a.wav"), limit: 0).first)
        let packed = store.pack([try XCTUnwrap(entry.audioFileName)])
        _ = try store.delete([entry], canComeBack: true)
        XCTAssertEqual(try store.adopt(packed: packed), [])
        XCTAssertEqual(files, [])
        let back = try store.putBack([entry])
        XCTAssertNotNil(store.audioURL(for: try XCTUnwrap(back.first)))

        // Packed first, and deleted by a page that knew it from before.
        let list = try store.adopt(packed: store.pack([try XCTUnwrap(back[0].audioFileName)]))
        XCTAssertNotEqual(list, back)
        _ = try store.delete(back, canComeBack: true)
        XCTAssertEqual(files, [])
        XCTAssertNotNil(store.audioURL(for: try XCTUnwrap(store.putBack(back).first)))
    }

    func testAPackedDictationCanBeContinued() throws {
        let entry = try XCTUnwrap(store.record(text: "one", audio: voice("a.wav", seconds: 1), limit: 0).first)
        _ = try store.adopt(packed: store.pack([try XCTUnwrap(entry.audioFileName)]))
        let list = try store.append(text: "one two", audio: voice("b.wav", seconds: 2), words: [], to: entry)
        XCTAssertEqual(try XCTUnwrap(list.first?.durationSeconds), 3.4, accuracy: 0.001)
        XCTAssertEqual(files, [try XCTUnwrap(list.first?.audioFileName)], "nothing of the parts is left")
    }

    /// Ramble ended in the middle, or the list was damaged: one dictation is
    /// never there twice, and no sound is lost.
    func testWhatACrashLeavesOfPackingIsClearedUp() throws {
        let entry = try XCTUnwrap(store.record(text: "said", audio: voice("a.wav"), limit: 0).first)
        let name = try XCTUnwrap(entry.audioFileName)
        let old = try Data(contentsOf: XCTUnwrap(store.audioURL(for: entry)))
        let list = try store.adopt(packed: store.pack([name]))
        try old.write(to: directory.appending(path: name))
        try Data("half".utf8).write(to: directory.appending(path: "other" + SoundPacking.draftSuffix))
        XCTAssertEqual(try store.settle(store.packingLeftovers(in: list)), list)
        XCTAssertEqual(files, [SoundPacking.name(for: name)])

        try old.write(to: directory.appending(path: name))
        try Data("not a list".utf8).write(to: directory.appending(path: "history.json"))
        let mended = store.loadAtLaunch().entries
        XCTAssertEqual(mended.count, 1)
        XCTAssertEqual(try XCTUnwrap(mended.first?.durationSeconds), 0.5, accuracy: 0.001)
    }

    /// The list names a packed sound that is missing or damaged, and the old
    /// file is still here: it is the dictation, whatever the list says.
    func testAnOldSoundIsUsedAgainWhenThePackedOneIsNotWhole() throws {
        let damages: [(Data) -> Data?] = [
            { _ in nil }, { _ in Data() }, { _ in Data("no sound".utf8) }, { _ in Data(repeating: 9, count: 5_000) },
            { $0.prefix($0.count / 2) },
        ]
        for (number, damage) in damages.enumerated() {
            let entry = try XCTUnwrap(store.record(text: "said", audio: voice("\(number).wav"), limit: 0).first)
            let name = try XCTUnwrap(entry.audioFileName)
            let old = try Data(contentsOf: XCTUnwrap(store.audioURL(for: entry)))
            let list = try store.adopt(packed: store.pack([name]))
            let packed = try XCTUnwrap(store.audioURL(for: list[0]))
            let left = damage(try Data(contentsOf: packed))
            try old.write(to: directory.appending(path: name))
            try FileManager.default.removeItem(at: packed)
            if let left { try left.write(to: packed) }

            if left == nil { XCTAssertEqual(store.audioURL(for: list[0])?.lastPathComponent, name, "at once") }
            let settled = try store.settle(store.packingLeftovers(in: list))
            XCTAssertEqual(settled.map(\.audioFileName), [name])
            XCTAssertEqual(settled.map(\.text), ["said"])
            XCTAssertEqual(DictationHistoryStore(directory: directory).load(), settled)
            XCTAssertEqual(files, [name])
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(store.audioURL(for: settled[0]))), old)

            XCTAssertEqual(try store.adopt(packed: store.pack([name])).map(\.audioFileName), [SoundPacking.name(for: name)])
            _ = try store.delete(store.load(), canComeBack: false)
            XCTAssertEqual(files, [])
        }
    }

    /// The old file is the damaged one: the list goes on naming the packed
    /// sound, and nothing is deleted.
    func testAPackedSoundStaysWhenTheOldOneIsDamaged() throws {
        let entry = try XCTUnwrap(store.record(text: "said", audio: voice("a.wav"), limit: 0).first)
        let name = try XCTUnwrap(entry.audioFileName), packed = SoundPacking.name(for: name)
        let old = try Data(contentsOf: XCTUnwrap(store.audioURL(for: entry)))
        let list = try store.adopt(packed: store.pack([name]))
        let whole = try Data(contentsOf: directory.appending(path: packed))
        for damaged in [Data(), Data("no sound".utf8), old.prefix(old.count / 2)] {
            try damaged.write(to: directory.appending(path: name))
            XCTAssertEqual(try store.settle(store.packingLeftovers(in: list)), list)
            XCTAssertEqual(files, [packed, name])
            XCTAssertEqual(try Data(contentsOf: directory.appending(path: packed)), whole)
        }
    }

    /// The list is damaged as well: what was recorded is believed, and a
    /// dictation that is deleted leaves neither of its files.
    func testADamagedListTakesTheOldSoundBeforeADamagedPackedOne() throws {
        let entry = try XCTUnwrap(store.record(text: "said", audio: voice("a.wav"), limit: 0).first)
        let name = try XCTUnwrap(entry.audioFileName)
        try Data("no sound".utf8).write(to: directory.appending(path: SoundPacking.name(for: name)))
        try Data("not a list".utf8).write(to: directory.appending(path: "history.json"))
        let mended = store.loadAtLaunch().entries
        XCTAssertEqual(mended.map(\.audioFileName), [name])
        _ = try store.delete(mended, canComeBack: false)
        XCTAssertEqual(files, [])
    }

    func testOnlySoundsNobodyAddedToSinceAreWaiting() throws {
        let now = Date()
        for (name, age) in [("new.wav", 60.0), ("old.wav", 100_000)] {
            _ = try store.record(text: name, audio: voice(name), limit: 0, date: now.addingTimeInterval(-age))
        }
        let list = store.load()
        let day = now.addingTimeInterval(-86_400)
        let old = try XCTUnwrap(list.first { $0.text == "old.wav" })
        XCTAssertEqual(DictationHistoryStore.unpacked(in: list, before: day), [try XCTUnwrap(old.audioFileName)])
        let continued = try store.append(text: "old.wav", audio: voice("more.wav"), words: [], to: old, now: now)
        XCTAssertEqual(DictationHistoryStore.unpacked(in: continued, before: day), [])
    }

    // MARK: - Dictations that never got their words

    /// One that Ramble was closed in the middle of comes back at its place in
    /// the list, with its sound, and says that nobody wrote it down yet.
    func testAnUnfinishedDictationStandsWhereItWasSpoken() throws {
        let now = Date()
        _ = try store.record(text: "before", audio: nil, limit: 0, date: now.addingTimeInterval(-3600))
        _ = try store.record(text: "after", audio: nil, limit: 0, date: now)
        let sound = try makeSound("recording-1.wav", spoken: now.addingTimeInterval(-600))

        let list = try store.takeUp(sound, limit: 0)

        XCTAssertEqual(list.map(\.text), ["after", "", "before"])
        XCTAssertEqual(list[1].isUnfinished, true)
        XCTAssertEqual(list[1].durationSeconds, 1)
        XCTAssertEqual(list[1].date.timeIntervalSince(now), -600, accuracy: 1)
        XCTAssertEqual(
            try store.audioURL(for: list[1]).map { try Data(contentsOf: $0) }, try Data(contentsOf: sound)
        )
        XCTAssertEqual(DictationHistoryStore(directory: directory).load(), list, "and it is there after quit")

        // Ramble ended before the file was gone from where it waited.
        XCTAssertEqual(try DictationHistoryStore(directory: directory).takeUp(sound, limit: 0), list)
    }

    /// Recognized again it is a dictation like any other, also when there was
    /// nothing to recognize.
    func testAnUnfinishedDictationIsFinishedOnceItWasRecognized() throws {
        for text in ["what I said", ""] {
            let list = try store.takeUp(makeSound("\(UUID().uuidString).wav", spoken: Date()), limit: 0)
            let changed = try XCTUnwrap(store.replaceText(text, for: list[0]).first)
            XCTAssertEqual(changed.text, text)
            XCTAssertNil(changed.isUnfinished)
            XCTAssertNotNil(store.audioURL(for: changed))
        }
    }

    /// Whoever keeps only a number of dictations: nothing here gives way to an
    /// unfinished one, and one without room is refused, so its file stays
    /// where it waited. That file is the only one there is.
    func testAnUnfinishedDictationWaitsUntilThereIsRoom() throws {
        let now = Date()
        _ = try store.record(text: "with words", audio: nil, limit: 1, date: now.addingTimeInterval(-7200))
        let older = try makeSound("recording-older.wav", spoken: now.addingTimeInterval(-3600))
        let newer = try makeSound("recording-newer.wav", spoken: now.addingTimeInterval(-600))

        for (first, second) in [(older, newer), (newer, older)] {
            let list = try store.takeUp(first, limit: 1)
            XCTAssertEqual(list.compactMap(\.audioFileName), [first.lastPathComponent])
            XCTAssertThrowsError(try store.takeUp(second, limit: 1), "it says that it has no place for it")
            XCTAssertEqual(store.load(), list, "and nothing gave way")
            XCTAssertNotNil(store.audioURL(for: try XCTUnwrap(list.first { $0.text.isEmpty })))

            let free = try store.delete(try XCTUnwrap(list.first { $0.text.isEmpty }))
            XCTAssertEqual(free.map(\.text), ["with words"])
            let taken = try store.takeUp(second, limit: 1)
            XCTAssertEqual(taken.compactMap(\.audioFileName), [second.lastPathComponent], "now there is room")
            _ = try store.delete(try XCTUnwrap(taken.first { $0.text.isEmpty }))
        }
    }

    /// A sound that cannot be played, or a list that cannot be written,
    /// changes nothing here, and the file stays where it waited.
    func testWhatCannotBeTakenUpLeavesTheListAsItWas() throws {
        let list = try store.record(text: "one", audio: nil, limit: 0)
        let noise = directory.appending(path: "../noise-\(UUID().uuidString).wav").standardizedFileURL
        try Data(repeating: 7, count: 64_000).write(to: noise)
        defer { try? FileManager.default.removeItem(at: noise) }
        XCTAssertThrowsError(try store.takeUp(noise, limit: 0))

        let sound = try makeSound("recording-2.wav", spoken: Date())
        let index = directory.appending(path: "history.json", directoryHint: .notDirectory)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: index.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: index.path) }
        XCTAssertThrowsError(try store.takeUp(sound, limit: 0))

        XCTAssertEqual(store.load(), list)
        XCTAssertTrue(FileManager.default.fileExists(atPath: noise.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sound.path))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: directory.appending(path: "recording-2.wav").path),
            "no copy that nothing names"
        )
    }

    /// The power went away before all of the sound was on the disk: the list
    /// shows the length of what is there.
    func testACutOffSoundIsAsLongAsWhatItHolds() throws {
        let sound = try makeSound("recording-cut.wav", spoken: Date())
        var data = try Data(contentsOf: sound)
        data.replaceSubrange(40..<44, with: withUnsafeBytes(of: UInt32(640_000).littleEndian) { Array($0) })
        try data.write(to: sound)
        XCTAssertEqual(try store.takeUp(sound, limit: 0).first?.durationSeconds, 1)
        try data.prefix(44).write(to: sound)
        XCTAssertNil(DictationHistoryStore.wavDurationSeconds(at: sound), "a head and nothing behind it")
    }

    /// One second of sound in a folder beside the store's own.
    private func makeSound(_ name: String, spoken: Date) throws -> URL {
        let folder = directory.appending(path: "waiting", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: name, directoryHint: .notDirectory)
        try writeAbandonedTestWAV(to: url, sampleBytes: 32_000)
        try FileManager.default.setAttributes([.creationDate: spoken], ofItemAtPath: url.path)
        return url
    }

    /// A truncated or hand-edited index must not take the app down.
    func testACorruptIndexReadsAsEmpty() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{ not json".utf8)
            .write(to: directory.appending(path: "history.json", directoryHint: .notDirectory))
        XCTAssertTrue(store.load().isEmpty)
    }

    /// An unreadable list is not an empty one. The next take used to write
    /// over it, and with it every dictation before.
    func testTheNextTakeDoesNotWriteOverAListItCannotRead() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let damaged = Data("[{ every word so far".utf8)
        try damaged.write(to: directory.appending(path: "history.json", directoryHint: .notDirectory))
        let orphan = directory.appending(path: "\(UUID().uuidString).wav", directoryHint: .notDirectory)
        try Data("sound".utf8).write(to: orphan)

        let entries = try store.record(text: "the next take", audio: nil, limit: 0)
        XCTAssertEqual(entries.map(\.text), ["the next take"])
        let aside = try XCTUnwrap(setAside.first)
        XCTAssertEqual(FileManager.default.contents(atPath: directory.appending(path: aside).path), damaged)

        // The person's own "Delete all" means that copy as well, and the sound
        // only it named.
        try store.deleteAll()
        XCTAssertEqual(setAside, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
    }

    /// "Keep dictations" counts for the copy of a damaged list too.
    func testACopyOfADamagedListGoesWithTheAgeOfItsWords() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("[{ words".utf8).write(to: directory.appending(path: "history.json", directoryHint: .notDirectory))
        let orphan = directory.appending(path: "\(UUID().uuidString).wav", directoryHint: .notDirectory)
        try Data("sound".utf8).write(to: orphan)
        let now = Date()
        let next = try XCTUnwrap(store.record(
            text: "the next take", audio: makeAudio("source.wav"), limit: 0, date: now.addingTimeInterval(1.5 * 86_400)
        ).first)
        XCTAssertEqual(setAside.count, 1)
        _ = try store.prune(olderThan: 86_400)
        XCTAssertEqual(setAside.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: orphan.path))
        _ = try store.prune(olderThan: 86_400, now: now.addingTimeInterval(2 * 86_400))
        XCTAssertEqual(setAside, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path), "no list names it any more")
        let sound = try XCTUnwrap(store.audioURL(for: next))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sound.path), "a dictation that is still listed keeps its sound")
    }

    private var setAside: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).filter { $0.contains("unreadable") }
    }

    /// A take that could not be taken off the list is still there to be heard.
    func testADeletionThatFailsLeavesTheSound() throws {
        let audio = try makeAudio("source.wav")
        let entry = try XCTUnwrap(store.record(text: "still here", audio: audio, limit: 0).first)
        let sound = try XCTUnwrap(store.audioURL(for: entry))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }

        XCTAssertThrowsError(try store.delete(entry))
        XCTAssertThrowsError(try store.deleteAll(), "a list that stays brings every word back")
        XCTAssertTrue(FileManager.default.fileExists(atPath: sound.path))
        XCTAssertEqual(store.load(), [entry])
    }

    /// A list that is there and cannot be read is not an empty one. The next
    /// dictation used to be written over all the others.
    func testAListThatCannotBeReadIsNeverWrittenOver() throws {
        _ = try store.record(text: "yesterday", audio: nil, limit: 0)
        let index = directory.appending(path: "history.json", directoryHint: .notDirectory)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: index.path)
        XCTAssertThrowsError(try store.record(text: "today", audio: makeAudio("a.wav"), limit: 0), "and the app says so")
        XCTAssertThrowsError(try store.prune(olderThan: 60))

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: index.path)
        XCTAssertEqual(store.load().map(\.text), ["yesterday"])
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(Set(names), ["a.wav", "history.json"], "nor is a second copy of the sound left behind")
    }

    /// After a dictation the folder is not searched, which takes the longer the
    /// more there is. What has aged goes all the same, with its sound.
    func testPruningWithoutASweepTakesOnlyWhatTheListNames() throws {
        _ = try store.record(text: "old", audio: makeAudio("old.wav"), limit: 0)
        let name = try XCTUnwrap(store.load().first?.audioFileName)
        let stray = directory.appending(path: "stray.wav", directoryHint: .notDirectory)
        try Data([1]).write(to: stray)
        let later = Date().addingTimeInterval(3_600)

        XCTAssertEqual(try store.prune(olderThan: 60, now: later, sweeping: false), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appending(path: name).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: stray.path))

        XCTAssertEqual(try store.prune(olderThan: 60, now: later), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: stray.path))
    }

    func testOneDamagedEntryDoesNotTakeTheOthersWithIt() throws {
        for text in ["one", "two", "three"] { _ = try store.record(text: text, audio: nil, limit: 0) }
        let index = directory.appending(path: "history.json", directoryHint: .notDirectory)
        var list = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: index)) as? [[String: Any]])
        list[1]["date"] = "yesterday"
        let damaged = try JSONSerialization.data(withJSONObject: list)
        try damaged.write(to: index)

        XCTAssertEqual(store.load().map(\.text), ["three", "one"])
        // The app does this at every start, and there is nothing to drop.
        _ = try store.prune(olderThan: 3_600)
        XCTAssertEqual(store.load().map(\.text), ["three", "one"])
        XCTAssertEqual(try store.record(text: "four", audio: nil, limit: 0).map(\.text), ["four", "three", "one"])
        func aside() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasPrefix("history-unreadable-") }
        }
        let kept = try XCTUnwrap(aside().first)
        XCTAssertEqual(try Data(contentsOf: directory.appending(path: kept)), damaged, "the damaged list is still there")

        try store.deleteAll()
        XCTAssertEqual(try aside(), [], "and goes when everything is deleted")
    }

    /// Its words went with the damaged entry, its sound did not: listed again,
    /// the dictation can be recognized again.
    func testTheSoundOfADamagedEntryIsListedAgain() throws {
        func sound(_ name: String) throws -> URL {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let writer = WAVWriter(url: directory.appending(path: name, directoryHint: .notDirectory))
            try writer.open()
            try writer.append([Float](repeating: 0.1, count: 16_000))
            return try writer.close()
        }
        let elsewhere = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: elsewhere) }
        try FileManager.default.moveItem(at: sound("a.wav"), to: elsewhere)
        let entry = try XCTUnwrap(try store.record(text: "said once", audio: elsewhere, limit: 0).first)
        let index = directory.appending(path: "history.json", directoryHint: .notDirectory)
        try Data("not a list".utf8).write(to: index)
        XCTAssertEqual(store.load(), [])

        let launch = store.loadAtLaunch(), mended = launch.entries
        XCTAssertTrue(launch.wasDamaged)
        XCTAssertEqual(mended.map(\.audioFileName), [entry.audioFileName])
        XCTAssertEqual(mended.map(\.text), [""])
        XCTAssertEqual(try XCTUnwrap(mended.first?.durationSeconds), 1, accuracy: 0.01)
        XCTAssertEqual(store.load(), mended, "and the list on the disk is whole again")
        XCTAssertEqual(store.loadAtLaunch().entries, mended, "nothing is listed twice")
        XCTAssertFalse(store.loadAtLaunch().wasDamaged, "and it is said once")
    }

    /// The copy of a damaged list holds words too. Deleting a dictation means
    /// them, and the words of the others stay.
    func testDeletingADictationTakesItOutOfADamagedListToo() throws {
        for text in ["one", "two", "three"] { _ = try store.record(text: text, audio: nil, limit: 0) }
        let index = directory.appending(path: "history.json", directoryHint: .notDirectory)
        var list = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: index)) as? [[String: Any]])
        list[1]["date"] = "yesterday"
        try JSONSerialization.data(withJSONObject: list).write(to: index)
        func aside() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: directory.path)
                .filter { $0.hasPrefix("history-unreadable-") }
                .map { String(decoding: try Data(contentsOf: directory.appending(path: $0)), as: UTF8.self) }
        }

        _ = try store.delete(try XCTUnwrap(store.loadAtLaunch().entries.first { $0.text == "three" }))
        let left = try XCTUnwrap(aside().first)
        XCTAssertFalse(left.contains("three"))
        XCTAssertTrue(left.contains("one") && left.contains("two"))

        // Half a list: no telling where the words of one dictation end.
        let one = try XCTUnwrap(store.load().first)
        let copy = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: directory.path).first { $0.hasPrefix("history-unreadable-") })
        try Data("[{\"id\":\"\(one.id.uuidString)\",\"text\":\"one".utf8).write(to: directory.appending(path: copy))
        _ = try store.delete(one)
        XCTAssertEqual(try aside(), [])
    }

    func testWhatWasAddedTodayDoesNotGoWithTheAgeOfItsDictation() throws {
        func sound(_ name: String) throws -> URL {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let writer = WAVWriter(url: directory.appending(path: name, directoryHint: .notDirectory))
            try writer.open()
            try writer.append([Float](repeating: 0.1, count: 8_000))
            return try writer.close()
        }
        let now = Date()
        let entry = try XCTUnwrap(try store.record(
            text: "the plan", audio: sound("a.wav"), limit: 0, date: now.addingTimeInterval(-6 * 86_400)
        ).first)
        _ = try store.append(text: "the plan and a change", audio: sound("b.wav"), words: [], to: entry, now: now)
        _ = try store.replaceText("The plan and a change", for: entry)

        XCTAssertEqual(try store.prune(olderThan: 7 * 86_400, now: now.addingTimeInterval(2 * 86_400)).count, 1)
        XCTAssertEqual(try store.prune(olderThan: 7 * 86_400, now: now.addingTimeInterval(8 * 86_400)).count, 0)
    }

    // MARK: - Word times

    private var wordFiles: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).filter { $0.hasSuffix(".words.json") }
    }

    /// The list is written whole at every take, so what is large about a take
    /// stays beside its sound: with every take kept for ever, the list grows
    /// for ever too.
    func testWordTimesAreKeptBesideTheSoundAndLeaveWithIt() throws {
        let words = [WordTimestamp(text: "hello", start: 0.1, end: 0.4), WordTimestamp(text: "there", start: 0.5, end: 0.9)]
        let entry = try XCTUnwrap(
            try store.record(text: "hello there", audio: try makeAudio("a.wav"), limit: 0, words: words).first
        )
        let list = String(decoding: try Data(contentsOf: directory.appending(path: "history.json")), as: UTF8.self)
        XCTAssertFalse(list.contains("\"words\""))
        XCTAssertEqual(DictationHistoryStore(directory: directory).words(for: entry), words)
        XCTAssertEqual(wordFiles.count, 1)

        // Another text or a star changes nothing about when it was said.
        _ = try store.replaceText("Hello there", for: entry)
        let starred = try XCTUnwrap(try store.setKept(true, for: entry).first)
        XCTAssertEqual(store.words(for: starred), words)

        _ = try store.delete(starred)
        XCTAssertTrue(wordFiles.isEmpty)
    }

    func testWordTimesLeaveWithATakeTheLimitOrTheAgeRemoves() throws {
        let words = [WordTimestamp(text: "one", start: 0, end: 0.3)]
        let now = Date()
        for age in [3.0, 2, 1] {
            _ = try store.record(
                text: "take \(age)", audio: try makeAudio("\(age).wav"), limit: 0,
                date: now.addingTimeInterval(-age * 86_400), words: words
            )
        }
        XCTAssertEqual(wordFiles.count, 3)
        _ = try store.applyLimit(2)
        XCTAssertEqual(wordFiles.count, 2)
        _ = try store.prune(olderThan: 1.5 * 86_400, now: now)
        XCTAssertEqual(wordFiles.count, 1)

        // Delete All means words no take names any more, too.
        try Data("[]".utf8).write(to: directory.appending(path: "\(UUID().uuidString).words.json"))
        try store.deleteAll()
        XCTAssertTrue(wordFiles.isEmpty)
    }

    /// 0.64 wrote the times into the list. They are read from there as before.
    func testWordTimesInAnOlderListAreStillFound() throws {
        let words = [WordTimestamp(text: "legacy", start: 0.2, end: 0.6)]
        let entry = HistoryEntry(date: Date(), text: "legacy", audioFileName: "old.wav", words: words)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode([entry]).write(to: directory.appending(path: "history.json"))
        XCTAssertEqual(store.words(for: try XCTUnwrap(store.load().first)), words)

        // And they are not lost when a new take rewrites the list.
        let entries = try store.record(text: "new", audio: nil, limit: 0)
        XCTAssertEqual(store.words(for: try XCTUnwrap(entries.last)), words)
    }

    /// A take whose list cannot be written is reported, as ever, and its words
    /// do not stay behind in a file nobody can find.
    func testAFailedWriteLeavesNoWordsBehind() throws {
        let audio = try makeAudio("a.wav")
        try FileManager.default.createDirectory(
            at: directory.appending(path: "history.json/in the way"), withIntermediateDirectories: true
        )
        XCTAssertThrowsError(try store.record(
            text: "hello", audio: audio, limit: 0, words: [WordTimestamp(text: "hello", start: 0, end: 1)]
        ))
        XCTAssertTrue(wordFiles.isEmpty)
    }

    func testOtherVoiceFlagRoundTripsAndStaysNilForOrdinaryEntries() throws {
        let held = try store.record(
            text: "Violet lanterns arrive at Copper Harbor", audio: nil, limit: 0, isOtherVoice: true
        )
        XCTAssertEqual(held.first?.isOtherVoice, true)
        XCTAssertEqual(store.load().first?.isOtherVoice, true)

        let normal = try store.record(text: "Fold the emerald map for Tuesday", audio: nil, limit: 0)
        XCTAssertNil(normal.first?.isOtherVoice)
        let reloaded = store.load()
        XCTAssertNil(reloaded.first?.isOtherVoice)
        XCTAssertEqual(reloaded.last?.isOtherVoice, true)
    }
}

/// Starred dictations, and the promise they carry.
final class KeptHistoryEntryTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func store() -> DictationHistoryStore {
        DictationHistoryStore(directory: directory)
    }

    /// A star is a promise that the dictation stays. A promise a later
    /// dictation can break is not one, so a starred entry neither counts
    /// against the limit nor falls out of it.
    func testStarredEntriesSurviveTheLimit() throws {
        let store = store()
        // Written oldest-last, the way the store keeps them.
        for index in 0..<6 {
            _ = try store.record(
                text: "dictation \(index)",
                audio: nil,
                limit: 100,
                date: Date(timeIntervalSince1970: Double(1000 + index))
            )
        }
        // Star the oldest, which is the first the limit would evict.
        let oldest = try XCTUnwrap(store.load().last)
        _ = try store.setKept(true, for: oldest)

        let kept = try store.applyLimit(2)

        XCTAssertTrue(
            kept.contains { $0.id == oldest.id },
            "the starred one is the oldest and would have been evicted first"
        )
        XCTAssertEqual(
            kept.filter { !$0.isKept }.count,
            2,
            "the limit still counts ordinary dictations, and only those"
        )
    }

    /// A new dictation trims the list the same way: the starred entry stays,
    /// with its audio, however many takes come after it.
    func testANewDictationNeverEvictsAStarredOne() throws {
        let store = store()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let audio = directory.appending(path: "keep.wav", directoryHint: .notDirectory)
        try Data("fake wav".utf8).write(to: audio)
        _ = try store.record(text: "keep me", audio: audio, limit: 2)
        let starred = try XCTUnwrap(store.load().first)
        _ = try store.setKept(true, for: starred)

        for index in 0..<5 {
            _ = try store.record(text: "dictation \(index)", audio: nil, limit: 2)
        }

        let entries = store.load()
        let kept = try XCTUnwrap(entries.first { $0.id == starred.id }, "five later takes pushed out a starred one")
        XCTAssertNotNil(kept.audioFileName)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.audioURL(for: kept)?.path ?? ""), "its audio was deleted")
        XCTAssertEqual(entries.filter { !$0.isKept }.count, 2)
    }

    /// Re-running recognition replaces the text and nothing else.
    ///
    /// The audio has to survive, or a second attempt would be impossible; the
    /// star has to survive, or re-running a kept dictation would quietly
    /// unprotect it.
    func testReRecognisingKeepsTheAudioAndTheStar() throws {
        let store = store()
        _ = try store.record(text: "as first heard", audio: nil, limit: 10)
        let entry = try XCTUnwrap(store.load().first)
        _ = try store.setKept(true, for: entry)

        let updated = try store.replaceText("after the dictionary changed", for: entry)
        let changed = try XCTUnwrap(updated.first { $0.id == entry.id })

        XCTAssertEqual(changed.text, "after the dictionary changed")
        XCTAssertEqual(changed.audioFileName, entry.audioFileName)
        XCTAssertTrue(changed.isKept, "re-running must not unprotect a kept dictation")
        XCTAssertEqual(changed.date, entry.date, "it is the same dictation, at the same time")
    }

    /// A history written before stars existed must still load. A store that
    /// refused its own older files would lose the dictations this is for.
    func testAHistoryWrittenBeforeStarsStillLoads() throws {
        let older = """
        [{"id":"\(UUID().uuidString)","date":0,"text":"from an older build","audioFileName":null}]
        """
        try older.write(
            to: directory.appending(path: "history.json"),
            atomically: true,
            encoding: .utf8
        )

        let loaded = store().load()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.text, "from an older build")
        XCTAssertEqual(loaded.first?.isKept, false)
    }

    /// The kind of app a take went to stays with it, so recognizing it again
    /// shapes the text the same way, and the new text is stored the way a
    /// take's text is.
    func testTheAppKindStaysWithTheEntryAndReRecognitionIsTrimmedLikeATake() throws {
        let store = store()
        _ = try store.record(text: "Dear John.", audio: nil, limit: 10, appCategory: .mail)
        let entry = try XCTUnwrap(DictationHistoryStore(directory: directory).load().first)
        XCTAssertEqual(entry.appCategory, .mail)

        let updated = try store.replaceText("Dear John,\n\nthanks. ", for: entry)
        let changed = try XCTUnwrap(updated.first { $0.id == entry.id })
        XCTAssertEqual(changed.appCategory, .mail)
        XCTAssertEqual(changed.text, "Dear John,\n\nthanks.")
    }

    /// A history written before the app kind was kept, or by a later version
    /// that knows a kind this one does not, still loads; such an entry is
    /// recognized again verbatim, as it always was.
    func testAHistoryWithoutAKnownAppKindStillLoads() throws {
        let older = """
        [{"id":"\(UUID().uuidString)","date":0,"text":"from an older build","audioFileName":null},
         {"id":"\(UUID().uuidString)","date":0,"text":"from a newer build","audioFileName":null,"appCategory":"hologram"}]
        """
        try older.write(
            to: directory.appending(path: "history.json"),
            atomically: true,
            encoding: .utf8
        )

        let loaded = store().load()
        XCTAssertEqual(loaded.map(\.text), ["from an older build", "from a newer build"])
        XCTAssertEqual(loaded.map(\.appCategory), [nil, nil])
    }

    func testMetadataAndWavDurationAreRecordedAndPreservedAcrossReRecognition() throws {
        let store = store()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let wavURL = directory.appending(path: "valid.wav", directoryHint: .notDirectory)
        // 16 kHz, 16-bit mono PCM WAV with 1.5 s (24,000 samples = 48,000 payload bytes)
        let dataBytes: UInt32 = 48_000
        var header = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { header.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { header.append(contentsOf: $0) } }
        header.append(contentsOf: "RIFF".utf8); u32(36 + dataBytes)
        header.append(contentsOf: "WAVEfmt ".utf8); u32(16); u16(1); u16(1)
        u32(16_000); u32(32_000); u16(2); u16(16)
        header.append(contentsOf: "data".utf8); u32(dataBytes)
        header.append(Data(count: Int(dataBytes)))
        try header.write(to: wavURL)

        _ = try store.record(
            text: "Check billing.ts",
            audio: wavURL,
            limit: 10,
            appCategory: .codeEditor,
            language: "en",
            appName: "Cursor"
        )
        let entry = try XCTUnwrap(DictationHistoryStore(directory: directory).load().first)
        XCTAssertEqual(entry.appName, "Cursor")
        XCTAssertEqual(entry.language, "en")
        XCTAssertEqual(entry.durationSeconds ?? 0, 1.5, accuracy: 0.001)

        let updated = try store.replaceText("Check @src/billing.ts", for: entry)
        let changed = try XCTUnwrap(updated.first { $0.id == entry.id })
        XCTAssertEqual(changed.appName, "Cursor")
        XCTAssertEqual(changed.language, "en")
        XCTAssertEqual(changed.durationSeconds ?? 0, 1.5, accuracy: 0.001)
    }

    func testReplaceTextUpdatesOrClearsLanguageWhenProvided() throws {
        let store = store()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let audio = directory.appending(path: "empty.wav", directoryHint: .notDirectory)
        try Data("RIFF".utf8).write(to: audio)
        let entry = try XCTUnwrap(store.record(text: "", audio: audio, limit: 10, language: "en").first)
        XCTAssertEqual(entry.language, "en")

        let russian = try XCTUnwrap(
            store.replaceText("Положи синий конверт на стол", for: entry, language: .some("ru")).first
        )
        XCTAssertEqual(russian.language, "ru")

        let cleared = try XCTUnwrap(
            store.replaceText("Да", for: russian, language: .some(nil)).first
        )
        XCTAssertNil(cleared.language)
    }
}
