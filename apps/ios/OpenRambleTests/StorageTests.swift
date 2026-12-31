import DictationCore
import LocalASR
import OpenRambleKit
import XCTest
@testable import OpenRamble

final class WaveFileTests: XCTestCase {
    private var url: URL!

    override func setUp() {
        url = URL.temporaryDirectory.appending(path: "wave-\(UUID().uuidString).wav")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: url)
    }

    func testTheFileGivesBackExactlyWhatTheAppHeard() throws {
        let spoken = speech(seconds: 1.5)
        let stored = spoken.map(WaveFileWriter.stored)
        let writer = try WaveFileWriter(url: url)
        // In uneven chunks, as a microphone hands them over.
        try writer.append(Array(stored[..<1_000]))
        try writer.append(Array(stored[1_000..<17_000]))
        try writer.append(Array(stored[17_000...]))
        writer.close()

        let read = try AudioFileReader().samples(from: url)

        XCTAssertEqual(writer.frames, 24_000)
        XCTAssertEqual(read, stored.map(WaveFileWriter.heard), "a take written again hears the same audio as the page did")
    }

    func testATakeEndedMidSentenceStillOpens() throws {
        let stored = speech(seconds: 2.125).map(WaveFileWriter.stored)
        let writer = try WaveFileWriter(url: url)
        try writer.append(Array(stored[..<20_000]))
        try writer.append(Array(stored[20_000...]))
        // The app is ended here: `close()` is never called.

        let read = try AudioFileReader().samples(from: url)

        XCTAssertGreaterThanOrEqual(read.count, stored.count - 16_000, "all but the last second at most")
        XCTAssertEqual(read, Array(stored.map(WaveFileWriter.heard).prefix(read.count)))
    }

    func testLoudSamplesAreClippedNotWrapped() {
        XCTAssertEqual(WaveFileWriter.stored(2), 32_767)
        XCTAssertEqual(WaveFileWriter.stored(-2), -32_767)
        XCTAssertEqual(WaveFileWriter.stored(0), 0)
    }

    func testAnEmptyTakeIsAValidFile() throws {
        try WaveFileWriter(url: url).close()
        XCTAssertEqual(FileManager.default.contents(atPath: url.path), WaveFileWriter.header(frames: 0))
        XCTAssertEqual(WaveFileWriter.header(frames: 0).count, 44)
    }
}

@MainActor
final class WordBookTests: XCTestCase {
    private var folder: URL!
    private var file: URL { folder.appending(path: "words.json") }

    override func setUp() async throws {
        folder = URL.temporaryDirectory.appending(path: "words-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testAWordIsKeptInTheFormatTheMacReads() throws {
        let book = WordBook(fileURL: file)
        XCTAssertTrue(book.add(spoken: "century", written: "Sentry"))

        let onDisk = try DictionaryTransfer.read(try XCTUnwrap(FileManager.default.contents(atPath: file.path)))
        XCTAssertEqual(onDisk.map(\.spoken), ["century"])
        XCTAssertEqual(onDisk.map(\.written), ["Sentry"])
        XCTAssertEqual(WordBook(fileURL: file).entries.map(\.written), ["Sentry"], "and is there at the next launch")
    }

    func testAWordWithOnlyItsSpellingIsHeardAsWritten() {
        let book = WordBook(fileURL: file)
        XCTAssertTrue(book.add(spoken: "  ", written: " OpenRamble "))
        XCTAssertEqual(book.entries.map(\.spoken), ["OpenRamble"])
        XCTAssertEqual(book.entries.map(\.written), ["OpenRamble"])
        XCTAssertFalse(book.add(spoken: "anything", written: "  "), "nothing to write is nothing to add")
    }

    func testTheSameSpokenWordIsChangedNotAddedTwice() {
        let book = WordBook(fileURL: file)
        book.add(spoken: "wiseman", written: "Wiseman")
        XCTAssertTrue(book.add(spoken: "Wiseman", written: "Mik Wiseman"))
        XCTAssertEqual(book.entries.map(\.written), ["Mik Wiseman"])
        XCTAssertFalse(book.add(spoken: "Wiseman", written: "Mik Wiseman"), "already so")
    }

    func testLargeOfflineTransferRetainsVariantsAndLateWords() throws {
        let entries = (1...250).map { DictionaryReplacement(spoken: "team number \($0)", written: "Team\($0)") }
        let data = try DictionaryTransfer.export(entries + [DictionaryReplacement(spoken: "team last", written: "Team250")])
        let book = WordBook(fileURL: file)
        XCTAssertEqual(try book.merge(file: data).added, 251)
        XCTAssertEqual(try book.merge(file: data).added, 0)
        let restored = WordBook(fileURL: file)
        XCTAssertEqual(restored.entries.count, 251)
        let polish = Polish(replacements: restored.entries)
        XCTAssertEqual(polish.vocabulary.count, 250)
        XCTAssertTrue(polish.vocabulary.contains("Team250"))
        XCTAssertTrue(polish("team last").contains("Team250"))
    }

    func testAFileFromTheMacIsMergedIn() throws {
        let book = WordBook(fileURL: file)
        book.add(spoken: "century", written: "Sentry")
        let fromMac = try DictionaryTransfer.export([
            DictionaryReplacement(spoken: "century", written: "Sentry.io"),
            DictionaryReplacement(spoken: "open ramble", written: "OpenRamble", noAcousticBoost: true),
        ])

        let result = try book.merge(file: fromMac)

        XCTAssertEqual(result.added, 1)
        XCTAssertEqual(result.updated, 1)
        XCTAssertEqual(book.entries.map(\.written), ["Sentry.io", "OpenRamble"])
        XCTAssertEqual(book.entries.last?.noAcousticBoost, true, "the Mac's finer settings survive the trip")
        XCTAssertThrowsError(try book.merge(file: Data("{\"other\": 1}".utf8))) { error in
            XCTAssertEqual(error as? DictionaryTransfer.TransferError, .notADictionaryFile)
        }
    }

    func testRemovingAWordAndHearingAboutEveryChange() {
        let book = WordBook(fileURL: file)
        var heard: [[String]] = []
        book.onChange = { replacements, _ in heard.append(replacements.map(\.written)) }
        book.add(spoken: "a", written: "Alpha")
        book.add(spoken: "b", written: "Beta")
        book.remove(book.entries[0].id)

        XCTAssertEqual(heard, [["Alpha"], ["Alpha", "Beta"], ["Beta"]])
        XCTAssertEqual(WordBook(fileURL: file).entries.map(\.written), ["Beta"])
    }

    func testVoiceSnippetsRoundTripAndExport() throws {
        let book = WordBook(fileURL: file)
        XCTAssertTrue(book.addSnippet(trigger: "my calendar", expansion: "https://cal.com/mik"))
        XCTAssertEqual(WordBook(fileURL: file).snippets.map(\.expansion), ["https://cal.com/mik"])

        let exported = try book.exported()
        let secondFile = folder.appending(path: "words-2.json")
        let second = WordBook(fileURL: secondFile)
        let merged = try second.merge(file: exported)
        XCTAssertEqual(merged.added, 1)
        XCTAssertEqual(second.snippets.map(\.trigger), ["my calendar"])
    }

    func testWordsFromOtherDevicesTakeThePlaceOfThoseHere() throws {
        let book = WordBook(fileURL: file)
        book.add(spoken: "", written: "Sentry")
        XCTAssertTrue(book.addSnippet(trigger: "my link", expansion: "https://openramble.org"))
        var learned: [String] = []
        var edits = 0
        book.onChange = { words, _ in learned = words.map(\.written) }
        book.onEdit = { edits += 1 }

        try book.replace([DictionaryReplacement(spoken: "codex", written: "Codex")], snippets: [])
        XCTAssertEqual(learned, ["Codex"], "the speech model listens for the new words")
        XCTAssertEqual(edits, 0, "what the others said is not told to them again")
        XCTAssertEqual(WordBook(fileURL: file).entries.map(\.written), ["Codex"])
        XCTAssertTrue(WordBook(fileURL: file).snippets.isEmpty)

        book.add(spoken: "", written: "Antigravity")
        XCTAssertEqual(edits, 1)
    }

    func testALockedBookIsReadAgainAndNotTakenForAnEmptyOne() throws {
        try WordBook(fileURL: file).replace([DictionaryReplacement(spoken: "codex", written: "Codex")], snippets: [])
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        let book = WordBook(fileURL: file)
        XCTAssertTrue(book.isUnread)
        XCTAssertTrue(book.entries.isEmpty)

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        book.readAgain()
        XCTAssertFalse(book.isUnread)
        XCTAssertEqual(book.entries.map(\.written), ["Codex"])
    }

    func testABookThatCannotBeReadIsSetAsideNotOverwritten() throws {
        try Data("not json".utf8).write(to: file)
        let book = WordBook(fileURL: file)

        XCTAssertTrue(book.entries.isEmpty)
        XCTAssertTrue(book.isUnread)
        XCTAssertNotNil(book.failure)
        let kept = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertEqual(kept.filter { $0.hasPrefix("words-unreadable-") }.count, 1)
    }
}

final class KeyboardBridgeTests: XCTestCase {
    private var container: URL!

    override func setUpWithError() throws {
        container = URL.temporaryDirectory.appending(path: "keyboard-bridge-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: container)
    }

    func testTheKeyboardReadsTheLanguagesTheAppSaved() {
        XCTAssertEqual(KeyboardBridge.loadLanguages(container: container), [], "nobody said")
        KeyboardBridge.saveLanguages(["en", "ru"], container: container)
        XCTAssertEqual(KeyboardBridge.loadLanguages(container: container), ["en", "ru"])
        KeyboardBridge.saveLanguages([], container: container)
        XCTAssertEqual(KeyboardBridge.loadLanguages(container: container), [])
    }

    /// The keyboard took a file that was missing, broken or old for "Everyone", and listened to
    /// everyone though "Only me" was on. Only a file that says so may start it without a question.
    func testTheKeyboardAsksWheneverItCannotTellWhetherTheLockIsOn() throws {
        func start() -> KeyboardStart {
            let locked = KeyboardBridge.loadSnapshot(container: container).requiresHostDictation
            return KeyboardStart(fullAccess: true, model: true, locked: locked)
        }
        XCTAssertEqual(start(), .confirmWithoutLock, "the app wrote nothing yet")
        let folder = try XCTUnwrap(KeyboardBridge.bridgeDirectory(container: container))
        for broken in ["", "{", #"{"recentTakes":[],"snippets":[],"isModelReady":true}"#] {
            try Data(broken.utf8).write(to: folder.appending(path: "snapshot.json"))
            XCTAssertEqual(start(), .confirmWithoutLock, broken)
        }
        KeyboardBridge.saveSnapshot(.init(requiresHostDictation: false), container: container)
        XCTAssertEqual(start(), .inPlace)

        // A full disk: the lock goes on, and the file of before still says that everyone is heard.
        var room = rlimit()
        getrlimit(RLIMIT_FSIZE, &room)
        let before = signal(SIGXFSZ, SIG_IGN)
        var none = rlimit(rlim_cur: 0, rlim_max: room.rlim_max)
        setrlimit(RLIMIT_FSIZE, &none)
        KeyboardBridge.saveSnapshot(.init(requiresHostDictation: true), container: container)
        setrlimit(RLIMIT_FSIZE, &room)
        signal(SIGXFSZ, before)
        XCTAssertEqual(start(), .confirmWithoutLock, "the lock could not be written down")

        KeyboardBridge.saveSnapshot(.init(requiresHostDictation: true), container: container)
        XCTAssertEqual(start(), .confirmWithoutLock)
    }

    func testSnapshotAndOneShotPendingInsertionRoundTrip() {
        let snapshot = KeyboardBridge.Snapshot(
            recentTakes: [KeyboardBridge.RecentTake(id: UUID(), text: "Hello from iPhone", recordedAt: Date())],
            snippets: [KeyboardBridge.Snippet(id: UUID(), trigger: "my calendar", expansion: "https://cal.com/mik")],
            isModelReady: true
        )
        KeyboardBridge.saveSnapshot(snapshot, container: container)
        let loaded = KeyboardBridge.loadSnapshot(container: container)
        XCTAssertEqual(loaded.recentTakes.map(\.text), ["Hello from iPhone"])
        XCTAssertEqual(loaded.snippets.map(\.expansion), ["https://cal.com/mik"])
        XCTAssertTrue(loaded.isModelReady)

        let now = Date()
        KeyboardBridge.writePendingInsertion("Dictated sentence.", now: now, container: container)
        XCTAssertEqual(KeyboardBridge.consumePendingInsertion(maxAge: 300, now: now.addingTimeInterval(10), container: container), "Dictated sentence.")
        XCTAssertNil(KeyboardBridge.consumePendingInsertion(maxAge: 300, now: now.addingTimeInterval(11), container: container), "one-shot consumption clears pending text")

        KeyboardBridge.writePendingInsertion("Stale text.", now: now, container: container)
        XCTAssertNil(KeyboardBridge.consumePendingInsertion(maxAge: 30, now: now.addingTimeInterval(60), container: container), "expired text must not surprise the user later")
    }
}
