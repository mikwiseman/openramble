import AppKit
import CoreGraphics
@testable import DictationCore
@testable import LocalASR
import XCTest

/// "Only me" and "Read my lips" are the same two switches on Home, in the menu, in the
/// listening window and when somebody says them.
@MainActor
final class MainSwitchesTests: XCTestCase {
    private var harness: AppHarness!
    private var overlay: DictationOverlay!
    private var now = Date(timeIntervalSince1970: 1_798_272_000)

    override func setUp() async throws {
        harness = try AppHarness()
        harness.lipReadingBuildEnabled = false
        overlay = DictationOverlay(announcer: FakeAnnouncer())
        harness.overlayOverride = overlay
        try harness.installModelMarker()
        try harness.installDiarizationModelMarker()
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
    }

    override func tearDown() async throws {
        await overlay.dismiss()
        harness.downloader.release()
        harness.tearDown()
    }

    func testWhatEachSwitchSaysAndDoes() {
        typealias Facts = SwitchMark.Facts
        func check(_ facts: Facts, _ one: MainSwitch, _ on: Bool, _ line: SwitchMark.Line,
                   _ click: SwitchMark.Click, file: StaticString = #filePath, at: UInt = #line) {
            let row = facts.mark(one)
            XCTAssertEqual(row.isOn, on, file: file, line: at)
            XCTAssertEqual(row.line, line, file: file, line: at)
            XCTAssertEqual(row.click, click, file: file, line: at)
        }
        check(Facts(), .onlyMe, true, .purpose, .off)
        check(Facts(onlyMe: false), .onlyMe, false, .purpose, .on)
        check(Facts(voice: .unknown), .onlyMe, false, .addVoice, .teach)
        check(Facts(voice: .unknown, waiting: .onlyMe), .onlyMe, false, .after, .cancel)
        check(Facts(voiceFiles: .missing(14)), .onlyMe, false, .download(14), .teach)
        check(Facts(voiceFiles: .coming(45)), .onlyMe, false, .downloading(45), .teach)
        for one in MainSwitch.allCases {
            check(Facts(voice: .unreadable), one, false, .again, .teach)
            check(Facts(supported: []), one, false, .unavailable, .none)
        }
        check(Facts(), .lips, false, .purpose, .on)
        check(Facts(lips: true), .lips, true, .purpose, .off)
        check(Facts(lips: true, next: true), .lips, true, .next, .off)
        check(Facts(onlyMe: false, lips: true), .lips, false, .together, .on)
        check(Facts(voice: .unknown, lips: true), .lips, true, .purpose, .off)
        check(Facts(lipFiles: .missing(995_000_000)), .lips, false, .download(995_000_000), .download)
        check(Facts(lipFiles: .missing(50), waiting: .lips), .lips, false, .after, .cancel)
        check(Facts(lips: true, camera: .ask, waiting: .lips), .lips, false, .after, .cancel)
        check(Facts(lips: true, camera: .refused, waiting: .lips), .lips, true, .after, .off)
        check(Facts(lips: true, lipFiles: .coming(45)), .lips, true, .downloading(45), .off)
        check(Facts(lips: true, lipFiles: .coming(45), camera: .ask), .lips, true, .downloading(45), .off)
        check(Facts(lips: true, lipFiles: .checking), .lips, true, .checking, .off)
        check(Facts(camera: .ask), .lips, false, .camera, .allow)
        check(Facts(camera: .refused), .lips, false, .blocked, .help)
        check(Facts(lips: true, camera: .refused), .lips, true, .blocked, .off)
        check(Facts(lips: true, camera: .unavailable), .lips, true, .noCamera, .off)
        check(Facts(lips: true, missedCamera: true), .lips, true, .missedCamera, .off)
        check(Facts(lips: true, late: true), .lips, true, .late, .off)
    }

    func testAllSwitchCombinations() {
        let files: [SwitchMark.Files] = [.ready, .missing(1), .coming(45), .checking]
        for bits in 0..<128 {
            func bit(_ mask: Int) -> Bool { bits & mask != 0 }
            let shown = MainSwitch.allCases.filter { bit($0 == .onlyMe ? 1 : 2) }
            for voice in SwitchMark.Voice.allCases {
                for camera in SwitchMark.Camera.allCases {
                    for voiceFiles in files {
                        for lipFiles in files {
                            let facts = SwitchMark.Facts(
                                supported: shown, voice: voice, onlyMe: bit(4), lips: bit(8),
                                voiceFiles: voiceFiles, lipFiles: lipFiles, camera: camera,
                                next: bit(16), missedCamera: bit(32), late: bit(64)
                            )
                            let rows = facts.marks
                            XCTAssertEqual(rows.map(\.one), shown)
                            for waiting in MainSwitch.allCases {
                                var pending = facts
                                pending.waiting = waiting
                                let after = pending.marks
                                XCTAssertEqual(after.map(\.one), shown)
                                for (before, now) in zip(rows, after) {
                                    if before.one == waiting {
                                        XCTAssertEqual(now.line, .after)
                                        XCTAssertEqual(now.click, before.isOn ? .off : .cancel)
                                    } else {
                                        XCTAssertEqual(now, before)
                                    }
                                }
                            }
                            for mark in rows {
                                XCTAssertEqual(mark.isOn, mark.click == .off)
                                XCTAssertNotEqual(mark.click, .none)
                                if voice == .unreadable { XCTAssertEqual(mark.click, .teach) }
                                if mark.one == .onlyMe {
                                    XCTAssertEqual(mark.isOn, voice == .known && bit(4) && voiceFiles == .ready)
                                } else if mark.isOn {
                                    XCTAssertTrue(bit(8))
                                    if lipFiles == .ready { XCTAssertNotEqual(camera, .ask) }
                                    XCTAssertTrue(voice == .unknown || bit(4) && voiceFiles == .ready)
                                    if case .missing = lipFiles { XCTFail("Nothing to read with") }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: One name, one state

    func testTheyAreCalledTheSameEverywhere() {
        for language in AppLanguage.allCases {
            XCTAssertEqual(MainSwitch.onlyMe.title(language: language), HearsChoice.onlyMe.title(language: language))
            XCTAssertEqual(MainSwitch.onlyMe.title(language: language), Setting.whoIsHeard.title(language: language))
            XCTAssertEqual(MainSwitch.lips.title(language: language), Setting.readsMyLips.title(language: language))
        }
    }

    /// Whatever the app proposes to say, it understands, in every language and as it is written there.
    func testEverySentenceThatTheAppProposesIsUnderstood() {
        for language in AppLanguage.allCases {
            let sayings = MainSwitch.sayings(language: language)
            for spoken in SpokenSwitch.allCases {
                let sentence = MainSwitch(spoken).saying(turnsOn: spoken.isOn, language: language)
                // Hebrew begins with a mark that says which way the line runs. Nobody speaks it.
                XCTAssertTrue(sentence.trimmingPrefix("\u{200F}").hasPrefix("Ramble"), "\(language) \(sentence)")
                XCTAssertEqual(SpokenSwitch.asked(in: sentence + ".", sayings: sayings), spoken, "\(language) \(sentence)")
                let part = sayings[spoken]?.first ?? ""
                XCTAssertNil(SpokenSwitch.asked(in: part, sayings: sayings), "\(language): without the name it is dictation")
            }
        }
    }

    func testAVoiceThatNobodyTaughtIsTaughtFirst() async throws {
        let state = try await makeState(knowsVoice: false)
        XCTAssertEqual(state.turn(.onlyMe, on: true), .page(.teachVoice))
        XCTAssertFalse(state.isOn(.onlyMe))
        XCTAssertFalse(state.turnsAtOnce(.onlyMe))
        XCTAssertEqual(state.switchMarks.first?.line, .addVoice)
    }

    func testOnlyMeGoesOnAndOff() async throws {
        let state = try await makeState()
        XCTAssertEqual(state.switchMarks, [SwitchMark(one: .onlyMe, isOn: false)])
        XCTAssertNil(state.turn(.onlyMe, on: true))
        XCTAssertTrue(state.isVoiceLockActive)
        XCTAssertEqual(state.switchMarks, [SwitchMark(one: .onlyMe, isOn: true)])
        XCTAssertNil(state.turn(.onlyMe, on: false))
        XCTAssertFalse(state.isVoiceLockActive)
    }

    /// They count only beside a voice that Ramble follows, so the camera has nothing to do then.
    func testTheLipsRestWhileEverybodyIsWritten() async throws {
        harness.lipReadingBuildEnabled = true
        let state = try await makeState()
        state.voiceLockEnabled = true
        state.readsMyLips = true
        XCTAssertTrue(state.isOn(.lips))

        XCTAssertNil(state.turn(.onlyMe, on: false))
        XCTAssertFalse(state.isOn(.lips))
        XCTAssertTrue(state.readsMyLips, "they come back")
        XCTAssertNil(state.lipReadingSource(), "the camera stays shut")
        XCTAssertEqual(state.lipsHelp, .nothing)

        XCTAssertNil(state.turn(.onlyMe, on: true))
        XCTAssertTrue(state.isOn(.lips))
        XCTAssertNil(state.turn(.lips, on: false))
        XCTAssertFalse(state.readsMyLips)
        XCTAssertTrue(state.isOn(.onlyMe), "that is a switch of its own")
    }

    /// A voice that is kept and can't be read was taught, too. Its camera stays shut like any other.
    func testTheLipsRestBesideAVoiceThatCannotBeRead() async throws {
        harness.lipReadingBuildEnabled = true
        let kept = try AppPaths(root: harness.root).support().appending(path: "voice-lock-profile.json")
        try Data("broken".utf8).write(to: kept)
        let state = try await makeState(knowsVoice: false)
        XCTAssertFalse(state.knowsVoice)
        state.readsMyLips = true
        XCTAssertFalse(state.isOn(.lips))
        XCTAssertNil(state.lipReadingSource())
    }

    /// Even with "Only me" still switched on in preferences, an unreadable voice profile keeps
    /// Voice Lock inactive, keeps the camera shut, and sends "Read my lips" to re-teach the voice.
    func testUnreadableVoiceProfileKeepsLipsRestingEvenWhenOnlyMePrefIsOn() async throws {
        harness.lipReadingBuildEnabled = true
        let kept = try AppPaths(root: harness.root).support().appending(path: "voice-lock-profile.json")
        try Data("broken".utf8).write(to: kept)
        let state = try await makeState(knowsVoice: false)
        XCTAssertTrue(state.hasUnreadableVoiceProfile)
        state.lipsAreReadyForTests = true
        state.voiceLockEnabled = true
        state.readsMyLips = true
        XCTAssertFalse(state.isOn(.onlyMe))
        XCTAssertTrue(state.lipsRest)
        XCTAssertFalse(state.isOn(.lips))
        XCTAssertNil(state.lipReadingSource())

        state.voiceLockEnabled = false
        state.readsMyLips = false
        XCTAssertEqual(state.turn(.lips, on: true), .page(.teachVoice))
        XCTAssertFalse(state.readsMyLips)
        XCTAssertEqual(state.turnOnLips(), .page(.teachVoice))
        XCTAssertFalse(state.readsMyLips)

        let voice = VoiceLockProfile(embedding: Self.voice, enrolledSeconds: 15, sampleCount: 1, enrolledDeviceUID: "mic")
        XCTAssertTrue(state.saveVoice(voice))
        XCTAssertFalse(state.hasUnreadableVoiceProfile)
    }

    func testAFirstClickAsksMacOSOnlyWhenSilent() async throws {
        harness.lipReadingBuildEnabled = true
        harness.screenCameraPermission = .notDetermined
        let state = try await makeState()
        state.lipsAreReadyForTests = true
        try speaks(0.6, to: state)
        await harness.capture.setBufferedSamples(MadeUpVoice.samples(seconds: 5, seed: 7))
        harness.monitor.onPress?()
        let model = overlay.shownTake
        try await waitUntil { state.dictationState == .listening && model.content.switches.count == 2 }
        XCTAssertEqual(model.content.switches.last?.line, .camera)
        model.onSwitchMark?(.lips)
        XCTAssertEqual(model.content.switches.last?.line, .after)
        XCTAssertEqual(harness.cameraRequests, 0)
        XCTAssertNil(state.requestedPlace)
        model.onSwitchMark?(.lips)
        XCTAssertFalse(state.readsMyLips)
        XCTAssertFalse(state.lipsCameraWaits)
        XCTAssertEqual(model.content.switches.last?.line, .camera)
        model.onSwitchMark?(.lips)
        XCTAssertTrue(state.lipsCameraWaits)
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle && state.screenCameraPermission == .granted }
        XCTAssertEqual(harness.cameraRequests, 1)
        XCTAssertTrue(state.switchMark(.lips).isOn)
        XCTAssertNil(state.requestedPlace)
    }

    func testARefusedCameraCanBeTurnedOffAndHelpWaitsForSilence() async throws {
        harness.lipReadingBuildEnabled = true
        harness.screenCameraPermission = .denied
        let state = try await makeState()
        state.lipsAreReadyForTests = true
        state.voiceLockEnabled = true
        state.readsMyLips = true
        try speaks(0.6, to: state)
        await harness.capture.setBufferedSamples(MadeUpVoice.samples(seconds: 5, seed: 7))
        harness.monitor.onPress?()
        let model = overlay.shownTake
        try await waitUntil { state.dictationState == .listening && model.content.switches.count == 2 }
        XCTAssertEqual(model.content.switches.last?.line, .blocked)
        model.onSwitchMark?(.lips)
        XCTAssertFalse(state.readsMyLips)
        model.onSwitchMark?(.lips)
        XCTAssertTrue(state.readsMyLips)
        XCTAssertNil(state.requestedPlace)
        XCTAssertEqual(model.content.switches.last?.line, .after)
        model.onSwitchMark?(.lips)
        XCTAssertNil(state.placeOnceSilent)
        model.onSwitchMark?(.lips)
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle && state.requestedPlace == .page(.home) }
        XCTAssertEqual(harness.cameraRequests, 0)
    }

    func testTheVoiceLessonWaitsForTheTake() async throws {
        let state = try await makeState(knowsVoice: false)
        await harness.capture.setBufferedSamples(MadeUpVoice.samples(seconds: 5, seed: 7))
        harness.monitor.onPress?()
        let model = overlay.shownTake
        try await waitUntil { state.dictationState == .listening && !model.content.switches.isEmpty }
        XCTAssertNil(state.turnFromTheMenu(.onlyMe, on: true))
        XCTAssertEqual(model.content.switches.first?.line, .after)
        model.onSwitchMark?(.onlyMe)
        XCTAssertNil(state.placeOnceSilent)
        XCTAssertEqual(model.content.switches.first?.line, .addVoice)
        model.onSwitchMark?(.onlyMe)
        // Asking out loud for the same thing is never a second click that cancels it.
        harness.transcription.text = "Ramble, only me."
        XCTAssertNil(state.requestedPlace)
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle && state.requestedPlace == .page(.teachVoice) }
    }

    func testHomeAsksBeforeDownloading() {
        let window = WindowModel()
        window.go(to: .settings)
        window.carryOut(.askAboutLips)
        XCTAssertEqual(window.page, .home)
        XCTAssertTrue(window.asksAboutLips)
        window.go(to: .dictionary)
        XCTAssertFalse(window.asksAboutLips)
    }

    // MARK: Said

    func testSayingItTurnsItAndNothingIsWritten() async throws {
        let state = try await makeState()
        try speaks(0.6, to: state)
        try await say("Ramble, only me.", to: state)
        XCTAssertTrue(state.isOn(.onlyMe))
        XCTAssertEqual(overlay.shownTake.outcome, .switched(SwitchMark(one: .onlyMe, isOn: true), hint: nil))
        let written = await harness.inserter.insertedTexts
        XCTAssertEqual(written, [])
        XCTAssertNil(state.lastNotice)
        XCTAssertNil(state.waitingWords)
        XCTAssertNil(state.lastWordsToCopy, "nothing of it can be pasted later")
    }

    /// A colleague says it beside somebody who holds the key. The sentence is written like every
    /// other, "Only me" stays on, and the small window says why.
    func testOnlyTheirOwnVoiceTurnsIt() async throws {
        harness.activeInputDeviceUIDOverride = { _ in "mic" }
        let state = try await makeState()
        XCTAssertNil(state.turn(.onlyMe, on: true))
        // As a whole it passes for theirs. Moment by moment it doesn't, and that decides here.
        state.cleanerLikenessOfSound = { _, _ in 0.62 }
        try speaks(0.1, to: state)
        try await say("Ramble, everyone.", to: state)
        XCTAssertTrue(state.isOn(.onlyMe))
        let written = await harness.inserter.insertedTexts
        XCTAssertEqual(written.count, 1)
        XCTAssertEqual(
            overlay.shownTake.outcome,
            .switched(SwitchMark(one: .onlyMe, isOn: true), hint: MainSwitch.onlyMe.wasThatYou())
        )

        try speaks(0.6, to: state)
        try await say("Ramble, everyone.", to: state)
        XCTAssertFalse(state.isOn(.onlyMe))
        let still = await harness.inserter.insertedTexts
        XCTAssertEqual(still.count, 1)
        XCTAssertEqual(overlay.shownTake.outcome, .switched(SwitchMark(one: .onlyMe, isOn: false), hint: nil))
    }

    /// Beside loud people two words say little about whose voice it is, and there "only me" is
    /// needed most. It protects them, whoever says it, and so does a camera that shuts.
    func testWhatProtectsThemNeedsNoProof() async throws {
        harness.lipReadingBuildEnabled = true
        harness.activeInputDeviceUIDOverride = { _ in "mic" }
        let state = try await makeState()
        state.personInSound = { _ in nil }
        try await say("Ramble, only me.", to: state)
        XCTAssertTrue(state.isOn(.onlyMe))
        state.readsMyLips = true
        state.cleanerLikenessOfSound = { _, _ in 0.62 }
        try speaks(0.1, to: state)
        try await say("Ramble, lips off.", to: state)
        XCTAssertFalse(state.readsMyLips)
        let written = await harness.inserter.insertedTexts
        XCTAssertEqual(written, [])
    }

    /// Lips that rest come back with "Only me", and the camera with them. That is for the person
    /// to say, not for a colleague.
    func testOnlyMeThatBringsTheCameraBackNeedsTheirVoice() async throws {
        harness.lipReadingBuildEnabled = true
        harness.activeInputDeviceUIDOverride = { _ in "mic" }
        let state = try await makeState()
        XCTAssertNil(state.turn(.onlyMe, on: true))
        state.readsMyLips = true
        XCTAssertNil(state.turn(.onlyMe, on: false))
        XCTAssertTrue(state.lipsRest)

        try speaks(0.1, to: state)
        try await say("Ramble, only me.", to: state)
        XCTAssertFalse(state.isOn(.onlyMe))
        XCTAssertNil(state.lipReadingSource())
        let written = await harness.inserter.insertedTexts
        XCTAssertEqual(written.count, 1, "it is dictation like any other")

        try speaks(0.6, to: state)
        try await say("Ramble, only me.", to: state)
        XCTAssertTrue(state.isOn(.onlyMe))
        XCTAssertTrue(state.isOn(.lips))
        let still = await harness.inserter.insertedTexts
        XCTAssertEqual(still.count, 1)
    }

    /// What stays out of the text, because it doesn't sound like them, turns nothing either.
    func testASentenceThatStaysOutTurnsNothing() async throws {
        harness.defaults.set(true, forKey: "otherVoiceWaits")
        harness.activeInputDeviceUIDOverride = { _ in "mic" }
        let state = try await makeState()
        XCTAssertNil(state.turn(.onlyMe, on: true))
        state.cleanerLikenessOfSound = { _, _ in 0.1 }
        try speaks(0.6, to: state)
        try await say("Ramble, everyone.", to: state)
        XCTAssertTrue(state.isOn(.onlyMe))
        XCTAssertNil(state.waitingWords, "nothing is asked")
        XCTAssertEqual(state.history.map(\.text), ["Ramble, everyone."])
        XCTAssertEqual(state.history.first?.isOtherVoice, true)
        let written = await harness.inserter.insertedTexts
        XCTAssertEqual(written, [])
    }

    /// Where nobody can say whose voice it is, it is a dictation, and nothing says "not you" about
    /// a switch that is that way already.
    func testNothingIsSaidWhereNothingWouldHaveTurned() async throws {
        let state = try await makeState()
        state.personInSound = { _ in nil }
        try await say("Ramble, everyone.", to: state)
        XCTAssertFalse(state.isOn(.onlyMe))
        XCTAssertNil(overlay.shownTake.outcome)
        let written = await harness.inserter.insertedTexts
        XCTAssertEqual(written.count, 1)
    }

    func testAnOrdinarySentenceWithTheSameWordsIsWritten() async throws {
        let state = try await makeState()
        try await say("It was only me.", to: state)
        XCTAssertFalse(state.isOn(.onlyMe))
        let written = await harness.inserter.insertedTexts
        XCTAssertEqual(written.count, 1)
    }

    /// Said before there is a voice to follow, it opens the page that teaches it.
    func testSayingItWithoutAVoiceOpensTheLesson() async throws {
        let state = try await makeState(knowsVoice: false)
        try await say("Ramble, only me.", to: state)
        XCTAssertEqual(state.requestedPlace, .page(.teachVoice))
        XCTAssertNil(overlay.shownTake.outcome, "nothing says that it is on")
        let written = await harness.inserter.insertedTexts
        XCTAssertEqual(written, [])
        XCTAssertEqual(state.history.map(\.text), ["Ramble, only me."], "nothing has turned, so nothing is lost")
    }

    /// They speak the next sentence into another app already. The window with the lesson comes
    /// after it, not over it.
    func testTheLessonDoesNotOpenOverTheNextSentence() async throws {
        let state = try await makeState(knowsVoice: false)
        harness.transcription.text = "Ramble, only me."
        harness.transcription.delay = .milliseconds(200)
        await harness.capture.setBufferedSamples(MadeUpVoice.samples(seconds: 2, seed: 7))
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .transcribing }
        harness.monitor.onPress?()
        try await waitUntil { state.history.count == 1 && state.dictationState == .listening }
        XCTAssertNil(state.requestedPlace)
        harness.transcription.text = "It was only me."
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle && state.requestedPlace != nil }
        XCTAssertEqual(state.requestedPlace, .page(.teachVoice))
        let written = await harness.inserter.insertedTexts
        XCTAssertEqual(written.count, 1)
    }

    /// Whoever asks for what is on already misses something. "Is on" would be no help.
    func testAskingForLipsThatMaySeeNothingLeadsToWhatHelps() async throws {
        harness.lipReadingBuildEnabled = true
        harness.screenCameraPermission = .denied
        let state = try await makeState()
        state.refreshScreenRecordingPermissions()
        state.voiceLockEnabled = true
        state.readsMyLips = true
        XCTAssertTrue(state.isOn(.lips))
        XCTAssertFalse(state.turnsAtOnce(.lips))
        try speaks(0.6, to: state)
        try await say("Ramble, read my lips.", to: state)
        // Home either way: with the button that helps, or with what else is missing on this Mac.
        let place = try XCTUnwrap(state.requestedPlace)
        XCTAssertTrue([.page(.home), .askAboutLips].contains(place), "\(place)")
        XCTAssertNil(overlay.shownTake.outcome)
        XCTAssertTrue(state.isOn(.lips))
    }

    /// The page, the recognizers and the microphones have to agree, also right after a switch.
    func testTheMicrophonesAreAimedWithOnlyMe() async throws {
        try XCTSkipUnless(EarlyAccess.isOffered)
        let state = try await makeState(), microphones = OreThreeMicProvider(isEnabled: { false })
        state.voicePack.isMacBook = true
        // It opens nothing here: this one only remembers whether it was told of a voice.
        state.threeMicProvider = microphones
        func isAimed() -> [Bool] {
            [state.isTrying(.aimAtMe), EarlyAccess(in: harness.defaults, atRest: []).tries(
                .aimAtMe, onlyMe: microphones.knowsVoice, isMacBook: true
            )]
        }
        XCTAssertEqual(isAimed(), [false, false], "everybody is written")
        state.voiceLockEnabled = true
        XCTAssertEqual(isAimed(), [true, true])
        XCTAssertNil(state.early.choices[Experiment.aimAtMe.id], "nothing is chosen in their name")
        state.voicePack.isMacBook = false
        XCTAssertFalse(state.isTrying(.aimAtMe))
        state.voicePack.isMacBook = true
        state.voiceLockEnabled = false
        XCTAssertEqual(isAimed(), [false, false])

        state.early.choices[Experiment.aimAtMe.id] = false
        state.voiceLockEnabled = true
        XCTAssertEqual(isAimed(), [false, false], "their own no stays")
        state.early.choices[Experiment.aimAtMe.id] = true
        state.voiceLockEnabled = false
        XCTAssertEqual(isAimed(), [true, true], "and so does their yes")
    }

    /// The same with the app's own microphones and the network that ships: "Only me" on aims the
    /// next take, off takes that back, and a choice made by hand stays.
    func testTheAppsOwnMicrophonesAimWithOnlyMe() async throws {
        try XCTSkipUnless(EarlyAccess.isOffered && ThisMac.isMacBook, "only a MacBook with Apple silicon aims")
        try XCTSkipUnless(OreKeeper.openBundled() != nil, "this build has no network to aim with")
        let state = try await makeState()
        let microphones = try XCTUnwrap(AppEnvironment.threeMicrophones(
            isEnabled: { false }, atRest: [], defaults: harness.defaults
        ))
        state.voicePack.isMacBook = true
        state.threeMicProvider = microphones
        func aims(_ expected: Bool, _ why: String, line: UInt = #line) async throws {
            // The network is read when somebody first asks for it.
            for _ in 0..<400 where microphones.aims() != expected { try await Task.sleep(for: .milliseconds(25)) }
            XCTAssertEqual(microphones.aims(), expected, why, line: line)
        }
        try await aims(false, "everybody is written")
        state.voiceLockEnabled = true
        try await aims(true, "on with Only me")
        state.voiceLockEnabled = false
        try await aims(false, "and off with it")
        state.early.choices[Experiment.aimAtMe.id] = false
        state.voiceLockEnabled = true
        try await aims(false, "their own no stays")
        state.early.choices[Experiment.aimAtMe.id] = true
        state.voiceLockEnabled = false
        try await aims(true, "and so does their yes")
    }

    /// Without a voice that Ramble knows, "Only me" leaves nobody out, and nothing is aimed.
    func testWithoutAVoiceNothingIsAimed() async throws {
        let state = try await makeState(knowsVoice: false), microphones = OreThreeMicProvider(isEnabled: { false })
        state.voicePack.isMacBook = true
        state.threeMicProvider = microphones
        state.voiceLockEnabled = true
        XCTAssertFalse(state.isTrying(.aimAtMe))
        XCTAssertFalse(microphones.knowsVoice)
    }

    /// The lesson learns how the microphone hears them. After a dictation it would get three of them.
    func testALessonHearsOneMicrophone() async throws {
        let state = try await makeState(), microphones = OreThreeMicProvider(isEnabled: { true })
        state.threeMicProvider = microphones
        state.voiceLockEnabled = true
        XCTAssertTrue(microphones.isEnabled())
        XCTAssertTrue(microphones.wantsThreeMicrophones())
        state.readingLesson = try ReadingLesson(XCTUnwrap(OneReading(known: nil)), knowsMouth: false, surroundings: .init(
            voice: { _ in nil }, microphone: { nil }, measured: { voice, _ in voice }, keepVoice: { _, _ in true },
            keepWhisper: { _ in true }, lips: { _, _ in nil }, meetMouth: {}
        ))
        state.tellMicrophonesOfTheVoice()
        XCTAssertFalse(microphones.wantsThreeMicrophones())
        XCTAssertFalse(microphones.knowsVoice)
        state.leaveReading()
        state.tellMicrophonesOfTheVoice()
        XCTAssertTrue(microphones.wantsThreeMicrophones())
        XCTAssertTrue(microphones.isEnabled())
    }

    /// The camera was turned on for a voice that Ramble knows. Without that voice it is off, and
    /// a new one doesn't bring it back.
    func testDeletingTheVoiceTurnsTheLipsOff() async throws {
        harness.lipReadingBuildEnabled = true
        let state = try await makeState()
        state.voiceLockEnabled = true
        state.readsMyLips = true
        state.voiceLockEnabled = false
        XCTAssertFalse(state.isOn(.lips), "they rest")
        _ = state.resetVoiceLockProfile()
        XCTAssertFalse(state.isOn(.lips))
        XCTAssertFalse(state.readsMyLips)
        XCTAssertNil(state.lipReadingSource())
    }

    /// Up to 0.76 the switch stayed on when the voice was deleted. Whoever teaches a voice later
    /// has asked for no camera by that.
    func testANewVoiceDoesNotOpenTheCameraByItself() async throws {
        harness.lipReadingBuildEnabled = true
        let voice = VoiceLockProfile(embedding: Self.voice, enrolledSeconds: 15, sampleCount: 1, enrolledDeviceUID: "mic")
        let left = try await makeState(knowsVoice: false)
        left.readsMyLips = true
        XCTAssertTrue(left.saveVoice(voice))
        XCTAssertFalse(left.readsMyLips)
        // A voice that is taught again is the same person, and what is on stays on.
        left.readsMyLips = true
        XCTAssertTrue(left.saveVoice(voice))
        XCTAssertTrue(left.readsMyLips)
    }

    /// Teaching a voice forgets any mouth that was trusted before, whether for ten minutes
    /// without a voice or for good under an earlier voice.
    func testTeachingAVoiceForgetsAnEarlierMouth() async throws {
        harness.lipReadingBuildEnabled = true
        let voice = VoiceLockProfile(embedding: Self.voice, enrolledSeconds: 15, sampleCount: 1, enrolledDeviceUID: "mic")
        let state = try await makeState(knowsVoice: false)
        let untaught = state.resolvedLipTakeCoordinator().mouth
        XCTAssertTrue(untaught.mayCount(lips: "send the brown letter", heard: "send the brown letter", throughLock: true))
        XCTAssertTrue(untaught.isKnown())
        XCTAssertTrue(state.saveVoice(voice))
        XCTAssertFalse(state.resolvedLipTakeCoordinator().mouth.isKnown())
        XCTAssertFalse(state.knowsYourMouth)

        state.resolvedLipTakeCoordinator().meetMouth()
        XCTAssertTrue(state.resolvedLipTakeCoordinator().mouth.isKnown())
        let another = VoiceLockProfile(
            embedding: Self.voice.map { -$0 }, enrolledSeconds: 15, sampleCount: 1, enrolledDeviceUID: "mic"
        )
        XCTAssertTrue(state.saveVoice(another))
        XCTAssertFalse(state.resolvedLipTakeCoordinator().mouth.isKnown())
        XCTAssertFalse(state.knowsYourMouth)
    }

    /// Who turns the lips on first and teaches the voice after it wants both.
    func testLipsThatWereJustAskedForStayOnWithTheNewVoice() async throws {
        harness.lipReadingBuildEnabled = true
        let state = try await makeState(knowsVoice: false)
        _ = state.turnOnLips()
        XCTAssertTrue(state.readsMyLips)
        // Ramble is opened again while their files are still on the way.
        let again = harness.makeState()
        XCTAssertTrue(again.readsMyLips)
        XCTAssertTrue(again.saveVoice(VoiceLockProfile(
            embedding: Self.voice, enrolledSeconds: 15, sampleCount: 1, enrolledDeviceUID: "mic"
        )))
        XCTAssertTrue(again.readsMyLips)
        // Turned off by a click, the wish is over, too.
        XCTAssertNil(again.turn(.lips, on: false))
        XCTAssertFalse(again.lipsWereAskedFor)
    }

    /// The switch was left on when the voice was deleted: macOS isn't asked for a camera at the start.
    func testLipsLeftOnWithoutAVoiceAreOffAfterTheStart() async throws {
        harness.lipReadingBuildEnabled = true
        harness.defaults.set(true, forKey: AppState.lipReadingEnabledKey)
        let left = try await makeState(knowsVoice: false)
        XCTAssertFalse(left.readsMyLips)
        XCTAssertFalse(left.isLipReadingSwitchActive)
        XCTAssertTrue(left.saveVoice(VoiceLockProfile(
            embedding: Self.voice, enrolledSeconds: 15, sampleCount: 1, enrolledDeviceUID: "mic"
        )))
        // Beside a voice that is known they stay as they were left, however they came on.
        harness.defaults.set(true, forKey: AppState.lipReadingEnabledKey)
        XCTAssertTrue(harness.makeState().readsMyLips)
    }

    func testAnUnfinishedOldLessonDoesNotBringTheCameraBack() async throws {
        harness.lipReadingBuildEnabled = true
        let lesson = try await makeState(knowsVoice: false)
        XCTAssertTrue(lesson.saveVoice(VoiceLockProfile(
            embedding: Self.voice, enrolledSeconds: 3, sampleCount: 1, enrolledDeviceUID: "mic"
        )))
        harness.defaults.set(true, forKey: AppState.lipReadingEnabledKey)
        harness.screenCameraPermission = .notDetermined
        let upgraded = try await makeState(knowsVoice: false)
        XCTAssertFalse(upgraded.knowsVoice)
        XCTAssertFalse(upgraded.readsMyLips)
        XCTAssertFalse(upgraded.isLipReadingSwitchActive)
        XCTAssertEqual(harness.cameraRequests, 0)
        XCTAssertEqual(upgraded.voiceLockProfiles["mic"]?.enrolledSeconds, 3)

        harness.defaults.set(true, forKey: AppState.lipReadingEnabledKey)
        harness.defaults.set(true, forKey: AppState.lipsWereAskedForKey)
        XCTAssertTrue(harness.makeState().readsMyLips)
    }

    // MARK: In the menu

    func testTheTickInTheMenuIsTheAnswer() async throws {
        let state = try await makeState()
        for isOn in [true, false] {
            XCTAssertNil(state.turnFromTheMenu(.onlyMe, on: isOn))
            XCTAssertEqual(state.isOn(.onlyMe), isOn)
            XCTAssertFalse(overlay.shownTake.isVisible)
        }
    }

    func testTheMenuHasBothWhereThisMacCan() async throws {
        let state = try await makeState()
        XCTAssertTrue(MenuSections.sections(for: state).contains([.microphonePicker, .turn(.onlyMe)]))
        harness.lipReadingBuildEnabled = true
        let withLips = try await makeState()
        withLips.readsMyLips = true
        XCTAssertTrue(MenuSections.sections(for: withLips).contains([.microphonePicker, .turn(.onlyMe), .turn(.lips)]))
    }

    // MARK: In the listening window

    func testBothRowsStayWhenOnlyMeGoesOffAndBackOnInOneTake() async throws {
        harness.lipReadingBuildEnabled = true
        harness.screenCameraPermission = .granted
        let state = try await makeState()
        state.lipsAreReadyForTests = true
        state.voiceLockEnabled = true
        state.readsMyLips = true
        try speaks(0.6, to: state)
        await harness.capture.setBufferedSamples(MadeUpVoice.samples(seconds: 5, seed: 7))
        harness.monitor.onPress?()
        let model = overlay.shownTake
        try await waitUntil { state.dictationState == .listening && !model.content.switches.isEmpty }
        XCTAssertTrue(MenuSections.sections(for: state).contains([.turn(.onlyMe), .turn(.lips)]))
        for on in [true, false, true] {
            if state.isOn(.onlyMe) != on { model.onSwitchMark?(.onlyMe) }
            XCTAssertEqual(model.content.switches.map(\.one), [.onlyMe, .lips])
            XCTAssertEqual(model.content.switches.map(\.isOn), [on, on])
            if !on { XCTAssertEqual(model.content.switches.last?.line, .together) }
            XCTAssertEqual(state.dictationState, .listening)
            XCTAssertNil(state.requestedPlace)
        }
        XCTAssertNil(state.turn(.onlyMe, on: false))
        XCTAssertEqual(model.content.switches.map(\.isOn), [false, false])
        XCTAssertNil(state.turnFromTheMenu(.lips, on: true))
        XCTAssertEqual(model.content.switches.map(\.isOn), [true, true])
        XCTAssertEqual(model.content.switches.last?.line, .next)
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle }
    }

    /// A missing whisper and an unanswered offer to learn must never send a click to a lesson.
    func testOneClickTurnsTheLipsBackOnEverywhereTenTimes() async throws {
        harness.lipReadingBuildEnabled = true
        harness.screenCameraPermission = .granted
        let state = try await makeState()
        state.lipsAreReadyForTests = true
        state.learnsLipsFromDictationsForTests = true
        state.canTeachLipsForTests = true
        state.knowsYourMouth = true
        state.refreshScreenRecordingPermissions()
        let window = WindowModel()
        for page in [WindowPage.home, .settings] {
            window.go(to: page)
            for _ in 0..<10 {
                for on in [true, false] {
                    if let first = state.turn(.lips, on: on) { window.carryOut(first) }
                    XCTAssertEqual(window.page, page)
                    XCTAssertFalse(window.asksAboutLips)
                    XCTAssertEqual(state.switchMark(.lips).isOn, on)
                    XCTAssertTrue(state.isOn(.onlyMe))
                }
            }
        }
        for _ in 0..<10 {
            for on in [true, false] {
                XCTAssertNil(state.turnFromTheMenu(.lips, on: on))
                XCTAssertEqual(state.switchMark(.lips).isOn, on)
            }
        }
        try speaks(0.6, to: state)
        await harness.capture.setBufferedSamples(MadeUpVoice.samples(seconds: 5, seed: 7))
        harness.monitor.onPress?()
        let model = overlay.shownTake
        try await waitUntil { state.dictationState == .listening && !model.content.switches.isEmpty }
        for _ in 0..<10 {
            for on in [true, false] {
                model.onSwitchMark?(.lips)
                XCTAssertEqual(model.content.switches.map(\.isOn), [true, on])
                XCTAssertEqual(model.content.switches.last?.line, on ? .next : .purpose)
                XCTAssertEqual(state.isOn(.lips), on)
                XCTAssertNil(state.requestedPlace)
                XCTAssertNil(state.placeOnceSilent)
            }
        }
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle }
        XCTAssertNil(state.requestedPlace)
        XCTAssertNil(state.lipsMayLearn)
        XCTAssertFalse(state.lipsStartNext)
    }

    /// Turned in the menu or in Settings while somebody speaks hands-free, the marks say so at
    /// once: a click on one that is behind would do the opposite of what it shows.
    func testTheMarksFollowEveryOtherPlace() async throws {
        let state = try await makeState()
        try speaks(0.6, to: state)
        await harness.capture.setBufferedSamples(MadeUpVoice.samples(seconds: 5, seed: 7))
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening && !self.overlay.shownTake.content.switches.isEmpty }
        XCTAssertNil(state.turnFromTheMenu(.onlyMe, on: true))
        XCTAssertEqual(overlay.shownTake.content.switches, [SwitchMark(one: .onlyMe, isOn: true)])
        XCTAssertFalse(state.writeOnlyMe(false))
        XCTAssertEqual(overlay.shownTake.content.switches, [SwitchMark(one: .onlyMe, isOn: false)])
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle }
    }

    func testAClickTurnsItWhileSomebodySpeaks() async throws {
        let state = try await makeState()
        let voice = try XCTUnwrap(SpeakerConditioning(ownerEmbedding: Self.voice))
        state.personInSound = { _ in voice }
        let speech = MadeUpVoice.samples(seconds: 5, seed: 7)
        await harness.capture.setBufferedSamples(speech)
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        try await waitUntil { !self.overlay.shownTake.content.switches.isEmpty }
        XCTAssertEqual(overlay.shownTake.content.switches, [SwitchMark(one: .onlyMe, isOn: false)])
        let before = await state.prepareSpeakerConditioningForCurrentTake(samples: speech)
        XCTAssertNil(before)

        overlay.shownTake.onSwitchMark?(.onlyMe)
        XCTAssertTrue(state.isOn(.onlyMe))
        XCTAssertEqual(overlay.shownTake.content.switches, [SwitchMark(one: .onlyMe, isOn: true)])
        XCTAssertEqual(state.dictationState, .listening, "the sentence goes on")
        let after = await state.prepareSpeakerConditioningForCurrentTake(samples: speech)
        XCTAssertNotNil(after, "and is written the new way")

        overlay.shownTake.onSwitchMark?(.onlyMe)
        XCTAssertFalse(state.isOn(.onlyMe))
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle }
        XCTAssertEqual(overlay.shownTake.switches, [])
    }

    /// Whatever the size, the block says all it can when the pointer rests on it, with the switches
    /// and their names. It lets every click through except right on one of them.
    func testTheSwitchesComeWithThePointerAndTakeAClick() async throws {
        let model = overlay.shownTake
        model.rest = .zero
        overlay.size = .small
        await overlay.present(.listening, elapsed: 0)
        overlay.showSwitches([SwitchMark(one: .onlyMe, isOn: false), SwitchMark(one: .lips, isOn: false)])
        let panel = try XCTUnwrap(overlay.activePanel)
        XCTAssertLessThan(
            panel.level.rawValue, Int(CGWindowLevelForKey(.desktopWindow)), "whoever works on this Mac sees nothing of a test"
        )
        func grows(to height: CGFloat) async throws {
            try await waitUntil {
                panel.contentView?.layoutSubtreeIfNeeded()
                return abs(model.blockPlace.height - height) < 1
            }
        }
        let line = Bauspiel.Size.capsuleHeight
        try await grows(to: Bauspiel.Size.capsuleSmallHeight)
        let onTheLine = CGPoint(
            x: panel.frame.minX + model.blockPlace.midX,
            y: panel.frame.maxY - model.blockPlace.minY - Bauspiel.Size.capsuleSmallHeight / 2
        )
        let size = panel.frame.size
        XCTAssertFalse(model.isPointedAt)
        XCTAssertTrue(panel.ignoresMouseEvents)
        overlay.pointerMoved(to: CGPoint(x: panel.frame.midX, y: panel.frame.minY + 4))
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertFalse(model.isPointedAt, "the window is larger than what is seen of it")

        overlay.pointerMoved(to: onTheLine)
        XCTAssertNil(model.pointedSwitch, "a click on \"Listening\" is for the app below")
        XCTAssertTrue(panel.ignoresMouseEvents)
        try await waitUntil {
            panel.contentView?.layoutSubtreeIfNeeded()
            return model.isPointedAt && self.place(of: .lips, in: panel) != nil
        }
        try await grows(to: line + 2 * NamedSwitches.row + NamedSwitches.gap + NamedSwitches.inset)
        XCTAssertEqual(panel.frame.size, size, "the glass grows, and its window stands still")

        // Within the glass and the row's rectangle, but outside its round end.
        overlay.pointerMoved(to: CGPoint(
            x: panel.frame.minX + model.blockPlace.minX + NamedSwitches.inset + 1,
            y: panel.frame.maxY - model.blockPlace.minY - line - 1
        ))
        XCTAssertTrue(model.isPointedAt)
        XCTAssertNil(model.pointedSwitch)
        XCTAssertTrue(panel.ignoresMouseEvents)
        for one in MainSwitch.allCases {
            let place = try XCTUnwrap(place(of: one, in: panel), "\(one)")
            overlay.pointerMoved(to: place)
            XCTAssertEqual(model.pointedSwitch, one)
            XCTAssertFalse(panel.ignoresMouseEvents)
        }
        overlay.pointerMoved(to: onTheLine, event: .leftMouseDragged)
        XCTAssertFalse(model.isPointedAt, "a selection drag is for the app underneath")
        XCTAssertTrue(panel.ignoresMouseEvents)
        overlay.pointerMoved(to: CGPoint(x: panel.frame.maxX + 40, y: panel.frame.minY - 40))
        XCTAssertFalse(model.isPointedAt)
        XCTAssertNil(model.pointedSwitch)
        XCTAssertTrue(panel.ignoresMouseEvents)
        try await grows(to: Bauspiel.Size.capsuleSmallHeight)

        overlay.pointerMoved(to: onTheLine)
        overlay.showSwitches([])
        XCTAssertFalse(model.isPointedAt, "the microphone has closed")
        XCTAssertTrue(panel.ignoresMouseEvents)
    }

    /// Who has no switches, too, finds the time and the key that finishes under the pointer.
    func testThePointerBringsWhatASmallerWindowLeavesOut() async throws {
        let model = OverlayModel(announcer: FakeAnnouncer())
        model.rest = .zero
        model.size = .tiny
        model.show(.listening, elapsed: 75)
        model.setHandsFree(finishKey: "Right Command")
        let before = model.content
        XCTAssertNil(before.elapsedTimer)
        XCTAssertFalse(before.showsKeyCap)

        model.setPointed(true)
        try await waitUntil { model.isPointedAt }
        XCTAssertNotNil(model.content.elapsedTimer)
        XCTAssertTrue(model.content.showsKeyCap)
        model.setPointed(false)
        XCTAssertEqual(model.content.size, .tiny)

        model.setPointed(true)
        try await waitUntil { model.isPointedAt }
        model.show(.transcribing, elapsed: 75)
        XCTAssertEqual(model.content.size, .tiny, "there is nothing to read any more")
        XCTAssertFalse(model.isPointedAt)
        // The next microphone can open without an intervening hide.
        model.show(.preparing, elapsed: 0)
        model.show(.listening, elapsed: 0)
        XCTAssertEqual(model.content.size, .tiny)
        model.hide()
        model.show(.listening, elapsed: 0)
        XCTAssertEqual(model.content.size, .tiny, "the pointer only lies there")
    }

    /// Who only passes on the way to another app finds nothing in the way.
    func testAPointerThatPassesBringsNothing() async throws {
        let model = OverlayModel(announcer: FakeAnnouncer())
        model.rest = .milliseconds(30)
        model.show(.listening, elapsed: 0)
        model.showSwitches([SwitchMark(one: .onlyMe, isOn: true)])
        model.setPointed(true)
        model.setPointed(false)
        try await Task.sleep(for: .milliseconds(90))
        XCTAssertFalse(model.isPointedAt)
    }

    func testTheMarksStandOnlyBesideListening() {
        let marks = [SwitchMark(one: .onlyMe, isOn: true)]
        func shown(_ state: DictationState, size: DictationOverlaySize = .normal) -> [SwitchMark] {
            OverlayContent.make(state: state, notice: nil, elapsed: 0, size: size, switches: marks).switches
        }
        XCTAssertEqual(shown(.listening), marks)
        for state in [DictationState.preparing, .transcribing, .inserting, .idle] { XCTAssertEqual(shown(state), [], "\(state)") }
        XCTAssertEqual(shown(.listening, size: .tiny), marks, "VoiceOver finds them there, too")
    }

    func testWhatIsSaidAboutThem() {
        let mark = SwitchMark(one: .lips, isOn: true), more = LipsQuestion.alsoOnlyMe()
        let on = TakeOutcome.switched(mark, hint: nil), told = TakeOutcome.switched(mark, hint: more)
        XCTAssertNotEqual(mark.sentence, SwitchMark(one: .lips, isOn: false).sentence)
        for outcome in [on, told] { XCTAssertEqual(outcome.title, mark.sentence) }
        XCTAssertEqual(on.message, mark.sentence)
        XCTAssertEqual(told.message, mark.sentence + " " + more)
        XCTAssertEqual([on.topic, told.topic], [.switched, .switchedWithMore], "there is more to read")
    }

    // MARK: Offered

    func testWhoWritesEverybodyIsOfferedOnlyMeOnceSomebodyElseTalked() async throws {
        let state = try await makeState()
        state.voiceOfferCountVoices = { _ in SpeakerVoiceCounts(voiced: 60, one: 35, mixed: 0) }
        state.evaluateVoiceOfferAfterTake(samples: MadeUpVoice.samples(seconds: 3, seed: 7), notice: nil)
        try await waitUntil { state.shownHomeOffer?.kind == .onlyMe }
        XCTAssertEqual(state.homeOffer?.actionTitle, HearsChoice.onlyMe.title())

        state.openVoiceOffer(.onlyMe)
        XCTAssertTrue(state.isOn(.onlyMe))
        XCTAssertNil(state.homeOffer)
        XCTAssertNil(state.requestedPlace, "the person stays where they are")
    }

    func testWhoHasJustTurnedItOffIsNotAskedThatDay() async throws {
        let state = try await makeState()
        state.voiceOfferCountVoices = { _ in SpeakerVoiceCounts(voiced: 60, one: 35, mixed: 0) }
        XCTAssertNil(state.turn(.onlyMe, on: true))
        XCTAssertNil(state.turn(.onlyMe, on: false))
        state.evaluateVoiceOfferAfterTake(samples: MadeUpVoice.samples(seconds: 3, seed: 7), notice: nil)
        try await waitUntil { state.voiceOfferTask == nil }
        XCTAssertNil(state.homeOffer)

        now += 86_401
        state.evaluateVoiceOfferAfterTake(samples: MadeUpVoice.samples(seconds: 3, seed: 7), notice: nil)
        try await waitUntil { state.homeOffer?.kind == .onlyMe }
    }

    // MARK: Helpers

    private static let voice = [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension)

    private func makeState(knowsVoice: Bool = true) async throws -> AppState {
        let state = harness.makeState()
        state.voiceOfferClock = { [weak self] in self?.now ?? .distantPast }
        await state.refreshModelState()
        try await waitUntil { state.isEngineReady }
        if knowsVoice {
            state.voiceLockProfiles = ["mic": VoiceLockProfile(
                embedding: Self.voice, enrolledSeconds: 12, sampleCount: 3, enrolledDeviceUID: "mic"
            )]
        }
        state.voiceLockEnabled = false
        return state
    }

    /// How much whoever speaks sounds like the person, as Voice Lock finds it.
    private func speaks(_ likeness: Float, to state: AppState) throws {
        let steps = (0..<25).flatMap { _ in [likeness, likeness, 0.1, 1] as [Float] }
        let heard = try XCTUnwrap(SpeakerConditioning(ownerEmbedding: Self.voice, fddt: steps))
        state.personInSound = { _ in heard }
    }

    private func say(_ words: String, to state: AppState) async throws {
        // As a take is read with the Lock: no word is taken out behind the recognizer's back.
        harness.transcription.usedSpeakerConditioning = state.isVoiceLockActive
        harness.transcription.text = words
        await harness.capture.setBufferedSamples(MadeUpVoice.samples(seconds: 2, seed: 7))
        harness.monitor.onPress?()
        try await waitUntil { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await waitUntil { state.dictationState == .idle }
        try await Task.sleep(for: .milliseconds(30))
    }

    /// The middle of a mark on the screen, found as the pointer finds it.
    private func place(of one: MainSwitch, in panel: NSPanel) -> CGPoint? {
        let size = panel.frame.size
        for y in stride(from: 0, to: size.height, by: 4) {
            let row = stride(from: 0, to: size.width, by: 2)
                .filter { self.overlay.shownTake.switchMark(at: CGPoint(x: $0, y: y)) == one }
            guard let first = row.first, let last = row.last else { continue }
            return CGPoint(x: panel.frame.minX + (first + last) / 2, y: panel.frame.maxY - y - 8)
        }
        return nil
    }

    private func waitUntil(
        _ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        for _ in 0..<30_000 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTFail("timed out", file: file, line: line)
    }
}

@MainActor
private final class MutableCount {
    var value = 0
}
