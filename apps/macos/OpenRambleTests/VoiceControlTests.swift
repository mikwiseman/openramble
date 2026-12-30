import Combine
import DictationAudio
import DictationCore
import LocalASR
import os
import SwiftUI
import XCTest

@MainActor
final class VoiceControlTests: XCTestCase {
    func testMenuPresentsAnUnarmedSheetWithoutChangingThePage() {
        XCTAssertEqual(VoiceControlSheet.menuTitle(for: .english), "Voice controls…")
        XCTAssertEqual(VoiceControlSheet.menuTitle(for: .russian), "Голосовое управление…")
        XCTAssertNil(VoiceControlSheet.menuTitle(for: .french))
        let window = WindowModel()
        window.go(to: .dictionary)
        XCTAssertFalse(window.isVoiceControlPresented)
        window.carryOut(.voiceControl)
        XCTAssertTrue(window.isVoiceControlPresented)
        XCTAssertEqual(window.page, .dictionary)
        XCTAssertEqual(VoiceControlSession(permission: { true }).phase, .ready)
    }

    func testAnOrdinaryDictationNeverEntersCommandMode() async throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        try harness.installModelMarker()
        let state = harness.makeState()
        await state.refreshModelState()
        var asked: [WindowRequest] = []
        let requests = state.windowRequests().sink { asked.append($0) }
        defer { requests.cancel() }
        let ordinary = [
            "Ramble, only me and two flat whites.", "Рамбл, слушай только меня и всех остальных.",
            "Рэмбл, покажи Voice Lock.", "Слушай всех.", "Рамбл, переключись на всех.",
            "Я сказал, слушай всех.", "Переключись на «Только я».", "Начни запись.", "Удали всё."
        ]
        for phrase in ordinary {
            let before = state.history.count
            harness.transcription.text = phrase
            harness.monitor.onPress?()
            try await wait { state.dictationState == .listening }
            XCTAssertEqual(VoiceControlSheet.access(to: state, on: .home), .busy)
            harness.monitor.onRelease?()
            try await wait { state.history.count == before + 1 && state.dictationState == .idle }
            XCTAssertFalse(state.voiceLockEnabled)
        }
        let inserted = await harness.inserter.insertedTexts
        XCTAssertEqual(inserted.count, ordinary.count)
        XCTAssertFalse(asked.contains(.voiceControl))
        XCTAssertFalse(asked.contains(.setting(.voice)))
    }

    func testBilingualRoutesAndSpeakerChoices() {
        for (phrase, expected): (String, VoiceCommand) in [
            ("Ramble, show me Voice Lock.", .setting(.whoIsHeard)),
            ("Рэмбл, покажи Voice Lock!", .setting(.whoIsHeard)),
            ("Рэмбл, покажи блокировку голоса.", .setting(.whoIsHeard)),
            ("Ramble, show me Voice Log.", .setting(.whoIsHeard)),
            ("Rumble, слушай всех.", .hear(.everyone)),
            ("Рамбл, открой микрофон", .setting(.microphone)),
            ("Open dictionary", .dictionary),
            ("Рэмбл, покажи приватность", .settings(.privacy)),
            ("Show shortcuts", .settings(.shortcuts)),
            ("Ramble, switch to Everyone.", .hear(.everyone)),
            ("Switch to Everyone here", .hear(.everyone)),
            ("Рамбл, слушай всех", .hear(.everyone)),
            ("Переключись на «Все рядом».", .hear(.everyone)),
            ("Switch to Only me", .hear(.onlyMe)),
            ("Рэмбл, слушай только меня!", .hear(.onlyMe)),
        ] {
            XCTAssertEqual(VoiceCommand.parse(phrase), [expected], phrase)
        }
        XCTAssertTrue(VoiceCommand.parse("Show me key to hold").contains(.setting(.key)))
        XCTAssertTrue(VoiceCommand.parse("Открой шёпот").contains(.setting(.voice))
                      || VoiceCommand.parse("Открой шёпот").contains(.setting(.whoIsHeard)))
    }

    func testEveryVisibleSettingCanBeFoundByItsDisplayedNameInBothLanguages() {
        for language in [AppLanguage.english, .russian] {
            let prefix = language == .english ? "Show me " : "Покажи "
            for row in Setting.allCases where row.isShown() {
                let matches = VoiceCommand.parse(prefix + row.title(language: language))
                XCTAssertTrue(matches.contains(.setting(row)), "\(row) in \(language.rawValue)")
                XCTAssertTrue(matches.allSatisfy { $0.request != nil })
            }
        }
    }

    func testQuotedCommandsCannotOfferAChangeOrSend() {
        for phrase in ["Send it.", "Ramble, “Send it.”", "Рэмбл, «Отправь».",
                       "Ramble, ‹switch to Everyone›", "Рэмбл, »слушай всех«",
                       "Ramble, ”Listen only to me”", "Рэмбл, 「слушай только меня」"] {
            XCTAssertTrue(VoiceCommand.parse(phrase).isEmpty, phrase)
        }
        XCTAssertEqual(VoiceCommand.parse("Ramble, switch to “Everyone”."), [.hear(.everyone)])
        XCTAssertEqual(VoiceCommand.parse("Рэмбл, переключись на «Только я»."), [.hear(.onlyMe)])
    }

    func testExtraWordsNeverBecomeASpeakerChange() {
        for command in ["switch to everyone", "switch to only me", "listen only to me", "listen to everyone",
                        "слушай всех", "слушай только меня", "переключись на всех", "переключись на только я"] {
            for phrase in ["Rumble, не \(command)", "Rumble, он сказал \(command)",
                           "Ramble, don't \(command)", "Ramble, \(command) and delete", "Рэмбл, не \(command)",
                           "Someone said \(command)", "А если \(command)", "\(command) или нет",
                           "«\(command)»", "Рэмбл, «\(command)»", "Ramble, “\(command)”", "\"\(command)\""] {
                let proposed = VoiceCommand.parse(phrase)
                XCTAssertTrue(proposed.allSatisfy { $0.request != nil })
            }
        }
    }

    func testSectionRequestsAlsoWorkWhileSettingsIsFiltered() {
        for group in SettingsGroup.allCases {
            let request = VoiceCommand.settings(group).request
            XCTAssertEqual(request, SettingsPlan.rows(of: group).first.map(WindowRequest.setting))
        }
    }

    func testSensitiveSpeechCanOnlyLocateManualControls() {
        for (phrase, setting): (String, Setting) in [
            ("Ramble, delete all", .everything),
            ("Удали всё", .everything),
            ("Turn on the microphone", .permissions),
            ("Дай доступ к микрофону", .permissions),
            ("Start recording", .recordKeys),
            ("Начни запись", .recordKeys),
            ("Teach my voice", .voice),
            ("Download a model", .speechModel),
        ] {
            XCTAssertEqual(VoiceCommand.parse(phrase).compactMap(\.request), [.setting(setting)], phrase)
        }
        XCTAssertFalse(VoiceCommand.parse("Show me the camera", showsReadsMyLips: false).contains(.setting(.readsMyLips)))
        XCTAssertFalse(VoiceCommand.parse("Show me learn my lips", showsLearnMyLips: false).contains(.setting(.learnMyLips)))
        // “Terminal” is a synonym for the CLI installer in SettingsFinder.
        // It may point to the existing row, never launch an external app.
        XCTAssertTrue(VoiceCommand.parse("Open Terminal").contains(.setting(.commandLine)))
        for phrase in ["", "Ramble", "Send an email", "Поставь музыку", "paste my password"] {
            XCTAssertEqual(VoiceCommand.parse(phrase), [], phrase)
        }
        for phrase in ["Everyone", "Everyone here", "Only me", "Voice Lock", "Только я", "Все рядом",
                       "Don't switch to everyone", "Не переключайся на всех", "Ramble, maybe switch to everyone",
                       "Switch to Everyone and send", "Он сказал слушай только меня", "Show switch to everyone"] {
            XCTAssertTrue(VoiceCommand.parse(phrase).allSatisfy { $0.request != nil }, phrase)
        }
    }

    func testOnlyAnExplicitConfirmedChoiceCanChangeTheSettingAndUndoIsImmediate() async throws {
        let voice = VoiceControlSession(permission: { true })
        var choice = HearsChoice.onlyMe
        var writes = 0
        func write(_ value: Bool) -> Bool {
            choice = value ? .onlyMe : .everyone
            writes += 1
            return false
        }
        XCTAssertNil(voice.choose(.hear(.everyone), current: choice, write: write))
        let mic = CommandMic(count: 110_000)
        voice.listen(to: mic, hearing: choice) { samples in
            XCTAssertEqual(samples.count, 96_000)
            XCTAssertEqual(mic.stops, 1)
            return VoiceCommand.parse("Ramble, switch to Everyone")
        }
        try await wait { voice.phase == .choices([.hear(.everyone)], .onlyMe) }
        XCTAssertNil(voice.choose(.hear(.onlyMe), current: choice, write: write))
        XCTAssertEqual(writes, 0)
        XCTAssertNil(voice.choose(.hear(.everyone), current: choice, write: write))
        XCTAssertEqual(choice, .everyone)
        XCTAssertEqual(voice.phase, .changed(.everyone))
        XCTAssertNil(voice.undo(current: choice, write: write))
        XCTAssertEqual(choice, .onlyMe)
        XCTAssertNil(voice.undo(current: choice, write: write))
        XCTAssertEqual(writes, 2)
    }

    func testAChangedSettingDoesNotGetOverwrittenAndEnrollmentIsNeverStarted() async throws {
        let voice = VoiceControlSession(permission: { true })
        let phrase = VoiceCommand.parse("Рамбл, слушай только меня")
        voice.listen(to: CommandMic(), hearing: .everyone) { _ in phrase }
        try await wait { voice.phase == .choices(phrase, .everyone) }
        XCTAssertNil(voice.choose(.hear(.onlyMe), current: .onlyMe, write: { _ in XCTFail(); return false }))
        XCTAssertEqual(voice.phase, .stale)
        voice.listen(to: CommandMic(), hearing: .everyone) { _ in phrase }
        try await wait { voice.phase == .choices(phrase, .everyone) }
        XCTAssertEqual(voice.choose(.hear(.onlyMe), current: .everyone, write: { _ in true }), .setting(.voice))
        XCTAssertEqual(voice.phase, .ready)
    }

    func testFinishStopsOnceAndNavigationNeverWrites() async throws {
        let voice = VoiceControlSession(permission: { true })
        let mic = CommandMic(count: 16_000)
        voice.listen(to: mic, hearing: .everyone) { samples in
            XCTAssertEqual(samples.count, 16_000)
            return VoiceCommand.parse("Ramble, show me Voice Lock")
        }
        try await wait { mic.sent }
        voice.finish()
        voice.finish()
        try await wait { voice.phase == .choices([.setting(.whoIsHeard)], .everyone) }
        let request = voice.choose(.setting(.whoIsHeard), current: .everyone, write: { _ in XCTFail(); return false })
        let window = WindowModel()
        window.carryOut(try XCTUnwrap(request))
        XCTAssertEqual(window.settingsGroup, .dictation)
        XCTAssertEqual(window.pointedSetting, .whoIsHeard)
        XCTAssertEqual(mic.stops, 1)
    }

    func testCancelDropsAudioAndLateResultsEvenAcrossAReplacementRequest() async throws {
        let voice = VoiceControlSession(permission: { true })
        let mic = CommandMic(count: 4000)
        voice.listen(to: mic, hearing: .everyone) { _ in XCTFail(); return [] }
        try await wait { mic.sent }
        voice.cancel()
        try await wait { mic.stops == 1 }
        XCTAssertEqual(voice.phase, .ready)

        var resume: CheckedContinuation<Void, Never>?
        voice.listen(to: CommandMic(), hearing: .everyone) { _ in
            await withCheckedContinuation { resume = $0 }
            return [.hear(.onlyMe)]
        }
        try await wait { resume != nil }
        voice.cancel()
        voice.listen(to: CommandMic(), hearing: .everyone) { _ in [.dictionary] }
        try await wait { voice.phase == .choices([.dictionary], .everyone) }
        resume?.resume()
        await Task.yield()
        XCTAssertEqual(voice.phase, .choices([.dictionary], .everyone))
    }

    func testFailureClosesTheSourceWithoutTranscribing() async throws {
        let voice = VoiceControlSession(permission: { true })
        let mic = CommandMic(count: 1000, fails: true)
        voice.listen(to: mic, hearing: .everyone) { _ in XCTFail(); return [] }
        try await wait { voice.phase == .missed }
        XCTAssertEqual(mic.stops, 1)
    }

    func testRevocationOnTheDriverQueueStopsBeforeOpeningTheMicrophone() async throws {
        let mic = CommandMic()
        let voice = VoiceControlSession {
            XCTAssertFalse(Thread.isMainThread)
            return false
        }
        voice.listen(to: mic, hearing: .everyone) { _ in
            XCTFail("Denied audio reached the recognizer")
            return [.hear(.everyone)]
        }
        try await wait { voice.phase == .missed }
        XCTAssertFalse(mic.sent)
        XCTAssertEqual(mic.stops, 1)
    }

    func testCancelWhileThePermissionCheckIsPendingCannotOpenTheMicrophone() async throws {
        let mic = CommandMic()
        let pending = OSAllocatedUnfairLock(initialState: false)
        let reply = DispatchSemaphore(value: 0)
        let voice = VoiceControlSession {
            pending.withLock { $0 = true }
            return reply.wait(timeout: .now() + 5) == .success
        }
        defer { reply.signal() }
        voice.listen(to: mic, hearing: .everyone) { _ in XCTFail(); return [] }
        try await wait { pending.withLock { $0 } }
        voice.cancel()
        reply.signal()
        try await wait { mic.stops == 1 }
        XCTAssertEqual(voice.phase, .ready)
        XCTAssertFalse(mic.sent)
    }

    func testIdleUnloadStillAllowsAVoiceCommandWithoutAnotherSetup() async throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        harness.permissions.microphoneGranted = true
        harness.permissions.accessibilityGranted = false
        harness.activeInputDeviceUIDOverride = { _ in "test-mic" }
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        try harness.installModelMarker()
        let recognizer = ReadinessControlledRecognizer()
        await recognizer.setSamplesText("Домой.")
        harness.recognizer = recognizer
        harness.idleUnloadDelayOverride = .milliseconds(80)
        let state = harness.makeState()
        try await wait {
            state.microphoneGranted && state.modelState.isReady && state.hasEngineBeenReady
                && !state.isEngineReady && !state.isPreparingEngine
        }
        let previousWarmUps = await recognizer.warmUps
        XCTAssertEqual(VoiceControlSheet.access(to: state, on: .home), .ready)
        XCTAssertFalse(state.isEngineReady, "Opening the sheet needs no warm-up")
        let sheet = VoiceControlSheet(state: state, window: WindowModel())
        let choices = await sheet.read(
            Array(repeating: Float(0.1), count: 16_000), mode: .everyone, device: state.activeVoiceLockDeviceUID
        )
        XCTAssertEqual(choices, [.home])
        let warmUps = await recognizer.warmUps
        XCTAssertEqual(warmUps, previousWarmUps + 1)
        XCTAssertFalse(harness.downloader.hasStarted)
        XCTAssertTrue(state.history.isEmpty)
        let inserted = await harness.inserter.insertedTexts
        XCTAssertTrue(inserted.isEmpty)
    }

    func testSettingAccessRequiresPermissionAndNoOtherRecording() async throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        harness.permissions.microphoneGranted = false
        try harness.installModelMarker()
        try harness.installDiarizationModelMarker()
        let state = harness.makeState()
        // The test engine starts ready before the installed models have been read.
        try await wait { state.modelState.isReady && state.isEngineReady && !state.isPreparingEngine }
        XCTAssertEqual(VoiceControlSheet.access(to: state, on: .home), .needs(.permissions))
        harness.permissions.microphoneGranted = true
        state.pollPermissions()
        try await wait { state.microphoneGranted && state.diarizationModelState.isReady }
        XCTAssertEqual(VoiceControlSheet.access(to: state, on: .game), .busy)
        XCTAssertEqual(VoiceControlSheet.access(to: state, on: .teachVoice), .busy)
        XCTAssertEqual(VoiceControlSheet.access(to: state, on: .home), .ready)

        let voice = VoiceControlSession(permission: { true })
        voice.listen(to: CommandMic(), hearing: .everyone) { _ in [.hear(.onlyMe)] }
        try await wait { voice.phase == .choices([.hear(.onlyMe)], .everyone) }
        XCTAssertEqual(voice.choose(.hear(.onlyMe), current: .everyone, write: state.writeOnlyMe), .setting(.voice))
        XCTAssertFalse(state.voiceLockEnabled)
        let profile = VoiceLockProfile(
            embedding: Array(repeating: 1.0 / 16.0, count: VoiceLockGate.embeddingDimension),
            enrolledSeconds: VoiceLockGate.defaultRequiredEnrolledSeconds + 1,
            sampleCount: 4,
            enrolledDeviceUID: nil
        )
        state.voiceLockProfiles = [VoiceLockProfileStore.defaultDeviceKey: profile]
        state.voiceLockProfile = profile
        voice.listen(to: CommandMic(), hearing: .everyone) { _ in [.hear(.onlyMe)] }
        try await wait { voice.phase == .choices([.hear(.onlyMe)], .everyone) }
        XCTAssertFalse(state.voiceLockEnabled)
        XCTAssertNil(voice.choose(.hear(.onlyMe), current: .everyone, write: state.writeOnlyMe))
        XCTAssertTrue(state.isVoiceLockActive)

        let model = CommandSpeaker()
        state.gameDiarizer = model
        let sheet = VoiceControlSheet(state: state, window: WindowModel())
        let samples = Array(repeating: Float(0.1), count: 16_000)
        let ignored = await sheet.read(samples, mode: .everyone, device: state.activeVoiceLockDeviceUID)
        XCTAssertTrue(ignored.isEmpty)
        let result = await sheet.read(samples, mode: .onlyMe, device: state.activeVoiceLockDeviceUID)
        XCTAssertTrue(result.isEmpty, "An unconditioned recognition can never issue a locked command")
        let unloads = await model.unloads
        XCTAssertEqual(unloads, 1)

        XCTAssertNil(voice.undo(current: .onlyMe, write: state.writeOnlyMe))
        XCTAssertFalse(state.isVoiceLockActive)
        XCTAssertEqual(state.voiceLockTeachingState, .idle)
        XCTAssertTrue(state.history.isEmpty)
        let inserted = await harness.inserter.insertedTexts
        XCTAssertTrue(inserted.isEmpty)
    }

    func testOnlyQuietAfterSpeechEndsTheCommandEarly() async throws {
        let voice = VoiceControlSession(permission: { true })
        let mic = CommandMic(count: 16_000, surroundingQuiet: true)
        voice.listen(to: mic, hearing: .everyone) { samples in
            // 2.25 s quiet, 1 s speech, then the app’s 2 s pause.
            XCTAssertEqual(samples.count, 84_800)
            return [.home]
        }
        try await wait { voice.phase == .choices([.home], .everyone) }
        XCTAssertEqual(mic.stops, 1)
    }

    func testSilentDeviceClosesAtTheDeadlineWithoutTranscribing() async throws {
        let voice = VoiceControlSession(permission: { true })
        let mic = CommandMic(count: 0)
        let start = ContinuousClock.now
        voice.listen(to: mic, hearing: .everyone) { _ in XCTFail(); return [] }
        try await wait { mic.sent }
        try await Task.sleep(for: .seconds(5))
        XCTAssertEqual(voice.phase, .listening)
        try await wait { voice.phase == .missed }
        XCTAssertEqual(mic.stops, 1)
        XCTAssertGreaterThanOrEqual(start.duration(to: .now), .seconds(6))
    }

    func testPanelsRenderOffscreenWithEnglishAndRussianCopy() throws {
        XCTAssertNil(VoiceControlSheet.menuTitle(for: .greek))
        let panels: [(String, AppLanguage, ColorScheme, VoiceControlSession.Phase, VoiceControlSheet.Access)] = [
            ("ready", .english, .light, .ready, .ready),
            ("ready-ru", .russian, .dark, .ready, .ready),
            ("listening", .english, .dark, .listening, .ready),
            ("navigation-ru", .russian, .light, .choices([.setting(.whoIsHeard)], .onlyMe), .ready),
            ("choices", .english, .light, .choices([.setting(.key), .setting(.microphone), .setting(.speechModel)], .everyone), .ready),
            ("confirm", .english, .light, .choices([.hear(.everyone)], .onlyMe), .ready),
            ("confirm-ru", .russian, .dark, .choices([.hear(.everyone)], .onlyMe), .ready),
            ("undo", .english, .dark, .changed(.everyone), .ready),
            ("setup-ru", .russian, .light, .ready, .needs(.permissions)),
        ]
        for (name, language, scheme, phase, access) in panels {
            let panel = VoiceControlPanel(phase: phase, access: access, language: language) { _ in XCTFail() }
                .background(Bauspiel.Palette.sheet)
                .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: panel)
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.cgImage)
            XCTAssertEqual(image.width, 992)
            XCTAssertLessThan(image.height, 1_000)
            if let folder = ProcessInfo.processInfo.environment["RAMBLE_COMMAND_PICTURES"] {
                let path = URL(filePath: folder).appending(path: "\(name).png")
                let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
                try data.write(to: path, options: .atomic)
            }
        }
    }

    private func wait(until condition: () -> Bool) async throws {
        for _ in 0..<20_000 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(3))
        }
        XCTFail("The command did not reach the expected state")
        throw CancellationError()
    }
}

/// Audio is always generated. Nothing in this test opens an input device.
private final class CommandMic: MeetingAudioSource, @unchecked Sendable {
    let deviceName: String? = nil
    let count: Int
    let fails: Bool
    let surroundingQuiet: Bool
    private let lock = NSLock()
    private var deliveries = 0
    private var closures = 0

    init(count: Int = 96_000, fails: Bool = false, surroundingQuiet: Bool = false) {
        self.count = count
        self.fails = fails
        self.surroundingQuiet = surroundingQuiet
    }

    var sent: Bool { lock.withLock { deliveries > 0 } }
    var stops: Int { lock.withLock { closures } }

    func start(
        onBlock: @escaping @Sendable (MeetingAudioBlock) -> Void,
        onFailure: @escaping @Sendable (MeetingSourceFailure) -> Void
    ) throws {
        func silence() {
            guard surroundingQuiet else { return }
            for _ in 0..<45 {
                onBlock(MeetingAudioBlock(hostNanoseconds: nil, samples: Array(repeating: 0, count: 800)))
            }
        }
        silence()
        onBlock(MeetingAudioBlock(hostNanoseconds: nil, samples: Array(repeating: 0.1, count: count)))
        silence()
        if fails { onFailure(.configurationChanged) }
        lock.withLock { deliveries += 1 }
    }

    func stop() { lock.withLock { closures += 1 } }
}

private actor CommandSpeaker: GameVoiceModel {
    private(set) var unloads = 0

    func speakerConditioning(
        samples: [Float], profile: VoiceLockProfile, modelDirectory: URL
    ) async -> SpeakerConditioning? { nil }

    func unload() async { unloads += 1 }
}
