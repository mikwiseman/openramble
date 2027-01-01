import AppKit
import CryptoKit
import DictationAudio
import DictationCore
import LocalASR
import QuartzCore
import SwiftUI
import XCTest

/// Every page of the one window, shown with a made-up library: something is on
/// it, it stays inside the window, and with 5,000 dictations it still comes at
/// once.
///
/// `scripts/window-pictures.sh <folder>` runs only this class and keeps a
/// picture of every page, to be laid beside the design. The folder arrives in
/// RAMBLE_WINDOW_PICTURES (with xcodebuild, TEST_RUNNER_RAMBLE_WINDOW_PICTURES).
/// Without it no picture is written and the pages are checked all the same.
///
/// The window is a real one, far outside the screen: it never comes to the front
/// and never takes the keyboard.
@MainActor
final class WindowPicturesTests: XCTestCase {
    /// How long the main thread may work before a page stands, in milliseconds.
    /// Far more than it should need: a busy build machine is not a broken page.
    private enum Limit {
        static let page = 2_500.0
        static let nextDictation = 600.0
    }

    private var worlds: [WindowWorld] = []
    /// One window at a time: two of them would share the search and the page of
    /// a recording that runs.
    private var stage: WindowStage?
    private var language = AppLanguage.english

    private var folder: URL? {
        let environment = ProcessInfo.processInfo.environment
        let path = environment["RAMBLE_WINDOW_PICTURES"] ?? environment["TEST_RUNNER_RAMBLE_WINDOW_PICTURES"]
        guard let path, !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    override func setUp() async throws {
        language = L10n.shared.language
        L10n.shared.language = .english
        if let folder { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    }

    override func tearDown() async throws {
        stage?.close()
        stage = nil
        worlds.forEach { $0.close() }
        worlds = []
        L10n.shared.language = language
    }

    // MARK: - The pages

    /// The world is what the pages below rely on.
    func testTheMadeUpWorldIsWhole() async throws {
        let state = try await makeWorld(.ordinary).state
        XCTAssertEqual(state.history.count, 14)
        XCTAssertEqual(state.history.filter(\.isKept).count, 1)
        XCTAssertEqual(Set(state.history.map { Calendar.current.startOfDay(for: $0.date) }).count, 3)
        XCTAssertEqual(state.recordings.map(\.id), [WindowWorld.Said.shop.id, WindowWorld.Said.talk.id])
        XCTAssertEqual(state.momentFlags(for: WindowWorld.Said.shop.id).count, 2)
        XCTAssertEqual(state.replacements.count, 9)
        XCTAssertEqual(state.snippets.count, 1)
        XCTAssertTrue(state.isVoiceLockActive)
        let numbers = RambleNumbers(state.rambleStats)
        XCTAssertEqual(numbers.words, 12_480)
        XCTAssertEqual(numbers.days.count, 56)
        XCTAssertEqual(numbers.daysInARow, 12)
    }

    func testEveryPage() async throws {
        let world = try await makeWorld(.ordinary)
        for look in looks {
            let stage = try await show(world, look)
            try await see("home", on: stage)
            try await see("dictation", on: stage) { $0.open(WindowWorld.Said.calm.id) }
            try await see("dictation-short", on: stage) { $0.open(WindowWorld.Said.dinner.id) }
            try await see("recording", on: stage) { $0.open(WindowWorld.Said.shop.id) }
            try await see("recording-one-voice", on: stage) { $0.open(WindowWorld.Said.talk.id) }
            try await see("chosen", on: stage) {
                $0.go(to: .said([WindowWorld.Said.calm.id, WindowWorld.Said.dinner.id, WindowWorld.Said.shop.id]))
            }
            try await see("dictionary", on: stage) { $0.go(to: .dictionary) }
            for (index, group) in SettingsGroup.allCases.enumerated() {
                try await see("settings-\(index + 1)", on: stage) { $0.openSettings(group) }
            }
            for setting in [Setting.windowSize, .aiApps, .credits] {
                try await see("settings-at-\(setting.rawValue)", on: stage) { $0.open(.setting(setting)) }
            }
            try await see("screen", on: stage) { $0.go(to: .recordScreen) }
            try await see("voice", on: stage) { $0.go(to: .teachVoice) }
            stage.change { $0.leave() }

            // The list the other way round: gone where it was, and here where
            // there was no room for it.
            let hidden = !look.isNarrow
            try await see(look.isNarrow ? "home-list" : "home-folded", on: stage) {
                $0.go(to: .home)
                $0.isListHidden = hidden
            }
            try await see(look.isNarrow ? "dictation-list" : "dictation-folded", on: stage) {
                $0.open(WindowWorld.Said.calm.id)
                $0.isListHidden = hidden
            }
            try await see(look.isNarrow ? "recording-list" : "recording-folded", on: stage) {
                $0.open(WindowWorld.Said.shop.id)
                $0.isListHidden = hidden
            }
            stage.change { $0.isListHidden = nil }

            world.state.coverHistoryText = true
            try await see("covered", on: stage) { $0.open(WindowWorld.Said.calm.id) }
            world.state.coverHistoryText = false

            let calm = try XCTUnwrap(world.state.history.first { $0.id == WindowWorld.Said.calm.id })
            world.state.shapedRambles[calm.id] = ShapedRamble(original: calm.text, shaped: WindowWorld.letter, recipe: .email)
            try await see("dictation-email", on: stage)
            world.state.shapedRambles[calm.id] = nil

            world.state.deleteHistoryEntries([WindowWorld.Said.dinner.id])
            XCTAssertNotNil(world.state.justDeleted)
            try await see("deleted", on: stage)
            stage.change { $0.putBackDeleted(in: world.state) }

            // The answer to a click, and what went wrong while nobody had the window before them.
            let failed = DictationNotice(kind: .failure, message: "Something with a longer sentence went wrong here.")
            world.state.notify(failed, on: stage.model.page)
            try await see("answer", on: stage)
            if let answer = world.state.windowNotices.overRecord(on: stage.model.page) { world.state.putAway(answer) }
            world.state.notify(failed)
            try await see("home-unread", on: stage) { $0.go(to: .home) }
            let unread = try XCTUnwrap(world.state.windowNotices.onHome)
            world.state.putAway(unread)
        }
    }

    /// The voice is known, and the café shows what it is good for: when others
    /// would have been written instead, and when nothing would.
    func testTheCafeAfterTheLesson() async throws {
        let world = try await makeWorld(.ordinary)
        let own = ReadLine.readAloudLines.prefix(2).joined(separator: " ")
        let everybody = "There was nothing so very remarkable. \(own) She thought it over afterwards."
        for look in looks {
            let stage = try await show(world, look)
            for (name, without) in [("voice-cafe", everybody), ("voice-cafe-nothing", "")] {
                stage.change { $0.go(to: .home) }
                try await stage.settle(for: false)
                try await see(name, on: stage) {
                    $0.go(to: .teachVoice)
                    world.state.voiceLockTeachingState = .completed
                    world.state.cafeVisit = CafeVisit(withVoice: own, without: without, sound: [])
                }
            }
        }
        // The longest words in the smallest window: what is on and the way on have to be seen.
        for language in [AppLanguage.german, .russian, .hebrew] {
            L10n.shared.language = language
            let stage = try await show(world, Look(size: Look.smallest, isDark: language == .russian))
            stage.change { $0.go(to: .home) }
            try await stage.settle(for: false)
            try await see("voice-cafe-\(language.rawValue)", on: stage) {
                $0.go(to: .teachVoice)
                world.state.voiceLockTeachingState = .completed
                world.state.cafeVisit = CafeVisit(withVoice: own, without: everybody, sound: [])
            }
        }
    }

    /// No bitmap, no click, no selected row. The runner checks AppKit's diagnostic too.
    func testSidebarSearchWithoutPicturesOrSelection() async throws {
        let world = try await makeWorld(.ordinary)
        let stage = try await show(world, Look(size: Look.wide, isDark: false))
        let initial = try XCTUnwrap(stage.sidebarRows)
        XCTAssertGreaterThan(initial, 10)
        for (query, found) in [("window", true), ("zeppelin", false)] {
            XCTAssertNil(stage.model.page.open)
            stage.change { $0.search.query = query }
            try await wait("search results") { stage.model.search.results != nil }
            XCTAssertEqual(stage.model.search.results?.isEmpty, !found)
            try await stage.settle(for: false)
            XCTAssertLessThan(try XCTUnwrap(stage.sidebarRows), initial)
            stage.change { $0.search.query = "" }
            try await wait("search cleared") { stage.model.search.results == nil }
            try await stage.settle(for: false)
            XCTAssertEqual(stage.sidebarRows, initial)
            XCTAssertNil(stage.model.page.open)
        }
    }

    func testTheThreeKindsOfList() async throws {
        let world = try await makeWorld(.ordinary)
        // Give the two saved recordings different signs in this set of pictures.
        var film = try XCTUnwrap(world.state.recordings.last)
        film.captureKind = .screen
        try XCTUnwrap(world.state.meetingStore).write(film)
        world.state.reloadRecordings()
        for language in [AppLanguage.english, .russian, .german, .hebrew] {
            L10n.shared.language = language
            for look in looks + [Look(size: Look.smallest, isDark: language == .hebrew || language == .russian)] {
                let stage = try await show(world, look)
                let name = "list-\(language.rawValue)"
                stage.change { $0.isListHidden = false }
                for scope in LibraryScope.allCases {
                    try await see("\(name)-\(scope.rawValue)", on: stage) { $0.scope = scope }
                    XCTAssertNotNil(stage.list)
                }
                // The train is in a dictation only. Show all leaves the query in place.
                stage.change { $0.search.query = "platform" }
                try await wait("the answer about the train") { stage.model.search.hasAnswer }
                try await see("\(name)-empty", on: stage)
                XCTAssertEqual(stage.model.scope, .recordings)
                // On a busy machine the table has its row a moment after the answer.
                try await wait("the row that offers all") { stage.sidebarRows == 1 }
                XCTAssertEqual(stage.sidebarRows, 1)
                stage.change { $0.scope = .all }
                try await stage.settle(for: false)
                XCTAssertEqual(stage.model.search.query, "platform")
                XCTAssertGreaterThan(try XCTUnwrap(stage.sidebarRows), 1)
            }
        }
    }

    func testChangingKindsKeepsTheChoiceAndLosingAKindShowsTheRest() async throws {
        let world = try await makeWorld(.ordinary)
        let stage = try await show(world, Look(size: Look.narrow, isDark: false))
        let dictation = WindowWorld.Said.calm.id, recording = WindowWorld.Said.shop.id
        stage.change {
            $0.isListHidden = false
            $0.go(to: .said([dictation, recording]))
        }
        try await stage.settle(for: false)
        stage.change { $0.scope = .dictations }
        try await stage.settle(for: false)
        XCTAssertEqual(stage.model.shownChoice(in: world.state), [dictation])
        XCTAssertEqual(stage.model.page.chosen, [dictation, recording])
        XCTAssertNotNil(stage.list)
        world.state.deleteHistoryEntries(Set(world.state.history.map(\.id)))
        try await stage.settle(for: false)
        XCTAssertEqual(stage.model.scope, .all)
        XCTAssertEqual(stage.model.page.chosen, [recording])
    }

    func testSearch() async throws {
        let world = try await makeWorld(.ordinary)
        for look in looks {
            let stage = try await show(world, look)
            // Some of what was said, a setting, and nothing at all.
            for (name, query, isFound) in [("search", "window", true), ("search-nothing", "zeppelin", false)] {
                stage.change {
                    $0.isListHidden = false
                    $0.search.query = query
                }
                try await wait("results for a search") { stage.model.search.results != nil }
                XCTAssertEqual(stage.model.search.results?.isEmpty, !isFound, name)
                try await see(name, on: stage)
                stage.change { $0.search.query = "" }
                try await wait("no search") { stage.model.search.results == nil }
            }
        }
    }

    /// The deletion menu must remain beside the disabled switch on older and broken versions.
    func testPersonalModelWithoutTeacherPictures() async throws {
        let world = try await makeWorld(.ordinary)
        let state = world.state
        XCTAssertNil(state.lessons)
        let models = try AppPaths(root: world.harness.root).models()
        let personal = models.appending(path: "Personal", directoryHint: .isDirectory)
        let data = Data("voice".utf8)
        let sum = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let base = try XCTUnwrap(try ModelManifest.bundled().files.first).sha256
        let version = personal.appending(path: String(sum.prefix(12)), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: version, withIntermediateDirectories: true)
        let weights = version.appending(path: "voice.gguf")
        try data.write(to: weights)
        for name in ["ready", "outdated", "damaged"] {
            let expected = name == "outdated" ? String(repeating: "b", count: 64) : base
            let note = Data(#"{"base":"\#(expected)","sha256":"\#(sum)","byteCount":\#(data.count)}"#.utf8)
            try (name == "damaged" ? Data() : note).write(to: personal.appending(path: "voice.json"))
            await state.refreshModelState()
            switch name {
            case "ready": XCTAssertNotNil(state.personalModel.directory)
            case "outdated": XCTAssertEqual(state.personalModel, .outdated)
            default: XCTAssertEqual(state.personalModel, .damaged)
            }
            for look in looks where (look.isNarrow == look.isDark) {
                let stage = try await show(world, look)
                try await see("personal-delete-\(name)", on: stage) { $0.openSettings(.ramble, at: .speechModel) }
            }
            XCTAssertTrue(FileManager.default.fileExists(atPath: weights.path))
            XCTAssertFalse(state.usesPersonalModel)
            XCTAssertFalse(world.harness.downloader.hasStarted)
        }
    }

    /// The one search leads from the first page of Settings to a row on another one, which lights
    /// up there.
    func testASettingIsFoundFromSettings() async throws {
        let world = try await makeWorld(.ordinary)
        for (language, words) in [(AppLanguage.english, "send it"), (.russian, "return")] {
            L10n.shared.language = language
            for look in looks {
                let stage = try await show(world, look)
                stage.change { $0.openSettings(.dictation) }
                stage.change { $0.openSearch() }
                try await wait("the caret in the search") { stage.isWriting }
                stage.write(words)
                try await see("settings-search-\(language.rawValue)", on: stage)
                stage.write("")
                try await see("settings-found-\(language.rawValue)", on: stage) { $0.open(.setting(.sendIt)) }
            }
        }
    }

    /// The words of a recording, what they come to, and the moments that were
    /// marked in it.
    func testTheTabsOfARecording() async throws {
        let world = try await makeWorld(.ordinary)
        for look in looks {
            let stage = try await show(world, look)
            stage.change { $0.open(WindowWorld.Said.shop.id) }
            try await stage.settle(for: folder != nil)
            var last = try stage.picture()
            for (name, tab) in [("recording-summary", RecordingTab.summary), ("recording-moments", .moments)] {
                try await see(name, on: stage) { $0.recordingTab = tab }
                let picture = try stage.picture()
                XCTAssertFalse(picture.isSame(as: last, in: stage.page), "\(name): the page stayed as it was")
                last = picture
            }
            // Another page opens with its words.
            stage.change { $0.open(WindowWorld.Said.talk.id) }
            XCTAssertEqual(stage.model.recordingTab, .said)
        }
    }

    /// On a shared Mac the most frequent speaker can be a guest. Even with
    /// fourteen matching takes the person opening the page has not pressed Start.
    func testOpeningTheVoicePageWaitsForStart() async throws {
        let world = try await makeWorld(.ordinary)
        let state = world.state
        XCTAssertTrue(state.resetVoiceLockProfile())
        XCTAssertTrue(state.diarizationModelState.isReady)
        XCTAssertGreaterThanOrEqual(state.soundsOfTheOwner().count, OwnerVoice.fewestAlike)
        state.voiceOfSound = { _ in
            XCTFail("Opening the voice page must not analyze saved dictations")
            return [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension)
        }
        for look in looks {
            let stage = try await show(world, look)
            try await see("voice-waits-for-start", on: stage) { $0.go(to: .teachVoice) }
            XCTAssertNil(state.voiceLockTeachingTask)
            XCTAssertFalse(state.isVoiceFromDictations)
            XCTAssertFalse(state.knowsVoice)
            XCTAssertFalse(state.voiceLockEnabled)
            XCTAssertEqual(state.voiceLockTeachingState, .idle)

            state.voiceLockTeachingState = .listening(
                enrolledSeconds: 5, requiredSeconds: 12, level: 0.25, promptIndex: 1, feedback: nil
            )
            try await see("voice-listens", on: stage)
            state.voiceLockTeachingState = .microphoneDenied
            try await see("voice-may-not-listen", on: stage)
            state.resetVoiceLockTeachingUI()
        }
    }

    /// A download finishing is neither a request to scan History nor a change
    /// from Everyone to Only me. Exercise both sides of the saved-profile path.
    func testSpeakerModelBecomingReadyKeepsTheListeningChoice() async throws {
        for known in [false, true] {
            let world = try await makeWorld(.ordinary)
            let state = world.state
            if !known { XCTAssertTrue(state.resetVoiceLockProfile()) }
            state.voiceLockEnabled = false
            let profiles = state.voiceLockProfiles
            state.voiceOfSound = { _ in
                XCTFail("Finishing a download must not analyze saved dictations")
                return nil
            }
            try FileManager.default.removeItem(at: world.harness.diarizationModelDirectory())
            await state.refreshModelState()
            XCTAssertFalse(state.diarizationModelState.isReady)
            let stage = try await show(world, Look(size: Look.narrow, isDark: false))
            stage.change { $0.go(to: .teachVoice) }
            try await stage.settle(for: false)
            try world.harness.installDiarizationModelMarker()
            await state.refreshModelState()
            XCTAssertTrue(state.diarizationModelState.isReady)
            try await stage.settle(for: false)
            XCTAssertNil(state.voiceLockTeachingTask)
            XCTAssertEqual(state.voiceLockProfiles, profiles)
            XCTAssertEqual(state.knowsVoice, known)
            XCTAssertFalse(state.voiceLockEnabled)
        }
    }

    /// The picture of a year with something said on most of its days.
    func testTheYear() async throws {
        let world = try await makeWorld(.wholeYear)
        for look in looks {
            let stage = try await show(world, look)
            stage.change { $0.openNumbers(.year) }
            // It is written in front of the person, longer than a page needs to
            // stand.
            try await stage.settle(for: folder != nil)
            try await see("year", on: stage)
        }
    }

    /// Every question about how somebody speaks, with its answer and its field.
    func testTheNumbers() async throws {
        let world = try await makeWorld(.wellCounted)
        XCTAssertEqual(world.state.whispersAndLips.looks, 40)
        let asked = NumbersView.allCases.filter { $0 != .year }
        for look in looks {
            let stage = try await show(world, look)
            for view in asked { try await see("numbers-\(view.rawValue)", on: stage) { $0.openNumbers(view) } }
        }
        for language in [AppLanguage.russian, .hebrew, .german] {
            L10n.shared.language = language
            let stage = try await show(world, Look(size: Look.narrow, isDark: language == .hebrew))
            for view in asked { try await see("numbers-\(view.rawValue)-\(language.rawValue)", on: stage) { $0.openNumbers(view) } }
        }
    }

    /// Before anything was said.
    func testTheNumbersOnTheirFirstDay() async throws {
        let world = try await makeWorld(.firstDay)
        for look in looks {
            let stage = try await show(world, look)
            for view in [NumbersView.days, .hours, .word] {
                try await see("numbers-nothing-\(view.rawValue)", on: stage) { $0.openNumbers(view) }
            }
        }
    }

    func testHomeWithWordsThatDidNotLand() async throws {
        let world = try await makeWorld(.ordinary)
        try await world.dictateIntoAClosedWindow()
        XCTAssertNotNil(world.state.waitingWords)
        for look in looks { try await see("home-needs", on: show(world, look)) }
    }

    func testTeachingAnotherRead() async throws {
        for language in [AppLanguage.english, .russian, .hebrew] {
            L10n.shared.language = language
            let world = try await WindowWorld(.firstDay, recognizer: ReadinessControlledRecognizer())
            worlds.append(world)
            let stage = try await show(world, Look(size: Look.narrow, isDark: language == .russian))
            try await see("read-again-\(language.rawValue)", on: stage) {
                $0.go(to: .teachVoice)
                world.state.voiceLockTeachingState = .listening(
                    enrolledSeconds: 3, requiredSeconds: 12, level: 0.4, promptIndex: 1, feedback: .tooNoisy
                )
            }
        }
    }

    func testTheFirstDay() async throws {
        let world = try await makeWorld(.firstDay)
        for look in looks {
            let stage = try await show(world, look)
            try await see("home-first-day", on: stage)
            try await see("dictionary-empty", on: stage) { $0.go(to: .dictionary) }
        }
    }

    func testWelcome() async throws {
        let world = try await makeWorld(.firstRun)
        for look in looks {
            let stage = try await show(world, look)
            try await see("welcome", on: stage) { $0.go(to: .welcome) }
        }
        // The same page for a person who asks how Ramble works.
        let known = try await makeWorld(.ordinary)
        known.state.startOnboardingReplay()
        let stage = try await show(known, looks[0])
        try await see("welcome-again", on: stage) { $0.go(to: .welcome) }

        // Everything is ready. What a language could get beside that isn't asked in the first minute.
        let ready = try await makeWorld(.firstDay)
        for language in [AppLanguage.english, .russian, .hebrew] {
            L10n.shared.language = language
            // The second is the window as it first opens.
            for size in [Look.wide, NSSize(width: 1_180, height: 760), Look.narrow, Look.smallest] {
                let stage = try await show(ready, Look(size: size, isDark: language == .hebrew))
                try await see("welcome-ready-\(language.rawValue)", on: stage) { $0.go(to: .welcome) }
            }
        }
    }

    private static let quotes = CharacterSet(charactersIn: "“”")

    /// The walk around Ramble, scene by scene. For these pictures alone:
    /// `scripts/window-pictures.sh <folder> testAround`.
    func testAround() async throws {
        // With a reader, because only then does somebody tell what the lips brought.
        let known = try await WindowWorld(.ordinary, recognizer: ReadinessControlledRecognizer())
        worlds.append(known)
        let new = try await makeWorld(.firstRun)
        known.state.makeGameOutput = { NextTable() }
        let mic = TalkingMicrophone()
        known.state.makeGameMicrophone = { _ in mic }
        known.harness.defaults.set("/lips/mouth.eyes", forKey: AppState.eyesModelPathKey)
        known.state.lipsAreReadyForTests = true
        let words = WelcomeTrialRules.samplePrompt.trimmingCharacters(in: Self.quotes)
        for look in looks {
            var stage = try await show(new, look)
            try await see("around-hello", on: stage) { $0.walk(to: .hello) }
            try await see("around-allow-the-microphone", on: stage) { $0.walk(to: .say) }
            try await see("around-typing", on: stage) { $0.walk(to: .typing) }
            try await see("around-wait", on: stage) { $0.walk(to: .wait) }

            stage = try await show(known, look)
            // Somebody speaks, so the sun is up and the reeds bend.
            stage.change { $0.walk(to: .say) }
            // This window is never in front, and only there does one open.
            try await Task.sleep(for: .milliseconds(100))
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
            try await wait("the microphone is open") { mic.isOpen }
            try await see("around-there-you-are", on: stage)
            try await see("around-key", on: stage) { $0.walk(to: .key) }
            try await wait("the microphone is closed again") { !mic.isOpen }
            try await see("around-key-done", on: stage) { $0.welcomeTrialText = words }
            try await see("around-whisper", on: stage) { $0.walk(to: .whisper) }
            try await see("around-whisper-done", on: stage) {
                $0.welcomeTrialText = WelcomeTrialRules.samplePrompt(for: .whisper).trimmingCharacters(in: Self.quotes)
            }
            try await see("around-languages", on: stage) { $0.around = AroundWalk(trying: .languages) }
            try await see("around-lips", on: stage) {
                $0.welcomeTrialText = ""
                $0.around = AroundWalk(trying: .lips)
            }
            try await see("around-lips-brought", on: stage) {
                $0.welcomeTrialText = "Meet me by the river after seven."
                known.state.controller?.onTakeSigns?(TakeSigns(
                    session: DictationSessionID(), text: "Meet me by the river after seven.",
                    withoutLips: "Meet me by a flat white the liver after seven.", sawLips: true, isWhispered: true
                ))
            }
            // First the wind takes the others.
            if folder != nil { try await Task.sleep(for: .seconds(2.5)) }
            try await see("around-lips-brought", on: stage)
        }
        // The longest words, the smallest window and the other direction.
        for language in [AppLanguage.german, .russian, .hebrew] {
            L10n.shared.language = language
            for size in [Look.wide, Look.smallest] {
                let stage = try await show(known, Look(size: size, isDark: language == .hebrew))
                try await see("around-hello-\(language.rawValue)", on: stage) { $0.walk(to: .hello) }
                try await see("around-key-\(language.rawValue)", on: stage) { $0.walk(to: .key) }
                try await see("around-whisper-\(language.rawValue)", on: stage) { $0.walk(to: .whisper) }
                try await see("around-languages-\(language.rawValue)", on: stage) { $0.around = AroundWalk(trying: .languages) }
                try await see("around-lips-\(language.rawValue)", on: stage) { $0.around = AroundWalk(trying: .lips) }
            }
        }
    }

    /// The guide and all three tries share the same window sizes, including
    /// the smallest Mac window with the longest words and right-to-left type.
    func testFindingWhatRambleCanDo() async throws {
        let new = try await makeWorld(.firstRun)
        let ready = try await makeWorld(.firstDay)
        let known = try await makeWorld(.ordinary)
        ready.state.voicePack.isMacBook = true
        ready.state.hasCameraForTips = { true }
        ready.state.voicePack.open(VoicePackStore(
            modelsRoot: try AppPaths(root: ready.harness.root).models(),
            downloader: ready.harness.downloader, memory: 16 << 30
        ))
        await ready.state.voicePack.refresh()
        for language in [AppLanguage.english, .russian, .german, .hebrew] {
            L10n.shared.language = language
            for size in [Look.smallest, Look.narrow, Look.wide] {
                for isDark in [false, true] {
                    let look = Look(size: size, isDark: isDark)
                    try await showTries(new, ready, known, look)
                    try await showGuide(ready.state, look)
                }
            }
        }
    }

    private func showTries(_ new: WindowWorld, _ ready: WindowWorld, _ known: WindowWorld, _ look: Look) async throws {
        let lang = L10n.shared.language.rawValue
        let setup = try await show(new, look)
        for scene in [AroundScene.hello, .say, .typing, .wait] {
            try await see("start-\(scene)-\(lang)", on: setup) { $0.walk(to: scene) }
        }
        let trial = try await show(ready, look)
        for scene in [AroundScene.key, .whisper, .nearby] {
            try await see("start-\(scene)-\(lang)", on: trial) { $0.walk(to: scene) }
        }
        try await see("try-languages-\(lang)", on: trial) { $0.around = AroundWalk(trying: .languages) }
        if ready.state.canReadForCafe {
            try await see("try-six-lines-\(lang)", on: trial) {
                ready.state.isReadingCafeLesson = true
                $0.around = AroundWalk(trying: .reading)
            }
        }
        ready.state.voiceOfferState = VoiceOfferState()
        ready.state.screenRecordingHint = .pending
        let screen = try await show(ready, look, inFront: true)
        try await see("first-screen-tip-\(lang)", on: screen) { $0.go(to: .home) }
        let home = try await show(known, look)
        try await see("home-guide-\(lang)", on: home) { $0.go(to: .home) }
        if L10n.shared.language != .hebrew {
            let own = VoiceTeachingStep.spoken.line(at: 0)
            try await see("start-cafe-\(lang)", on: home) {
                known.state.keepCafeLesson([])
                known.state.cafeVisit = CafeVisit(withVoice: own, without: "A coffee. \(own)", sound: [])
                $0.walk(to: .nearby)
            }
        }
    }

    private func showGuide(_ state: AppState, _ look: Look) async throws {
        let model = WindowModel()
        state.pendingTries = ReleaseTry.allCases
        model.pointedSituation = .quiet
        try await captureGuide("guide", look, WhatsNewSheet(state: state, window: model))
        try await captureGuide("guide-meeting", look, WhatsNewSheet(state: state, window: model, confirmsMeeting: true))
        for feature in ReleaseTry.allCases {
            let card = WhatsNewCard(state: state, window: model, feature: feature)
            try await captureGuide("update-\(feature)", look, card.frame(maxWidth: HomeLayout.width).padding(24))
        }
        for kind in VoiceOfferKind.allCases {
            let line = OfferLine(state: state, offer: VoiceOffer(kind: kind, megabytes: 995))
            try await captureGuide("hint-\(kind)", look, line.padding(24))
        }
    }

    private func captureGuide<V: View>(_ name: String, _ look: Look, _ view: V) async throws {
        let size = look.size
        let host = NSHostingView(rootView: view
            .frame(width: size.width, height: size.height)
            .background(Bauspiel.Palette.sheet)
            .followingInterfaceLanguage()
            .environment(\.colorScheme, look.isDark ? .dark : .light)
            .environment(\._accessibilityReduceTransparency, true)
            .transaction { $0.disablesAnimations = true })
        host.appearance = NSAppearance(named: look.isDark ? .darkAqua : .aqua)
        host.frame.size = size
        host.layoutSubtreeIfNeeded()
        await Task.yield()
        host.layoutSubtreeIfNeeded()
        let picture = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: picture)
        XCTAssertGreaterThan(picture.ink(in: host.bounds), NSBitmapImageRep.emptyInk, name)
        guard let folder else { return }
        let file = "\(name)-\(L10n.shared.language.rawValue)-\(look.name).png"
        try XCTUnwrap(picture.representation(using: .png, properties: [:])).write(to: folder.appending(path: file))
    }

    func testWelcomeLiveTryItStage() async throws {
        let world = try await makeWorld(.firstDay)
        world.harness.defaults.set(false, forKey: AppState.onboardingCompletedKey)
        for language in [AppLanguage.english, .russian, .hebrew] {
            L10n.shared.language = language
            let stage = try await show(world, Look(size: Look.narrow, isDark: language == .hebrew))
            try await see("welcome-try-it-waits-\(language.rawValue)", on: stage) {
                $0.go(to: .welcome)
                $0.welcomeStage = .tryIt
            }
            // Turned up a moment ago. Why nothing was heard is drawn by the test that really
            // dictates: ScreenReaderTests.testATryThatWasNotHeardIsRepairedRightThere.
            try await see("welcome-try-it-louder-\(language.rawValue)", on: stage) { _ in
                world.state.louderMicrophone = L10n.mac("Microphone at %@. Try again.", "80%")
            }
            world.state.louderMicrophone = nil
            try await see("welcome-try-it-\(language.rawValue)", on: stage) {
                $0.welcomeTrialText = WelcomeTrialRules.samplePrompt
            }
            stage.model.go(to: .home)
            XCTAssertEqual(stage.model.welcomeStage, .setup)
        }
    }

    func testTheFirstSoundRecordingOffersTheScreenOnce() async throws {
        for look in looks {
            let world = try await makeWorld(.firstDay)
            let state = world.state
            state.startNewRecording()
            try await wait("the voice note") { state.meetingState == .recording }
            try await world.endRecording()
            XCTAssertEqual(state.screenRecordingHint, .pending)
            let id = try XCTUnwrap(state.lastFinishedRecordingID)
            let stage = try await show(world, look, inFront: true)
            try await wait("the invitation over Record") { state.screenRecordingHint == .showing }
            try await see("screen-hint", on: stage) { $0.open(id) }
            stage.close()
            try await wait("the invitation is gone") { state.screenRecordingHint == .done }
        }
    }

    func testARecordingThatRuns() async throws {
        let recognizer = ReadinessControlledRecognizer()
        let world = try await WindowWorld(.ordinary, recognizer: recognizer)
        worlds.append(world)
        try await world.startRecording(with: recognizer)
        XCTAssertFalse(world.state.liveTranscript.isEmpty, "the words are there while it runs")
        let id = try XCTUnwrap(world.state.liveRecording?.id)
        for look in looks {
            let stage = try await show(world, look)
            // The window opens it by itself.
            try await wait("the page of the recording") { stage.model.page == .said([id]) }
            stage.isSpoken = true
            try await see("live", on: stage)
            stage.isSpoken = false
        }
        // On another page Record goes on at its place, and says over itself that a sound is lost.
        world.harness.meetingCapture.microphoneHealth = .init(everDeliveredBuffers: false, everDeliveredAudio: false)
        try await wait("a microphone that says nothing", seconds: 8) { world.state.liveMicrophoneHealth.title != nil }
        for look in looks { try await see("live-elsewhere", on: show(world, look)) { $0.open(WindowWorld.Said.calm.id) } }
        world.state.pauseRecording()
        try await wait("a pause") { world.state.meetingState == .paused }
        try await see("live-paused", on: show(world, looks[0]))
        try await world.endRecording()
    }

    func testSendItWithAndWithoutTerminals() async throws {
        let world = try await makeWorld(.ordinary)
        for language in [AppLanguage.english, .russian, .german, .hebrew] {
            L10n.shared.language = language
            let name = "send-it-\(language.rawValue)"
            world.state.sendItPolicy = SendItTargetPolicy()
            let stage = try await show(world, Look(size: Look.narrow, isDark: language == .german || language == .hebrew))
            stage.change { $0.openSettings(.ramble, at: .sendIt) }
            try await stage.settle(for: false)
            // Exclude the 1.2 s location highlight from before/after comparisons.
            try await Task.sleep(for: .milliseconds(1_250))
            try await see("\(name)-terminals", on: stage)
            let enabled = try stage.picture()
            world.state.binding(\.sendItPolicy.allowAllTerminals).wrappedValue = false
            try await see("\(name)-off", on: stage)
            let off = try stage.picture()
            XCTAssertFalse(off.isSame(as: enabled, in: stage.page), "\(name) still shows terminals")
            world.state.setSendItEnabled(true, forBundleIdentifier: "com.openai.chat")
            world.state.setSendItEnabled(true, forBundleIdentifier: "com.tinyspeck.slackmacgap")
            try await see("\(name)-apps", on: stage)
            XCTAssertFalse(try stage.picture().isSame(as: off, in: stage.page), "\(name) still shows Off")
        }
    }

    func testHandsFreeInSettings() async throws {
        for language in [AppLanguage.english, .russian, .hebrew] {
            L10n.shared.language = language
            let world = try await WindowWorld(.firstDay, recognizer: ReadinessControlledRecognizer())
            worlds.append(world)
            world.state.hotkey = .rightOption
            let look = Look(size: Look.narrow, isDark: language == .russian)
            let stage = try await show(world, look)
            let name = "hands-\(language.rawValue)"
            try await see("\(name)-key", on: stage) { $0.openSettings(.dictation) }
            if language == .english {
                world.state.hotkey = .fn
                try await see("\(name)-warning", on: stage)
                world.state.hotkey = .rightOption
            }
            world.state.handsFreeEnd = .thirty
            try await see("\(name)-pause", on: stage) { $0.openSettings(.ramble, at: .handsFreeEnd) }
        }
    }

    func testReadsMyLipsInSettings() async throws {
        let world = try await makeWorld(.ordinary)
        // The row is there only with its file, or once the switch is on.
        world.harness.defaults.set("/lips/mouth.eyes", forKey: AppState.eyesModelPathKey)
        L10n.shared.language = .english
        let setting = try XCTUnwrap(Setting.matching(ReadsMyLipsCopy.title, showsReadsMyLips: true).first)
        XCTAssertEqual(setting, .readsMyLips)
        XCTAssertEqual(setting.group, .dictation)
        for dark in [false, true] {
            let stage = try await show(world, Look(size: Look.wide, isDark: dark))
            try await see("settings-lips-en", on: stage) { $0.open(.setting(setting)) }
        }
        // Switched on, it can be tried right beside the switch.
        world.state.readsMyLips = true
        for language in [AppLanguage.english, .russian, .german] {
            L10n.shared.language = language
            let stage = try await show(world, Look(size: Look.narrow, isDark: language == .russian))
            try await see("settings-lips-on-\(language.rawValue)", on: stage) { $0.open(.setting(setting)) }
        }
    }

    /// The two cards on Home: switched off, asking, bringing what the lips need, and
    /// with a camera that may not look.
    func testTheTwoCardsOnHome() async throws {
        let looks = [
            (AppLanguage.english, Look(size: Look.wide, isDark: false)), (.english, Look(size: Look.wide, isDark: true)),
            (.english, Look(size: Look.narrow, isDark: true)), (.english, Look(size: Look.smallest, isDark: false)),
            (.russian, Look(size: Look.narrow, isDark: false)), (.german, Look(size: Look.narrow, isDark: false)),
            (.russian, Look(size: Look.smallest, isDark: true)), (.german, Look(size: Look.smallest, isDark: false)),
            (.french, Look(size: Look.smallest, isDark: false)), (.hebrew, Look(size: Look.wide, isDark: true)),
        ]
        for (language, look) in looks {
            L10n.shared.language = language
            let world = try await makeWorld(.ordinary)
            let state = world.state
            state.voicePack.isMacBook = true
            // GitHub's Macs have less than the 16 GB that the lips need.
            state.voicePack.open(VoicePackStore(
                modelsRoot: try AppPaths(root: world.harness.root).models(),
                downloader: world.harness.downloader, memory: 16 << 30
            ))
            await state.voicePack.refresh()
            state.pendingTries = []
            let stage = try await show(world, look)
            let name = "home-cards-\(language.rawValue)"
            state.voiceLockEnabled = false
            try await see("\(name)-off", on: stage) { $0.go(to: .home) }
            state.voiceLockEnabled = true
            try await see("\(name)-only-me", on: stage)
            state.voiceLockEnabled = false
            #if arch(arm64)
            XCTAssertTrue(state.showsReadsMyLipsSetting)
            try await see("\(name)-asks", on: stage) { $0.asksAboutLips = true }
            stage.change { $0.asksAboutLips = false }
            _ = state.turnOnLips()
            try await wait("half of it is here") { state.voicePack.download(of: state.fetchedForLips).received > 0 }
            try await see("\(name)-comes", on: stage)
            world.harness.screenCameraPermission = .denied
            state.refreshScreenRecordingPermissions()
            try await see("\(name)-no-camera", on: stage)
            #endif
        }
    }

    /// What a third Russian dictation brings, and the line while it downloads.
    func testTheBetterRussianOnHome() async throws {
        #if arch(arm64)
        for (language, look) in [
            (AppLanguage.english, Look(size: Look.wide, isDark: false)), (.russian, Look(size: Look.narrow, isDark: true)),
            (.german, Look(size: Look.smallest, isDark: false)), (.hebrew, Look(size: Look.wide, isDark: true)),
        ] {
            L10n.shared.language = language
            let world = try await makeWorld(.ordinary)
            let state = world.state
            // GitHub's Macs have less than the 16 GB that the model needs.
            state.voicePack.open(VoicePackStore(
                modelsRoot: try AppPaths(root: world.harness.root).models(),
                downloader: world.harness.downloader, memory: 16 << 30
            ))
            await state.voicePack.refresh()
            state.pendingTries = []
            state.homeOffer = VoiceOffer(kind: .betterRussian, megabytes: 867)
            XCTAssertNotNil(state.shownHomeOffer)
            let stage = try await show(world, look)
            try await see("home-better-russian-\(language.rawValue)", on: stage) { $0.go(to: .home) }
            state.openVoiceOffer(.betterRussian)
            try await wait("it is on its way") { state.russianGetsBetter?.isOnItsWay == true }
            try await see("home-better-russian-comes-\(language.rawValue)", on: stage)
        }
        #endif
    }

    /// While the speech model downloads, the small speaker model is here already.
    func testTheWaitOffersTheVoice() async throws {
        for (language, look) in [
            (AppLanguage.english, Look(size: Look.wide, isDark: false)), (.russian, Look(size: Look.narrow, isDark: true)),
            (.german, Look(size: Look.smallest, isDark: false)),
        ] {
            L10n.shared.language = language
            let world = try await makeWorld(.firstRun)
            let state = world.state
            world.harness.permissions.microphoneGranted = true
            state.refreshPermissions()
            try world.harness.installDiarizationModelMarker()
            await state.refreshModelState()
            try await wait("the speech model is on its way") {
                if case .downloading = state.modelState { true } else { false }
            }
            XCTAssertTrue(AroundWait.offersVoiceLesson(
                modelState: state.modelState, isDiarizationAvailable: state.isDiarizationModelAvailable,
                diarizationState: state.diarizationModelState, microphoneGranted: state.microphoneGranted,
                knowsVoice: state.knowsVoice
            ), "\(state.modelState), \(state.diarizationModelState)")
            let stage = try await show(world, look)
            try await see("around-wait-voice-\(language.rawValue)", on: stage) { $0.walk(to: .wait) }
        }
    }

    /// Home as this version has it, with everything that rests left out.
    func testHomeAsItShips() async throws {
        for (language, look) in [
            (AppLanguage.english, Look(size: Look.wide, isDark: true)), (.english, Look(size: Look.narrow, isDark: false)),
            (.russian, Look(size: Look.wide, isDark: false)), (.french, Look(size: Look.smallest, isDark: true)),
        ] {
            L10n.shared.language = language
            let world = try await WindowWorld(.ordinary, asShipped: true)
            worlds.append(world)
            world.state.voicePack.isMacBook = true
            world.state.pendingTries = []
            let stage = try await show(world, look)
            try await see("home-ships-\(language.rawValue)-only-me", on: stage) { $0.go(to: .home) }
            world.state.voiceLockEnabled = false
            try await see("home-ships-\(language.rawValue)-everyone", on: stage)
        }
    }

    /// Six lines that are read once: the first one, a whisper that was none, and both ends.
    func testTheSixLines() async throws {
        let looks = [
            (AppLanguage.english, Look(size: Look.wide, isDark: false)), (.english, Look(size: Look.smallest, isDark: true)),
            (.russian, Look(size: Look.narrow, isDark: true)), (.german, Look(size: Look.smallest, isDark: false)),
            (.hebrew, Look(size: Look.wide, isDark: false)),
        ]
        let spoken = VoiceLockProfile(
            embedding: [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension),
            enrolledSeconds: 12, sampleCount: 3, enrolledDeviceUID: "mic"
        )
        let whole = spoken.withMark(
            VoiceLockPrototype(
                slot: .whispered, embedding: spoken.embedding, voicedSeconds: 12, rmsDBFS: -38, immutable: false,
                updatedAt: spoken.updatedAt
            ), now: spoken.updatedAt
        )
        let nothing = ReadingLesson.Surroundings(
            voice: { _ in nil }, microphone: { nil }, measured: { voice, _ in voice }, keepVoice: { _, _ in true },
            keepWhisper: { _ in true }, lips: { _, _ in nil }, meetMouth: {}
        )
        for (language, look) in looks {
            L10n.shared.language = language
            let world = try await makeWorld(.ordinary), state = world.state
            let stage = try await self.show(world, look)
            func show(_ name: String, knowing voice: VoiceLockProfile?, _ lesson: ReadingLesson?) async throws {
                stage.change { $0.go(to: .home) }
                try await stage.settle(for: false)
                state.voiceLockProfiles = voice.map { ["mic": $0] } ?? [:]
                try await see("six-lines-\(name)-\(language.rawValue)", on: stage) {
                    state.readingLesson = lesson
                    $0.carryOut(.tryIt(.reading))
                }
            }
            func lesson(_ voice: VoiceLockProfile?) throws -> ReadingLesson {
                var reading = try XCTUnwrap(OneReading(known: voice))
                if voice != nil { _ = reading.miss(.notAWhisper) }
                return ReadingLesson(reading, knowsMouth: true, surroundings: nothing)
            }
            try await show("aloud", knowing: nil, lesson(nil))
            try await show("whispered", knowing: spoken, lesson(spoken))
            let failed = try lesson(nil)
            failed.leave()
            try await show("failed", knowing: nil, failed)
            try await show("done", knowing: whole, nil)
        }
    }

    /// A microphone at 25%: its control in Settings, what Home says after a take in which
    /// nobody was heard, and the same beside the whisper lesson.
    func testALowMicrophone() async throws {
        let looks = [
            (AppLanguage.english, Look(size: Look.wide, isDark: false)), (.english, Look(size: Look.narrow, isDark: true)),
            (.russian, Look(size: Look.narrow, isDark: false)), (.german, Look(size: Look.narrow, isDark: false)),
            (.hebrew, Look(size: Look.wide, isDark: true)),
        ]
        for (language, look) in looks {
            L10n.shared.language = language
            let world = try await makeWorld(.ordinary)
            let level = MicrophoneLevel(device: "mic", position: 0.25, decibels: -6, isBuiltIn: true, canBeSet: true)
            world.state.microphoneLevelDriver = FakeMicrophoneLevel(level)
            let stage = try await show(world, look)
            let name = "low-microphone-\(language.rawValue)"
            try await see("\(name)-settings", on: stage) { $0.openSettings(.dictation, at: .microphone) }
            try await see("\(name)-lesson", on: stage) {
                world.state.pendingVoiceLockExtraMark = .whispered
                $0.go(to: .teachVoice)
            }
            try await see("\(name)-whisper", on: stage) { $0.walk(to: .whisper) }
            stage.change { $0.go(to: .home) }
            try await stage.settle(for: false)
            world.state.takeLevel = level
            let notice = try XCTUnwrap(world.state.explainSilence(nil, .tooQuiet))
            world.state.notify(notice)
            try await see("\(name)-home", on: stage)
            await world.state.turnUpMicrophone()
            XCTAssertNotNil(world.state.louderMicrophone)
            try await see("\(name)-home-louder", on: stage)
        }
    }

    func testTryNewThingsEarlyInSettings() async throws {
        for language in [AppLanguage.english, .russian, .hebrew] {
            L10n.shared.language = language
            let world = try await makeWorld(.ordinary)
            let stage = try await show(world, Look(size: Look.narrow, isDark: language == .russian))
            let name = "settings-early-\(language.rawValue)"
            try await see("\(name)-off", on: stage) { $0.open(.setting(.tryEarly)) }
            world.state.early.isOn = true
            try await see("\(name)-on", on: stage)
        }
    }

    /// Unified voice -> whisper continuation screen and Settings → "Only me"
    /// missing-whisper line in English and Russian, light and dark, 760 and 1280 wide.
    func testWhisperFlowAndMissingWhisperSettingsPictures() async throws {
        let world = try await makeWorld(.ordinary)
        XCTAssertTrue(world.state.knowsVoice)
        XCTAssertFalse(world.state.hasWhisperedVoiceMark)

        let allLooks = [Look.wide, Look.narrow].flatMap { [Look(size: $0, isDark: false), Look(size: $0, isDark: true)] }
        for language in [AppLanguage.english, .russian] {
            L10n.shared.language = language
            let suffix = "-\(language.rawValue)"
            for look in allLooks {
                let stage = try await show(world, look)

                // Settings → "Only me" with only spoken voice taught.
                try await see("settings-voice-missing-whisper\(suffix)", on: stage) {
                    $0.openSettings(.dictation)
                }

                // Finishing the spoken voice read MUST stay on spoken taught first
                // so the real CafeVisit audio proof renders (never auto-jumping to whisper).
                stage.change { $0.go(to: .teachVoice) }
                try await stage.settle(for: false)
                let spokenReady = try stage.picture()

                world.state.voiceLockTeachingState = .listening(
                    enrolledSeconds: 12,
                    requiredSeconds: 12,
                    level: 0.25,
                    promptIndex: 0,
                    feedback: nil
                )
                try await stage.settle(for: false)
                world.state.cafeVisit = CafeVisit(
                    withVoice: ReadLine.readAloudLines[0],
                    without: "There was nothing so very remarkable. \(ReadLine.readAloudLines[0])",
                    sound: [0]
                )
                world.state.voiceLockTeachingState = .completed
                try await stage.settle(for: false)

                XCTAssertEqual(
                    world.state.voiceLockTeachingState,
                    .completed,
                    "VoicePage must stay on spoken taught + café proof instead of auto-jumping to whisper"
                )
                try await see("voice-cafe-first\(suffix)", on: stage)
                XCTAssertFalse(
                    try stage.picture().isSame(as: spokenReady, in: stage.page),
                    "voice-cafe-first\(suffix) (\(look.name)): page did not show taught café proof"
                )
                world.state.cafeVisit = nil
                world.state.resetVoiceLockTeachingUI()
                stage.change { $0.go(to: .home) }
            }
        }
    }

    /// The words that wait for a click and the messages with a button, whole in both languages.
    func testTheCardsAfterATake() throws {
        for language in [AppLanguage.english, .russian] {
            L10n.shared.language = language
            let said = language == .russian ? "Встретимся у входа в семь." : "Let’s meet at the door at seven."
            let question = try XCTUnwrap(SpokenQuestion(
                language == .russian ? "Кнопка оплаты: зелёная или синяя? Синяя лучше видна на белом."
                    : "The pay button: green or blue? Blue stands out more on white.", from: "Claude Code", asker: 1
            ))
            for name in [
                "not-pasted", "copied", "not-you", "not-checked", "only-lips", "short", "quiet", "asked", "answering", "answered",
            ] {
                let model = OverlayModel(announcer: FakeAnnouncer())
                switch name {
                case "asked": model.setQuestion(question, answered: nil)
                case "answering":
                    model.setQuestion(question, answered: question)
                    model.show(.listening, elapsed: 2)
                    model.setHandsFree(finishKey: "Right Command", teaches: true)
                    model.growLines()
                case "answered": model.showOutcome(.answered("Claude Code", words: said))
                case "not-pasted": model.setWaiting(WaitingWords(words: said, cause: .notPasted))
                case "copied": model.setWaiting(WaitingWords(words: said, cause: .noTextField, isCopied: true))
                case "quiet": model.showNotice(DictationNotice(
                    kind: .info, topic: .tooQuiet, message: L10n.mac("Too quiet to hear.")
                ))
                case "not-checked": model.showNotice(DictationNotice(
                    kind: .warning, topic: .voiceNotChecked,
                    message: L10n.tr("Ramble can’t tell your voice from others now. Look at “My voice” in Settings.")
                ))
                case "only-lips": model.showNotice(DictationNotice(
                    kind: .info, topic: .nothingRecognized, message: DraftHoldRule.noticeMessage(for: .onlyLips)
                ))
                case "short": model.showNotice(DictationNotice(
                    kind: .info, topic: .tooShort, message: L10n.tr("Too short. Hold the key a little longer.")
                ))
                default: model.showNotice(DictationController.notYou())
                }
                for isDark in [false, true] {
                    let card = NSHostingView(rootView: OverlayView(model: model).padding(24)
                        .background(Color(nsColor: NSColor(white: isDark ? 0.12 : 0.94, alpha: 1))))
                    card.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
                    card.frame.size = card.fittingSize
                    card.layoutSubtreeIfNeeded()
                    XCTAssertGreaterThanOrEqual(card.frame.height, 48 + Bauspiel.Size.capsuleHeight, name)
                    XCTAssertLessThan(card.frame.height, 48 + 240, name)
                    guard let folder else { continue }
                    let picture = try XCTUnwrap(card.bitmapImageRepForCachingDisplay(in: card.bounds))
                    card.cacheDisplay(in: card.bounds, to: picture)
                    try picture.representation(using: .png, properties: [:])?.write(to: folder.appending(
                        path: "card-\(name)-\(language.rawValue)-\(isDark ? "dark" : "light").png"
                    ))
                }
            }
        }
    }

    func testOnlyMeOffOnHomeAndInSettings() async throws {
        for language in [AppLanguage.english, .russian, .german, .hebrew] {
            L10n.shared.language = language
            let world = try await makeWorld(.ordinary)
            let state = world.state
            state.dismissWhatsNewCard()
            state.lipsAreReadyForTests = true
            world.harness.screenCameraPermission = .granted
            state.refreshScreenRecordingPermissions()
            state.voiceLockEnabled = false
            state.readsMyLips = true
            XCTAssertEqual(state.switchMark(.lips).line, .together)
            for dark in [false, true] {
                let stage = try await show(world, Look(size: Look.smallest, isDark: dark))
                let name = "only-me-off-\(language.rawValue)-\(dark ? "dark" : "light")"
                try await see("home-\(name)", on: stage) { $0.go(to: .home) }
                try await see("settings-\(name)", on: stage) { $0.open(.setting(.readsMyLips)) }
            }
        }
    }

    func testEverySwitchLineInTheSmallWindow() async throws {
        let cases: [(String, SwitchMark.Facts)] = [
            ("ready", .init(lips: true)), ("off", .init()), ("together", .init(onlyMe: false, lips: true)),
            ("voice", .init(voice: .unknown)), ("again", .init(voice: .unreadable)),
            ("voice-missing", .init(voiceFiles: .missing(14_000_000))),
            ("voice-coming", .init(voiceFiles: .coming(45))),
            ("lesson-after", .init(voice: .unknown, waiting: .onlyMe)),
            ("next", .init(lips: true, next: true)),
            ("files", .init(lipFiles: .missing(995_000_000))),
            ("files-after", .init(lipFiles: .missing(995_000_000), waiting: .lips)),
            ("coming", .init(lips: true, lipFiles: .coming(45))),
            ("checking", .init(lips: true, lipFiles: .checking)),
            ("camera", .init(camera: .ask)), ("camera-after", .init(camera: .ask, waiting: .lips)),
            ("blocked", .init(lips: true, camera: .refused)), ("blocked-off", .init(camera: .refused)),
            ("missing-camera", .init(lips: true, camera: .unavailable)),
            ("missed-camera", .init(lips: true, missedCamera: true)), ("busy", .init(lips: true, late: true)),
            ("unsupported", .init(supported: [.onlyMe])), ("practice", .init(supported: [])),
            ("paused", .init(lips: true)), ("answer", .init(onlyMe: false)),
        ]
        for language in [AppLanguage.english, .russian, .german, .hebrew] {
            L10n.shared.language = language
            for (name, facts) in cases {
                let model = OverlayModel(announcer: FakeAnnouncer())
                model.rest = .zero
                model.size = name == "paused" ? .small : .tiny
                model.growsUp = name == "answer" || name == "next"
                model.show(.listening, elapsed: 65)
                if name == "paused" || name == "answer" { model.setHandsFree(finishKey: "Right Command") }
                if name == "paused" { model.setRamblePaused(true) }
                if name == "answer" {
                    let question = try XCTUnwrap(SpokenQuestion("Which time works for you?", from: nil, asker: 1))
                    model.setQuestion(nil, answered: question)
                    model.setLivePreview("Let’s meet at the door of the station a few minutes after seven.")
                }
                model.showSwitches(facts.marks)
                model.setPointed(true)
                try await wait("the switches") { model.isPointedAt }
                for dark in [false, true] {
                    try switchPicture(model, name: "lines-\(name)-\(language.rawValue)", dark: dark)
                }
            }
        }
    }

    private func switchPicture(_ model: OverlayModel, name: String, dark: Bool) throws {
        let card = NSHostingView(rootView: OverlayView(model: model).followingInterfaceLanguage().padding(24)
            .background(Color(nsColor: NSColor(white: dark ? 0.12 : 0.94, alpha: 1))))
        card.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        card.frame.size = card.fittingSize
        card.layoutSubtreeIfNeeded()
        XCTAssertLessThanOrEqual(card.frame.width, OverlayStage.room.width + 48, name)
        XCTAssertLessThanOrEqual(card.frame.height, OverlayStage.room.height + 48, name)
        guard let folder else { return }
        let picture = try XCTUnwrap(card.bitmapImageRepForCachingDisplay(in: card.bounds))
        card.cacheDisplay(in: card.bounds, to: picture)
        try picture.representation(using: .png, properties: [:])?.write(to: folder.appending(
            path: "\(name)-\(dark ? "dark" : "light").png"
        ))
    }

    /// Small by default when "Show words while I talk" is off, expanding with the
    /// newest words (LTR and RTL) or one short cover line when the pointer rests on it.
    func testPeekingAtWordsInTheSmallWindow() async throws {
        struct Case {
            let name: String
            let size: DictationOverlaySize
            let growsUp: Bool
            let pointed: Bool
            let paused: Bool
            let switches: [SwitchMark]
            let words: String?
            let cover: LivePreviewCover?
        }
        let switches = SwitchMark.Facts(onlyMe: false, lips: false).marks
        let onlyMeOn = SwitchMark.Facts(onlyMe: true, lips: false).marks
        let longLTR = "We should keep the small window quiet while dictating, and only show the newest words when you point at it."
        let rtl = "ניפגש ליד תחנת הרכבת בשעה שבע בערב ונמשיך משם יחד אל המשרד החדש."
        let cases: [Case] = [
            .init(name: "small-default", size: .small, growsUp: false, pointed: false, paused: false, switches: switches, words: longLTR, cover: nil),
            .init(name: "tiny-default", size: .tiny, growsUp: false, pointed: false, paused: false, switches: switches, words: longLTR, cover: nil),
            .init(name: "words-top", size: .small, growsUp: false, pointed: true, paused: false, switches: switches, words: longLTR, cover: nil),
            .init(name: "words-bottom", size: .tiny, growsUp: true, pointed: true, paused: false, switches: switches, words: longLTR, cover: nil),
            .init(name: "words-paused", size: .small, growsUp: false, pointed: true, paused: true, switches: switches, words: longLTR, cover: nil),
            .init(name: "words-no-switches", size: .small, growsUp: false, pointed: true, paused: false, switches: [], words: longLTR, cover: nil),
            .init(name: "words-rtl", size: .small, growsUp: false, pointed: true, paused: false, switches: switches, words: rtl, cover: nil),
            .init(name: "cover-only-me", size: .small, growsUp: false, pointed: true, paused: false, switches: onlyMeOn, words: nil, cover: .voiceLock),
            .init(name: "cover-hidden-bottom", size: .small, growsUp: true, pointed: true, paused: false, switches: switches, words: nil, cover: .coveredText),
            .init(name: "cover-no-switches", size: .tiny, growsUp: false, pointed: true, paused: false, switches: [], words: nil, cover: .coveredText),
        ]
        for language in [AppLanguage.english, .russian, .german, .hebrew] {
            L10n.shared.language = language
            for item in cases {
                let model = OverlayModel(announcer: FakeAnnouncer())
                model.rest = .zero
                model.size = item.size
                model.growsUp = item.growsUp
                model.setLiveWordsConfiguration(alwaysShows: false, cover: item.cover)
                model.show(.listening, elapsed: 42)
                if item.paused {
                    model.setHandsFree(finishKey: "Right Command")
                    model.setRamblePaused(true)
                }
                model.showSwitches(item.switches)
                if let words = item.words { model.setLivePreview(words) }
                if item.pointed {
                    model.setPointed(true)
                    try await wait("pointed") { model.isPointedAt }
                    XCTAssertEqual(model.content.liveWordsCover, item.cover, item.name)
                    XCTAssertEqual(model.content.showsDictatedWords, item.cover == nil && item.words != nil, item.name)
                } else {
                    XCTAssertNil(model.content.livePreview, item.name)
                    XCTAssertNil(model.content.liveWordsCover, item.name)
                    XCTAssertFalse(model.content.showsDictatedWords, item.name)
                }
                for dark in [false, true] {
                    try switchPicture(model, name: "peek-\(item.name)-\(language.rawValue)", dark: dark)
                }
            }
        }
    }

    /// The small window while it listens, writes and is paused, with the two switches under it
    /// where the pointer rests there, and what it says once one of them was turned.
    func testTheTwoMarksInTheSmallWindow() async throws {
        let off = MainSwitch.allCases.map { SwitchMark(one: $0, isOn: false) }
        let on = MainSwitch.allCases.map { SwitchMark(one: $0, isOn: true) }
        for language in [AppLanguage.english, .russian, .german, .hebrew] {
            L10n.shared.language = language
            for name in [
                "alone", "off", "on", "one", "pointed", "writing", "paused", "said", "told", "not-you", "undo", "louder",
            ] {
                let model = OverlayModel(announcer: FakeAnnouncer())
                model.size = .normal
                switch name {
                case "said": model.showOutcome(.switched(off[0], hint: nil))
                case "told": model.showOutcome(.switched(on[1], hint: LipsQuestion.alsoOnlyMe()))
                case "undo": model.showOutcome(.unsure)
                case "louder": model.showOutcome(.louderMicrophone(
                    L10n.mac("Microphone at %@. Try again.", MicrophoneLevel.share(0.8))
                ))
                case "not-you": model.showOutcome(.switched(on[0], hint: MainSwitch.onlyMe.wasThatYou()))
                case "writing":
                    model.show(.transcribing, elapsed: 14)
                    try await wait("the word") { model.hasLingered }
                case "paused":
                    model.show(.listening, elapsed: 14)
                    model.setHandsFree(finishKey: "Right Command")
                    model.setRamblePaused(true)
                default:
                    model.rest = .zero
                    model.show(.listening, elapsed: 14)
                    model.growLines()
                    model.showSwitches(name == "off" ? off : name == "one" ? [on[0]] : on)
                    if name != "alone" {
                        model.setPointed(true)
                        try await wait("the switches") { model.isPointedAt }
                    }
                    if name == "pointed" { model.pointedSwitch = .lips }
                }
                for isDark in [false, true] {
                    let card = NSHostingView(rootView: OverlayView(model: model).padding(24)
                        .background(Color(nsColor: NSColor(white: isDark ? 0.12 : 0.94, alpha: 1))))
                    card.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
                    card.frame.size = card.fittingSize
                    card.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(60))
                    XCTAssertLessThan(card.frame.width, 48 + 460, "\(name) \(language)")
                    guard let folder else { continue }
                    let picture = try XCTUnwrap(card.bitmapImageRepForCachingDisplay(in: card.bounds))
                    card.cacheDisplay(in: card.bounds, to: picture)
                    try picture.representation(using: .png, properties: [:])?.write(to: folder.appending(
                        path: "marks-\(name)-\(language.rawValue)-\(isDark ? "dark" : "light").png"
                    ))
                }
            }
        }
    }

    /// With no history, a crash can still leave a draft. The row keeps that exception visible.
    func testWhatCanBeRecoveredWithHistoryOff() async throws {
        let world = try await makeWorld(.ordinary)
        world.state.historyRetention = .never
        for language in [AppLanguage.english, .russian] {
            L10n.shared.language = language
            for look in [Look(size: Look.wide, isDark: false), Look(size: Look.narrow, isDark: true)] {
                let stage = try await show(world, look)
                try await see("never-\(language.rawValue)", on: stage) { $0.openSettings(.privacy) }
                XCTAssertEqual(world.state.historyRetention, .never)
                XCTAssertFalse(world.state.keepsDictations)
            }
        }
    }

    /// What "Delete all" leaves alone, what is said when a file would not go, and the two sheets.
    func testPrivacyAndLicences() async throws {
        let world = try await makeWorld(.ordinary)
        let support = try AppPaths(root: world.harness.root).support()
        let list = support.appending(path: "History/history.json")
        for language in [AppLanguage.english, .russian] {
            L10n.shared.language = language
            for look in [Look.wide, Look.narrow].flatMap({ [Look(size: $0, isDark: false), Look(size: $0, isDark: true)] }) {
                let stage = try await show(world, look)
                try await see("privacy-\(language.rawValue)", on: stage) { $0.openSettings(.privacy) }
            }
            // A standalone xctest's main bundle is the runner. Read from
            // the same product that a person opens in this build.
            let products = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
            let app = try XCTUnwrap([Bundle.main, Bundle(url: products.appendingPathComponent("OpenRambleDev.app")),
                                     Bundle(url: products.appendingPathComponent("OpenRamble.app"))]
                .compactMap { $0 }.first { $0.url(forResource: "THIRD_PARTY_LICENSES", withExtension: "md") != nil })
            XCTAssertGreaterThan(LicenceText.loadAll(in: app).count, 5)
            for isDark in [false, true] {
                try await drawSheet("credits-\(language.rawValue)", isDark) { SettingsSheet(title: Setting.credits.title) { Credits(extraModels: Set(VoiceBundleItem.allCases), namesTheTeacher: true) } }
                try await drawSheet("licences-\(language.rawValue)", isDark) {
                    SettingsSheet(title: L10n.tr("Licenses"), width: 640) { Licences(bundle: app) }
                }
            }
        }
        // Locked in the Finder, the list can't be deleted.
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: list.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: list.path) }
        world.state.clearHistory()
        XCTAssertTrue(world.state.historyClearFailed)
        try await see("privacy-stuck-ru", on: show(world, Look(size: Look.narrow, isDark: false))) { $0.openSettings(.privacy) }
    }

    private func drawSheet(_ name: String, _ isDark: Bool, @ViewBuilder _ sheet: () -> some View) async throws {
        let view = NSHostingView(rootView: sheet())
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        window.contentView = view
        window.setContentSize(view.fittingSize)
        try await Task.sleep(for: .milliseconds(300))
        view.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(view.frame.height, 300, name)
        XCTAssertLessThan(view.frame.height, 800, "\(name) does not fit on a small screen")
        guard let folder else { return }
        let picture = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: picture)
        try picture.representation(using: .png, properties: [:])?
            .write(to: folder.appending(path: "\(name)-\(isDark ? "dark" : "light").png"))
    }

    /// Long words, another alphabet, and the other direction.
    func testOtherLanguages() async throws {
        let world = try await makeWorld(.ordinary)
        for language in [AppLanguage.german, .russian, .hebrew] {
            L10n.shared.language = language
            for look in looks where !look.isDark || folder == nil {
                let stage = try await show(world, look)
                let mark = "-\(language.rawValue)"
                try await see("home" + mark, on: stage)
                try await see("dictation" + mark, on: stage) { $0.open(WindowWorld.Said.calm.id) }
                try await see("recording" + mark, on: stage) { $0.open(WindowWorld.Said.shop.id) }
                // All of the settings where they have the least room, and the
                // first of them in both windows.
                for (index, group) in SettingsGroup.allCases.enumerated() where index == 0 || look.isNarrow {
                    try await see("settings-\(index + 1)" + mark, on: stage) { $0.openSettings(group) }
                }
                guard look.isNarrow else { continue }
                for setting in [Setting.appearance, .aiApps, .credits] {
                    try await see("settings-at-\(setting.rawValue)" + mark, on: stage) { $0.open(.setting(setting)) }
                }
                try await see("dictionary" + mark, on: stage) { $0.go(to: .dictionary) }
            }
        }
    }

    // MARK: - The time

    /// With 5,000 dictations a page comes as it does with five.
    func testAPageComesAtOnceInALargeLibrary() async throws {
        let world = try await makeWorld(.large(5_000))
        XCTAssertEqual(world.state.history.count, 5_000)
        let clock = BusyClock()
        clock.start()
        defer { clock.stop() }

        // The first window of a program also waits for its fonts and for what
        // the system draws with, whatever is in it.
        let look = Look(size: Look.wide, isDark: false)
        _ = try await show(makeWorld(.ordinary), look)
        stage?.close()
        try await time("open the window", limit: Limit.page, clock) { stage = WindowStage(world, look) }
        let shown = try XCTUnwrap(stage)
        try await shown.settle(for: false)
        try check("home of a large library", on: shown)

        let pages: [(String, WindowPage)] = [
            ("a long dictation", .said([WindowWorld.Said.calm.id])),
            ("a meeting", .said([WindowWorld.Said.shop.id])),
            ("three chosen", .said([WindowWorld.Said.calm.id, WindowWorld.Said.dinner.id, WindowWorld.Said.shop.id])),
            ("the dictionary", .dictionary),
            ("the settings", .settings),
            ("the screen", .recordScreen),
            ("the voice", .teachVoice),
            ("home again", .home),
        ]
        for (name, page) in pages {
            try await time(name, limit: Limit.page, clock) { shown.change { $0.go(to: page) } }
            try check(name, on: shown)
        }
        for scope in [LibraryScope.recordings, .dictations, .all] {
            try await time(scope.rawValue, limit: Limit.page, clock) { shown.change { $0.scope = scope } }
        }

        // From one to the next, as the arrow keys do it. The middle one counts:
        // one can always meet something else that the Mac does.
        let ids = Array(world.state.history.prefix(13).map(\.id))
        shown.change { $0.open(ids[0]) }
        try await clock.quiet()
        var spans: [Double] = []
        for id in ids.dropFirst() { spans.append(try await span(clock) { shown.change { $0.open(id) } }) }
        spans.sort()
        let middle = spans[spans.count / 2]
        print(String(format: "WINDOW 5,000 dictations | the next dictation | %.0f ms, worst %.0f ms", middle, spans.last ?? 0))
        XCTAssertLessThan(middle, Limit.nextDictation, "the next dictation")
    }

    /// Main thread, milliseconds, until the app is quiet again.
    private func span(_ clock: BusyClock, _ act: () -> Void) async throws -> Double {
        try await clock.quiet()
        clock.reset()
        let start = CACurrentMediaTime()
        act()
        let own = CACurrentMediaTime() - start
        try await clock.quiet()
        return max(own, clock.total) * 1_000
    }

    private func time(_ name: String, limit: Double, _ clock: BusyClock, _ act: () -> Void) async throws {
        let milliseconds = try await span(clock, act)
        print(String(format: "WINDOW 5,000 dictations | %@ | %.0f ms", name, milliseconds))
        XCTAssertLessThan(milliseconds, limit, name)
    }

    // MARK: - Showing and checking

    /// Both sizes in light and dark for the pictures. A check alone needs each
    /// of them once.
    private var looks: [Look] {
        guard folder != nil else { return [Look(size: Look.wide, isDark: false), Look(size: Look.narrow, isDark: true)] }
        return [Look.wide, Look.narrow].flatMap { [Look(size: $0, isDark: false), Look(size: $0, isDark: true)] }
    }

    private func makeWorld(_ kind: WindowWorld.Kind) async throws -> WindowWorld {
        let world = try await WindowWorld(kind)
        worlds.append(world)
        return world
    }

    private func show(_ world: WindowWorld, _ look: Look, inFront: Bool = false) async throws -> WindowStage {
        stage?.close()
        let shown = WindowStage(world, look, inFront: inFront)
        stage = shown
        try await shown.settle(for: false)
        return shown
    }

    private func wait(
        _ what: String, seconds: Int = 3, file: StaticString = #filePath, line: UInt = #line, until isDone: () -> Bool
    ) async throws {
        for _ in 0..<200 * seconds {
            if isDone() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("timed out: \(what)", file: file, line: line)
    }

    /// Goes to a page, waits until it stands, checks it and keeps its picture.
    private func see(
        _ page: String, on stage: WindowStage, file: StaticString = #filePath, line: UInt = #line,
        _ act: (WindowModel) -> Void = { _ in }
    ) async throws {
        stage.change(act)
        try await stage.settle(for: folder != nil)
        let picture = try check(page, on: stage, file: file, line: line)
        guard let folder else { return }
        let png = try XCTUnwrap(
            (picture.retagging(with: .sRGB) ?? picture).representation(using: .png, properties: [:]), file: file, line: line
        )
        try png.write(to: folder.appending(path: "\(page)-\(stage.name).png"))
    }

    @discardableResult
    private func check(
        _ page: String, on stage: WindowStage, file: StaticString = #filePath, line: UInt = #line
    ) throws -> NSBitmapImageRep {
        let picture = try stage.picture()
        let name = "\(page), \(stage.name)"
        let all = CGRect(origin: .zero, size: stage.size)
        XCTAssertGreaterThan(picture.ink(in: all), 0.002, "\(name): the window is one flat colour", file: file, line: line)
        XCTAssertGreaterThan(picture.ink(in: stage.page), NSBitmapImageRep.emptyInk, "\(name): the page is empty", file: file, line: line)
        XCTAssertLessThan(picture.black(in: stage.page), 0.3, "\(name): the page is black", file: file, line: line)
        if let list = stage.list {
            XCTAssertGreaterThan(picture.ink(in: list), NSBitmapImageRep.emptyInk, "\(name): the list is empty", file: file, line: line)
        }
        XCTAssertEqual(stage.outside, [], "\(name): something is outside of the window", file: file, line: line)
        return picture
    }
}

// MARK: - The window

private struct Look {
    static let wide = NSSize(width: 1_280, height: 800)
    static let narrow = NSSize(width: 760, height: 640)
    /// What `RambleWindow` asks for at least, and the strip of the window's
    /// buttons above it. No person can pull it smaller.
    static let smallest = NSSize(width: 620, height: 560 + WindowSize.bar)

    let size: NSSize
    let isDark: Bool

    var isNarrow: Bool { size.width < WindowShape.narrow }
    var name: String { "\(Int(size.width))-\(isDark ? "dark" : "light")" }
}

private extension WindowModel {
    /// Right to this scene of the walk around Ramble.
    func walk(to scene: AroundScene) {
        if page != .welcome { go(to: .welcome) }
        welcomeStage = .around
        around = AroundWalk(at: scene)
    }
}

/// Somebody says hello to it for as long as it is open. The sound is a sine
/// wave, and no microphone of this Mac is asked.
private final class TalkingMicrophone: MeetingAudioSource, @unchecked Sendable {
    private let lock = NSLock()
    private var timer: (any DispatchSourceTimer)?
    var isOpen: Bool { lock.withLock { timer != nil } }
    var deviceName: String? { nil }

    func start(
        onBlock: @escaping @Sendable (MeetingAudioBlock) -> Void,
        onFailure _: @escaping @Sendable (MeetingSourceFailure) -> Void
    ) throws {
        let hello = (0..<800).map { 0.3 * sin(Float($0) * 2 * .pi * 200 / 16_000) }
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        timer.schedule(deadline: .now(), repeating: .milliseconds(50))
        timer.setEventHandler { onBlock(MeetingAudioBlock(hostNanoseconds: nil, samples: hello)) }
        lock.withLock { self.timer = timer }
        timer.activate()
    }

    func stop() {
        lock.withLock {
            timer?.cancel()
            timer = nil
        }
    }
}

/// One window far outside the screen, and what is seen in it.
@MainActor
private final class WindowStage {
    let model = WindowModel()
    let size: NSSize
    let name: String
    /// Somebody speaks while it is looked at.
    var isSpoken = false
    private let world: WindowWorld
    private let window: NSWindow
    private var isOpen = true
    private var isPlaced = false

    init(_ world: WindowWorld, _ look: Look, inFront: Bool = false) {
        self.world = world
        size = look.size
        name = look.name
        window = OffstageWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: look.isDark ? .darkAqua : .aqua)
        // As the scene in `OpenRambleApp` asks for it.
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        let page = RambleWindow(state: world.state, window: model)
            .environment(\.colorScheme, look.isDark ? .dark : .light)
            // The invitation waits for the window. Leave the real keyboard alone.
            .transformEnvironment(\.controlActiveState) { if inFront { $0 = .key } }
            // Glass is put together by the screen. A window that draws itself leaves a page black
            // that scrolls and has glass in it, so here everything is paper.
            .environment(\._accessibilityReduceTransparency, true)
            // Not the AI apps and the tools of whoever runs this.
            .environment(\.homeFolder, world.harness.root)
            // Nothing is caught halfway to its place.
            .transaction { change in
                change.animation = nil
                change.disablesAnimations = true
            }
        window.contentViewController = NSHostingController(rootView: page)
        window.setContentSize(size)
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderBack(nil)
        window.layoutIfNeeded()
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        window.close()
        window.contentViewController = nil
    }

    func change(_ act: (WindowModel) -> Void) {
        var atOnce = Transaction(animation: nil)
        atOnce.disablesAnimations = true
        withTransaction(atOnce) { act(model) }
    }

    /// A field of the page has the keyboard.
    var isWriting: Bool { window.firstResponder is NSTextView }

    /// Writes this into it, instead of what it holds.
    func write(_ text: String) {
        guard let field = window.firstResponder as? NSTextView else { return }
        field.insertText(text, replacementRange: NSRange(location: 0, length: field.string.utf16.count))
    }

    var sidebarRows: Int? {
        guard let root = window.contentView else { return nil }
        return Self.views(in: root).compactMap { $0 as? NSTableView }.first?.numberOfRows
    }

    /// Until the page stands: what it reads from the disk has come, and for a
    /// picture its reeds have grown. A field paints its next picture when the
    /// clock of its screen asks for one. This window is on no screen, so its
    /// clock never does, and the fields are asked here.
    func settle(for picture: Bool) async throws {
        var turn = 0
        while turn < (!picture ? 6 : !growing.isEmpty ? 40 : hasVoice ? 30 : 10) {
            if isSpoken { world.hearBothSides(loud: turn % 5 == 4 ? 0.02 : 0.32) }
            if picture { NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window) }
            try await Task.sleep(for: .milliseconds(50))
            window.contentView?.layoutSubtreeIfNeeded()
            // SwiftUI brings the strip with the button of the list by itself,
            // and a window may grow by it. Once: a page that asks for more than
            // there is has to be seen.
            if !isPlaced, turn == 3 {
                isPlaced = true
                window.setContentSize(size)
            }
            turn += 1
        }
    }

    // MARK: What is seen

    /// Where the page is, in points from the top left corner of the window. The
    /// Record button does not count: it is there on an empty page too.
    var page: CGRect {
        let list = list?.width ?? 0
        let foot: CGFloat = shape.showsList ? 12 : 90
        let start = L10n.shared.language.isRightToLeft ? 12 : max(12, list)
        return CGRect(x: start, y: 56, width: size.width - max(12, list) - 12, height: size.height - 56 - foot)
    }

    /// Where the list is, under the window's own buttons.
    var list: CGRect? {
        guard shape.showsList else { return nil }
        let start = L10n.shared.language.isRightToLeft ? size.width - WindowShape.listWidth : 0
        return CGRect(x: start, y: 56, width: WindowShape.listWidth, height: size.height - 56 - 90)
    }

    private var shape: WindowShape {
        WindowShape(width: size.width, isListHidden: model.isListHidden, page: model.page)
    }

    /// The window's content and its buttons, two pixels to a point.
    func picture() throws -> NSBitmapImageRep {
        let content = try XCTUnwrap(window.contentView)
        let frame = content.superview ?? content
        frame.layoutSubtreeIfNeeded()
        let picture = try drawing(ofWindow: frame)

        // A field of reeds draws itself on a layer of its own, and such a layer
        // may be left out of a picture of the views around it. Then the picture
        // is the same without the field, and the field is drawn on top.
        let fields = fields
        guard !fields.isEmpty else { return picture }
        // The rows of a list go on under its edge. Asked now: nothing of a view
        // that is hidden can be seen.
        let parts = fields.map { Self.place(of: $0.visibleRect, of: $0, in: frame) }
        fields.forEach { $0.isHidden = true }
        defer { fields.forEach { $0.isHidden = false } }
        let bare = try drawing(ofWindow: frame)
        let missing = zip(fields, parts).filter { !$1.isEmpty && picture.isSame(as: bare, in: $1) }
        // Where a list shows one of its lines, one that is not there is covered.
        let shown = Set(fields.map(ObjectIdentifier.init)).subtracting(missing.map { ObjectIdentifier($0.0) })
        let drawn = zip(fields, parts).filter { shown.contains(ObjectIdentifier($0)) && !$1.isEmpty }.compactMap(\.0.enclosingScrollView)
        for (field, seen) in missing where !drawn.contains(where: { $0 === field.enclosingScrollView }) {
            let place = Self.place(of: field.bounds, of: field, in: frame)
            field.isHidden = false
            let reeds = try drawing(of: field, scale: 2)
            field.isHidden = true
            picture.lay(reeds, at: place, within: seen)
        }
        return picture
    }

    /// All views of the window. Before macOS 27 such a picture has a hole for
    /// each `ScrollView`: what softens the edge of its content, which the screen
    /// draws right, wipes the whole of it out. There the edge is left away.
    private func drawing(ofWindow frame: NSView) throws -> NSBitmapImageRep {
        guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27 else { return try drawing(of: frame, scale: 2) }
        let edges = Self.views(in: frame).filter { String(describing: type(of: $0)) == "NSScrollPocket" }
        edges.forEach { $0.isHidden = true }
        defer { edges.forEach { $0.isHidden = false } }
        return try drawing(of: frame, scale: 2)
    }

    private func drawing(of view: NSView, scale: CGFloat) throws -> NSBitmapImageRep {
        let size = view.bounds.size
        let picture = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: max(1, Int((size.width * scale).rounded())),
            pixelsHigh: max(1, Int((size.height * scale).rounded())),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        picture.size = size
        view.cacheDisplay(in: view.bounds, to: picture)
        return picture
    }

    /// The fields that grow when their page comes. Dots and other small signs stand.
    private var growing: [FieldLayer] { fields.filter { $0.bounds.height > 18 } }

    /// The line of the player grows too, for a second once its sound is read.
    private var hasVoice: Bool {
        guard let content = window.contentView else { return false }
        return Self.views(in: content).contains { $0 is VoiceReedsView && !$0.isHiddenOrHasHiddenAncestor && $0.bounds.width > 0 }
    }

    /// The fields of reeds that can be seen.
    private var fields: [FieldLayer] {
        guard let content = window.contentView else { return [] }
        return Self.views(in: content).compactMap { $0 as? FieldLayer }.filter {
            !$0.isHiddenOrHasHiddenAncestor && $0.bounds.width > 0 && $0.bounds.height > 0
        }
    }

    // MARK: What is outside

    /// The parts that reach over the top or the bottom of the window, and the
    /// window itself when it grew. A page that asks for more height than there
    /// is pushes them there: once it left a window with nothing in it.
    var outside: [String] {
        guard let content = window.contentView else { return ["there is no window"] }
        let bounds = content.bounds
        var found: [String] = []
        if abs(bounds.width - size.width) > 1 || abs(bounds.height - size.height) > 1 {
            found.append("the window is \(Int(bounds.width)) by \(Int(bounds.height))")
        }
        // What scrolls may be as long as it likes, so nobody looks into it.
        for view in Self.views(in: content, intoScrolling: false) {
            let isScroll = view is NSScrollView
            guard isScroll || view is FieldLayer, view.bounds.height > 0 else { continue }
            let place = Self.place(of: view.bounds, of: view, in: content)
            // The glow of a sun reaches over its field, never under it.
            if place.maxY > bounds.height + 1 || (isScroll && place.minY < -1) {
                found.append("\(isScroll ? "a scroll view" : "a field") from \(Int(place.minY)) to \(Int(place.maxY))")
            }
        }
        return found
    }

    /// In points from the top left corner of `root`.
    private static func place(of part: NSRect, of view: NSView, in root: NSView) -> CGRect {
        let place = root.convert(part, from: view)
        guard !root.isFlipped else { return place }
        return CGRect(x: place.minX, y: root.bounds.height - place.maxY, width: place.width, height: place.height)
    }

    private static func views(in root: NSView, intoScrolling: Bool = true) -> [NSView] {
        root.subviews.filter { !$0.isHidden }.flatMap { view -> [NSView] in
            if !intoScrolling, view is NSScrollView { return [view] }
            return [view] + views(in: view, intoScrolling: intoScrolling)
        }
    }
}

/// A window that never takes the keyboard, and that stays where it was put, on a
/// small screen too. It says that it can be seen, because a field of reeds rests
/// while its window cannot.
private final class OffstageWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override var occlusionState: NSWindow.OcclusionState { .visible }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private extension NSBitmapImageRep {
    /// A part with less ink than this has nothing on it.
    static let emptyInk = 0.001

    /// Lays another picture on this one, as far as `seen` goes. Both places are
    /// in points from the top left corner.
    func lay(_ other: NSBitmapImageRep, at place: CGRect, within seen: CGRect) {
        func fromTheFoot(_ part: CGRect) -> NSRect {
            NSRect(x: part.minX, y: size.height - part.maxY, width: part.width, height: part.height)
        }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: self)
        fromTheFoot(seen).clip()
        other.draw(
            in: fromTheFoot(place), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil
        )
    }

    /// The share of a part of the picture that is not in the colour most of it
    /// has. The part is in points from the top left corner.
    func ink(in part: CGRect) -> Double {
        guard let bitmapData, samplesPerPixel == 4, bitsPerSample == 8 else { return 0 }
        let pixels = pixels(of: part)
        var counts = [Int](repeating: 0, count: 1 << 15)
        var total = 0
        for y in stride(from: pixels.top, to: pixels.bottom, by: 2) {
            var pixel = bitmapData + y * bytesPerRow + pixels.left * 4
            for _ in stride(from: pixels.left, to: pixels.right, by: 2) {
                let red = Int(pixel[0] >> 3), green = Int(pixel[1] >> 3), blue = Int(pixel[2] >> 3)
                counts[red << 10 | green << 5 | blue] += 1
                total += 1
                pixel += 8
            }
        }
        return total == 0 ? 0 : 1 - Double(counts.max() ?? 0) / Double(total)
    }

    /// The share of a part that is black or not there at all. No page of ours has such a ground, not
    /// even in the dark.
    func black(in part: CGRect) -> Double {
        guard let bitmapData, samplesPerPixel == 4, bitsPerSample == 8 else { return 1 }
        let pixels = pixels(of: part)
        var black = 0, total = 0
        for y in stride(from: pixels.top, to: pixels.bottom, by: 4) {
            for x in stride(from: pixels.left, to: pixels.right, by: 4) {
                let pixel = bitmapData + y * bytesPerRow + x * 4
                if pixel[0] < 4, pixel[1] < 4, pixel[2] < 4 { black += 1 }
                total += 1
            }
        }
        return total == 0 ? 0 : Double(black) / Double(total)
    }

    /// Whether a part is the same in another picture of the same size.
    func isSame(as other: NSBitmapImageRep, in part: CGRect) -> Bool {
        guard let mine = bitmapData, let theirs = other.bitmapData, bytesPerRow == other.bytesPerRow,
              pixelsHigh == other.pixelsHigh, samplesPerPixel == 4, bitsPerSample == 8 else { return false }
        let pixels = pixels(of: part)
        guard pixels.right > pixels.left else { return true }
        for y in pixels.top..<max(pixels.top, pixels.bottom) {
            let start = y * bytesPerRow + pixels.left * 4
            if memcmp(mine + start, theirs + start, (pixels.right - pixels.left) * 4) != 0 { return false }
        }
        return true
    }

    private func pixels(of part: CGRect) -> (left: Int, right: Int, top: Int, bottom: Int) {
        let scale = size.width > 0 ? CGFloat(pixelsWide) / size.width : 1
        func inside(_ value: CGFloat, _ end: Int) -> Int { min(end, max(0, Int((value * scale).rounded()))) }
        return (
            inside(part.minX, pixelsWide), inside(part.maxX, pixelsWide),
            inside(part.minY, pixelsHigh), inside(part.maxY, pixelsHigh)
        )
    }
}

// MARK: - The clock

/// How long the main thread works, from every waking of its run loop to its
/// next sleep: the rule of `SpeedLab`.
@MainActor
private final class BusyClock {
    private(set) var total = 0.0
    private var woke: CFTimeInterval?
    private var observers: [CFRunLoopObserver] = []

    func reset() {
        total = 0
        // The turn that runs now counts from here.
        if woke != nil { woke = CACurrentMediaTime() }
    }

    /// Waits until the main thread has had nothing to do for a while.
    func quiet() async throws {
        var calm = 0
        for _ in 0..<80 {
            let before = total
            try await Task.sleep(for: .milliseconds(50))
            calm = total - before < 0.004 ? calm + 1 : 0
            if calm == 3 { return }
        }
    }

    func start() {
        observe(.afterWaiting, order: .min) { $0.woke = CACurrentMediaTime() }
        observe([.beforeWaiting, .exit], order: .max) { clock in
            guard let woke = clock.woke else { return }
            clock.woke = nil
            clock.total += CACurrentMediaTime() - woke
        }
    }

    func stop() {
        observers.forEach { CFRunLoopRemoveObserver(CFRunLoopGetMain(), $0, .commonModes) }
        observers = []
    }

    private func observe(_ moment: CFRunLoopActivity, order: CFIndex, _ note: @escaping @MainActor (BusyClock) -> Void) {
        let observer = CFRunLoopObserverCreateWithHandler(nil, moment.rawValue, true, order) { [weak self] _, _ in
            MainActor.assumeIsolated { if let self { note(self) } }
        }
        guard let observer else { return }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        observers.append(observer)
    }
}
