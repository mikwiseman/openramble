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
        overlay = DictationOverlay(announcer: FakeAnnouncer(), offerDuration: .seconds(60))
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

    // MARK: One name, one state

    func testTheyAreCalledTheSameEverywhere() {
        for language in AppLanguage.allCases {
            XCTAssertEqual(MainSwitch.onlyMe.title(language: language), HearsChoice.onlyMe.title(language: language))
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
        XCTAssertEqual(state.switchMarks, [], "whoever has set up neither sees the window as it always was")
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

    /// Before the camera opens and anything is downloaded, Home says so.
    func testTheLipsAskOnHomeFirst() async throws {
        harness.lipReadingBuildEnabled = true
        harness.screenCameraPermission = .notDetermined
        let state = try await makeState()
        XCTAssertNotNil(state.lipsQuestion)
        XCTAssertEqual(state.turn(.lips, on: true), .askAboutLips)
        XCTAssertFalse(state.readsMyLips)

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

    /// What waits for a click, because it doesn't sound like them, turns nothing either.
    func testASentenceThatWaitsForAClickTurnsNothing() async throws {
        harness.defaults.set(true, forKey: "otherVoiceWaits")
        harness.activeInputDeviceUIDOverride = { _ in "mic" }
        let state = try await makeState()
        XCTAssertNil(state.turn(.onlyMe, on: true))
        state.cleanerLikenessOfSound = { _, _ in 0.1 }
        try speaks(0.6, to: state)
        try await say("Ramble, everyone.", to: state)
        XCTAssertTrue(state.isOn(.onlyMe))
        XCTAssertEqual(state.waitingWords?.words, "Ramble, everyone.")
        XCTAssertEqual(state.history.map(\.text), ["Ramble, everyone."])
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

    /// The lips are asked only about a whisper that the three microphones heard, and those wait
    /// for a habit otherwise. Where the lips may see, already the first whisper has them.
    func testWhereTheLipsMaySeeTheThreeMicrophonesComeAtOnce() async throws {
        harness.lipReadingBuildEnabled = true
        let state = try await makeState(), microphones = OreThreeMicProvider(isEnabled: { false })
        state.threeMicProvider = microphones
        state.voiceLockEnabled = true
        XCTAssertTrue(state.isVoiceLockActive)
        XCTAssertFalse(microphones.readsLips, "nobody pays for lips that are off")
        state.readsMyLips = true
        XCTAssertTrue(microphones.readsLips)
        state.voiceLockEnabled = false
        XCTAssertFalse(microphones.readsLips, "they rest")
        state.voiceLockEnabled = true
        XCTAssertTrue(microphones.readsLips)

        // The app starts with them on.
        let next = OreThreeMicProvider(isEnabled: { false })
        state.threeMicProvider = next
        XCTAssertTrue(next.readsLips)
        state.turnOffLips()
        XCTAssertFalse(next.readsLips)
    }

    /// The lesson learns how the microphone hears them. After a whisper it would get three of them.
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
        XCTAssertFalse(microphones.isEnabled())
        XCTAssertFalse(microphones.wantsThreeMicrophones())
        state.leaveReading()
        state.tellMicrophonesOfTheVoice()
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

    // MARK: In the menu

    func testTheMenuSaysOnceHowToTurnItOff() async throws {
        let state = try await makeState()
        XCTAssertNil(state.turnFromTheMenu(.onlyMe, on: true))
        let told = SwitchMark(one: .onlyMe, isOn: true)
        XCTAssertEqual(overlay.shownTake.outcome, .switched(told, hint: MainSwitch.onlyMe.howToTurnOff()))
        await overlay.dismiss()
        overlay.shownTake.show(.preparing, elapsed: 0)
        overlay.shownTake.hide()
        XCTAssertNil(state.turnFromTheMenu(.onlyMe, on: false))
        XCTAssertNil(state.turnFromTheMenu(.onlyMe, on: true))
        XCTAssertNil(overlay.shownTake.outcome, "the tick is the answer")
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

    /// A sign without a word says its name in the first three takes, and no more.
    func testAMarkSaysItsNameInTheFirstTakes() async throws {
        let state = try await makeState()
        let voice = try XCTUnwrap(SpeakerConditioning(ownerEmbedding: Self.voice))
        state.personInSound = { _ in voice }
        await harness.capture.setBufferedSamples(MadeUpVoice.samples(seconds: 5, seed: 7))
        XCTAssertNil(state.turn(.onlyMe, on: true))
        let model = overlay.shownTake
        // The state is known a moment before the window is there.
        model.introductionTimes = (.milliseconds(100), .seconds(60))
        for take in 1...AppState.introductions + 1 {
            harness.monitor.onPress?()
            try await waitUntil { state.dictationState == .listening && !model.content.switches.isEmpty }
            if take <= AppState.introductions {
                try await waitUntil { model.introducedSwitch == .onlyMe }
                XCTAssertEqual(model.namedSwitch, .onlyMe)
            } else {
                try await Task.sleep(for: .milliseconds(100))
                XCTAssertNil(model.introducedSwitch, "they know it by now")
            }
            XCTAssertEqual(
                harness.defaults.integer(forKey: AppState.introducedKey(.onlyMe)), min(take, AppState.introductions)
            )
            harness.monitor.onRelease?()
            try await waitUntil { state.dictationState == .idle }
            XCTAssertNil(model.introducedSwitch, "it goes with the microphone")
        }
    }

    /// The name alone would say that it is on, and the pointer knows better what is asked for.
    func testAMarkThatIsOffDoesNotSayItsName() async throws {
        let model = overlay.shownTake, on = MainSwitch.allCases.map { SwitchMark(one: $0, isOn: true) }
        model.introductionTimes = (.zero, .seconds(60))
        let shown = MutableCount()
        await overlay.present(.listening, elapsed: 0)
        overlay.showSwitches([SwitchMark(one: .onlyMe, isOn: false)])
        overlay.introduce(.onlyMe) { shown.value += 1 }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(model.introducedSwitch)
        XCTAssertEqual(shown.value, 0)

        overlay.showSwitches([])
        overlay.showSwitches(on)
        overlay.introduce(.onlyMe) { shown.value += 1 }
        try await waitUntil { model.introducedSwitch == .onlyMe }
        overlay.introduce(.lips) { shown.value += 1 }
        XCTAssertEqual(model.namedSwitch, .onlyMe, "one in each take")
        model.pointedSwitch = .lips
        XCTAssertEqual(model.namedSwitch, .lips)
        model.pointedSwitch = nil

        overlay.showSwitches([SwitchMark(one: .onlyMe, isOn: false), on[1]])
        XCTAssertNil(model.namedSwitch)
        overlay.showSwitches(on)
        XCTAssertNil(model.namedSwitch)
        XCTAssertEqual(shown.value, 1)

        overlay.showSwitches([])
        model.introductionTimes = (.zero, .milliseconds(10))
        overlay.showSwitches(on)
        overlay.introduce(.lips) { shown.value += 1 }
        try await waitUntil { shown.value == 2 && model.introducedSwitch == nil }
    }

    /// The window lets every click through to the app below, except right on a mark.
    func testTheWindowTakesAClickOnlyOnAMark() async throws {
        await overlay.present(.listening, elapsed: 0)
        overlay.showSwitches([SwitchMark(one: .onlyMe, isOn: false), SwitchMark(one: .lips, isOn: false)])
        let panel = try XCTUnwrap(overlay.activePanel)
        panel.contentView?.layoutSubtreeIfNeeded()
        try await waitUntil { panel.contentView?.layoutSubtreeIfNeeded(); return self.place(of: .lips, in: panel) != nil }
        XCTAssertTrue(panel.ignoresMouseEvents)

        for one in MainSwitch.allCases {
            let place = try XCTUnwrap(place(of: one, in: panel), "\(one)")
            overlay.pointerMoved(to: place)
            XCTAssertEqual(overlay.shownTake.pointedSwitch, one)
            XCTAssertFalse(panel.ignoresMouseEvents)
        }
        overlay.pointerMoved(to: CGPoint(x: panel.frame.minX + 20, y: panel.frame.midY))
        XCTAssertNil(overlay.shownTake.pointedSwitch, "on the reeds")
        XCTAssertTrue(panel.ignoresMouseEvents)

        let last = try XCTUnwrap(place(of: .lips, in: panel))
        overlay.pointerMoved(to: last)
        overlay.showSwitches([])
        XCTAssertTrue(panel.ignoresMouseEvents, "the microphone has closed")
    }

    /// A name that comes under the pointer moves no mark away from it.
    func testTheNamesMoveNothing() async throws {
        await overlay.present(.listening, elapsed: 0)
        overlay.showSwitches([SwitchMark(one: .onlyMe, isOn: true), SwitchMark(one: .lips, isOn: true)])
        let panel = try XCTUnwrap(overlay.activePanel)
        try await waitUntil { panel.contentView?.layoutSubtreeIfNeeded(); return self.place(of: .lips, in: panel) != nil }
        let size = panel.contentView?.fittingSize
        for one in [MainSwitch.onlyMe, .lips, nil] {
            overlay.shownTake.pointedSwitch = one
            panel.contentView?.layoutSubtreeIfNeeded()
            XCTAssertEqual(panel.contentView?.fittingSize, size, "\(String(describing: one))")
        }
    }

    func testTheMarksStandOnlyBesideListening() {
        let marks = [SwitchMark(one: .onlyMe, isOn: true)]
        func shown(_ state: DictationState, size: DictationOverlaySize = .normal) -> [SwitchMark] {
            OverlayContent.make(state: state, notice: nil, elapsed: 0, size: size, switches: marks).switches
        }
        XCTAssertEqual(shown(.listening), marks)
        for state in [DictationState.preparing, .transcribing, .inserting, .idle] { XCTAssertEqual(shown(state), [], "\(state)") }
        XCTAssertEqual(shown(.listening, size: .small), [], "the reeds have it to themselves")
        XCTAssertEqual(shown(.listening, size: .tiny), [])
    }

    func testWhatIsSaidAboutThem() {
        let original = L10n.shared.language
        defer { L10n.shared.language = original }
        L10n.shared.language = .english
        let on = TakeOutcome.switched(SwitchMark(one: .onlyMe, isOn: true), hint: nil)
        XCTAssertEqual(on.title, "“Only me” is on.")
        XCTAssertEqual(on.message, "“Only me” is on.")
        let off = TakeOutcome.switched(SwitchMark(one: .lips, isOn: false), hint: nil)
        XCTAssertEqual(off.title, "“Read my lips” is off.")
        let told = TakeOutcome.switched(SwitchMark(one: .onlyMe, isOn: true), hint: MainSwitch.onlyMe.howToTurnOff())
        XCTAssertEqual(told.message, "“Only me” is on. To turn it off, say “Ramble, everyone”.")
        XCTAssertGreaterThan(told.duration, on.duration, "there is more to read")
    }

    // MARK: Offered

    func testWhoWritesEverybodyIsOfferedOnlyMeOnceSomebodyElseTalked() async throws {
        let state = try await makeState()
        state.voiceOfferCountVoices = { _ in SpeakerVoiceCounts(voiced: 60, one: 35, mixed: 0) }
        state.evaluateVoiceOfferAfterTake(samples: MadeUpVoice.samples(seconds: 3, seed: 7), notice: nil)
        try await waitUntil { self.overlay.shownTake.voiceOffer?.kind == .onlyMe }
        XCTAssertEqual(overlay.shownTake.voiceOffer?.actionTitle, HearsChoice.onlyMe.title())

        overlay.shownTake.triggerVoiceOfferAction()
        XCTAssertTrue(state.isOn(.onlyMe))
        XCTAssertNil(state.requestedPlace, "the person stays where they are")
        XCTAssertEqual(
            overlay.shownTake.outcome,
            .switched(SwitchMark(one: .onlyMe, isOn: true), hint: MainSwitch.onlyMe.howToTurnOff())
        )
    }

    func testWhoHasJustTurnedItOffIsNotAskedThatDay() async throws {
        let state = try await makeState()
        state.voiceOfferCountVoices = { _ in SpeakerVoiceCounts(voiced: 60, one: 35, mixed: 0) }
        XCTAssertNil(state.turn(.onlyMe, on: true))
        XCTAssertNil(state.turn(.onlyMe, on: false))
        state.evaluateVoiceOfferAfterTake(samples: MadeUpVoice.samples(seconds: 3, seed: 7), notice: nil)
        try await waitUntil { state.voiceOfferTask == nil }
        XCTAssertNil(overlay.shownTake.voiceOffer)

        now += 86_401
        state.evaluateVoiceOfferAfterTake(samples: MadeUpVoice.samples(seconds: 3, seed: 7), notice: nil)
        try await waitUntil { self.overlay.shownTake.voiceOffer?.kind == .onlyMe }
        overlay.shownTake.dismissVoiceOfferAsNotNow()
        now += 30 * 86_400
        state.evaluateVoiceOfferAfterTake(samples: MadeUpVoice.samples(seconds: 3, seed: 7), notice: nil)
        try await waitUntil { state.voiceOfferTask == nil }
        XCTAssertNil(overlay.shownTake.voiceOffer, "one “Not now” is an answer")
    }

    // MARK: The marks as drawn

    func testAMarkStaysInItsPlace() {
        let rect = CGRect(origin: .zero, size: SwitchGlyph.size)
        for one in MainSwitch.allCases {
            for part in [SwitchStrokes.Part.own, .others] {
                for on in stride(from: 0.0, through: 1, by: 0.25) {
                    let drawn = SwitchStrokes(one: one, part: part, on: on).path(in: rect).boundingRect
                    guard !drawn.isNull, !drawn.isEmpty else { continue }
                    XCTAssertTrue(rect.contains(drawn), "\(one) \(part) \(on): \(drawn)")
                }
            }
        }
        func tall(_ part: SwitchStrokes.Part, _ on: Double) -> CGFloat {
            SwitchStrokes(one: .onlyMe, part: part, on: on).path(in: rect).boundingRect.height
        }
        XCTAssertGreaterThan(tall(.own, 1), 3 * tall(.others, 1), "one stands and the others lie down")
        XCTAssertGreaterThan(tall(.others, 0), 0.7 * tall(.own, 0), "nobody stands out")
        let shut = SwitchStrokes(one: .lips, part: .own, on: 0).path(in: rect).boundingRect.height
        XCTAssertGreaterThan(SwitchStrokes(one: .lips, part: .own, on: 1).path(in: rect).boundingRect.height, shut + 3)
    }

    // MARK: Helpers

    private static let voice = [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension)

    private func makeState(knowsVoice: Bool = true) async throws -> AppState {
        let state = harness.makeState()
        state.isOverFullScreenTalk = { false }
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
        let row = stride(from: 0, to: size.width, by: 2)
            .filter { self.overlay.shownTake.switchMark(at: CGPoint(x: $0, y: size.height / 2)) == one }
        guard let first = row.first, let last = row.last else { return nil }
        return CGPoint(x: panel.frame.minX + (first + last) / 2, y: panel.frame.midY)
    }

    private func waitUntil(
        _ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        for _ in 0..<1500 {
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
