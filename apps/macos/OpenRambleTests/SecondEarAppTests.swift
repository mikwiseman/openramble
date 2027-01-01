import DictationCore
import LocalASR
import XCTest

/// The second recognizers: used while they are on this Mac, offered to whoever
/// speaks their language, and a dictation never waits for a broken one. Every
/// sentence is invented.
@MainActor
final class SecondEarAppTests: XCTestCase {
    private var harness: AppHarness!
    private let ear = ScriptedSecondEar()
    private var opened: [URL] = []

    override func setUp() async throws { harness = try AppHarness() }
    override func tearDown() async throws { harness.tearDown() }

    // MARK: What is there

    /// Settings has the switch for the language of the Mac's keyboard, which is
    /// English here, and Home offers nothing yet.
    func testWithoutAFileNothingIsOpened() async throws {
        let state = try await started()

        XCTAssertFalse(state.secondEars.isShown(.russian))
        #if arch(arm64)
        XCTAssertTrue(state.secondEars.isShown(.english))
        #else
        XCTAssertFalse(state.secondEars.isShown(.english))
        #endif
        XCTAssertEqual(state.secondEars.offered, [])
        XCTAssertEqual(opened, [])
        XCTAssertNil(state.secondEarSource())
        let inserted = try await dictate(state)
        XCTAssertEqual(inserted, "Мы идём в магозин утром")
    }

    /// Every update starts Ramble anew, and the first whisper after it counts like the next one.
    func testAStartKnowsWhichLanguageWasDictatedLast() async throws {
        let ramble = L10n.shared.language
        var used: [AppHarness] = []
        defer {
            L10n.shared.language = ramble
            used.forEach { $0.tearDown() }
        }
        func start(_ kept: String?, newest: [(text: String, language: String?, isHeld: Bool)]) throws -> AppState {
            let harness = try AppHarness()
            used.append(harness)
            harness.defaults.set(kept, forKey: AppState.lastLanguageKey)
            let folder = try AppPaths(root: harness.root).support().appending(path: "History", directoryHint: .isDirectory)
            let store = DictationHistoryStore(directory: folder)
            for (index, take) in newest.reversed().enumerated() {
                _ = try store.record(
                    text: take.text, audio: nil, limit: 10, date: Date().addingTimeInterval(Double(index) - 60),
                    language: take.language, holdReason: take.isHeld ? .unverifiedWhisper : nil
                )
            }
            return harness.makeState()
        }
        let english = (text: "Call the printer tomorrow.", language: "en", isHeld: false)
        let russian = (text: "Позвони завтра в типографию.", language: "ru", isHeld: false)
        L10n.shared.language = .russian
        // The first start of a version that notes the language: only History knows.
        // Words that wait may be anybody's.
        for newest in [[english], [english, russian], [(russian.text, russian.language, true), english]] {
            let state = try start(nil, newest: newest)
            XCTAssertEqual(state.controller?.expectsEnglish, true)
            XCTAssertEqual(state.controller?.previousTakeLanguage, .english)
            XCTAssertEqual(state.secondEars.last, .english)
        }
        // With History off the note alone says it.
        XCTAssertEqual(try start("en", newest: []).controller?.expectsEnglish, true)
        // Nobody has dictated yet.
        XCTAssertEqual(try start(nil, newest: []).controller?.expectsEnglish, false)
        L10n.shared.language = .english
        let first = try start(nil, newest: [])
        XCTAssertEqual(first.controller?.expectsEnglish, true)
        XCTAssertNil(first.controller?.previousTakeLanguage)
        for (kept, newest) in [(String?.none, [russian, english]), ("ru", [english]), ("ru", [])] {
            let state = try start(kept, newest: newest)
            XCTAssertEqual(state.controller?.expectsEnglish, false)
            XCTAssertEqual(state.controller?.previousTakeLanguage, .russian)
            XCTAssertEqual(state.secondEars.last, .russian)
        }
    }

    /// What a dictation confirms is there at the next start, until "Delete all".
    func testTheLastLanguageIsKept() async throws {
        let state = try await started()
        state.controller?.onLastLanguage?(.russian)
        XCTAssertEqual(harness.defaults.string(forKey: AppState.lastLanguageKey), "ru")
        let ramble = L10n.shared.language
        defer { L10n.shared.language = ramble }
        L10n.shared.language = .english
        let restarted = harness.makeState()
        XCTAssertEqual(restarted.controller?.expectsEnglish, false)
        XCTAssertEqual(restarted.controller?.previousTakeLanguage, .russian)
        XCTAssertEqual(restarted.secondEars.last, .russian)
        XCTAssertTrue(restarted.canClearHistory, "even when only the language remains")
        restarted.clearHistory()
        XCTAssertNil(harness.defaults.string(forKey: AppState.lastLanguageKey))
        XCTAssertEqual(restarted.controller?.expectsEnglish, true)
        XCTAssertNil(restarted.controller?.previousTakeLanguage)
        XCTAssertEqual(restarted.secondEars.last, .english)
    }

    func testAFileOfAnotherSizeIsNoFile() async throws {
        try putFile(shorterBy: 1)
        let state = try await started()
        XCTAssertEqual(state.secondEars.state(of: .russian), .notInstalled)
        XCTAssertNil(state.secondEarSource())
    }

    /// Two models and the person's own apps don't fit into 8 GB.
    func testAMacWithTooLittleMemoryHasNone() async throws {
        try putFile()
        let state = try await started(memory: 8 << 30)
        XCTAssertFalse(state.secondEars.isShown(.russian))
        XCTAssertNil(state.secondEarSource())
        XCTAssertEqual(opened, [])
    }

    func testOneThatIsHereIsUsed() async throws {
        try putFile()
        let state = try await started()
        XCTAssertTrue(state.secondEars.state(of: .russian).isReady)
        XCTAssertTrue(state.secondEars.isShown(.russian))
        XCTAssertTrue(state.secondEars.isShown(.english), "not here, and the keyboard is English")
        XCTAssertEqual(state.secondEars.state(of: .english), .notInstalled)
        XCTAssertEqual(opened.map(\.lastPathComponent), ["second-ear-Q8_0.gguf"])
        XCTAssertEqual(ear.preparations, 1)

        let inserted = try await dictate(state)
        XCTAssertEqual(inserted, "Мы идём в магазин утром")
        XCTAssertEqual(ear.readings, 1)
        XCTAssertEqual(ear.first, "мы идем в магозин утром")
        XCTAssertEqual(ear.preparations, 2, "its file is fetched while the person still speaks")
    }

    /// The other model for Russian comes in the place of the first one, and back.
    func testAnotherModelTakesThePlaceOfTheFirst() async throws {
        let (ears, russian, english) = try twoEars(memory: 32 << 30)
        ears.isEnabled = true
        await ears.refresh()
        let first = ears.models, models = try AppPaths(root: harness.root).models()
        XCTAssertEqual(Set(ears.readers.keys), [.russian, .english])

        let file = ModelManifest.File(path: "other.gguf", byteCount: 1, sha256: String(repeating: "0", count: 64))
        let other = [SecondEarModel(language: .russian, files: [file], manifest: nil), first[1]]
        ears.open(other, in: models, downloader: harness.downloader)
        await ears.refresh()
        XCTAssertEqual(Set(ears.readers.keys), [.english], "the first one is not asked while the other is chosen")

        try Data([0]).write(to: OreSecondEar.folder(inModels: models).appending(path: file.path))
        await ears.refresh()
        XCTAssertEqual(Set(ears.readers.keys), [.russian, .english])
        XCTAssertEqual(russian.file.lastPathComponent, "other.gguf")

        ears.open(first, in: models, downloader: harness.downloader)
        await ears.refresh()
        XCTAssertEqual(russian.file.lastPathComponent, "russian.gguf")
        XCTAssertEqual(english.file.lastPathComponent, "english.gguf")
    }

    /// It writes down strangers and noise as well, so it is never asked for words of
    /// its own.
    func testTheWhisperNeverWritesAlone() async throws {
        let folder = OreSecondEar.folder(inModels: try AppPaths(root: harness.root).models())
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: TheWhisperEar.file.path)
        _ = FileManager.default.createFile(atPath: file.path, contents: nil)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: UInt64(TheWhisperEar.file.byteCount))
        try handle.close()
        let ears = SecondEars()
        try harness.offerRussian(ears, file: TheWhisperEar.file)
        // Before its content is looked at: the file here is empty inside.
        await ears.refresh()
        XCTAssertTrue(ears.russianNeverWritesAlone)
        XCTAssertEqual(ears.readyLanguages, [])
        let alone = await ears.readWithoutLock([0.1], language: .russian)
        XCTAssertNil(alone)
    }

    func testRussianVocabularyArrivesBeforeOpenAndCanBeCleared() async throws {
        let (ears, russian, english) = try twoEars(memory: 32 << 30)
        ears.isEnabled = true
        ears.setRussianVocabulary(["Верещагин", "Figma"])
        await ears.refresh()
        XCTAssertEqual(russian.vocabulary, ["Верещагин", "Figma"])
        XCTAssertNil(english.vocabulary)
        ears.setRussianVocabulary(["Claude"])
        XCTAssertEqual(russian.vocabulary, ["Claude"])
        ears.setRussianVocabulary([])
        XCTAssertEqual(russian.vocabulary, [])
        XCTAssertNil(english.vocabulary)
    }

    /// The dictionary keeps new words at its end, and those are the ones wanted.
    func testOfALongDictionaryTheRussianOneGetsTheNewestHundred() async throws {
        let (ears, russian, _) = try twoEars(memory: 32 << 30)
        ears.isEnabled = true
        await ears.refresh()
        ears.setRussianVocabulary((1...101).map { "Слово\($0)" })
        XCTAssertEqual(russian.vocabulary?.count, 100)
        XCTAssertEqual(russian.vocabulary?.first, "Слово2")
        XCTAssertEqual(russian.vocabulary?.last, "Слово101")
    }

    // MARK: The switch

    func testAnUpgradeStartsOnAndRemembersBothChoices() {
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        XCTAssertNil(harness.defaults.object(forKey: "checksWordsTwice"))
        let state = harness.makeState()
        XCTAssertTrue(SettingsDefaults.checksWordsTwice)
        XCTAssertTrue(state.checksWordsTwice)
        state.checksWordsTwice = false
        XCTAssertEqual(harness.defaults.object(forKey: "checksWordsTwice") as? Bool, false)
        state.checksWordsTwice = true
        XCTAssertEqual(harness.defaults.object(forKey: "checksWordsTwice") as? Bool, true)
    }

    func testOffKeepsTheFileColdUntilTheVeryNextTakeWithItOn() async throws {
        try putFile()
        harness.defaults.set(false, forKey: "checksWordsTwice")
        let state = try await started()
        XCTAssertFalse(state.checksWordsTwice)
        XCTAssertTrue(state.secondEars.state(of: .russian).isReady)
        XCTAssertTrue(state.secondEars.isShown(.russian))
        XCTAssertNil(state.secondEarSource())
        let first = try await dictate(state)
        XCTAssertEqual(first, "Мы идём в магозин утром")
        XCTAssertTrue(opened.isEmpty)
        XCTAssertEqual(ear.preparations, 0)
        XCTAssertEqual(ear.readings, 0)

        state.checksWordsTwice = true
        XCTAssertNotNil(state.secondEarSource())
        let second = try await dictate(state)
        XCTAssertEqual(second, "Мы идём в магазин утром")
        XCTAssertEqual(ear.readings, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: ear.file.path))
    }

    func testTurningOnDuringTheFinalPauseChecksWordsAlreadyHeard() async throws {
        try await checkFinalPause(replacingDamagedFile: false)
    }

    func testAReplacementFoundAfterTheSwitchChecksTheFinalPause() async throws {
        try await checkFinalPause(replacingDamagedFile: true)
    }

    private func checkFinalPause(replacingDamagedFile: Bool) async throws {
        try putFile()
        harness.defaults.set(false, forKey: "checksWordsTwice")
        ear.isWhole = !replacingDamagedFile
        let recognizer = CertaintyRecognizer()
        harness.recognizer = recognizer
        let state = try await started()
        if replacingDamagedFile {
            state.checksWordsTwice = true
            try await waitUntil { state.secondEars.state(of: .russian).requiresRepair }
            try await waitUntilAsync { await recognizer.reports == false }
        }
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        let samples = [Float](repeating: 0.1, count: 32_000) + [Float](repeating: 0, count: 5_600)
        await harness.capture.setBufferedSamples(samples)
        await harness.capture.startSpeculative(samples)
        try await waitUntilAsync { await recognizer.readings == [false] }

        if replacingDamagedFile {
            try FileManager.default.removeItem(at: ear.file)
            try putFile()
            ear.isWhole = true
            await state.secondEars.refresh()
        } else {
            state.checksWordsTwice = true
        }
        try await waitUntilAsync { await recognizer.reports == true }
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle }
        let readings = await recognizer.readings
        XCTAssertEqual(readings, [false, true])
        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Мы идём в магазин утром"])
        XCTAssertEqual(ear.readings, 1)
    }

    func testTurningOnWhileSpeakingCanCheckTheFinalWords() async throws {
        try putFile()
        harness.defaults.set(false, forKey: "checksWordsTwice")
        let state = try await started()
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        XCTAssertEqual(ear.preparations, 0)
        state.checksWordsTwice = true
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle }
        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Мы идём в магазин утром"])
        XCTAssertEqual(ear.readings, 1)
    }

    func testSwitchingOffWhileSpeakingKeepsTheWordsAndStopsEvenAnEarlierReader() async throws {
        try putFile()
        harness.defaults.set(true, forKey: "secondEarHearsLongTakes")
        harness.defaults.set(["russian"], forKey: "secondEarAsksTheVoice")
        let state = try await started()
        let earlier = try XCTUnwrap(state.secondEars.readers[.russian])
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        state.checksWordsTwice = false
        XCTAssertEqual(ear.rests, 1)
        XCTAssertNil(state.secondEarSource())
        let answer = await earlier([0], "")
        XCTAssertNil(answer)
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle }
        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Мы идём в магозин утром"])
        XCTAssertEqual(ear.readings, 0)

        state.checksWordsTwice = true
        let stale = await earlier([0], "")
        XCTAssertNil(stale, "only a fresh reader belongs to the next take")
        XCTAssertEqual(state.secondEarSource()?.hearsLongTakes, true)
        XCTAssertEqual(state.secondEarSource()?.asksTheVoice, [.russian])
    }

    func testSwitchingOffWhileReadingLeavesBothTakesIntact() async throws {
        try putFile()
        let state = try await started()
        let held = AsyncStream<Void>.makeStream()
        defer { held.continuation.finish() }
        ear.waitForAnswer = held.stream
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await waitUntil { self.ear.readings == 1 }
        state.checksWordsTwice = false
        XCTAssertEqual(ear.rests, 1)
        let before = ear.preparations
        harness.monitor.onPress?()
        try await waitUntilAsync { await self.harness.capture.startCount == 2 }
        harness.monitor.onRelease?()
        held.continuation.finish()
        try await waitUntilAsync { await self.harness.inserter.insertedTexts.count == 2 && state.dictationState == .idle }
        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted, ["Мы идём в магозин утром", "Мы идём в магозин утром"])
        XCTAssertGreaterThan(ear.rests, 1, "a read that opened after the first rest gives the memory back too")
        XCTAssertEqual(ear.readings, 1)
        XCTAssertEqual(ear.preparations, before)
    }

    func testAnEnglishBlankIsAnAnswerUnlessTheReadWasRevokedOrCancelled() async throws {
        let ears = try twoEars(memory: 24 << 30)
        await ears.both.refresh()
        ears.english.text = ""

        for cancel in [false, true] {
            let read = try XCTUnwrap(ears.both.readers[.english])
            let held = AsyncStream<Void>.makeStream()
            defer { held.continuation.finish() }
            ears.english.waitForAnswer = held.stream
            let before = ears.english.readings
            let pending = Task { await read([0], "yes") }
            try await waitUntil { ears.english.readings == before + 1 }
            if cancel {
                pending.cancel()
            } else {
                ears.both.isEnabled = false
                ears.both.isEnabled = true
            }
            held.continuation.finish()
            let late = await pending.value
            XCTAssertNil(late, "a discarded read must never count as silence")

            ears.english.waitForAnswer = nil
            let fresh = try XCTUnwrap(ears.both.readers[.english])
            let silence = await fresh([0], "yes")
            XCTAssertEqual(silence, "")
        }

        ears.english.text = "We both spoke."
        let group = try XCTUnwrap(ears.both.readers[.english])
        let answer = await group([0], "")
        XCTAssertEqual(answer, "We both spoke.")
    }

    func testCertaintyFollowsTheSwitchEvenAfterAnotherLookAtTheDisk() async throws {
        try putFile()
        let recognizer = CertaintyRecognizer()
        harness.recognizer = recognizer
        let state = try await started()
        state.checksWordsTwice = false
        try await waitUntilAsync { await recognizer.reports == false }
        await state.refreshModelState()
        let off = await recognizer.reports
        XCTAssertEqual(off, false)
        state.checksWordsTwice = true
        try await waitUntilAsync { await recognizer.reports == true }
    }

    /// Pieces of a long take lost words in the first count.
    func testItHearsLongTakesOnlyWhenItIsToldTo() async throws {
        try putFile()
        let state = try await started()
        XCTAssertEqual(state.secondEarSource()?.hearsLongTakes, false)
        harness.defaults.set(true, forKey: "secondEarHearsLongTakes")
        XCTAssertEqual(state.secondEarSource()?.hearsLongTakes, true)
    }

    /// Until it has won on recordings nobody chose it with.
    func testTheVoiceDecidesOnlyWhenItIsToldTo() async throws {
        try putFile()
        let state = try await started()
        XCTAssertEqual(state.secondEarSource()?.asksTheVoice, [])
        harness.defaults.set(["russian", "greek"], forKey: "secondEarAsksTheVoice")
        XCTAssertEqual(state.secondEarSource()?.asksTheVoice, [.russian])
    }

    // MARK: Whose words stay

    /// What the person taught, and what calls a snippet, is theirs.
    func testTaughtWordsAreHandedOver() async throws {
        try putFile()
        let state = try await started()
        state.addReplacement(spoken: "магозин", written: "Магозин")
        let inserted = try await dictate(state)
        XCTAssertEqual(inserted, "Мы идём в Магозин утром")
        XCTAssertEqual(ear.readings, 1)
    }

    /// The habits Ramble learned hold for the second one's words too.
    func testAPersonWhoLeavesYoOutGetsNoneFromIt() async throws {
        try putFile()
        var habits = WritingHabits()
        for _ in 0..<10 { habits.learn(typed: "Он еще идет.") }
        harness.defaults.set(try JSONEncoder().encode(habits), forKey: AppState.writingHabitsKey)
        let state = try await started(hearing: "у нас чюрный кот")
        ear.text = "У нас чёрный кот."
        let inserted = try await dictate(state)
        XCTAssertEqual(inserted, "У нас черный кот")
        XCTAssertEqual(ear.readings, 1)
    }

    // MARK: When something is wrong

    func testADamagedFileIsSaidAndNotUsed() async throws {
        try putFile()
        ear.isWhole = false
        let state = try await started()
        try await waitUntil { state.secondEars.state(of: .russian).requiresRepair }

        XCTAssertTrue(state.secondEars.isShown(.russian))
        let inserted = try await dictate(state)
        XCTAssertEqual(inserted, "Мы идём в магозин утром")
        XCTAssertEqual(ear.readings, 0)

        // The right file is put in its place, and the next look finds it.
        ear.isWhole = true
        await state.refreshModelState()
        try await waitUntil { state.secondEars.state(of: .russian).isReady }
        let after = try await dictate(state)
        XCTAssertEqual(after, "Мы идём в магазин утром")
        XCTAssertEqual(opened.count, 1)
    }

    func testDamageAtTheSamePathIsReportedAfterAReadyFile() async throws {
        for whileOff in [false, true] {
            let ears = try twoEars(memory: 24 << 30)
            await ears.both.refresh()
            XCTAssertNotNil(ears.both.readers[.english])
            if whileOff { ears.both.isEnabled = false }
            try Data([1]).write(to: ears.english.file, options: .atomic)
            ears.english.isWhole = false
            await ears.both.refresh()
            if whileOff {
                XCTAssertEqual(ears.english.preparations, 1)
                ears.both.isEnabled = true
            }
            try await waitUntil { ears.both.state(of: .english).requiresRepair }
            XCTAssertNil(ears.both.readers[.english])
            XCTAssertNotNil(ears.both.readers[.russian])
        }
    }

    func testDamageFoundAtTheNextPressReachesSettings() async throws {
        let ears = try twoEars(memory: 24 << 30)
        await ears.both.refresh()
        try Data([1]).write(to: ears.english.file, options: .atomic)
        ears.english.isWhole = false
        ears.both.prepare()
        try await waitUntil { ears.both.state(of: .english).requiresRepair }
        XCTAssertNil(ears.both.readers[.english])
    }

    func testReplacingAFileRejectedAtKeyDownNeedsNoVisitToTheModelsPage() async throws {
        for whileOff in [true, false] {
            let ears = try twoEars(memory: 16 << 30)
            await ears.both.refresh()
            _ = await ears.both.readers[.english]?([0], "")
            try Data([1]).write(to: ears.english.file, options: .atomic)
            ears.english.isWhole = false
            ears.both.prepare()
            try await waitUntil { ears.both.state(of: .english).requiresRepair }
            let before = ears.english.preparations
            ears.both.prepare()
            XCTAssertEqual(ears.english.preparations, before)

            if whileOff { ears.both.isEnabled = false }
            try Data([0]).write(to: ears.english.file, options: .atomic)
            ears.english.isWhole = true
            if whileOff { ears.both.isEnabled = true } else { ears.both.prepare() }
            XCTAssertEqual(ears.english.preparations, before + 1)
            XCTAssertNotNil(ears.both.readers[.english])
        }
    }

    func testAnEarThatFailsLeavesTheText() async throws {
        try putFile()
        let state = try await started()
        ear.text = nil
        let inserted = try await dictate(state)
        XCTAssertEqual(inserted, "Мы идём в магозин утром")
        XCTAssertEqual(ear.readings, 1)
    }

    /// The recognizer says how sure it was only while somebody asks.
    func testTheRecognizerIsAskedForItsCertaintyOnlyWhileOneIsHere() async throws {
        try putFile()
        let recognizer = CertaintyRecognizer()
        harness.recognizer = recognizer
        let state = try await started()
        let with = await recognizer.reports
        XCTAssertEqual(with, true)

        try FileManager.default.removeItem(at: OreSecondEar.folder(inModels: AppPaths(root: harness.root).models()))
        await state.refreshModelState()
        let without = await recognizer.reports
        XCTAssertEqual(without, false)
    }

    // MARK: Two of them

    /// With 16 GB only the one that is asked is open.
    func testOnASmallMacOneIsOpenAtATime() async throws {
        let ears = try twoEars(memory: 16 << 30)
        await ears.both.refresh()
        XCTAssertEqual(ears.english.rests, 1, "both are checked, and one stays open")
        XCTAssertEqual(ears.russian.rests, 0)

        _ = await ears.both.readers[.english]?([0], "")
        XCTAssertEqual(ears.english.readings, 1)
        XCTAssertEqual(ears.russian.rests, 1)

        // The next dictation is most likely in the same language.
        let before = (ears.russian.preparations, ears.english.preparations)
        ears.both.prepare()
        XCTAssertEqual(ears.russian.preparations, before.0)
        XCTAssertEqual(ears.english.preparations, before.1 + 1)
    }

    func testOnALargeMacBothStayOpen() async throws {
        let ears = try twoEars(memory: 24 << 30)
        await ears.both.refresh()
        _ = await ears.both.readers[.english]?([0], "")
        _ = await ears.both.readers[.russian]?([0], "")
        ears.both.prepare()
        XCTAssertEqual([ears.russian.rests, ears.english.rests], [0, 0])
        XCTAssertEqual([ears.russian.preparations, ears.english.preparations], [2, 2])

        ears.both.rest()
        XCTAssertEqual([ears.russian.rests, ears.english.rests], [1, 1])
    }

    func testTurningOffRestsBothEvenWhileOneIsOpening() async throws {
        let ears = try twoEars(memory: 24 << 30)
        ears.english.holdPreparation = true
        await ears.both.refresh()
        let finish = try XCTUnwrap(ears.english.finishPreparation)
        ears.both.isEnabled = false
        XCTAssertEqual([ears.russian.rests, ears.english.rests], [1, 1])
        finish(false)
        try await waitUntil { ears.both.state(of: .english).requiresRepair }
        await ears.both.refresh()
        ears.both.prepare()
        XCTAssertTrue(ears.both.readers.isEmpty)
        XCTAssertEqual([ears.russian.preparations, ears.english.preparations], [1, 1])
        ears.english.holdPreparation = false
        ears.both.isEnabled = true
        XCTAssertEqual(ears.english.preparations, 2, "the replacement seen while off is checked when switched on")
    }

    func testLateRecheckOnASmallMacLeavesOnlyTheCurrentReaderOpen() async throws {
        for isReplaced in [false, true] {
            let ears = try twoEars(memory: 16 << 30)
            ears.english.holdPreparation = true
            await ears.both.refresh()
            let finish = try XCTUnwrap(ears.english.finishPreparation)
            ears.both.isEnabled = false
            if isReplaced { try Data([1]).write(to: ears.english.file, options: .atomic) }
            await ears.both.refresh()
            ears.english.holdPreparation = false
            ears.both.isEnabled = true
            // A new file is looked at, and let go of, as soon as the switch is
            // on. The same file waits for the late answer.
            XCTAssertEqual(ears.english.preparations, isReplaced ? 2 : 1)
            ears.both.prepare()
            let rests = (ears.russian.rests, ears.english.rests)

            finish(false)
            try await waitUntil { ears.english.preparations == 2 }
            for _ in 0..<20 { await Task.yield() }
            XCTAssertEqual(ears.english.preparations, 2)
            XCTAssertEqual(ears.russian.rests, rests.0)
            XCTAssertEqual(ears.english.rests, isReplaced ? rests.1 : rests.1 + 1)
            XCTAssertNotNil(ears.both.readers[.english])
        }
    }

    func testAReplacementFoundWhileOffIsCheckedEvenIfTheOldFailureArrivesLast() async throws {
        for switchOnFirst in [false, true] {
            let ears = try twoEars(memory: 24 << 30)
            ears.english.holdPreparation = true
            await ears.both.refresh()
            let finish = try XCTUnwrap(ears.english.finishPreparation)
            ears.both.isEnabled = false
            try Data([1]).write(to: ears.english.file, options: .atomic)
            await ears.both.refresh()
            XCTAssertEqual(ears.english.preparations, 1)
            ears.english.holdPreparation = false
            if switchOnFirst { ears.both.isEnabled = true }
            finish(false)
            try await waitUntil { ears.both.state(of: .english).requiresRepair || ears.english.preparations == 2 }
            if !switchOnFirst { ears.both.isEnabled = true }
            XCTAssertEqual(ears.english.preparations, 2)
            XCTAssertNotNil(ears.both.readers[.english])
        }
    }

    // MARK: Getting one

    /// It is offered to whoever dictates in its language, and to nobody else.
    func testItIsOfferedToWhoeverSpeaksTheLanguage() async throws {
        let ears = try publishedEars()
        ears.person = { (Array(repeating: "Мы идём домой.", count: 5), ["de-DE"]) }
        await ears.refresh()
        XCTAssertEqual(ears.offered, [.russian])
        XCTAssertTrue(ears.isShown(.russian))
        XCTAssertEqual(ears.megabytes(of: .russian), 855)

        ears.person = { (["Wir gehen nach Hause."], ["de-DE"]) }
        await ears.refresh()
        XCTAssertEqual(ears.offered, [])
        XCTAssertFalse(ears.isShown(.russian))

        // Nothing is kept, but there is a Russian keyboard: it stands in
        // Settings, and Home doesn't ask.
        ears.person = { ([], ["de-DE", "ru"]) }
        await ears.refresh()
        XCTAssertEqual(ears.offered, [])
        XCTAssertTrue(ears.isShown(.russian))
    }

    /// On a capable Mac whose system and keyboards have no "en" code (for instance German only),
    /// Settings still offers the English model row, while Home does not offer it unasked.
    func testEnglishModelRowIsShownOnACapableMacWithoutAnEnglishKeyboard() async throws {
        try skipOnIntel()
        let state = try await started()
        state.secondEars.person = { ([], ["de-DE"]) }
        await state.secondEars.refresh()
        XCTAssertTrue(state.secondEars.isShown(.english))
        XCTAssertFalse(state.secondEars.isShown(.russian))
        XCTAssertEqual(state.secondEars.offered, [])

        // Still hidden on an 8 GB Mac that cannot run two models at once.
        state.secondEars.memory = 8 << 30
        XCTAssertFalse(state.secondEars.isShown(.english))
    }

    func testAFailedDownloadSaysSoUntilItIsTriedAgain() async throws {
        let ears = try publishedEars()
        await ears.refresh()
        ears.install(.russian)
        try await waitUntil { if case .downloading = ears.state(of: .russian) { true } else { false } }
        XCTAssertEqual(ears.offered, [])
        harness.downloader.release(throwing: .cancelled)
        try await waitUntil { if case .downloading = ears.state(of: .russian) { false } else { true } }
        await ears.refresh()
        XCTAssertFalse(ears.state(of: .russian).isReady)
        XCTAssertTrue(ears.readers.isEmpty)
        XCTAssertTrue(harness.downloader.requestedURLs.allSatisfy { $0.host() == "huggingface.co" })
    }

    func testCancellingWhileOffLeavesOnlyTheSettingsButton() async throws {
        let ears = try publishedEars()
        ears.person = { (Array(repeating: "Мы идём домой.", count: 5), ["ru"]) }
        await ears.refresh()
        XCTAssertEqual(ears.offered, [.russian])
        defer { harness.downloader.release() }
        ears.install(.russian)
        try await waitUntil { self.harness.downloader.hasStarted && ears.state(of: .russian).progress != nil }
        ears.isEnabled = false
        XCTAssertNotNil(ears.state(of: .russian).progress)
        ears.cancelInstall(.russian)
        try await waitUntil { ears.state(of: .russian) == .notInstalled }
        XCTAssertTrue(ears.isShown(.russian))
        XCTAssertTrue(ears.offered.isEmpty)
        ears.isEnabled = true
        XCTAssertTrue(ears.readers.isEmpty)
        XCTAssertEqual(ears.offered, [.russian])
    }

    /// The store keeps it in a folder inside the one it calls ready.
    func testADownloadedOneIsOpenedWhereItLies() async throws {
        let state = try await started()
        let download = try offerADownload(state.secondEars)
        await state.secondEars.refresh()
        download.held.continuation.finish()
        state.secondEars.install(.russian)
        try await waitUntil { !state.secondEars.readers.isEmpty }
        XCTAssertEqual(opened.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: ear.file.path))
    }

    func testOpeningSettingsWhileThePackDownloadsKeepsItsStaging() async throws {
        let ears = SecondEars()
        let held = try offerADownload(ears)
        defer { held.held.continuation.finish() }
        let model = try XCTUnwrap(ears.models.first?.manifest)
        let root = try AppPaths(root: harness.root).models()
        let layout = try ModelInstallLayout(manifest: model, root: root)
        let pack = VoicePackStore(modelsRoot: root, manifests: [.russianHelper: model], downloader: held, retryDelay: .zero)
        let installing = Task { await pack.install([.russianHelper]) }
        func hasStage() -> Bool {
            let names = try? FileManager.default.contentsOfDirectory(atPath: layout.modelDirectory.path)
            return names?.contains { $0.hasPrefix(".staging-") } == true
        }
        try await waitUntil { hasStage() }
        await ears.refresh()
        XCTAssertTrue(hasStage())
        held.held.continuation.finish()
        let result = await installing.value
        XCTAssertEqual(result, .completed)
    }

    func testADownloadCanFinishWhileOffWithoutOpeningTheFile() async throws {
        let state = try await started()
        let ears = state.secondEars
        let download = try offerADownload(ears)
        await ears.refresh()
        var finished = false
        ears.onChange = { [weak ears] in finished = ears?.state(of: .russian).isReady == true }
        ears.install(.russian)
        try await waitUntil { if case .downloading = ears.state(of: .russian) { true } else { false } }
        state.checksWordsTwice = false
        download.held.continuation.finish()
        try await waitUntil { finished && ears.state(of: .russian).isReady }
        XCTAssertTrue(opened.isEmpty)
        XCTAssertTrue(ears.readers.isEmpty)
        XCTAssertEqual(ear.preparations, 0)
        state.checksWordsTwice = true
        XCTAssertNotNil(state.secondEarSource())
        XCTAssertTrue(FileManager.default.fileExists(atPath: ear.file.path))
    }

    // MARK: What is said

    /// One that was put here by hand can't be fetched again, so it can't be
    /// removed by a click either.
    func testOnlyWhatCanBeFetchedAgainCanBeRemoved() {
        let ready = ModelState.ready(directory: URL(fileURLWithPath: "/"))
        XCTAssertEqual(ModelStatus.secondEar(state: ready, downloadMegabytes: 0, canDownload: false).actions, [])
        XCTAssertEqual(ModelStatus.secondEar(state: ready, downloadMegabytes: 855, canDownload: true).actions, [.delete])
        let damaged = ModelState.repairRequired("")
        XCTAssertEqual(ModelStatus.secondEar(state: damaged, downloadMegabytes: 0, canDownload: false).actions, [])
        XCTAssertEqual(
            ModelStatus.secondEar(state: damaged, downloadMegabytes: 855, canDownload: true).actions, [.repair, .delete]
        )
    }

    /// The log line has numbers and nothing else.
    func testTheLogLineHasNumbersOnly() {
        XCTAssertEqual(
            AppState.secondEarLine(ear.report),
            "second ear language=russian audio=5.00s waited=0.12s decided=0.000s answered=yes changes=2"
        )
        // A whisper for which the helper came too late has the first one's words.
        XCTAssertTrue(AppState.secondEarLine(SecondEarReport(
            language: .english, audio: .seconds(4), waited: .seconds(2.5), answered: false, changes: 0, whisper: .first
        )).hasSuffix("answered=no changes=0 whisper=first"))
    }

    /// The system's answer, with the number that was measured.
    func testWhatIsEnglish() {
        for text in ["We meet at the station tomorrow.", "Can you send me the file before lunch?"] {
            XCTAssertTrue(SecondEars.isEnglish(text), text)
        }
        for text in ["Wir treffen uns morgen am Bahnhof.", "Nous nous retrouvons demain à la gare.", "Nos vemos mañana en la estación."] {
            XCTAssertFalse(SecondEars.isEnglish(text), text)
        }
        XCTAssertEqual(SecondEars.language(of: "Ci vediamo domani mattina alla stazione."), "it")
        XCTAssertEqual(SecondEars.language(of: "Merci beaucoup.", among: ["en", "fr"]), "fr")
        XCTAssertNil(SecondEars.language(of: "123"))
    }

    /// A whisper at a third of the microphone's level comes louder to the English one. An
    /// ordinary voice stays as it was, and an empty room is no speech for being turned up.
    func testTheEnglishOneHearsAQuietTakeTurnedUp() {
        var random = SystemRandomNumberGenerator()
        func noise(_ level: Float, _ seconds: Double) -> [Float] {
            (0 ..< Int(seconds * 16_000)).map { _ in Float.random(in: -1 ... 1, using: &random) * level * Float(3).squareRoot() }
        }
        func loudness(_ samples: ArraySlice<Float>) -> Float {
            10 * log10(samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count))
        }
        func take(room: Float, speech: Float) -> [Float] {
            noise(pow(10, room / 20), 1) + noise(pow(10, speech / 20), 2) + noise(pow(10, room / 20), 1)
        }
        let whisper = take(room: -70, speech: -52), heard = SecondEars.turnedUp(whisper)
        XCTAssertEqual(heard.count, whisper.count)
        XCTAssertGreaterThan(loudness(heard[16_000 ..< 48_000]), -36)
        XCTAssertLessThan(loudness(heard[0 ..< 16_000]), -41)
        let voice = take(room: -60, speech: -24)
        XCTAssertEqual(SecondEars.turnedUp(voice), voice)
        XCTAssertLessThan(loudness(SecondEars.turnedUp(noise(0.0005, 4))[...]), -41)
        XCTAssertEqual(SecondEars.turnedUp([]), [])
    }

    // MARK: Helpers

    private func started(
        hearing text: String = "мы идем в магозин утром", memory: UInt64 = 16 << 30
    ) async throws -> AppState {
        try harness.installModelMarker()
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        harness.transcription.text = text
        harness.transcription.words = text.split(separator: " ").enumerated().map {
            ASRResult.Word(text: String($1), start: Double($0) * 0.3, end: Double($0) * 0.3 + 0.3, confidence: 0.5)
        }
        await harness.capture.setBufferedSamples([Float](repeating: 0.1, count: 32_000))
        let state = harness.makeState()
        state.secondEars.memory = memory
        state.secondEars.limit = .seconds(20)
        // One Mac with one English keyboard, whatever languages this one has.
        state.secondEars.person = { [weak state] in (state?.history.prefix(50).map(\.text) ?? [], ["en"]) }
        state.secondEars.makeEar = { [ear, weak self] _, file in
            self?.opened.append(file)
            ear.file = file
            return ear
        }
        await state.refreshModelState()
        return state
    }

    private func dictate(_ state: AppState) async throws -> String? {
        let before = await harness.inserter.insertedTexts.count
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle }
        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted.count, before + 1)
        return inserted.last
    }

    /// One for each language, both on the disk.
    private func twoEars(
        memory: UInt64
    ) throws -> (both: SecondEars, russian: ScriptedSecondEar, english: ScriptedSecondEar) {
        let files = [SecondEar.Language.russian, .english].map {
            ModelManifest.File(path: "\($0.rawValue).gguf", byteCount: 1, sha256: String(repeating: "0", count: 64))
        }
        let models = try AppPaths(root: harness.root).models(), folder = OreSecondEar.folder(inModels: models)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for file in files { try Data([0]).write(to: folder.appending(path: file.path)) }
        let (both, russian, english) = (SecondEars(), ScriptedSecondEar(), ScriptedSecondEar())
        both.memory = memory
        both.makeEar = { language, file in
            let ear = language == .russian ? russian : english
            ear.file = file
            return ear
        }
        both.open(
            zip([.russian, .english], files).map { SecondEarModel(language: $0, files: [$1], manifest: nil) },
            in: models, downloader: harness.downloader
        )
        try skipOnIntel()
        return (both, russian, english)
    }

    /// The Russian one as it is once it has a public address.
    private func publishedEars() throws -> SecondEars {
        let ears = SecondEars()
        try harness.offerRussian(ears)
        return ears
    }

    private func skipOnIntel() throws {
        #if !arch(arm64)
        throw XCTSkip("only Apple silicon is fast enough for a second one")
        #endif
    }

    /// Of the right length and empty inside, so it takes no room on the disk.
    private func putFile(shorterBy missing: Int64 = 0) throws {
        let folder = OreSecondEar.folder(inModels: try AppPaths(root: harness.root).models())
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = OreSecondEar.published[0], url = folder.appending(path: file.path)
        _ = FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(file.byteCount - missing))
        try handle.close()
        try skipOnIntel()
    }

    private func offerADownload(_ ears: SecondEars) throws -> HeldDownload {
        let download = HeldDownload(file: harness.root.appending(path: "download"))
        try Data([0]).write(to: download.file)
        let digest = try ModelVerifier().sha256(of: download.file, path: "test")
        try harness.offerRussian(ears, file: .init(path: "test", byteCount: 1, sha256: digest), using: download)
        return download
    }

    private func waitUntil(
        _ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        try await waitUntilAsync(condition, file: file, line: line)
    }

    private func waitUntilAsync(
        _ condition: @MainActor () async -> Bool, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        for _ in 0..<30_000 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTFail("timed out", file: file, line: line)
    }
}

extension AppHarness {
    func offerRussian(
        _ ears: SecondEars, file: ModelManifest.File = OreSecondEar.published[0], using download: (any ModelDownloading)? = nil
    ) throws {
        #if !arch(arm64)
        throw XCTSkip("A second reading needs Apple silicon")
        #else
        ears.memory = 16 << 30
        ears.person = { ([], ["ru"]) }
        let manifest = ModelManifest(
            modelID: "second-ear-russian", repository: "example/second-ear", revision: String(repeating: "a", count: 40),
            runtimeVersion: "test", quantization: "test", license: "MIT", files: [file]
        )
        ears.open(
            [SecondEarModel(language: .russian, files: [file], manifest: manifest)],
            in: try AppPaths(root: root).models(), downloader: download ?? downloader
        )
        #endif
    }
}

private struct HeldDownload: ModelDownloading {
    let file: URL
    let held = AsyncStream<Void>.makeStream()

    func download(
        from url: URL, expectedBytes: Int64, onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws -> URL {
        onProgress(0)
        for await _ in held.stream {}
        return file
    }
}

/// Hears what it is told to.
final class ScriptedSecondEar: SecondEarReading, @unchecked Sendable {
    private let lock = NSLock()
    private var counts = (preparations: 0, readings: 0, rests: 0)
    private var answer: String? = "мы идем в магазин утром"
    private var held: AsyncStream<Void>?
    var waitForAnswer: AsyncStream<Void>? {
        get { lock.withLock { held } }
        set { lock.withLock { held = newValue } }
    }
    var holdPreparation = false
    var finishPreparation: (@Sendable (Bool) -> Void)?
    private var whole = true
    private var url = URL(fileURLWithPath: "/")
    private var known: String?
    private var terms: [String]?
    var vocabulary: [String]? { lock.withLock { terms } }
    func setVocabulary(_ words: [String]) { lock.withLock { terms = words } }

    var file: URL { get { lock.withLock { url } } set { lock.withLock { url = newValue } } }
    var text: String? { get { lock.withLock { answer } } set { lock.withLock { answer = newValue } } }
    var isWhole: Bool { get { lock.withLock { whole } } set { lock.withLock { whole = newValue } } }
    /// The first one's words it was told last.
    var first: String? { lock.withLock { known } }
    var preparations: Int { lock.withLock { counts.preparations } }
    var readings: Int { lock.withLock { counts.readings } }
    var rests: Int { lock.withLock { counts.rests } }
    let report = SecondEarReport(language: .russian, audio: .seconds(5), waited: .milliseconds(120), answered: true, changes: 2)

    func prepare(isWhole tell: (@Sendable (Bool) -> Void)?) {
        lock.withLock { counts.preparations += 1 }
        if holdPreparation { finishPreparation = tell } else { tell?(isWhole) }
    }

    func read(_ samples: [Float], knowing first: String) async -> String? {
        lock.withLock { counts.readings += 1; known = first }
        if let waitForAnswer { for await _ in waitForAnswer {} }
        return text
    }

    func rest() { lock.withLock { counts.rests += 1 } }
}

/// Remembers whether it was asked how sure it is.
private actor CertaintyRecognizer: DictationRecognizing {
    private(set) var reports: Bool?
    func setReportsCertainty(_ reports: Bool) { self.reports = reports }

    var isPrepared: Bool { true }
    var isBusy: Bool { false }
    var idleDuration: Duration? { nil }
    func readinessChanges() -> AsyncStream<Bool> { AsyncStream { $0.yield(true) } }
    func prepare(modelDirectory: URL) async throws {}
    func transcribe(fileURL: URL) async throws -> ASRResult {
        ASRResult(text: "", audioDuration: 1, processingDuration: 0)
    }
    private(set) var readings: [Bool] = []
    func transcribe(samples: [Float]) async throws -> ASRResult {
        let asked = reports == true
        readings.append(asked)
        let text = "мы идем в магозин утром"
        let words = text.split(separator: " ").enumerated().map {
            ASRResult.Word(text: String($1), start: Double($0) * 0.3, end: Double($0) * 0.3 + 0.3,
                           confidence: asked ? 0.5 : nil)
        }
        return ASRResult(text: text, words: words, audioDuration: Double(samples.count) / 16_000, processingDuration: 0)
    }
    func warmUpInference() async throws {}
    func unload() async {}
    func unloadIfIdle() async -> Bool { false }
}
