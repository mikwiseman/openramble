import DictationCore
import LocalASR
import XCTest

/// One switch for each language: on downloads its better model, off deletes it.
@MainActor
final class LanguageModelRowTests: XCTestCase {
    // MARK: What the row says

    func testTheRowSaysWhatOneGetsAndHowBigItIsBeforeAnythingIsDownloaded() {
        let off = LanguageModelRowPlan(.russian, .off, megabytes: 867)
        XCTAssertEqual(off.title, "More accurate Russian")
        XCTAssertEqual(off.hint, SecondEarWords.whatItDoes)
        XCTAssertEqual(off.size, "867 MB")
        XCTAssertFalse(off.isOn)
        XCTAssertTrue(off.canSwitch)
        XCTAssertEqual(LanguageModelRowPlan(.english, .off, megabytes: 995).hint, SecondEarWords.writesEnglish)
    }

    /// On the first start every language is one short sentence. The English one was
    /// taught whispers and says so.
    func testOnTheFirstStartEveryLanguageIsOneShortSentence() {
        let sentences: [SecondEar.Language: String] = [
            .russian: "Optional. Fewer mistakes, and your text comes a moment later.",
            .english: "Optional. Fewer mistakes, also when you whisper. Your text comes a moment later.",
        ]
        for (language, sentence) in sentences {
            let plan = LanguageModelRowPlan(language, .off, megabytes: 900, isFirstStart: true)
            XCTAssertEqual(plan.hint, sentence)
            XCTAssertEqual(plan.size, "900 MB")
        }
    }

    func testTheRowShowsHowFarADownloadIs() {
        let waiting = LanguageModelRowPlan(.english, .waiting(isNext: false), megabytes: 995)
        XCTAssertTrue(waiting.isOn)
        XCTAssertEqual(waiting.progressLabel, "0 of 995 MB")
        XCTAssertEqual(waiting.hint, "Available once the model has downloaded.")
        XCTAssertEqual(
            LanguageModelRowPlan(.english, .waiting(isNext: true), megabytes: 995).hint, SecondEarWords.writesEnglish
        )

        let half = LanguageModelRowPlan(
            .english, .downloading(receivedBytes: 500_000_000, totalBytes: 1_000_000_000), megabytes: 1000
        )
        XCTAssertEqual(half.progress, 0.5)
        XCTAssertEqual(half.progressLabel, "500 of 1000 MB")
        // Nothing is here yet, so nothing is asked.
        XCTAssertFalse(half.asksBeforeOff)
        XCTAssertNil(half.size)
    }

    func testOffAsksOnlyWhereItDeletes() {
        let on = LanguageModelRowPlan(.russian, .on(isManaged: true), megabytes: 867)
        XCTAssertTrue(on.isOn && on.canSwitch && on.asksBeforeOff)
        // What was put there by hand can't be fetched again, so no click deletes it.
        let placed = LanguageModelRowPlan(.russian, .on(isManaged: false), megabytes: 867)
        XCTAssertTrue(placed.isOn)
        XCTAssertFalse(placed.canSwitch)
        let damaged = LanguageModelRowPlan(.russian, .damaged(nil), megabytes: 867)
        XCTAssertTrue(damaged.canRetry && damaged.asksBeforeOff && damaged.isProblem)
        let failed = LanguageModelRowPlan(.russian, .failed("Not enough disk space."), megabytes: 867)
        XCTAssertEqual(failed.hint, "Not enough disk space. Dictation keeps working without it.")
        XCTAssertFalse(failed.isOn)
        XCTAssertTrue(failed.canSwitch)
        let noSpace = LanguageModelRowPlan(.russian, .damaged("Not enough disk space."), megabytes: 867)
        XCTAssertEqual(noSpace.hint, "Not enough disk space. Dictation keeps working without it.")
        XCTAssertTrue(noSpace.isOn && noSpace.canRetry)
        XCTAssertFalse(LanguageModelRowPlan(.russian, .removing, megabytes: 867).isOn)
    }

    // MARK: One after the other

    func testTheSecondOneWaitsForTheFirst() async throws {
        let pack = try await makePack()
        pack.switchOn(.russian)
        pack.switchOn(.english)
        try await waitUntil { self.downloads.names == ["russian.bin"] }
        XCTAssertEqual(pack.model(for: .english), .waiting(isNext: true))
        downloads.deliver("russian.bin")
        try await waitUntil { pack.model(for: .russian) == .on(isManaged: true) }
        try await waitUntil { self.downloads.names == ["russian.bin", "english.bin"] }
        downloads.deliver("english.bin")
        try await waitUntil { pack.model(for: .english) == .on(isManaged: true) && pack.asked == [] }
        // They have rows of their own and are no "extra models".
        XCTAssertEqual(pack.summary.removableItems, [])
        XCTAssertFalse(pack.summary.showsInModelsList)
    }

    func testRamblesOwnModelComesFirst() async throws {
        let pack = try await makePack()
        let own = Noted(false)
        pack.mayFetchModels = { own.value }
        pack.switchOn(.russian)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(downloads.names, [])
        XCTAssertEqual(pack.model(for: .russian), .waiting(isNext: false))
        own.value = true
        pack.goOn()
        try await waitUntil { self.downloads.names == ["russian.bin"] }
        downloads.deliver("russian.bin")
        try await waitUntil { pack.model(for: .russian) == .on(isManaged: true) }
    }

    func testOffStopsWhatIsOnItsWayAndTheNextOneGoesOn() async throws {
        let pack = try await makePack()
        pack.switchOn(.russian)
        pack.switchOn(.english)
        try await waitUntil { self.downloads.names == ["russian.bin"] }
        pack.switchOff(.russian)
        try await waitUntil { self.downloads.names == ["russian.bin", "english.bin"] }
        XCTAssertEqual(pack.model(for: .russian), .off)
        // One that only waits never begins.
        pack.switchOn(.russian)
        pack.switchOff(.russian)
        XCTAssertEqual(pack.asked, [[.englishHelper]])
        try await waitUntil { pack.model(for: .russian) == .off }
        downloads.deliver("english.bin")
        try await waitUntil { pack.model(for: .english) == .on(isManaged: true) }
        XCTAssertEqual(downloads.names, ["russian.bin", "english.bin"])
    }

    /// The other model for Russian takes the row and its switch. What was coming
    /// stops, and what is here stays for the way back.
    func testTheOtherModelForRussianTakesTheRow() async throws {
        let pack = try await makePack()
        pack.switchOn(.russian)
        try await waitUntil { self.downloads.names == ["russian.bin"] }
        pack.useRussian(.otherRussianHelper)
        XCTAssertEqual(pack.model(for: .russian), .off)
        XCTAssertEqual(pack.asked, [])

        pack.useRussian(.russianHelper)
        pack.switchOn(.russian)
        try await waitUntil { self.downloads.count == 2 }
        downloads.deliver("russian.bin")
        try await waitUntil { pack.model(for: .russian) == .on(isManaged: true) && pack.asked == [] }
        pack.useRussian(.otherRussianHelper)
        XCTAssertEqual(pack.model(for: .russian), .off)
        pack.useRussian(.russianHelper)
        XCTAssertEqual(pack.model(for: .russian), .on(isManaged: true))
    }

    func testOffDeletesOneWhileTheOtherIsStillComing() async throws {
        let pack = try await makePack()
        pack.switchOn(.russian)
        try await waitUntil { self.downloads.names == ["russian.bin"] }
        downloads.deliver("russian.bin")
        try await waitUntil { pack.model(for: .russian) == .on(isManaged: true) }
        try await waitUntil { pack.readyFiles[.russianHelper] != nil }
        let file = try XCTUnwrap(pack.readyFiles[.russianHelper])
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))

        pack.switchOn(.english)
        try await waitUntil { self.downloads.names.count == 2 }
        pack.switchOff(.russian)
        try await waitUntil { pack.model(for: .russian) == .off }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        downloads.deliver("english.bin")
        try await waitUntil { pack.model(for: .english) == .on(isManaged: true) }
        XCTAssertEqual(downloads.names.count, 2)
    }

    func testAFailureStaysOnItsOwnRow() async throws {
        let pack = try await makePack()
        pack.switchOn(.russian)
        pack.switchOn(.english)
        try await waitUntil { self.downloads.names == ["russian.bin"] }
        downloads.fail("russian.bin")
        try await waitUntil { self.downloads.names.last == "english.bin" }
        guard case .failed = pack.model(for: .russian) else { return XCTFail("The failure is not told") }
        XCTAssertFalse(pack.summary.showsQuietRow)
        pack.switchOn(.russian)
        XCTAssertEqual(pack.model(for: .russian), .waiting(isNext: true))
        downloads.deliver("english.bin")
        try await waitUntil { self.downloads.names.last == "russian.bin" }
        downloads.deliver("russian.bin")
        try await waitUntil { pack.model(for: .russian) == .on(isManaged: true) }
    }

    /// The person's last click counts, however fast it came.
    func testOffAndOnAgainAtOnceStillBringsIt() async throws {
        let pack = try await makePack()
        pack.switchOn(.russian)
        try await waitUntil { self.downloads.names == ["russian.bin"] }
        pack.switchOff(.russian)
        pack.switchOn(.russian)
        try await waitUntil { self.downloads.count == 2 }
        XCTAssertEqual(pack.asked, [[.russianHelper]])
        downloads.deliver("russian.bin")
        try await waitUntil { pack.model(for: .russian) == .on(isManaged: true) && pack.asked == [] }
    }

    /// Two are deleted and one of them is wanted again: it comes after both are gone.
    func testOneComesAgainOnlyAfterEverythingIsDeleted() async throws {
        let pack = try await makePack()
        // A row says "on" a moment before the download behind it is put away.
        let arrived = Noted(0)
        pack.onFilesChanged = { _ in arrived.value += 1 }
        for (language, name) in [(SecondEar.Language.russian, "russian.bin"), (.english, "english.bin")] {
            pack.switchOn(language)
            try await waitUntil { self.downloads.names.last == name }
            downloads.deliver(name)
            try await waitUntil { pack.model(for: language) == .on(isManaged: true) }
        }
        try await waitUntil { arrived.value == 2 }
        // How many downloads had begun when each deletion was over.
        let begun = Noted<[Int]>([])
        pack.onFilesChanged = { _ in
            try? await Task.sleep(for: .milliseconds(100))
            begun.value.append(self.downloads.count)
        }
        pack.switchOff(.russian)
        pack.switchOff(.english)
        pack.switchOn(.russian)
        try await waitUntil { self.downloads.count == 3 }
        XCTAssertEqual(begun.value, [2, 2])
        XCTAssertEqual(pack.model(for: .english), .off)
        downloads.deliver("russian.bin")
        try await waitUntil { pack.model(for: .russian) == .on(isManaged: true) }
        XCTAssertEqual(pack.model(for: .english), .off)
    }

    func testADownloadStartsAgainAfterARestart() async throws {
        let name = "language-models-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let before = try await makePack(wishes: defaults)
        before.switchOn(.russian)
        try await waitUntil { self.downloads.count == 1 }
        XCTAssertEqual(defaults.stringArray(forKey: VoicePackController.wishesKey), ["russian"])

        // Ramble quits in the middle. The next one finds the wish and nothing else.
        root = root.appending(path: "next")
        defer { root = root.deletingLastPathComponent() }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let first = downloads!
        defer { first.stop() }
        downloads = DownloadsByHand(folder: root)
        let after = try await makePack(wishes: defaults)
        try await waitUntil { self.downloads.names == ["russian.bin"] }
        downloads.deliver("russian.bin")
        try await waitUntil { after.model(for: .russian) == .on(isManaged: true) && after.asked == [] }
        XCTAssertNil(defaults.object(forKey: VoicePackController.wishesKey))

        // Switched off is no wish, and neither is what is here already.
        let last = try await makePack(wishes: defaults)
        XCTAssertEqual(last.asked, [])
    }

    /// A disk can lose a part of a file and keep its size and its time.
    func testAFileTheEngineRefusesSaysSoAndCanBeFetchedAgain() async throws {
        let pack = try await makePack()
        pack.switchOn(.russian)
        try await waitUntil { self.downloads.count == 1 }
        downloads.deliver("russian.bin")
        try await waitUntil { pack.model(for: .russian) == .on(isManaged: true) }
        try await waitUntil { pack.readyFiles[.russianHelper] != nil }
        let file = try XCTUnwrap(pack.readyFiles[.russianHelper])
        let handle = try FileHandle(forWritingTo: file)
        try handle.write(contentsOf: Data([1]))
        try handle.close()
        pack.doubt(.russian)
        try await waitUntil { pack.model(for: .russian) == .damaged(nil) }
        pack.switchOn(.russian)
        try await waitUntil { self.downloads.count == 2 }
        downloads.deliver("russian.bin")
        try await waitUntil { pack.model(for: .russian) == .on(isManaged: true) }
        try await waitUntil { pack.readyFiles[.russianHelper] != nil }
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(pack.readyFiles[.russianHelper])), Data([0]))
    }

    /// The click counts at once, not when the disk has followed.
    func testTheSwitchFollowsTheClickAndNotTheDisk() async throws {
        let pack = try await makePack()
        pack.switchOn(.russian)
        try await waitUntil { self.downloads.count == 1 }
        pack.switchOff(.russian)
        XCTAssertEqual(pack.model(for: .russian), .removing)
        pack.switchOn(.russian)
        XCTAssertEqual(pack.model(for: .russian), .waiting(isNext: true))
        pack.switchOff(.russian)
        XCTAssertEqual(pack.model(for: .russian), .removing)
        try await waitUntil { pack.model(for: .russian) == .off }
        XCTAssertEqual(downloads.count, 1)
    }

    /// Damaged, asked for anew, and still waiting: off takes the old files too.
    func testOffDeletesADamagedOneThatWaits() async throws {
        let pack = try await makePack()
        let file = try await damage(.russian, "russian.bin", in: pack)
        pack.switchOn(.english)
        try await waitUntil { self.downloads.names.last == "english.bin" }
        pack.switchOn(.russian)
        XCTAssertEqual(pack.model(for: .russian), .waiting(isNext: true))
        pack.switchOff(.russian)
        try await waitUntil { pack.model(for: .russian) == .off }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        downloads.deliver("english.bin")
        try await waitUntil { pack.model(for: .english) == .on(isManaged: true) }
    }

    /// The old files are still there, and the row says why no new ones came.
    func testARepairThatFailsSaysWhy() async throws {
        let pack = try await makePack()
        _ = try await damage(.russian, "russian.bin", in: pack)
        pack.switchOn(.russian)
        try await waitUntil { self.downloads.count == 2 }
        downloads.fail("russian.bin")
        try await waitUntil { pack.asked.isEmpty }
        guard case .damaged(.some) = pack.model(for: .russian) else {
            return XCTFail("\(pack.model(for: .russian))")
        }
        pack.switchOff(.russian)
        try await waitUntil { pack.model(for: .russian) == .off }
    }

    // MARK: The lip reader

    /// Nothing comes before the press, and the size stands on the button.
    func testTheLipReaderComesOnlyAfterThePressAndGoesAgain() async throws {
        let pack = try await makePack()
        pack.isMacBook = true
        let news = Noted<[Bool]>([])
        pack.onLipReader = { news.value.append($0) }
        XCTAssertTrue(pack.canHave(.lipReader))
        XCTAssertFalse(pack.summary.showsQuietRow, "nobody asked for it")
        pack.isMacBook = false
        XCTAssertFalse(pack.canHave(.lipReader), "without the MacBook's microphones it would never be asked")
        pack.computePlan = { VoiceBundlePlan(onlyMyVoice: false, readsMyLips: true) }
        pack.updatePlan()
        XCTAssertNil(VoicePackRowPlan(pack.summary).action, "also with the switch on there is no button")
        pack.isMacBook = true
        pack.offersLipReader = { false }
        XCTAssertFalse(pack.canHave(.lipReader), "an experiment is only for who tries new things early")
        XCTAssertNil(VoicePackRowPlan(pack.summary).action)
        pack.offersLipReader = { true }

        XCTAssertEqual(VoicePackRowPlan(pack.summary).action, .download(megabytes: 1))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(downloads.names, [])

        pack.perform(.download(megabytes: 1))
        try await waitUntil { self.downloads.names == ["reader.bin"] }
        XCTAssertEqual(VoicePackRowPlan(pack.summary).action, .cancel)
        downloads.deliver("reader.bin")
        try await waitUntil { pack.readyFiles[.lipReader] != nil && pack.asked == [] }
        XCTAssertEqual(news.value, [true])
        XCTAssertFalse(pack.summary.showsQuietRow)
        XCTAssertEqual(pack.summary.removableItems, [.lipReader])
        let file = try XCTUnwrap(pack.readyFiles[.lipReader])
        pack.offersLipReader = { false }
        XCTAssertTrue(pack.canHave(.lipReader), "who has it keeps it")
        XCTAssertEqual(pack.summary.removableItems, [.lipReader])
        pack.offersLipReader = { true }

        pack.removeInstalled()
        try await waitUntil { pack.readyFiles[.lipReader] == nil && news.value == [true, false] }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        try await waitUntil { VoicePackRowPlan(pack.summary).action == .download(megabytes: 1) }
        XCTAssertEqual(downloads.count, 1, "it doesn't come back by itself")
    }

    /// The lips are on where nobody is offered their reader: the sound cleaner still comes, alone.
    func testALipReaderThatIsNotOfferedLeavesTheCleanerItsButton() async throws {
        let pack = try await makePack()
        pack.computePlan = { VoiceBundlePlan(onlyMyVoice: true, readsMyLips: true) }
        pack.updatePlan()
        pack.isMacBook = true
        XCTAssertEqual(pack.summary.missingItems, [.cleaner, .lipReader])
        pack.isMacBook = false
        XCTAssertEqual(VoicePackRowPlan(pack.summary).action, .download(megabytes: 1))
        XCTAssertEqual(pack.summary.missingItems, [.cleaner])

        pack.perform(.download(megabytes: 1))
        try await waitUntil { self.downloads.names == ["cleaner.bin"] }
        downloads.deliver("cleaner.bin")
        try await waitUntil { pack.readyFiles[.cleaner] != nil && pack.asked == [] }
        XCTAssertEqual(downloads.names, ["cleaner.bin"], "and no lip reader behind it")
        XCTAssertFalse(pack.summary.showsQuietRow)
    }

    /// Whoever has the file already loads nothing, and there is nothing to delete.
    func testALipReaderPutThereByHandIsFoundAndNotLoadedAgain() async throws {
        let mine = root.appending(path: "Models").appending(path: VoicePackStore.lipReaderFile)
        try FileManager.default.createDirectory(at: mine.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("lips".utf8).write(to: mine)
        let pack = try await makePack()
        pack.isMacBook = false
        XCTAssertTrue(pack.canHave(.lipReader))
        pack.computePlan = { VoiceBundlePlan(onlyMyVoice: false, readsMyLips: true) }
        pack.updatePlan()
        XCTAssertFalse(pack.summary.showsQuietRow)
        XCTAssertEqual(pack.summary.removableItems, [])
        pack.installMissing()
        try await waitUntil { pack.asked == [] }
        XCTAssertEqual(downloads.names, [])
        XCTAssertEqual(pack.readyFiles[.lipReader]?.path, mine.path)
        XCTAssertEqual(try Data(contentsOf: mine), Data("lips".utf8))
    }

    // MARK: Helpers

    /// Downloads one, changes its byte and has it read again.
    private func damage(_ language: SecondEar.Language, _ name: String, in pack: VoicePackController) async throws -> URL {
        pack.switchOn(language)
        try await waitUntil { self.downloads.names.last == name }
        downloads.deliver(name)
        try await waitUntil { pack.model(for: language) == .on(isManaged: true) }
        try await waitUntil { pack.readyFiles[VoiceBundleItem(language)] != nil }
        let file = try XCTUnwrap(pack.readyFiles[VoiceBundleItem(language)])
        let handle = try FileHandle(forWritingTo: file)
        try handle.write(contentsOf: Data([1]))
        try handle.close()
        pack.doubt(language)
        try await waitUntil { pack.model(for: language) == .damaged(nil) }
        return file
    }

    private var root: URL!
    private var downloads: DownloadsByHand!

    override func setUp() async throws {
        #if !arch(arm64)
        throw XCTSkip("A second reading needs Apple silicon")
        #endif
        root = FileManager.default.temporaryDirectory.appending(path: "language-models-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        downloads = DownloadsByHand(folder: root)
    }

    override func tearDown() async throws {
        downloads?.stop()
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    /// As in the app, no switch can be clicked before the first look at the disk.
    private func makePack(wishes: UserDefaults? = nil) async throws -> VoicePackController {
        let sample = root.appending(path: "sample")
        try Data([0]).write(to: sample)
        let sum = try ModelVerifier().sha256(of: sample, path: "sample")
        func manifest(_ name: String) -> ModelManifest {
            ModelManifest(
                modelID: "test-\(name)", repository: "example/\(name)", revision: String(repeating: "a", count: 40),
                runtimeVersion: "test", quantization: "test", license: "MIT",
                files: [.init(path: "\(name).bin", byteCount: 1, sha256: sum)]
            )
        }
        let pack = VoicePackController()
        pack.wishes = wishes
        pack.open(VoicePackStore(
            modelsRoot: root.appending(path: "Models"),
            manifests: [
                .russianHelper: manifest("russian"), .englishHelper: manifest("english"), .lipReader: manifest("reader"),
                .cleaner: manifest("cleaner"),
            ],
            downloader: downloads, retryDelay: .zero, memory: 16 << 30
        ))
        await pack.refresh()
        return pack
    }

    private func waitUntil(
        _ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        for _ in 0..<2000 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("timed out", file: file, line: line)
    }
}

/// What a test and the closures it hands over both know.
@MainActor
private final class Noted<Value> {
    var value: Value
    init(_ value: Value) { self.value = value }
}

/// Every download waits until the test hands over its one byte.
private final class DownloadsByHand: ModelDownloading, @unchecked Sendable {
    private let lock = NSLock()
    private let folder: URL
    private var open: [String: CheckedContinuation<URL, any Error>] = [:]
    private var asked: [String] = []
    private var begun = 0

    /// How often a download began.
    var count: Int { lock.withLock { begun } }

    init(folder: URL) { self.folder = folder }

    /// What was asked for, once each time in a row.
    var names: [String] { lock.withLock { asked } }

    func download(
        from url: URL, expectedBytes: Int64, onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws -> URL {
        let name = url.lastPathComponent
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock {
                    begun += 1
                    if asked.last != name { asked.append(name) }
                    open[name] = continuation
                }
                if Task.isCancelled { finish(name, .failure(CancellationError())) }
            }
        } onCancel: {
            finish(name, .failure(CancellationError()))
        }
    }

    func deliver(_ name: String) {
        let file = folder.appending(path: "download-\(UUID().uuidString)")
        try? Data([0]).write(to: file)
        finish(name, .success(file))
    }

    func fail(_ name: String) { finish(name, .failure(ModelDownloadError.httpStatus(404))) }

    func stop() { for name in names { finish(name, .failure(CancellationError())) } }

    private func finish(_ name: String, _ result: Result<URL, any Error>) {
        lock.withLock { open.removeValue(forKey: name) }?.resume(with: result)
    }
}
