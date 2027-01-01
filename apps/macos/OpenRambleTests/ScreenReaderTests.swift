import AppKit
import DictationAudio
import DictationCore
import SwiftUI
import XCTest

/// What a screen reader finds in the window, and what its press does.
///
/// SwiftUI makes its elements only for the accessibility interface, so the
/// question goes there and not to the views. A program that asks about itself is
/// answered on the thread that asks: always ask on the main one.
@MainActor
final class ScreenReaderTests: XCTestCase {
    private struct Found {
        let role: String, name: String, element: AXUIElement
    }

    private var harness: AppHarness!
    private var window: NSWindow?

    override class func setUp() {
        super.setUp()
        // Before this a test program does not answer the interface.
        MainActor.assumeIsolated { NSApplication.shared.finishLaunching() }
    }

    override func setUp() async throws { harness = try AppHarness() }

    override func tearDown() async throws {
        window?.close()
        window = nil
        harness.tearDown()
    }

    /// A menu whose whole label is hidden is not there for a screen reader, and
    /// its icon hides itself.
    func testMoreIsThereOnThePagesOfWhatWasSaid() async throws {
        let sentence = "Leave the keys on the table."
        let short = try dictate(sentence), long = try dictate(Array(repeating: sentence, count: 60).joined(separator: " "))
        let recording = MeetingRecordingMetadata(
            startedAt: Date(), duration: 5, title: "Plans", systemAudio: SystemAudioSummary(wasRequested: false)
        )
        let store = MeetingStore(root: try AppPaths(root: harness.root).recordings())
        try store.write(recording)
        try store.write(
            MeetingTranscript(utterances: [MeetingUtterance(channel: .microphone, start: 0, end: 5, text: sentence)]),
            for: recording.id
        )
        let model = try await open()

        for (id, what) in [(short, "a short dictation"), (long, "a long one"), (recording.id, "a recording")] {
            model.open(id)
            try await wait("one menu on the page of \(what)") {
                self.found().filter { $0.role == kAXMenuButtonRole && $0.name == L10n.tr("More") }.count == 1
            }
        }
    }

    /// The way to put a word right, also far down a long text, whose lines are
    /// made only when they come into sight.
    func testAWordOpensItsMenuWhereverItStands() async throws {
        let few = (0..<12).map { "short\($0)" }, many = (0..<1_500).map { "word\($0)" }
        let short = try dictate(few.joined(separator: " ")), long = try dictate(many.joined(separator: " "))
        let model = try await open()
        ReadMenu.begin()
        defer { ReadMenu.end() }

        for (id, words, part, what) in [
            (short, few, 0.0, "a short dictation"), (long, many, 0.0, "the start of a long one"), (long, many, 0.7, "far down a long one"),
        ] {
            model.open(id)
            let known = Set(words)
            try await wait("the words of \(what)") { self.found().contains { known.contains($0.name) } }
            if part > 0 { try await scroll(to: part) }
            let word = try XCTUnwrap(found().last { known.contains($0.name) && $0.role == kAXButtonRole }, what)
            if part > 0 { XCTAssertGreaterThan(Int(word.name.dropFirst(4)) ?? 0, 800, "a word from there") }
            ReadMenu.rows = nil
            XCTAssertEqual(AXUIElementPerformAction(word.element, kAXPressAction as CFString), .success, what)
            try await wait("the menu of a word, \(what)") { ReadMenu.rows != nil }
            XCTAssertEqual(ReadMenu.rows, [L10n.mac("Fix it, and remember…")], what)
        }
    }

    /// The group hint must work before typing in other apps has been allowed.
    func testGroupCanReachSpeakerSettingsBeforeTyping() async throws {
        let world = try await WindowWorld(.ordinary)
        defer { world.close() }
        world.harness.permissions.accessibilityGranted = false
        let state = world.state, model = WindowModel()
        state.refreshPermissions()
        XCTAssertFalse(state.accessibilityGranted)
        XCTAssertTrue(state.isVoiceLockActive)
        show(WhatsNewSheet(state: state, window: model, initialExpandedDemo: .voiceNoteVsMeeting))
        let settings = L10n.tr("Settings…")
        func button() -> Found? { found().last { $0.role == kAXButtonRole && $0.name == settings } }
        try await wait("speaker settings for a group") { button() != nil }
        // The directions must name the switch on the page this button opens.
        let speakerSwitch = Setting.whoIsHeard.title
        XCTAssertTrue(axStrings().contains { $0 != speakerSwitch && $0.contains(speakerSwitch) })
        let action = try XCTUnwrap(button())
        XCTAssertEqual(AXUIElementPerformAction(action.element, kAXPressAction as CFString), .success)
        try await wait("the way to who is heard") { model.pendingAfterWhatsNew == .setting(.whoIsHeard) }
        // The window goes there once the sheet is gone.
        model.finishWhatsNewDismissal()
        XCTAssertEqual(model.page, .settings)
        XCTAssertEqual(model.settingsGroup, .dictation)
        XCTAssertEqual(model.pointedSetting, .whoIsHeard)
        XCTAssertTrue(state.isVoiceLockActive)
        XCTAssertEqual(state.meetingState, .idle)
        XCTAssertNil(WhatsNewSheet.RecordDryRunMode.voiceNote.speakerSettings(onlyMe: false))
        XCTAssertNil(WhatsNewSheet.RecordDryRunMode.meeting.speakerSettings(onlyMe: true))
    }

    /// Declined Mac sound in What's New must lead to Permissions, not Recordings.
    func testDeclinedSystemAudioInWhatsNewLinksToPermissions() async throws {
        let world = try await WindowWorld(.firstDay)
        defer { world.close() }
        let state = world.state, model = WindowModel()
        state.setSystemAudioDeclined(true)
        guard state.systemAudioMode == .declined else { throw XCTSkip("this Mac cannot record what it plays") }
        XCTAssertEqual(state.systemAudioPermission, .declined)
        XCTAssertFalse(state.isVoiceLockActive)

        show(WhatsNewSheet(state: state, window: model, initialExpandedDemo: .voiceNoteVsMeeting))
        let settings = L10n.tr("Settings…")
        func button() -> Found? { found().last { $0.role == kAXButtonRole && $0.name == settings } }
        try await wait("permissions settings for declined Mac sound") { button() != nil }
        XCTAssertEqual(AXUIElementPerformAction(try XCTUnwrap(button()).element, kAXPressAction as CFString), .success)
        try await wait("pending permissions route") { model.pendingAfterWhatsNew == .setting(.permissions) }
        model.finishWhatsNewDismissal()
        XCTAssertEqual(model.page, .settings)
        XCTAssertEqual(model.settingsGroup, .privacy)
        XCTAssertEqual(model.pointedSetting, .permissions)
    }

    /// With both Voice Lock active and Mac sound declined, What's New offers
    /// Permissions alongside the group speaker Settings link.
    func testDeclinedSystemAudioWithVoiceLockStillOffersPermissionsLink() async throws {
        let world = try await WindowWorld(.ordinary)
        defer { world.close() }
        let state = world.state, model = WindowModel()
        state.setSystemAudioDeclined(true)
        guard state.systemAudioMode == .declined else { throw XCTSkip("this Mac cannot record what it plays") }
        XCTAssertTrue(state.isVoiceLockActive)

        show(WhatsNewSheet(state: state, window: model, initialExpandedDemo: .voiceNoteVsMeeting))
        let permissionsTitle = Setting.permissions.title
        func permissionsButton() -> Found? { found().last { $0.role == kAXButtonRole && $0.name == permissionsTitle } }
        try await wait("permissions button beside group settings") { permissionsButton() != nil }
        XCTAssertEqual(
            AXUIElementPerformAction(try XCTUnwrap(permissionsButton()).element, kAXPressAction as CFString),
            .success
        )
        try await wait("pending permissions route") { model.pendingAfterWhatsNew == .setting(.permissions) }
        model.finishWhatsNewDismissal()
        XCTAssertEqual(model.page, .settings)
        XCTAssertEqual(model.settingsGroup, .privacy)
        XCTAssertEqual(model.pointedSetting, .permissions)
    }

    /// Dictating into another app while Try it is visible must not mirror words
    /// into the scratchpad, and covering text must hide completed trial words too.
    func testWelcomeScratchpadIgnoresOtherAppDictationAndCoversText() async throws {
        try harness.installModelMarker()
        let takeOverlay = FakeTakeOverlay()
        harness.overlayOverride = takeOverlay
        harness.inserter.frontmost = TargetApplication(
            bundleIdentifier: "com.apple.Notes",
            processIdentifier: ProcessInfo.processInfo.processIdentifier + 100,
            localizedName: "Notes"
        )
        harness.transcription.text = "Private note for Notes."

        let state = harness.makeState()
        state.coverHistoryText = false
        await state.refreshModelState()
        let model = WindowModel()
        model.go(to: .welcome)
        model.welcomeStage = .tryIt
        let host = showFront(WelcomePage(state: state, window: model))

        try await wait("scratchpad editor focused") { host.firstResponder is NSTextView }

        harness.monitor.onPress?()
        try await wait("dictation listening in another app") { state.dictationState == .listening }
        takeOverlay.shownTake.setLivePreview("Private live words")
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(
            axStrings().contains { $0.contains("Private live words") },
            "live words for another app must not appear in Welcome"
        )
        harness.monitor.onRelease?()
        try await wait("dictation completed in Notes") {
            state.dictationState == .idle && state.lastDictation?.insertedText == "Private note for Notes."
        }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(model.welcomeTrialText, "", "dictation into another app must not mirror into Welcome")

        // Text covering must hide completed text in the scratchpad too.
        model.welcomeTrialText = "Secret trial sentence."
        state.coverHistoryText = true
        let showText = L10n.tr("Show text")
        func showButton() -> Found? { found().last { $0.role == kAXButtonRole && $0.name == showText } }
        try await wait("covered scratchpad button") { showButton() != nil }
        XCTAssertFalse(
            axStrings().contains { $0.contains("Secret trial sentence.") },
            "covered scratchpad must not expose its text"
        )
        XCTAssertTrue(
            textViews(in: host.contentView).allSatisfy { !$0.string.contains("Secret trial sentence.") }
        )
        // What the press answers says nothing: the button is gone by then, and
        // the system calls that a failure. What counts is that the words are back.
        AXUIElementPerformAction(try XCTUnwrap(showButton()).element, kAXPressAction as CFString)
        try await wait("text uncovered") { !state.coverHistoryText }
        try await wait("the words can be read again") {
            axStrings().contains { $0.contains("Secret trial sentence.") }
        }
        XCTAssertNil(showButton())
    }

    /// Live preview in Try it must keep the original focused TextEditor mounted
    /// through insertion so TextInserter's focused-element check still matches.
    func testWelcomeScratchpadKeepsFocusedEditorMountedWhileLiveWordsShow() async throws {
        try harness.installModelMarker()
        let takeOverlay = FakeTakeOverlay()
        harness.overlayOverride = takeOverlay
        harness.targetOverride = TargetApplication(
            bundleIdentifier: Bundle.main.bundleIdentifier,
            processIdentifier: ProcessInfo.processInfo.processIdentifier,
            localizedName: "Ramble"
        )
        harness.transcription.text = "Testing live preview."

        let state = harness.makeState()
        state.coverHistoryText = false
        await state.refreshModelState()
        let model = WindowModel()
        model.go(to: .welcome)
        model.welcomeStage = .tryIt
        let host = showFront(WelcomePage(state: state, window: model))

        try await wait("scratchpad editor focused") { host.firstResponder is NSTextView }
        let editor = try XCTUnwrap(host.firstResponder as? NSTextView)
        let root = try XCTUnwrap(host.contentView)
        XCTAssertTrue(editor.isDescendant(of: root))

        await harness.inserter.holdInsertions()
        defer { Task { await harness.inserter.releaseInsertions() } }
        harness.monitor.onPress?()
        try await wait("dictation listening in scratchpad") { state.dictationState == .listening }
        takeOverlay.shownTake.setLivePreview("Testing live preview")
        try await wait("live words appear in scratchpad") {
            self.axStrings().contains { $0.contains("Testing live preview") }
        }
        XCTAssertTrue(editor.isDescendant(of: root), "live preview must not unmount the TextEditor")
        XCTAssertTrue(host.firstResponder === editor, "live preview must keep the original focused editor")

        harness.monitor.onRelease?()
        try await wait("dictation inserting into scratchpad") { state.dictationState == .inserting }
        XCTAssertTrue(editor.isDescendant(of: root), "TextEditor must stay mounted during insertion focus check")
        XCTAssertTrue(host.firstResponder === editor, "focused editor must stay identical through insertion")

        await harness.inserter.releaseInsertions()
        try await wait("trial sentence arrives") {
            state.dictationState == .idle && model.welcomeTrialText == "Testing live preview."
        }
    }

    /// macOS may need most of a second for the microphone. "Listening" asks the person to
    /// speak, so the page waits for the microphone, as the panel and the menu bar do.
    func testWelcomeSaysListeningOnceTheMicrophoneHears() async throws {
        try harness.installModelMarker()
        harness.targetOverride = TargetApplication(
            bundleIdentifier: Bundle.main.bundleIdentifier,
            processIdentifier: ProcessInfo.processInfo.processIdentifier,
            localizedName: "Ramble"
        )
        let state = harness.makeState()
        await state.refreshModelState()
        let model = WindowModel()
        model.go(to: .welcome)
        model.welcomeStage = .tryIt
        let host = showFront(WelcomePage(state: state, window: model))
        try await wait("scratchpad editor focused") { host.firstResponder is NSTextView }
        let listening = L10n.tr("Listening"), hint = L10n.mac("Let go when you are done. Escape cancels it.")

        await harness.capture.holdStarts()
        await harness.capture.holdWake()
        harness.monitor.onPress?()
        try await wait("the page knows of the press") { self.axStrings().contains(hint) }
        XCTAssertEqual(state.dictationState, .preparing)
        XCTAssertFalse(axStrings().contains(listening), "the microphone isn't even open")

        await harness.capture.releaseStarts()
        try await wait("the microphone is open") { state.dictationState == .listening }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(axStrings().contains(listening), "it is open and hears nothing yet")

        await harness.capture.releaseWake()
        try await wait("the page says it") { self.axStrings().contains(listening) }
        XCTAssertEqual(state.menuBarState, .listening)
        harness.monitor.onRelease?()
        try await wait("the take is over") { state.dictationState == .idle }
    }

    /// A late activation notification correcting the destination to Notes within
    /// 250 ms must stop live preview words from appearing in Welcome.
    func testWelcomeScratchpadHidesLivePreviewAfterLateActivationToOtherApp() async throws {
        try harness.installModelMarker()
        let takeOverlay = FakeTakeOverlay()
        harness.overlayOverride = takeOverlay
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let start = ContinuousClock.now
        let front = ActiveApplicationSnapshot(visit: nil, now: { start })
        let ownTarget = TargetApplication(
            bundleIdentifier: Bundle.main.bundleIdentifier,
            processIdentifier: ownPID,
            localizedName: "Ramble"
        )
        let notesTarget = TargetApplication(
            bundleIdentifier: "com.apple.Notes",
            processIdentifier: ownPID + 100,
            localizedName: "Notes"
        )
        front.cameToTheFront(ownTarget)
        harness.targetOverride = front.current()
        harness.transcription.text = "Private note for Notes."

        let state = harness.makeState()
        state.coverHistoryText = false
        await state.refreshModelState()
        let model = WindowModel()
        model.go(to: .welcome)
        model.welcomeStage = .tryIt
        let host = showFront(WelcomePage(state: state, window: model))

        try await wait("scratchpad editor focused") { host.firstResponder is NSTextView }

        harness.monitor.onPress?()
        try await wait("dictation listening before activation arrives") { state.dictationState == .listening }
        // Notes activation arrives within the 250 ms late-report window.
        front.cameToTheFront(notesTarget)
        XCTAssertEqual(state.currentDictationTargetPID, notesTarget.processIdentifier)

        takeOverlay.shownTake.setLivePreview("Private live words for Notes")
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(
            axStrings().contains { $0.contains("Private live words for Notes") },
            "late destination correction must block private live words from Welcome"
        )

        harness.monitor.onRelease?()
        try await wait("dictation completed in Notes") {
            state.dictationState == .idle && state.lastDictation?.insertedText == "Private note for Notes."
        }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(model.welcomeTrialText, "")
        let destinations = await harness.inserter.destinations
        XCTAssertEqual((destinations.last ?? nil)?.processIdentifier, notesTarget.processIdentifier)
    }

    /// An inactive Welcome window must not treat its stale firstResponder as an
    /// active scratchpad even when Ramble itself is the target process.
    func testWelcomeScratchpadIgnoresLivePreviewWhenWindowIsNotKey() async throws {
        try harness.installModelMarker()
        let takeOverlay = FakeTakeOverlay()
        harness.overlayOverride = takeOverlay
        harness.targetOverride = TargetApplication(
            bundleIdentifier: Bundle.main.bundleIdentifier,
            processIdentifier: ProcessInfo.processInfo.processIdentifier,
            localizedName: "Ramble"
        )
        harness.transcription.text = "Words for another Ramble window."

        let state = harness.makeState()
        state.coverHistoryText = false
        await state.refreshModelState()
        let model = WindowModel()
        model.go(to: .welcome)
        model.welcomeStage = .tryIt
        let host = show(WelcomePage(state: state, window: model))
        XCTAssertFalse(host.isKeyWindow)

        try await wait("scratchpad editor mounted") { !self.textViews(in: host.contentView).isEmpty }
        let editor = try XCTUnwrap(textViews(in: host.contentView).first)
        XCTAssertTrue(host.makeFirstResponder(editor))

        harness.monitor.onPress?()
        try await wait("dictation listening") { state.dictationState == .listening }
        takeOverlay.shownTake.setLivePreview("Private in another window")
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(
            axStrings().contains { $0.contains("Private in another window") },
            "inactive Welcome window must not display live preview"
        )

        harness.monitor.onRelease?()
        try await wait("dictation finished") { state.dictationState == .idle }
        XCTAssertEqual(model.welcomeTrialText, "")
    }

    /// The reeds of the first page grow with the download, up behind the way
    /// out. Grown, they took the click from it.
    func testTryItAnswersInFrontOfTheGrownReeds() async throws {
        let (state, model) = try await clickTheWayOut(L10n.mac("Try it"))
        try await wait("a click on Try it goes on") { model.welcomeStage == .tryIt }
        XCTAssertEqual(model.page, .welcome)
        XCTAssertFalse(state.hasCompletedOnboarding)
    }

    func testDoneAnswersInFrontOfTheGrownReeds() async throws {
        let (state, model) = try await clickTheWayOut(L10n.tr("Done"))
        try await wait("a click on Done goes on") { model.page == .home }
        XCTAssertTrue(state.hasCompletedOnboarding)
    }

    /// The rows scroll and the way out doesn't, so it is in sight in the smallest window too.
    func testTheWayOutAnswersInEveryWindow() async throws {
        let own = [NSSize(width: 1_180, height: 760), NSSize(width: 1_200, height: 800), NSSize(width: 620, height: 560)]
        // First, because a window that closes with everything ready ends the first run.
        let (state, skipped) = try await clickTheWayOut(L10n.tr("Done"), size: own[2])
        try await wait("Done in the smallest window") { skipped.page == .home }
        XCTAssertTrue(state.hasCompletedOnboarding)
        window?.close()
        for size in own {
            let (_, model) = try await clickTheWayOut(L10n.mac("Try it"), size: size)
            try await wait("Try it in \(size)") { model.welcomeStage == .tryIt }
            window?.close()
        }
    }

    /// The walk around Ramble has its buttons in one place, in front of the
    /// field in every window. Whoever has everything already walks through it
    /// and finds everything as it was.
    func testTheWalkGoesOnByItsButtonsAndChangesNothing() async throws {
        let said = try dictate("Leave the keys on the table.")
        harness.permissions.microphoneGranted = true
        harness.permissions.accessibilityGranted = true
        try harness.installModelMarker()
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        harness.defaults.set(2, forKey: AppState.onboardingSavedStepKey)
        let state = harness.makeState()
        let mic = QuietMicrophone()
        state.makeGameMicrophone = { _ in mic }
        await state.refreshModelState()
        state.reloadHistoryForTests()
        // Ramble's own settings alone: macOS writes into the common ones whenever it likes.
        func kept() -> [String: String]? {
            harness.defaults.persistentDomain(forName: harness.suiteName)?.mapValues { String(describing: $0) }
        }

        for size in [NSSize(width: 1_180, height: 760), NSSize(width: 620, height: 560)] {
            // A window that closes takes its place with it.
            let model = WindowModel()
            model.go(to: .dictionary)
            let window = show(state, model)
            window.setContentSize(size)
            try await Task.sleep(for: .milliseconds(200))
            let before = try XCTUnwrap(kept())

            state.startOnboardingReplay()
            model.carryOut(.page(.welcome))
            XCTAssertEqual(model.page, .welcome)
            try await wait("the walk begins") { state.onboardingLaunchRequest == nil }
            XCTAssertEqual(model.welcomeStage, .around)
            for (name, next) in [
                (L10n.tr("Start"), AroundScene.say), (L10n.tr("Not now"), .key), (L10n.tr("Not now"), .whisper),
            ] {
                try await click(name, in: window)
                try await wait("\(next) after \(name) in \(size)") { model.around.scene == next }
            }
            // Everything is set up already, so nothing is skipped. The last step has its × where the others have it.
            try await click(L10n.mac("Close"), in: window)
            try await wait("back where it was asked for, in \(size)") { model.page == .dictionary }
            XCTAssertEqual(kept(), before, "nothing of the person's is changed")
            XCTAssertEqual(state.history.map(\.id), [said])
            XCTAssertTrue(state.hasCompletedOnboarding)
            window.close()
        }
        try await wait("the microphone is closed behind the person") { !mic.isOpen }
    }

    /// A dictation takes the microphone from hello and gives it back. Behind
    /// another app hello doesn't listen.
    func testHelloListensAgainAfterADictationAndOnlyInFront() async throws {
        try harness.installModelMarker()
        harness.permissions.microphoneGranted = true
        let state = harness.makeState(), model = WindowModel()
        let mic = QuietMicrophone()
        state.makeGameMicrophone = { _ in mic }
        await state.refreshModelState()
        model.carryOut(.page(.welcome))
        model.welcomeStage = .around
        model.around = AroundWalk(at: .say)
        _ = show(state, model)
        try await Task.sleep(for: .milliseconds(150))
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        try await wait("hello listens") { mic.isOpen }

        harness.monitor.onPress?()
        try await wait("the dictation has the microphone") { state.dictationState == .listening && !mic.isOpen }
        harness.monitor.onRelease?()
        try await wait("hello listens again") { state.dictationState == .idle && mic.isOpen }

        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        try await wait("and not behind another app") { !mic.isOpen }
        harness.permissions.microphoneGranted = false
        state.refreshPermissions()
        try await Task.sleep(for: .milliseconds(100))
        harness.permissions.microphoneGranted = true
        state.refreshPermissions()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(mic.isOpen, "nobody pressed Allow here")
    }

    func testLeavingAnExplicitReplayPreservesUnfinishedSetup() async throws {
        harness.defaults.set(2, forKey: AppState.onboardingSavedStepKey)
        let state = harness.makeState(), model = WindowModel()
        state.startOnboardingReplay()
        model.carryOut(.page(.welcome))
        let host = show(state, model)
        try await wait("replay accepted") { state.onboardingLaunchRequest == nil }
        try await click(L10n.mac("Close"), in: host)
        try await wait("replay closed") { model.page == .home }
        XCTAssertFalse(state.hasCompletedOnboarding)
        XCTAssertEqual(harness.defaults.integer(forKey: AppState.onboardingSavedStepKey), 2)
    }

    func testRevealingPracticeWordsDoesNotUncoverHistory() async throws {
        let state = harness.makeState(), model = WindowModel()
        state.coverHistoryText = true
        state.finishOnboarding()
        model.carryOut(.page(.welcome))
        model.around = AroundWalk(at: .key)
        model.welcomeTrialText = "Practice only."
        let host = showFront(WelcomePage(state: state, window: model))
        try await click(L10n.tr("Show text"), in: host)
        try await wait("practice words are visible") {
            axStrings().contains { $0.contains("Practice only.") }
        }
        XCTAssertTrue(state.coverHistoryText)
        XCTAssertTrue(harness.defaults.bool(forKey: "coverHistoryText"))
        model.welcomeTrialText = "New sentence."
        try await wait("new sentence is covered") {
            found().contains { $0.name == L10n.tr("Show text") }
        }
    }

    /// Nothing was recognized: the page says so where the person looks, and the next
    /// sentence takes its place. Whoever only wants to be shown around finds History
    /// and the last dictation as they were.
    func testATryWithoutWordsSaysWhatHappened() async throws {
        let (state, model, host) = try await tryOut(.key, saying: "")
        let kept = state.history.map(\.id)
        harness.monitor.onPress?()
        try await wait("it listens") { state.dictationState == .listening }
        harness.monitor.onRelease?()
        // The page says it by itself: a try is in no History a message could lead to.
        try await wait("what happened") {
            state.dictationState == .idle && self.axStrings().contains(WelcomeTrialRules.noWords)
        }
        XCTAssertEqual(model.welcomeTrialText, "")

        harness.transcription.text = "Hello Ramble."
        harness.monitor.onPress?()
        try await wait("it listens again") { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await wait("the sentence is there") {
            model.welcomeTrialText == "Hello Ramble."
                && self.axStrings().contains(L10n.mac("Ramble types where your cursor is, in any app."))
        }
        try await click(L10n.tr("Done"), in: host)
        try await wait("back in Settings") { model.page == .settings }
        XCTAssertEqual(state.history.map(\.id), kept, "what was tried out is not in History")
    }

    /// Where Ramble may not type yet, no try ends without a word: each of the three ways
    /// to get none says which one it was, and the button beside it helps.
    func testATryWithoutTypingSaysWhyNothingCame() async throws {
        harness.permissions.microphoneGranted = true
        harness.permissions.accessibilityGranted = false
        try harness.installModelMarker()
        let recognizer = ReadinessControlledRecognizer()
        harness.recognizer = recognizer
        let mic = QuietMicrophone()
        let state = harness.makeState(), model = WindowModel()
        state.makeGameMicrophone = { _ in mic }
        await state.refreshModelState()
        try await wait("the engine") { state.isEngineReady }
        XCTAssertFalse(state.accessibilityGranted)
        model.carryOut(.page(.welcome))
        model.welcomeStage = .around
        model.around = AroundWalk(at: .typing)
        let window = showFront(WelcomePage(state: state, window: model))
        // Return does the one thing that a page is for, here as on every other.
        try await wait("the page of typing") { self.found().contains { $0.name.hasSuffix(TypingAct.name) } }
        try press("\r", 36, [], in: window)
        try await wait("macOS is asked") { self.harness.accessibilityManager.requestCount == 1 }
        model.around = AroundWalk(at: .key)

        func speak(_ samples: [Float], by button: String) async throws {
            mic.samples = samples
            try await click(button, in: window)
            try await wait("it listens") { mic.isOpen && self.axStrings().contains(L10n.tr("Listening")) }
            try await click(L10n.tr("Stop"), in: window)
        }
        func isSaid(_ miss: WelcomeMiss) -> Bool { axStrings().contains(miss.text) }
        let hello = (0..<8_000).map { 0.3 * sin(Float($0) * 2 * .pi * 200 / 16_000) }

        // Nobody is asked to speak before the microphone hears.
        try await click(L10n.mac("Speak a test sentence"), in: window)
        try await wait("it is opened") { mic.isOpen && self.axStrings().contains(L10n.tr("Turning on the microphone")) }
        XCTAssertFalse(axStrings().contains(L10n.tr("Listening")))
        try await click(L10n.tr("Stop"), in: window)
        try await wait("no sound") { isSaid(.deaf) }

        try await speak(hello, by: L10n.tr("Try again"))
        try await wait("no words") { isSaid(.silent) }

        await recognizer.setSamplesError(ASREngineError.modelsNotLoaded)
        try await speak(hello, by: L10n.tr("Try again"))
        try await wait("not written down") { isSaid(.broken) }

        await recognizer.setSamplesError(nil)
        await recognizer.setSamplesText("Hello Ramble.")
        try await speak(hello, by: L10n.tr("Try again"))
        try await wait("the words") { model.welcomeTrialText == "Hello Ramble." }
        XCTAssertFalse(isSaid(.broken))
    }

    func testRetryInSetupExplainsSilenceAfterASuccess() async throws {
        harness.permissions.microphoneGranted = true
        harness.permissions.accessibilityGranted = false
        let mic = QuietMicrophone()
        let state = harness.makeState(), model = WindowModel()
        state.makeGameMicrophone = { _ in mic }
        state.refreshPermissions()
        model.carryOut(.page(.welcome))
        model.welcomeStage = .tryIt
        model.welcomeTrialText = "Hello Ramble."
        let window = showFront(WelcomePage(state: state, window: model))
        try await click(L10n.tr("Try again"), in: window)
        try await wait("the microphone is open") { mic.isOpen }
        try await click(L10n.tr("Stop"), in: window)
        try await wait("the failed retry") { self.axStrings().contains(WelcomeMiss.deaf.text) }
        XCTAssertTrue(model.welcomeTrialText.isEmpty)
    }

    /// Who presses the key again while the first sentence is written is heard already.
    func testTheNextTryListensWhileTheFirstIsWritten() async throws {
        let (state, _, _) = try await tryOut(.key, saying: "Meet me at seven.")
        await harness.inserter.holdInsertions()
        harness.monitor.onPress?()
        try await wait("the first") { state.microphoneHears }
        harness.monitor.onRelease?()
        try await wait("it is written") { state.dictationState == .inserting && self.axStrings().contains(L10n.mac("Writing")) }
        harness.monitor.onPress?()
        try await wait("the second") { state.microphoneHears }
        // The first one gives up after some seconds, and then the page would say it in any case.
        try await wait("it says so") { self.axStrings().contains(L10n.tr("Listening")) && state.dictationState == .inserting }
        XCTAssertFalse(axStrings().contains(L10n.mac("Writing")))
        harness.monitor.onRelease?()
        await harness.inserter.releaseInsertions()
        try await wait("both") { state.dictationState == .idle }
    }

    /// The whisper has a row of its own beside how Ramble works, also for whoever has
    /// taught nothing, and one press leads to where it is tried.
    func testSettingsLeadToTheWhisper() async throws {
        harness.permissions.microphoneGranted = true
        harness.permissions.accessibilityGranted = true
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        try harness.installModelMarker()
        let state = harness.makeState(), model = WindowModel()
        state.refreshPermissions()
        await state.refreshModelState()
        model.openSettings(.ramble, at: .howItWorks)
        let window = show(state, model)
        window.setContentSize(NSSize(width: 1_200, height: 800))
        try await wait("how it goes") {
            self.axStrings().contains {
                $0.hasPrefix(L10n.mac("Hold %@ and whisper.", HomeWords.key(state.hotkey.shortTitle, isFirst: false)))
            }
        }
        try await click(L10n.mac("Try it"), in: window)
        try await wait("the whisper") { model.around == AroundWalk(trying: .whisper) }
        XCTAssertEqual(model.page, .welcome)
        XCTAssertEqual(model.welcomeStage, .around)
    }

    /// Somebody presses "Try it" in Settings and whispers a sentence with the
    /// usual key. Afterwards they are back there, and nothing was kept.
    func testAWhisperIsTriedOutAndLeadsBack() async throws {
        let (state, model, host) = try await tryOut(.whisper, saying: "Nobody else has to hear this.")
        let counted = state.rambleStats.totalTakes, kept = state.history.map(\.id)
        try await wait("one line about the key") {
            self.axStrings().contains { $0.contains(L10n.mac("Ramble notices that you whisper.")) }
        }
        XCTAssertEqual(harness.defaults.string(forKey: WhatsNew.key), WhatsNew.currentMilestone, "Home needn't offer it")

        harness.monitor.onPress?()
        try await wait("it listens") { state.dictationState == .listening }
        harness.monitor.onRelease?()
        try await wait("it works everywhere") {
            self.axStrings().contains(L10n.mac("Whispering works in any app, too."))
        }
        XCTAssertEqual(model.welcomeTrialText, "Nobody else has to hear this.")
        try await click(L10n.tr("Done"), in: host)
        try await wait("back in Settings") { model.page == .settings }
        XCTAssertEqual(model.settingsGroup, .dictation)
        XCTAssertEqual(state.history.map(\.id), kept)
        XCTAssertEqual(state.rambleStats.totalTakes, counted)
    }

    /// One reason and one button for it, on the page where it is tried. A microphone that
    /// stands low is turned up there, and "Only me" is turned off there.
    func testATryThatWasNotHeardIsRepairedRightThere() async throws {
        let microphone = FakeMicrophoneLevel(MicrophoneLevel(
            device: "mic", position: 0.32, decibels: -4, isBuiltIn: true, canBeSet: true
        ))
        harness.microphoneLevelDriver = microphone
        let (state, model, host) = try await tryOut(.whisper, saying: "")
        await harness.capture.setBufferedSamples((0 ..< 32_000).map { $0 % 2 == 0 ? 0.002 : -0.002 })
        func attempt() async throws {
            harness.monitor.onPress?()
            try await wait("it listens") { state.dictationState == .listening }
            harness.monitor.onRelease?()
            try await wait("it is over") { state.dictationState == .idle }
        }
        let turnUp = MicrophoneLevel.turnUpTitle, turnOff = WelcomeTrialRules.turnOffOnlyMe
        func has(_ name: String) -> Bool { found().contains { $0.role == kAXButtonRole && $0.name == name } }

        try await attempt()
        try await wait("why, and what helps") {
            self.axStrings().contains(L10n.mac("Too quiet to hear."))
        }
        XCTAssertTrue(has(turnUp))
        XCTAssertFalse(has(turnOff))
        XCTAssertEqual(microphone.moves, [], "it belongs to the whole Mac")
        try keepPicture("try-too-quiet", of: host)
        try await click(turnUp, in: host)
        try await wait("what the click did") { self.axStrings().contains(L10n.mac("Microphone at %@. Try again.", "80%")) }
        XCTAssertEqual(microphone.moves, [0.8])
        try await wait("no button any more") { !has(turnUp) }
        try keepPicture("try-turned-up", of: host)

        // Still nothing, and now the microphone isn't why.
        try await attempt()
        try await wait("the next try is judged anew") { state.emptyTake != nil && state.louderMicrophone == nil }
        XCTAssertFalse(has(turnUp))

        // "Only me" took it for somebody else.
        state.voiceLockProfiles = ["mic": VoiceLockProfile(
            embedding: [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension),
            enrolledSeconds: 12, sampleCount: 3, enrolledDeviceUID: "mic"
        )]
        state.voiceLockEnabled = true
        XCTAssertTrue(state.isOn(.onlyMe))
        try await attempt()
        let finish = try XCTUnwrap(state.controller?.onFinishedTake)
        XCTAssertTrue(try finish(FinishedTake(
            session: XCTUnwrap(state.emptyTake?.session), text: "", audio: harness.root.appending(path: "none.wav"),
            target: nil, leftOutByLock: true, voiceWasRefused: true, wasTooQuiet: true, microphone: nil, words: [],
            isLate: false
        )))
        try await wait("the true reason") {
            self.axStrings().contains(
                L10n.mac("“%@” didn’t recognize your voice. Come closer, or turn it off.", HearsChoice.onlyMe.title())
            )
        }
        XCTAssertFalse(has(turnUp))
        try keepPicture("try-only-me", of: host)
        try await click(turnOff, in: host)
        try await wait("everybody is written") { !state.isOn(.onlyMe) && !has(turnOff) }
        XCTAssertEqual(model.welcomeTrialText, "")
    }

    /// Whoever leaves the page with the lines has ended the lesson, whichever way they went.
    /// Otherwise every later dictation would count as a line of it.
    func testLeavingTheLinesEndsTheLesson() async throws {
        let (state, model, _) = try await tryOut(.whisper, saying: "Nobody else has to hear this.")
        for leave in [{ $0.go(to: .home) }, { $0.openSettings(.dictation) }] as [@MainActor (WindowModel) -> Void] {
            model.carryOut(.tryIt(.reading))
            try await wait("the page with the lines") { model.page == .welcome && model.around.scene == .reading }
            let lesson = try ReadingLesson(XCTUnwrap(OneReading(known: nil)), knowsMouth: false, surroundings: .init(
                voice: { _ in nil }, microphone: { nil }, measured: { voice, _ in voice }, keepVoice: { _, _ in true },
                keepWhisper: { _ in true }, lips: { _, _ in nil }, meetMouth: {}
            ))
            // Without the small model of voices none begins by itself here.
            state.readingLesson = lesson
            XCTAssertTrue(state.isReadingLines)
            // The page is really there, not only asked for.
            try await Task.sleep(for: .milliseconds(200))
            leave(model)
            try await wait("the lesson is over") { !state.isReadingLines }
            XCTAssertNil(state.readingLesson)
        }
    }

    /// Words that wait are covered until somebody asks for them, each time anew.
    func testWordsThatWaitAreCoveredUntilAskedFor() async throws {
        let model = OverlayModel(announcer: FakeAnnouncer())
        func press(_ name: String) throws {
            let button = try XCTUnwrap(found().last { $0.role == kAXButtonRole && $0.name == name }, name)
            XCTAssertEqual(AXUIElementPerformAction(button.element, kAXPressAction as CFString), .success, name)
        }
        model.setWaiting(WaitingWords(words: "Meet me at seven.", cause: .notPasted))
        show(OverlayView(model: model))
        try await wait("the button that shows them") { self.found().contains { $0.name == L10n.tr("Show") } }
        XCTAssertTrue(found().contains { $0.name == L10n.tr("Paste") })
        XCTAssertFalse(axStrings().contains("Meet me at seven."))
        try press(L10n.tr("Show"))
        try await wait("the words") { self.axStrings().contains("Meet me at seven.") }

        model.setWaiting(nil)
        try await wait("the block is gone") { !self.found().contains { $0.name == L10n.tr("Hide") } }
        model.setWaiting(WaitingWords(words: "The key is under the mat.", cause: .notPasted))
        try await wait("the next words wait") { self.found().contains { $0.name == L10n.tr("Show") } }
        XCTAssertFalse(axStrings().contains("The key is under the mat."), "nobody asked to see these")
    }

    /// Nothing comes out of this Mac while the lips are tried. What they changed is told
    /// as it was, and a sentence they had no part in says so, too.
    func testTheLipsAreTriedInSilence() async throws {
        let table = NextTable()
        let (state, model, host) = try await tryOut(.lips, saying: "Meet me by the liver after seven.", table: table)
        try await wait("what to do") { self.axStrings().contains(ReadsMyLipsCopy.whatToDo()) }
        try await wait("and what to say") { self.axStrings().contains(WelcomeTrialRules.sampleForTheLips) }
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        try await Task.sleep(for: .milliseconds(100))

        harness.monitor.onPress?()
        try await wait("the key is held") { state.dictationState == .listening }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(table.isWatched || table.isTalking, "a voice out of the Mac frightened who tried it")
        harness.monitor.onRelease?()
        try await wait("and let go") { state.dictationState == .idle }
        try await wait("nobody whispered") {
            self.axStrings().contains(L10n.mac("That was your normal voice, not a whisper. Try again, softer."))
        }

        let tell = try XCTUnwrap(state.controller?.onTakeSigns), session = try XCTUnwrap(state.lastDictation?.session)
        tell(TakeSigns(
            session: session, text: "Meet me by the river after seven.",
            withoutLips: "Meet me by the liver after seven.", sawLips: true, isWhispered: true
        ))
        try await wait("it says which word the lips brought") {
            self.axStrings().contains("\(L10n.mac("Lip reading added the underlined words.")) river")
        }
        try await wait("and the word is there") { self.axStrings().contains("Meet me by the river after seven.") }
        // The same × as on every page of the walk.
        try await click(L10n.mac("Close"), in: host)
        // The page takes its signs along a moment after Settings is there.
        try await wait("back in Settings, and nothing is left of it") { model.page == .settings && state.padSigns == nil }
        XCTAssertFalse(table.isWatched)
    }

    /// Everything is here, and "Try it" was pressed in Settings.
    private func tryOut(
        _ scene: AroundScene, saying words: String, table: NextTable? = nil
    ) async throws -> (AppState, WindowModel, NSWindow) {
        harness.permissions.microphoneGranted = true
        harness.permissions.accessibilityGranted = true
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        try harness.installModelMarker()
        harness.overlayOverride = FakeTakeOverlay()
        harness.targetOverride = TargetApplication(
            bundleIdentifier: Bundle.main.bundleIdentifier,
            processIdentifier: ProcessInfo.processInfo.processIdentifier,
            localizedName: "Ramble"
        )
        harness.transcription.text = words
        let state = harness.makeState()
        state.coverHistoryText = false
        state.refreshPermissions()
        await state.refreshModelState()
        if let table {
            harness.defaults.set("/lips/mouth.eyes", forKey: AppState.eyesModelPathKey)
            state.lipsAreReadyForTests = true
            state.makeGameOutput = { table }
        }
        let model = WindowModel()
        model.openSettings(.dictation)
        model.carryOut(.tryIt(scene))
        let host = showFront(WelcomePage(state: state, window: model))
        try await wait("the pad has the keyboard") { host.firstResponder is NSTextView }
        return (state, model, host)
    }

    /// Everything is ready, and the reeds stand at their full height. The
    /// button is found by its name, because every row above it moves it.
    private func clickTheWayOut(
        _ name: String, size: NSSize = NSSize(width: 1_200, height: 800)
    ) async throws -> (AppState, WindowModel) {
        harness.defaults.set(false, forKey: AppState.onboardingCompletedKey)
        harness.permissions.microphoneGranted = true
        harness.permissions.accessibilityGranted = true
        try harness.installModelMarker()
        let state = harness.makeState(), model = WindowModel()
        await state.refreshModelState()
        XCTAssertTrue(state.modelState.isReady)
        model.go(to: .welcome)
        let window = show(state, model)
        window.setContentSize(size)
        XCTAssertEqual(model.page, .welcome)
        XCTAssertTrue(state.accessibilityGranted && state.microphoneGranted, "\(name) waits for nothing")

        try await click(name, in: window)
        return (state, model)
    }

    private func click(_ name: String, in window: NSWindow) async throws {
        func button() -> Found? { found().last { $0.role == kAXButtonRole && $0.name == name } }
        try await wait(name) { button() != nil }
        // The page comes to rest before its place is read. On a busy Mac it scrolls for longer.
        try await Task.sleep(for: .milliseconds(400))
        var place = try place(of: XCTUnwrap(button()), in: window)
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(100))
            let now = try self.place(of: XCTUnwrap(button()), in: window)
            if now == place { break }
            place = now
        }
        XCTAssertGreaterThanOrEqual(place.minY, 0, "\(name) is in sight in \(window.frame.size)")
        // Near its lower edge, which the reeds reach first.
        try click(at: NSPoint(x: place.midX, y: place.minY + 6), in: window)
    }

    /// The frame of a screen reader is drawn there, and a click by voice goes to its middle.
    func testASwitchHasItsNameAndStandsWhereItIsDrawn() async throws {
        let window = show(Toggle("Only me", isOn: .constant(true)).toggleStyle(BlockSwitchStyle()))
        try await wait("the switch") { self.found().contains { $0.role == kAXCheckBoxRole } }
        let one = try XCTUnwrap(found().first { $0.role == kAXCheckBoxRole })
        XCTAssertEqual(one.name, "Only me")
        let place = try place(of: one, in: window), page = try XCTUnwrap(window.contentView).frame
        XCTAssertEqual(place.midX, page.midX, accuracy: 2, "beside the switch: \(place)")
    }

    func testTheScreenButtonOpensTheChoicesWithoutStarting() async throws {
        let state = harness.makeState(), model = WindowModel()
        _ = show(state, model)
        try await openScreen(with: ScreenWords.record, state: state, model: model)
    }

    func testTheInvitationOpensTheSameChoices() async throws {
        let state = harness.makeState(), model = WindowModel()
        state.screenRecordingHint = .pending
        _ = show(RambleWindow(state: state, window: model).environment(\.controlActiveState, .key))
        try await openScreen(with: ScreenWords.invitation, state: state, model: model)
        XCTAssertEqual(state.screenRecordingHint, .done)
    }

    private func openScreen(with name: String, state: AppState, model: WindowModel) async throws {
        func button() -> Found? { found().first { $0.role == kAXButtonRole && $0.name == name } }
        try await wait("the screen button") { button() != nil }
        XCTAssertEqual(AXUIElementPerformAction(try XCTUnwrap(button()).element, kAXPressAction as CFString), .success)
        try await wait("screen choices") { model.page == .recordScreen && state.isScreenRecordingSetupPresented }
        XCTAssertEqual(state.meetingState, .idle)
        XCTAssertEqual(harness.screenCapture.startCount, 0)
    }

    /// Pause and Stop stand beside the time of a recording that runs. The time itself does nothing.
    func testTheTimeOfARunningRecordingIsNoButton() async throws {
        let state = harness.makeState(), model = WindowModel()
        _ = show(state, model)
        func isAButton(_ name: String) -> Bool { found().contains { $0.role == kAXButtonRole && $0.name == name } }
        try await wait("Record") { isAButton(L10n.tr("Record")) }
        state.startNewRecording()
        try await wait("Stop") { isAButton(L10n.tr("Stop recording")) }
        XCTAssertFalse(isAButton(ScreenWords.record))
        // Of plain words the interface hands on what stands in them, and drops a value beside them.
        let times = (0...30).map { L10n.tr("Recording") + ", " + RecordingTime.spoken(TimeInterval($0)) }
        try await wait("the time") { self.axStrings().contains(where: times.contains) }
        XCTAssertFalse(found().contains { $0.role == kAXButtonRole && times.contains($0.name) })
    }

    /// A running recording that is chosen together with a dictation brings none of its hidden words to the page.
    func testHiddenWordsStayHiddenBesideARunningRecording() async throws {
        let id = try dictate("A confidential offer.")
        let state = harness.makeState(), model = WindowModel()
        state.coverHistoryText = true
        state.reloadHistoryForTests()
        _ = show(state, model)
        state.startNewRecording()
        try await wait("the recording") { state.meetingState == .recording && state.liveRecording != nil }
        let live = try XCTUnwrap(state.liveRecording?.id)
        // The window opens a new recording by itself, a moment later on a busy Mac.
        try await wait("its own page") { model.page.open == live }
        model.go(to: .said([id, live]))
        try await wait("the page is covered") {
            found().contains { $0.role == kAXButtonRole && $0.name == L10n.tr("Show text") }
        }
        XCTAssertFalse(axStrings().contains { $0.contains("confidential") })
        state.coverHistoryText = false
        try await wait("both are there") { axStrings().contains { $0.contains("confidential") } }
    }

    /// In a narrow window Record floats over the page. What scrolls to a row scrolls no further than
    /// it must, and a click on the row would then meet Record.
    func testARowThatIsScrolledToStopsOverRecord() async throws {
        let model = WindowModel()
        model.go(to: .settings)
        let window = show(harness.makeState(), model)
        window.setContentSize(NSSize(width: 620, height: 612))
        func button(_ name: String) -> Found? { found().last { $0.role == kAXButtonRole && $0.name == name } }
        let doors = SettingsGroup.opened.map(\.pageTitle), name = L10n.tr("Record")
        try await wait("the page and Record") { button(name) != nil && doors.allSatisfy { button($0) != nil } }
        try await Task.sleep(for: .milliseconds(400))
        let record = try place(of: XCTUnwrap(button(name)), in: window)
        func scrolls(_ view: NSView) -> [NSScrollView] { (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrolls) }
        let page = try XCTUnwrap(scrolls(XCTUnwrap(window.contentView)).first?.documentView)

        // They stand under one another at the foot of the page, so each is just out of sight.
        // SwiftUI says yes to the interface's own "scroll to visible" and scrolls nothing, so AppKit is asked.
        for door in doors {
            let row = try place(of: XCTUnwrap(button(door), door), in: window)
            XCTAssertLessThan(row.minY, record.maxY, "the page has to scroll for \(door)")
            XCTAssertTrue(page.scrollToVisible(page.convert(row, from: nil)), door)
            try await wait("\(door) over Record") {
                button(door).flatMap { try? self.place(of: $0, in: window) }.map { $0.minY >= record.maxY - 0.5 } ?? false
            }
        }
    }

    /// The list and its shade lie over all of a narrow page, and no hand reaches what is under them.
    func testWhatTheOpenListCoversIsNotThere() async throws {
        let model = WindowModel()
        model.go(to: .settings)
        show(harness.makeState(), model).setContentSize(NSSize(width: 760, height: 700))
        func isThere(_ name: String) -> Bool { found().contains { $0.role == kAXButtonRole && $0.name == name } }
        let doors = SettingsGroup.opened.map(\.pageTitle)
        try await wait("the page") { doors.allSatisfy(isThere) }

        model.isListHidden = false
        try await wait("only the list") { !doors.contains(where: isThere) }
        XCTAssertTrue(isThere(L10n.tr("Record")), "it lies on the list")
        model.isListHidden = nil
        try await wait("the page again") { doors.allSatisfy(isThere) }
    }

    func testARowWithASwitchSaysItsNameOnce() async throws {
        show(SwitchRow(title: "Find my words", hint: "Only on this Mac", isOn: .constant(true)))
        try await wait("the switch") { self.found().contains { $0.role == kAXCheckBoxRole } }
        XCTAssertEqual(found().first { $0.role == kAXCheckBoxRole }?.name, "Find my words, Only on this Mac")

        // "Only me" is such a row, too.
        window?.close()
        let state = harness.makeState(), name = Setting.whoIsHeard.title
        state.voiceLockEnabled = true
        show(OnlyMeRow(state: state, window: WindowModel()))
        try await wait("who is heard") { self.found().contains { $0.role == kAXCheckBoxRole } }
        XCTAssertTrue(found().first { $0.role == kAXCheckBoxRole }?.name.hasPrefix(name + ", ") ?? false)
        XCTAssertFalse(axStrings().contains(name), "beside the switch it would be read out twice")
    }

    /// A search shows five settings and words above what was said. The others were nowhere to be found.
    func testASearchShowsEverythingThatItFound() async throws {
        let state = harness.makeState(), model = WindowModel()
        let words = (1...8).map { "Keycloak \($0)" }
        for word in words { XCTAssertNotNil(state.addToDictionary(DictionaryDraft(said: "cloak \(word.last!)", written: word))) }
        let window = show(state, model)
        model.search.query = "keycloak"
        func seen() -> [String] { words.filter { word in found().contains { $0.name.contains(word) } } }
        try await wait("the first five") { seen().count == ListFind.atFirst }
        let all = try XCTUnwrap(found().last { $0.role == kAXButtonRole && $0.name == L10n.tr("Show all") })
        // The rows come in with a movement.
        try await Task.sleep(for: .milliseconds(600))
        try keepPicture("search-first-five", of: window)
        XCTAssertEqual(AXUIElementPerformAction(all.element, kAXPressAction as CFString), .success)
        try await wait("all of them") { seen() == words }
        XCTAssertFalse(found().contains { $0.role == kAXButtonRole && $0.name == L10n.tr("Show all") })
    }

    /// The row stays chosen while it is changed, and a second click on it threw the change away.
    func testASecondClickOnAWordKeepsWhatWasTyped() async throws {
        let state = harness.makeState(), model = WindowModel()
        for word in ["Keycloak", "Lamp"] {
            XCTAssertNotNil(state.addToDictionary(DictionaryDraft(said: "my \(word)", written: word)))
        }
        model.go(to: .dictionary)
        _ = show(state, model)
        func press(_ name: String) async throws {
            try await wait(name) { self.found().contains { $0.role == kAXButtonRole && $0.name == name } }
            let row = try XCTUnwrap(found().last { $0.role == kAXButtonRole && $0.name == name })
            XCTAssertEqual(AXUIElementPerformAction(row.element, kAXPressAction as CFString), .success)
        }
        try await press("my Keycloak")
        try await wait("its words are in the fields") { model.dictionaryDraft.written == "Keycloak" }
        model.dictionaryDraft.written = "Keycloak 2"
        try await press("my Keycloak")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(model.dictionaryDraft.written, "Keycloak 2")
        try await press("my Lamp")
        try await wait("another row") { model.dictionaryDraft.written == "Lamp" }
    }

    /// Three keys work without a button that is seen. One that is only made clear was still read out.
    func testAKeyWithoutAButtonIsNotReadOut() async throws {
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        let state = harness.makeState(), model = WindowModel()
        func buttons(_ name: String) -> Int {
            found().filter { $0.role == kAXButtonRole && $0.name == name && !isOfTheFrame($0) }.count
        }
        model.openSettings(.recordings)
        let window = show(state, model)
        let doors = SettingsGroup.opened.map(\.pageTitle)
        try await wait("the opened page") { self.axStrings().contains { $0.contains(Setting.callOffer.title) } }
        XCTAssertEqual(buttons(""), 0, "the key of the search")
        XCTAssertEqual(buttons(L10n.mac("Back")), 0)
        try press("[", 33, .command, in: window)
        try await wait("Command [ leads back") { doors.allSatisfy { buttons($0) == 1 } }

        let calls = model.searchCalls
        try press("k", 40, .command, in: window)
        try await wait("Command K searches") { model.searchCalls == calls + 1 }

        state.startOnboardingReplay()
        model.go(to: .welcome)
        try await wait("the walk") { model.welcomeStage == .around }
        model.welcomeStage = .setup
        try await wait("the list of what it needs") { buttons(L10n.tr("Done")) == 1 }
        XCTAssertEqual(buttons(""), 0, "the key of the way out")
        try press("\u{1b}", 53, [], in: window)
        try await wait("Escape leaves") { model.page != .welcome }
    }

    /// The two arrows beside the word were a second menu of the same name.
    func testAMenuIsReadOutOnce() async throws {
        func menus(_ name: String) -> Int { found().filter { $0.role == kAXMenuButtonRole && $0.name == name }.count }
        let model = WindowModel()
        model.go(to: .welcome)
        model.welcomeStage = .setup
        _ = show(harness.makeState(), model)
        try await wait("the language") { menus(L10n.tr("Interface language")) > 0 }
        XCTAssertEqual(menus(L10n.tr("Interface language")), 1)
        model.openNumbers(.word)
        try await wait("the open question") { menus(L10n.tr("More")) > 0 }
        XCTAssertEqual(menus(L10n.tr("More")), 1)
    }

    // MARK: What a person would do

    private func press(_ key: String, _ code: UInt16, _ held: NSEvent.ModifierFlags, in window: NSWindow) throws {
        let press = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: held, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code
        ))
        XCTAssertTrue(window.performKeyEquivalent(with: press), "nothing answers \(key)")
    }

    /// Close, minimize and zoom have no name of their own.
    private func isOfTheFrame(_ one: Found) -> Bool {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(one.element, kAXSubroleAttribute as CFString, &value) == .success
            && [kAXCloseButtonSubrole, kAXMinimizeButtonSubrole, kAXZoomButtonSubrole, kAXFullScreenButtonSubrole]
            .contains(value as? String ?? "")
    }

    private func dictate(_ text: String) throws -> UUID {
        let directory = try AppPaths(root: harness.root).support().appending(path: "History", directoryHint: .isDirectory)
        let store = DictationHistoryStore(directory: directory)
        _ = try store.record(text: text, audio: nil, limit: 0)
        return try XCTUnwrap(store.load().first { $0.text == text }).id
    }

    private func open() async throws -> WindowModel {
        let state = harness.makeState(), model = WindowModel()
        state.coverHistoryText = false
        state.reloadHistoryForTests()
        _ = show(state, model)
        return model
    }

    private func show(_ state: AppState, _ model: WindowModel) -> NSWindow {
        show(RambleWindow(state: state, window: model))
    }

    @discardableResult
    private func show(_ page: some View) -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: page))
        window.isReleasedWhenClosed = false
        window.title = "Screen reader"
        window.setContentSize(NSSize(width: 1_200, height: 800))
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderBack(nil)
        self.window = window
        return window
    }

    @discardableResult
    private func showFront(_ page: some View) -> NSWindow {
        let window = FrontReaderWindow(contentViewController: NSHostingController(rootView: page))
        window.isReleasedWhenClosed = false
        window.title = "Screen reader"
        window.setContentSize(NSSize(width: 1_200, height: 800))
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderBack(nil)
        self.window = window
        return window
    }

    /// Beside the pictures of all pages, where somebody asked for them.
    private func keepPicture(_ name: String, of window: NSWindow) throws {
        let environment = ProcessInfo.processInfo.environment
        guard let folder = environment["RAMBLE_WINDOW_PICTURES"] ?? environment["TEST_RUNNER_RAMBLE_WINDOW_PICTURES"],
              !folder.isEmpty, let page = window.contentView,
              let picture = page.bitmapImageRepForCachingDisplay(in: page.bounds) else { return }
        page.cacheDisplay(in: page.bounds, to: picture)
        try picture.representation(using: .png, properties: [:])?
            .write(to: URL(fileURLWithPath: folder, isDirectory: true).appending(path: "\(name).png"))
    }

    private func textViews(in view: NSView?) -> [NSTextView] {
        guard let view else { return [] }
        return ((view as? NSTextView).map { [$0] } ?? []) + view.subviews.flatMap { textViews(in: $0) }
    }

    private func axStrings() -> [String] {
        func read(_ element: AXUIElement, _ attribute: String) -> String? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
            return value as? String
        }
        return found().flatMap { item in
            [kAXValueAttribute, kAXDescriptionAttribute, kAXTitleAttribute].compactMap { read(item.element, $0) }
        }
    }

    private func scroll(to part: CGFloat) async throws {
        func scrolls(_ view: NSView?) -> [NSScrollView] {
            guard let view else { return [] }
            return ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap { scrolls($0) }
        }
        let page = try XCTUnwrap(scrolls(window?.contentView).filter { !($0.documentView is NSTableView) }.max {
            ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0)
        })
        for step in 1...10 {
            let end = (page.documentView?.frame.height ?? 0) - page.contentView.bounds.height
            page.contentView.scroll(to: NSPoint(x: 0, y: end * part * CGFloat(step) / 10))
            page.reflectScrolledClipView(page.contentView)
            try await Task.sleep(for: .milliseconds(40))
        }
    }

    // MARK: What the interface says

    private func found() -> [Found] {
        func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
        }
        func all(_ element: AXUIElement) -> [Found] {
            let name = [kAXDescriptionAttribute, kAXTitleAttribute].lazy.compactMap { value(element, $0) as? String }.first { !$0.isEmpty }
            let children = value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
            return [Found(role: value(element, kAXRoleAttribute) as? String ?? "", name: name ?? "", element: element)]
                + children.flatMap(all)
        }
        let windows = value(AXUIElementCreateApplication(getpid()), kAXWindowsAttribute) as? [AXUIElement] ?? []
        return windows.filter { value($0, kAXTitleAttribute) as? String == window?.title }.flatMap(all)
    }

    /// Where it stands in the window, counted from below as for a click.
    private func place(of one: Found, in window: NSWindow) throws -> NSRect {
        func value(_ name: String) throws -> AXValue {
            var value: CFTypeRef?
            XCTAssertEqual(AXUIElementCopyAttributeValue(one.element, name as CFString, &value), .success, name)
            return try XCTUnwrap(value) as! AXValue
        }
        var corner = CGPoint.zero, size = CGSize.zero
        XCTAssertTrue(AXValueGetValue(try value(kAXPositionAttribute), .cgPoint, &corner))
        XCTAssertTrue(AXValueGetValue(try value(kAXSizeAttribute), .cgSize, &size))
        // The interface counts from the top of the first screen.
        let top = try XCTUnwrap(NSScreen.screens.first).frame.maxY
        return window.convertFromScreen(NSRect(origin: NSPoint(x: corner.x, y: top - corner.y - size.height), size: size))
    }

    private func wait(
        _ what: String, file: StaticString = #filePath, line: UInt = #line, until isTrue: () -> Bool
    ) async throws {
        for _ in 0..<1_200 {
            if isTrue() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("timed out: \(what)", file: file, line: line)
    }
}

/// Reads the rows of a menu that would open. An open one holds the program until
/// a hand closes it.
@MainActor
private enum ReadMenu {
    static var rows: [String]?

    static func begin() { exchange() }
    static func end() { exchange() }

    private static func exchange() {
        guard let own = class_getInstanceMethod(NSMenu.self, #selector(NSMenu.popUp(positioning:at:in:))),
              let read = class_getInstanceMethod(NSMenu.self, #selector(NSMenu.isReadAndNotOpened(positioning:at:in:))) else { return }
        method_exchangeImplementations(own, read)
    }
}

extension NSMenu {
    /// Closed again, and nothing was chosen.
    @MainActor @objc fileprivate func isReadAndNotOpened(positioning item: NSMenuItem?, at place: NSPoint, in view: NSView?) -> Bool {
        ReadMenu.rows = items.map(\.title)
        return false
    }
}

private final class FrontReaderWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
}

/// Open, and nobody speaks.
private final class QuietMicrophone: MeetingAudioSource, @unchecked Sendable {
    private let lock = NSLock()
    private var open = false
    private var heard: [Float] = []
    var isOpen: Bool { lock.withLock { open } }
    var deviceName: String? { nil }
    /// What it hears as soon as it is open.
    var samples: [Float] {
        get { lock.withLock { heard } }
        set { lock.withLock { heard = newValue } }
    }

    func start(
        onBlock: @escaping @Sendable (MeetingAudioBlock) -> Void,
        onFailure _: @escaping @Sendable (MeetingSourceFailure) -> Void
    ) throws {
        lock.withLock { open = true }
        if !samples.isEmpty { onBlock(MeetingAudioBlock(hostNanoseconds: nil, samples: samples)) }
    }

    func stop() { lock.withLock { open = false } }
}

@MainActor
private final class FakeTakeOverlay: OverlayPresenting, TakeShowing {
    let shownTake = OverlayModel(announcer: FakeAnnouncer())
    func present(_ state: DictationState, elapsed: TimeInterval) async {}
    func dismiss() async { shownTake.setLivePreview(nil) }
    func presentNotice(_ notice: DictationNotice) async {}
}
