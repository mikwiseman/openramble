import CryptoKit
@testable import DictationCore
@testable import LocalASR
import XCTest

/// The two cards on Home: what one click on "Read my lips" brings, what its card says
/// while something is missing, and when the pictures move.
@MainActor
final class HomeFacesTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws {
        harness = try AppHarness()
        harness.lipReadingBuildEnabled = true
        try harness.installModelMarker()
        try harness.installDiarizationModelMarker()
    }

    override func tearDown() async throws {
        harness.downloader.release()
        harness.tearDown()
    }

    // MARK: What the cards say

    /// Whatever is missing, there is one thing to do about it.
    func testTheCardOfTheLipsNamesOneThingAtATime() {
        var facts = LipsHelp.Facts(isOn: false, isCameraRefused: true, isReady: true, missing: "a file")
        XCTAssertEqual(LipsHelp(facts), .nothing, "switched off, nothing is asked of anybody")
        XCTAssertFalse(LipsHelp(facts).bringsTheEnglish, "whoever only whispers still finds the download")
        facts.isOn = true
        XCTAssertEqual(LipsHelp(facts), .camera, "no file helps a camera that may not look")
        facts.isCameraRefused = false
        facts.download = OneDownload(received: 1, total: 3_000_000, missing: 1_000_000, isOnItsWay: true, problem: "No internet")
        XCTAssertEqual(LipsHelp(facts), .fetching(facts.download))
        facts.download.isOnItsWay = false
        XCTAssertEqual(LipsHelp(facts), .failed("No internet"))
        XCTAssertTrue(LipsHelp(facts).bringsTheEnglish)
        facts.download.problem = nil
        XCTAssertEqual(LipsHelp(facts), .download(megabytes: 1))
        XCTAssertTrue(LipsHelp(facts).bringsTheEnglish, "one button for one file")
        facts.download.missing = 0
        facts.wasLate = true
        XCTAssertEqual(LipsHelp(facts), .tooBusy)
        XCTAssertFalse(LipsHelp(facts).bringsTheEnglish)
        facts.wasLate = false
        XCTAssertEqual(LipsHelp(facts), .ready)
        facts.asksToLearn = true
        XCTAssertEqual(LipsHelp(facts), .mayLearn)
        facts.isReady = false
        XCTAssertEqual(LipsHelp(facts), .other("a file"))
        facts.missing = nil
        XCTAssertEqual(LipsHelp(facts), .nothing)
    }

    /// Without the lip reader the camera stays shut, so the picture doesn't move either.
    func testThePictureOfTheLipsOnlyMovesWhenTheyAreRead() {
        for help in [LipsHelp.ready, .mayLearn, .tooBusy, .nothing] { XCTAssertTrue(help.letsThemBeRead) }
        for help in [LipsHelp.camera, .fetching(OneDownload()), .failed("No internet"), .download(megabytes: 1), .other("a file")] {
            XCTAssertFalse(help.letsThemBeRead, "\(help)")
        }
    }

    /// Settings named a missing file and had no button for it, while Home had one.
    func testWhateverTheLipsWaitForIsSaidOrHasItsButton() {
        let original = L10n.shared.language
        defer { L10n.shared.language = original }
        L10n.shared.language = .english
        let camera = ScreenRecordingSetupIssue.cameraPermission
        XCTAssertEqual(LipsHelp.camera.words(refusal: camera), camera.title)
        XCTAssertEqual(LipsHelp.failed("No internet").words(refusal: nil), "No internet")
        XCTAssertEqual(LipsHelp.tooBusy.words(refusal: nil), ReadsMyLipsCopy.tooBusy())
        for speaksByItsButton in [LipsHelp.download(megabytes: 994), .fetching(OneDownload()), .ready, .nothing] {
            XCTAssertNil(speaksByItsButton.words(refusal: nil), "\(speaksByItsButton)")
        }
        XCTAssertEqual(OneDownload(received: 4_000_000, total: 8_000_000).label, "4 of 8 MB")
    }

    /// The camera and the download are said before the first of them, and nobody is
    /// asked twice about what they have.
    func testTheQuestionSaysOnlyWhatIsNew() throws {
        for isOnlyMe in [true, false] {
            XCTAssertNil(
                LipsQuestion(bytes: 0, asksForCamera: false, isOnlyMe: isOnlyMe, first: .nothing, language: .english),
                "both switches are seen to go on"
            )
        }
        let all = try XCTUnwrap(LipsQuestion(
            bytes: 1_424_000_000, asksForCamera: true, isOnlyMe: false, first: .voice, language: .english
        )).words
        XCTAssertTrue(all.hasPrefix("Ramble also looks at your lips, to understand your whisper better when others talk. The camera is on only while you dictate, and no picture is saved. One download, 1.42"), all)
        XCTAssertTrue(all.hasSuffix("First read a few lines aloud, so that Ramble knows you."), all)
        let learns = try XCTUnwrap(LipsQuestion(
            bytes: 0, asksForCamera: false, isOnlyMe: true, first: .nothing, willLearn: true, language: .english
        ), "nobody is learned without having read it").words
        XCTAssertTrue(learns.hasSuffix("Ramble learns how your lips move. It keeps only numbers, only on this Mac."), learns)
        let known = try XCTUnwrap(LipsQuestion(
            bytes: 0, asksForCamera: true, isOnlyMe: false, first: .nothing, language: .english
        )).words
        XCTAssertEqual(
            known,
            "Ramble also looks at your lips, to understand your whisper better when others talk. The camera is on only while you dictate, "
                + "and no picture is saved. This also turns on “Only me”."
        )
        for (first, end) in [
            (LipsQuestion.First.sixLines, "First read a few short lines in English, some of them whispered, so that Ramble knows you."),
            (.threeWhispers, "First whisper a few short lines in English, so that Ramble knows your whisper."),
        ] {
            let read = try XCTUnwrap(LipsQuestion(
                bytes: 0, asksForCamera: false, isOnlyMe: true, first: first, language: .english
            )).words
            XCTAssertTrue(read.hasSuffix("no picture is saved. \(end)"), read)
        }
        let chosen = try XCTUnwrap(LipsQuestion(
            bytes: 0, asksForCamera: false, isOnlyMe: false, first: .threeWhispers, language: .english
        )).words
        XCTAssertTrue(chosen.hasSuffix("knows your whisper. This also turns on “Only me”."), chosen)
        XCTAssertEqual(LipsQuestion.First(nil, knowsVoice: true), .nothing)
        XCTAssertEqual(LipsQuestion.First(.page(.teachVoice), knowsVoice: false), .voice)
        XCTAssertEqual(LipsQuestion.First(.tryIt(.reading), knowsVoice: false), .sixLines)
        XCTAssertEqual(LipsQuestion.First(.tryIt(.reading), knowsVoice: true), .threeWhispers)
    }

    /// In a low window the pictures give way. The words, which are longer in most languages than in
    /// English, never do, and neither do the numbers.
    func testInALowWindowThePicturesGiveWay() {
        func fit(_ room: CGFloat, above: CGFloat = 52, cards: CGFloat = 130, numbers: Bool = true) -> HomeFit {
            HomeFit(room: room, above: above, cards: cards, hasNumbers: numbers)
        }
        let numbers = HomeLayout.overNumbers + WindowSize.pill
        let all = 52 + 130 + HomeFaces.underPicture + HomeFaces.tallest + numbers
        XCTAssertEqual(fit(all).picture, HomeFaces.tallest)
        XCTAssertEqual(fit(all - 40).picture, HomeFaces.tallest - 40)
        XCTAssertNil(fit(all - 80).picture, "it would show nothing")
        XCTAssertNil(fit(52 + 130).picture)
        XCTAssertEqual(fit(all - numbers, numbers: false).picture, HomeFaces.tallest, "nobody said anything yet")
    }

    /// The smallest window, with the list away and Record on the page.
    func testTheSmallestWindowHasRoomForBothPictures() {
        let shape = WindowShape(width: 620, isListHidden: true)
        let room = HomeLayout.room(in: 612, top: shape.top, lift: shape.lift)
        var heights = HomeFaces.Heights()
        XCTAssertNil(heights.whole(of: [.onlyMe, .lips], asks: false, isNarrow: shape.isNarrow), "it is not measured yet")
        heights.words = [.onlyMe: 47, .lips: 65]
        heights.feet = [.onlyMe: 46, .lips: 46]
        let cards = heights.whole(of: [.onlyMe, .lips], asks: false, isNarrow: shape.isNarrow)
        // A sentence of two lines, and words of three.
        let fit = HomeFit(room: room, above: 82, cards: cards, hasNumbers: true)
        XCTAssertNotNil(fit.picture)
    }

    // MARK: Learning the lips

    /// It waits until a real Mac has shown that it learns. Until then nobody is asked, no text speaks of it
    /// and nothing is kept, also not after a yes in a version that was only tried.
    func testNoVersionLearnsLipsFromDictationsYet() async throws {
        let state = try await makeState(downloader: OneFile(folder: harness.root))
        state.canTeachLipsForTests = true
        state.lipsAreReadyForTests = true
        state.knowsYourMouth = true
        XCTAssertFalse(state.canLearnLipsFromDictations)
        XCTAssertFalse(state.asksToLearnLips)
        XCTAssertNotEqual(state.lipsHelp, .mayLearn)
        XCTAssertNotEqual(state.lipsQuestion?.willLearn, true)
        XCTAssertFalse(state.lipsQuestion?.words.contains(ReadsMyLipsCopy.learns()) ?? false)
        state.lipsMayLearn = true
        XCTAssertNil(state.syncEverydayLips())
        XCTAssertNil(state.everydayLips)
    }

    func testAYesCanBeTakenBackBeforeAnythingWasLearned() async throws {
        let state = try await makeState(downloader: OneFile(folder: harness.root))
        XCTAssertFalse(state.canForgetLips)
        state.lipsMayLearn = true
        XCTAssertTrue(state.canForgetLips)
        state.forgetLearnedLips()
        XCTAssertNil(state.lipsMayLearn)
        XCTAssertFalse(state.canForgetLips)
    }

    /// With "Everyone" the switch shows the lips as off, and what is off doesn't learn.
    func testWithEveryoneNoLessonOfTheLipsBegins() async throws {
        let state = try await makeState(downloader: OneFile(folder: harness.root))
        _ = state.turnOnLips()
        XCTAssertTrue(state.isOn(.lips))
        XCTAssertGreaterThan(state.nightForLips(beside: harness.root).sinceDictation, 0)
        state.voiceLockEnabled = false
        XCTAssertTrue(state.readsMyLips, "it comes back with \"Only me\"")
        XCTAssertFalse(state.isOn(.lips))
        XCTAssertEqual(state.nightForLips(beside: harness.root).sinceDictation, 0)
    }

    /// Whoever had them on before there was anything to learn is asked once, and "No" is an answer, too.
    func testNobodysLipsAreLearnedWithoutTheirYes() async throws {
        let state = try await makeState(downloader: OneFile(folder: harness.root))
        state.learnsLipsFromDictationsForTests = true
        XCTAssertFalse(state.asksToLearnLips, "this Mac has nothing to teach them with")
        state.canTeachLipsForTests = true
        state.lipsAreReadyForTests = true
        XCTAssertFalse(state.asksToLearnLips, "their mouth isn't known yet, and only a known one can teach")
        state.knowsYourMouth = true
        XCTAssertTrue(state.asksToLearnLips)
        XCTAssertNil(state.syncEverydayLips(), "until then nothing is kept")

        XCTAssertEqual(state.lipsQuestion?.willLearn, true, "whoever turns them on reads what is learned")
        _ = state.turnOnLips()
        XCTAssertNil(state.lipsMayLearn, "other buttons turn them on, too, and say nothing of it")

        state.lipsMayLearn = false
        XCTAssertFalse(state.asksToLearnLips)
        XCTAssertNotEqual(state.lipsQuestion?.willLearn, true, "a no is a no")
        let row = ReadsMyLipsRow(state: state, window: WindowModel())
        XCTAssertFalse(row.hint.contains(ReadsMyLipsCopy.learns()))
        state.lipsMayLearn = true
        XCTAssertTrue(row.hint.contains(ReadsMyLipsCopy.learns()), "Settings say what is kept while it learns")
        XCTAssertFalse(state.asksToLearnLips)
        state.forgetLearnedLips()
        XCTAssertNil(state.lipsMayLearn, "what was deleted isn't learned anew before the next yes")
        XCTAssertNil(state.everydayLips)
    }

    // MARK: One click

    func testOneClickOnTheLipsBringsEverythingTheyNeed() async throws {
        let state = try await makeState(downloader: OneFile(folder: harness.root))
        XCTAssertNotNil(state.lipsQuestion)
        XCTAssertEqual(state.lipsHelp, .nothing)

        XCTAssertNil(state.turnOnLips(), "the voice and the whisper are known, so nothing has to be read first")
        XCTAssertTrue(state.readsMyLips)
        XCTAssertTrue(state.isVoiceLockActive, "they count only beside the person's own voice")
        guard case let .fetching(download) = state.lipsHelp else { return XCTFail("\(state.lipsHelp)") }
        XCTAssertEqual(download.total, 8, "two files, one bar")

        try await waitUntil { state.voicePack.readyFiles[.englishHelper] != nil }
        XCTAssertNotNil(state.voicePack.readyFiles[.lipReader])
        XCTAssertNil(state.voicePack.readyFiles[.cleaner], "the question didn't name it")
        XCTAssertTrue(state.checksWordsTwice)
        XCTAssertTrue(state.isTrying(.aimAtMe))
        XCTAssertNil(state.lipsQuestion, "all of it is here")

        state.turnOffLips()
        XCTAssertFalse(state.readsMyLips)
        XCTAssertTrue(state.isVoiceLockActive, "that is a switch of its own")
        XCTAssertNotNil(state.voicePack.readyFiles[.englishHelper], "what is here stays")
        XCTAssertEqual(state.lipsHelp, .nothing)
    }

    /// In the version for everybody, with "Try new things early" off: the MacBook aims, a
    /// whisper is read twice, and the lips have a say in it.
    func testWithoutEarlyVersionsAWhisperIsReadTwiceAndTheLipsAreReady() async throws {
        let state = try await makeState(downloader: OneFile(folder: harness.root))
        XCTAssertNil(state.turnOnLips())
        try await waitUntil { state.voicePack.readyFiles[.englishHelper] != nil && state.voicePack.asked.isEmpty }

        // The English model as it lies on a Mac, here with a stand-in for the engine.
        let folder = CohereSecondEar.folder(inModels: try AppPaths(root: harness.root).models())
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = CohereSecondEar.published[0], big = folder.appending(path: file.path)
        XCTAssertTrue(FileManager.default.createFile(atPath: big.path, contents: nil))
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: UInt64(file.byteCount))
        try handle.close()
        let small = harness.root.appending(path: "english.gguf")
        try OneFile.bytes.write(to: small)
        try OneFile.bytes.write(to: small.deletingPathExtension().appendingPathExtension("orearlk"))
        let entry = ModelManifest.File(
            path: "english.gguf", byteCount: Int64(OneFile.bytes.count),
            sha256: SHA256.hash(data: OneFile.bytes).map { String(format: "%02x", $0) }.joined()
        )
        state.secondEars.memory = 24 << 30
        state.secondEars.makeEar = { _, _ in CohereSecondEar(file: small, published: [entry]) { _ in EnglishStandIn() } }
        await state.secondEars.refresh()

        XCTAssertFalse(state.early.isOn, "nobody has to find that switch")
        XCTAssertTrue(state.lipsAreReady)
        XCTAssertNil(state.missingLips)
        let source = try XCTUnwrap(state.secondEarSource())
        let sure = try XCTUnwrap(source.sureEnglish)
        let words = await sure([Float](repeating: 0.01, count: 32_000))
        XCTAssertEqual(words?.map(\.text), ["hello"])
        XCTAssertNotNil(source.followingEnglish, "and once more, following the person's voice")
        XCTAssertNotNil(source.lipListeners)
        XCTAssertTrue(EarlyAccess(in: harness.defaults, atRest: []).tries(.aimAtMe), "the microphones ask the saved settings")

        // Somebody turned it off once.
        state.early.choices[Experiment.aimAtMe.id] = false
        XCTAssertFalse(state.lipsAreReady)
        XCTAssertEqual(state.missingLips, ReadsMyLipsCopy.missing(Experiment.aimAtMe.title(nil)))
        XCTAssertNil(state.secondEarSource()?.sureEnglish)
        XCTAssertFalse(EarlyAccess(in: harness.defaults, atRest: []).tries(.aimAtMe))
        XCTAssertFalse(harness.makeState().isTrying(.aimAtMe), "it stays off")

        // Without "Only me" the English model reads the aimed sound all the same, and follows a
        // whisper, but nobody without the small model that knows voices.
        state.early.choices[Experiment.aimAtMe.id] = true
        state.voiceLockEnabled = false
        let untaught = try XCTUnwrap(state.secondEarSource())
        XCTAssertNotNil(untaught.sureEnglish)
        XCTAssertNil(untaught.followingEnglish)
        let follow = try XCTUnwrap(untaught.followingAWhisper), signs = try XCTUnwrap(AimSigns([1, 0, 0, 0, 0, -6]))
        let followed = await follow("hello", [Float](repeating: 0.01, count: 32_000), signs)
        XCTAssertNil(followed)
        XCTAssertNil(untaught.lipListeners, "a voice is known and everyone is written, so the lips rest")

        // Whoever never taught a voice writes for one person, and their lips help.
        state.voiceLockProfiles = [:]
        XCTAssertNotNil(state.secondEarSource()?.followingAWhisper)
        XCTAssertNotNil(state.secondEarSource()?.lipListeners)
        XCTAssertTrue(state.lipsAreReady)
        state.readsMyLips = false
        XCTAssertNil(state.secondEarSource()?.lipListeners)
    }

    func testAVoiceThatNobodyTaughtIsTaughtFirst() async throws {
        let state = try await makeState(downloader: OneFile(folder: harness.root), knowsVoice: false)
        XCTAssertEqual(state.onlyMeNeedsFirst, .page(.teachVoice))
        XCTAssertEqual(state.turnOnOnlyMe(), .page(.teachVoice))
        XCTAssertEqual(state.turnOnLips(), .tryIt(.reading), "one reading teaches the voice, the whisper and the mouth")
        XCTAssertEqual(state.lipsNeedFirst, .tryIt(.reading))
        // Its lines are dictations, and without the key nobody can read them.
        harness.permissions.accessibilityGranted = false
        state.refreshPermissions()
        XCTAssertEqual(state.turnOnLips(), .page(.teachVoice))
        XCTAssertTrue(state.readsMyLips)
        XCTAssertFalse(state.voiceLockEnabled, "a lock without a voice holds every dictation back")
        try await waitUntil { state.voicePack.asked.isEmpty }
        XCTAssertTrue(state.isOn(.lips), "whoever leaves the lines has their lips read all the same")
        XCTAssertFalse(state.lipsNeedVoiceLock)
    }

    /// The voice is known and the whisper isn't: three lines, and whoever leaves them isn't led
    /// there by the switch once more.
    func testAWhisperThatNobodyTaughtIsReadOnce() async throws {
        let state = try await makeState(downloader: OneFile(folder: harness.root), knowsWhisper: false)
        XCTAssertNil(state.onlyMeNeedsFirst)
        XCTAssertEqual(state.turnOnLips(), .tryIt(.reading))
        XCTAssertTrue(state.isVoiceLockActive)
        state.beginReading()
        XCTAssertEqual(state.readingLesson?.reading.way, .whispered)
        XCTAssertTrue(state.isReadingLines)
        state.leaveReading()
        XCTAssertFalse(state.isReadingLines)
        XCTAssertNil(state.turnOnLips())
        XCTAssertNil(state.turnOnOnlyMe())
    }

    /// The first line can show whose mouth it is before enough lines
    /// have been read to save a voice. Leaving ends that trust.
    func testLeavingReadingBeforeAVoiceIsSavedForgetsTheMouth() async throws {
        let state = try await makeState(downloader: OneFile(folder: harness.root), knowsVoice: false)
        state.refreshScreenRecordingPermissions()
        XCTAssertEqual(state.turnOnLips(), .tryIt(.reading))
        try await waitUntil { state.voicePack.asked.isEmpty }
        state.beginReading()
        let lesson = try XCTUnwrap(state.readingLesson)
        XCTAssertTrue(state.isReadingForLips)
        lesson.surroundings.meetMouth()
        XCTAssertTrue(state.resolvedLipTakeCoordinator().remembersMouth)
        state.leaveReading()
        XCTAssertFalse(state.knowsVoice)
        XCTAssertFalse(state.resolvedLipTakeCoordinator().remembersMouth)
        XCTAssertFalse(state.knowsYourMouth)
    }

    /// With the last line aloud Ramble knows the voice and "Only me" is on. Whoever turns it off
    /// while they still read has turned it off: no camera, and the end doesn't turn it on again.
    func testWhoTurnsOnlyMeOffWhileReadingHasTurnedItOff() async throws {
        let state = try await makeState(downloader: OneFile(folder: harness.root), knowsVoice: false)
        state.refreshScreenRecordingPermissions()
        XCTAssertEqual(state.turnOnLips(), .tryIt(.reading))
        try await waitUntil { state.voicePack.asked.isEmpty }
        state.beginReading()
        let lesson = try XCTUnwrap(state.readingLesson)
        XCTAssertTrue(state.isReadingForLips)
        XCTAssertFalse(state.isOn(.onlyMe))
        XCTAssertTrue(lesson.surroundings.keepVoice(VoiceLockProfile(
            embedding: [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension),
            enrolledSeconds: 12, sampleCount: 3, enrolledDeviceUID: "mic"
        ), []))
        XCTAssertTrue(state.isOn(.onlyMe))
        XCTAssertTrue(state.isReadingForLips)

        XCTAssertNil(state.turn(.onlyMe, on: false))
        XCTAssertFalse(state.isOn(.lips), "they rest")
        XCTAssertTrue(state.isReadingLines, "the whispered lines teach all the same")
        XCTAssertFalse(state.isReadingForLips)
        state.leaveReading()
        XCTAssertTrue(state.knowsVoice)
        XCTAssertFalse(state.isOn(.onlyMe))
    }

    /// What lets the English model see the lips comes with the same click. The question counts it,
    /// and the card goes on speaking of the two models alone.
    func testWhatSeesTheLipsComesWithTheSameClickAndIsNotNamed() async throws {
        let plain = try await makeState(downloader: OneFile(folder: harness.root))
        let two = plain.voicePack.download(of: [.lipReader, .englishHelper]).total
        XCTAssertEqual(plain.lipsQuestion?.words.contains(Self.oneDownload(two)), true)

        let state = try await makeState(downloader: OneFile(folder: harness.root), hasLayers: true)
        XCTAssertEqual(state.lipsQuestion?.words.contains(Self.oneDownload(two + 4)), true)
        _ = state.turnOnLips()
        guard case let .fetching(download) = state.lipsHelp else { return XCTFail("\(state.lipsHelp)") }
        XCTAssertEqual(download.total, two)
        try await waitUntil { state.voicePack.readyFiles[.seeingLayers] != nil && state.voicePack.asked.isEmpty }
        XCTAssertNil(state.lipsQuestion, "all of it is here")
        XCTAssertNil(state.lipReaderDownload)
        let path = try XCTUnwrap(state.installedSeeingLayers)
        XCTAssertTrue(path.hasSuffix("/layers.gguf"), path)

        let mine = try AppPaths(root: harness.root).models().appending(path: AppState.seeingLayersFile)
        try FileManager.default.createDirectory(at: mine.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: mine)
        XCTAssertEqual(state.installedSeeingLayers, mine.path, "what somebody laid there comes first")
        state.voicePack.removeInstalled()
        try await waitUntil { state.voicePack.readyFiles[.lipReader] == nil && !FileManager.default.fileExists(atPath: path) }
        XCTAssertEqual(try Data(contentsOf: mine), Data("mine".utf8), "and stays")
    }

    /// Whoever had both models before gets these alone, and turning the lips off stops them.
    func testWhoeverHasBothModelsGetsOnlyWhatSeesTheLips() async throws {
        let first = try await makeState(downloader: OneFile(folder: harness.root))
        _ = first.turnOnLips()
        try await waitUntil { first.voicePack.readyFiles[.englishHelper] != nil && first.voicePack.asked.isEmpty }

        let state = try await makeState(downloader: harness.downloader, hasLayers: true)
        state.turnOffLips()
        XCTAssertEqual(state.lipsQuestion?.words.contains(Self.oneDownload(4)), true)
        _ = state.turnOnLips()
        XCTAssertEqual(state.voicePack.asked, [[.seeingLayers]])
        if case .fetching = state.lipsHelp { XCTFail("nothing that the lips need is missing") }
        if case .failed = state.lipsHelp { XCTFail("nothing that the lips need is missing") }
        state.turnOffLips()
        XCTAssertEqual(state.voicePack.asked, [])
    }

    private static func oneDownload(_ bytes: Int64) -> String {
        let size = bytes.formatted(.byteCount(style: .file).locale(L10n.shared.language.locale))
        return L10n.mac("One download, %@.", size)
    }

    /// Nobody waits for more than a gigabyte that they don't want any more, and what
    /// somebody asked for elsewhere still comes.
    func testTurningTheLipsOffStopsWhatCameForThem() async throws {
        let state = try await makeState(downloader: harness.downloader)
        _ = state.turnOnLips()
        XCTAssertEqual(state.voicePack.asked, [[.lipReader], [.englishHelper]])
        state.turnOffLips()
        XCTAssertEqual(state.voicePack.asked, [])

        state.switchOnModel(for: .english)
        _ = state.turnOnLips()
        XCTAssertEqual(state.voicePack.asked, [[.englishHelper], [.lipReader]])
        state.turnOffLips()
        XCTAssertEqual(state.voicePack.asked, [[.englishHelper]], "it was wanted before the lips")
    }

    func testADownloadThatFailsSaysSoAndCanBeTriedAgain() async throws {
        let state = try await makeState(downloader: harness.downloader)
        harness.downloader.release(throwing: .httpStatus(404))
        _ = state.turnOnLips()
        // An older look at the files can still be on its way when the list of wishes is empty.
        try await waitUntil { if case .failed = state.lipsHelp { true } else { false } }
        XCTAssertEqual(state.voicePack.asked, [])
        guard case let .failed(problem) = state.lipsHelp else { return XCTFail("\(state.lipsHelp)") }
        XCTAssertFalse(problem.isEmpty)
        state.fetchLipsModels()
        guard case .fetching = state.lipsHelp else { return XCTFail("\(state.lipsHelp)") }
    }

    /// The better English comes for whispers, too: one bar, wherever it was asked for.
    func testWhatMakesWhispersBetterIsSaidOnlyWhileItComes() async throws {
        let state = try await makeState(downloader: OneFile(folder: harness.root))
        XCTAssertNil(state.whisperGetsBetter, "nobody asked for it")
        state.openVoiceOffer(.betterEnglish)
        XCTAssertEqual(state.whisperGetsBetter?.isOnItsWay, true)
        XCTAssertEqual(state.whisperGetsBetter?.total, 4)
        // The store tells of the last bytes a moment after the file is there.
        try await waitUntil { state.voicePack.readyFiles[.englishHelper] != nil && state.whisperGetsBetter == nil }
    }

    func testTheCardOfTheLipsShowsThatDownloadAlone() async throws {
        let state = try await makeState(downloader: harness.downloader)
        _ = state.turnOnLips()
        XCTAssertTrue(state.voicePack.isOnItsWay(.englishHelper))
        XCTAssertNil(state.whisperGetsBetter, "one bar is enough")
        state.turnOffLips()
        XCTAssertNil(state.whisperGetsBetter)
    }

    func testABetterEnglishThatDidNotComeSaysWhy() async throws {
        let state = try await makeState(downloader: harness.downloader)
        harness.downloader.release(throwing: .httpStatus(404))
        state.switchOnModel(for: .english)
        try await waitUntil { state.whisperGetsBetter?.problem != nil }
        XCTAssertEqual(state.voicePack.asked, [])
    }

    // MARK: The pictures

    /// Everything in the window stands still unless something happens.
    func testAPictureMovesOnlyForAMoment() {
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        var clock = PictureClock(isOn: false)
        XCTAssertEqual(clock.moment(at: start), .init(), "at rest from the first moment on")
        clock.wake(at: start)
        XCTAssertEqual(clock.moment(at: start.addingTimeInterval(1)), .init(time: 1, on: 0, life: 1))
        XCTAssertTrue(clock.isAwake(at: start.addingTimeInterval(2.9)))
        XCTAssertFalse(clock.isAwake(at: start.addingTimeInterval(3)), "no page pays for it longer")
        XCTAssertEqual(clock.moment(at: start.addingTimeInterval(20)), .init())

        let click = start.addingTimeInterval(30)
        clock.turn(true, at: click)
        XCTAssertEqual(clock.moment(at: click).on, 0, "it doesn't jump")
        XCTAssertEqual(clock.moment(at: click.addingTimeInterval(1)).on, 1)
        XCTAssertEqual(clock.moment(at: click.addingTimeInterval(20)), .init(on: 1))
    }

    /// It begins to move out of the picture that stood there.
    func testAPictureDoesNotJumpWhenItComesAlive() {
        let size = CGSize(width: 308, height: 124)
        for picture in [ReedPicture.voices, .mouthAlone] {
            for on in [0.0, 1] {
                XCTAssertEqual(
                    picture.rows(in: size, .init(on: on)), picture.rows(in: size, .init(on: on, life: 1)), "\(picture)"
                )
            }
        }
    }

    func testOnlyMeLeavesOneVoiceStanding() {
        let size = CGSize(width: 308, height: 124)
        func tallest(_ row: ReedPicture.Row) -> CGFloat { row.strokes.map { $0.from.y - $0.to.y }.max() ?? 0 }
        let all = ReedPicture.voices.rows(in: size, .init())
        XCTAssertEqual(all.count, 3)
        XCTAssertTrue(all.allSatisfy { tallest($0) > 9 && $0.ink == 0.75 }, "nobody stands out")
        let me = ReedPicture.voices.rows(in: size, .init(on: 1))
        XCTAssertGreaterThan(tallest(me[1]), tallest(all[1]))
        XCTAssertEqual(me[1].ink, 1)
        for other in [me[0], me[2]] {
            XCTAssertLessThan(tallest(other), 5)
            XCTAssertLessThan(other.ink, 0.3)
        }
    }

    /// The words under the mouth need the last 20 points.
    func testNothingIsDrawnOutsideOfAPicture() {
        for size in [CGSize(width: 308, height: 124), CGSize(width: 308, height: 88), CGSize(width: 240, height: 88)] {
            for time in stride(from: 0.0, to: 30, by: 0.1) {
                for on in [0.0, 0.5, 1] {
                    let moment = ReedPicture.Moment(time: time, on: on, life: 1)
                    let drawn = [ReedPicture.voices, .mouth].map { picture in
                        picture.rows(in: size, moment).flatMap(\.strokes).flatMap { [$0.from, $0.to] }
                    }
                    let edge = CGRect(origin: .zero, size: size)
                    XCTAssertTrue(drawn.joined().allSatisfy(edge.contains), "\(size) \(moment)")
                    if on == 1 { XCTAssertLessThan(drawn[1].map(\.y).max() ?? 0, size.height - 17, "\(size) \(moment)") }
                }
            }
        }
    }

    func testTheWordsOfTheLipsComeOneByOne() {
        func inks(_ time: Double, on: Double = 1, life: Double = 1) -> [Double] {
            ReedPicture.words.indices.map { ReedPicture.ink(ofWord: $0, .init(time: time, on: on, life: life)) }
        }
        XCTAssertEqual(inks(0), [0, 0, 0, 0])
        XCTAssertEqual(inks(0.5), [1, 0, 0, 0])
        XCTAssertEqual(inks(2.5), [1, 1, 1, 1], "all of it is said before the picture rests")
        XCTAssertEqual(inks(2.5, life: 0.5), [0, 0, 0, 0], "under a mouth that rests there are no words")
        XCTAssertEqual(inks(2.5, on: 0), [0, 0, 0, 0])
    }

    // MARK: At the end of the first steps

    func testTheFirstStepsOfferTheBetterEnglishUntilItIsHereOrSomebodySaysNo() async throws {
        let state = try await makeState(downloader: OneFile(folder: harness.root))
        XCTAssertTrue(state.aroundFacts.canGetEnglish)
        state.noteEnglishWasDeclined()
        XCTAssertFalse(state.aroundFacts.canGetEnglish, "“Not now” is an answer")

        let other = try await makeState(downloader: OneFile(folder: harness.root))
        other.voiceOfferState = VoiceOfferState()
        other.noteEnglishWasOffered()
        XCTAssertEqual(other.voiceOfferState.betterEnglish.shownCount, 1)
        XCTAssertFalse(other.aroundFacts.canGetEnglish, "not twice in one day")
        other.voiceOfferState = VoiceOfferState()
        XCTAssertTrue(other.aroundFacts.canGetEnglish)
        other.switchOnModel(for: .english)
        XCTAssertFalse(other.aroundFacts.canGetEnglish, "it is on its way")
        try await waitUntil { other.voicePack.asked.isEmpty }
        XCTAssertFalse(other.aroundFacts.canGetEnglish)
    }

    // MARK: Helpers

    /// A MacBook that tries new things early, with small files in place of the real ones.
    private func makeState(
        downloader: any ModelDownloading, knowsVoice: Bool = true, knowsWhisper: Bool = true, hasLayers: Bool = false
    ) async throws -> AppState {
        #if !arch(arm64)
        throw XCTSkip("The lips need Apple silicon")
        #endif
        harness.defaults.set(false, forKey: "checksWordsTwice")
        let state = harness.makeState()
        await state.refreshModelState()
        let sum = SHA256.hash(data: OneFile.bytes).map { String(format: "%02x", $0) }.joined()
        func manifest(_ name: String) -> ModelManifest {
            ModelManifest(
                modelID: "test-\(name)", repository: "example/\(name)", revision: String(repeating: "a", count: 40),
                runtimeVersion: "test", quantization: "test", license: "MIT",
                files: [.init(path: "\(name).gguf", byteCount: Int64(OneFile.bytes.count), sha256: sum)]
            )
        }
        var manifests: [VoiceBundleItem: ModelManifest] = [
            .lipReader: manifest("lips"), .englishHelper: manifest("english"), .cleaner: manifest("cleaner"),
        ]
        if hasLayers { manifests[.seeingLayers] = manifest("layers") }
        state.voicePack.isMacBook = true
        state.voicePack.open(VoicePackStore(
            modelsRoot: try AppPaths(root: harness.root).models(), manifests: manifests,
            downloader: downloader, retryDelay: .zero, memory: 16 << 30
        ))
        await state.voicePack.refresh()
        if knowsVoice {
            let spoken = VoiceLockProfile(
                embedding: [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension),
                enrolledSeconds: 12, sampleCount: 3, enrolledDeviceUID: "mic"
            )
            state.voiceLockProfiles = ["mic": knowsWhisper ? spoken.withMark(
                VoiceLockPrototype(
                    slot: .whispered, embedding: spoken.embedding, voicedSeconds: 12, rmsDBFS: -38, immutable: false,
                    updatedAt: spoken.updatedAt
                ), now: spoken.updatedAt
            ) : spoken]
        }
        return state
    }

    /// Hears one word in everything.
    private final class EnglishStandIn: CohereReader {
        var hearsVoices: Bool { true }
        func read(_: [Float], knowing _: String, until _: CohereSecondEar.Stop) -> CohereReading { .text("hello") }
        func readWithCertainty(
            _: [Float], until _: CohereSecondEar.Stop
        ) -> (CohereReading, [TwoReaders.Word]) {
            (.text("hello"), [TwoReaders.Word(text: "hello", certainty: 0.9, start: 0, end: 1)])
        }
        func warmUp() -> CohereReading { .text("") }
    }

    private struct OneFile: ModelDownloading {
        static let bytes = Data("lips".utf8)
        let folder: URL

        func download(
            from _: URL, expectedBytes _: Int64, onProgress _: @escaping @Sendable (Int64) -> Void
        ) async throws -> URL {
            let file = folder.appending(path: "download-\(UUID().uuidString)")
            try Self.bytes.write(to: file)
            return file
        }
    }

    private func waitUntil(
        _ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        for _ in 0..<12_000 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("timed out", file: file, line: line)
    }
}
