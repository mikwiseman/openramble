import AppKit
import Carbon.HIToolbox
import DictationCore
import XCTest

final class TextInserterTests: XCTestCase {
    private var log: CallLog!
    private var system: FakeInputSystem!
    private var pasteboard: FakePasteboard!
    private var inserter: TextInserter!
    private var visit: WritingVisit!
    private var before: WordsBefore!

    private let target = TargetApplication(
        bundleIdentifier: "com.apple.TextEdit",
        processIdentifier: 4242,
        localizedName: "TextEdit"
    )

    override func setUp() {
        log = CallLog()
        system = FakeInputSystem(log: log)
        pasteboard = FakePasteboard(log: log)
        visit = WritingVisit()
        before = WordsBefore()
        inserter = TextInserter(
            system: system,
            pasteboard: pasteboard,
            readQuiet: .zero,
            readFloor: .zero,
            readLimit: .seconds(1),
            operationLane: TextInsertionLane(),
            visit: visit,
            before: before
        )
        system.setFrontmost(target)
    }

    // MARK: - Taking words back

    func testUndoGoesToTheFieldWhereTheWordsAre() async throws {
        system.setUndoKeyCode(44)
        try await inserter.takeBack(from: target, writtenAt: .now)
        XCTAssertEqual(system.postedKeys.map(\.keyCode), [44])
        XCTAssertEqual(system.postedKeys.map(\.flags), [.maskCommand])
        XCTAssertFalse(log.entries.contains("activate"), "nothing is brought forward")
    }

    /// It would take something else back there.
    func testUndoLeavesEverythingElseAlone() async {
        let writtenAt = ContinuousClock.now
        XCTAssertFalse(inserter.hasTyped(since: writtenAt))
        system.typeALetter()
        XCTAssertTrue(inserter.hasTyped(since: writtenAt))
        await XCTAssertThrowsErrorAsync(
            try await inserter.takeBack(from: target, writtenAt: writtenAt), expected: .targetChanged
        )

        let afterwards = ContinuousClock.now
        system.setFrontmost(TargetApplication(
            bundleIdentifier: "com.apple.mail", processIdentifier: 7, localizedName: "Mail"
        ))
        do {
            try await inserter.takeBack(from: target, writtenAt: afterwards)
            XCTFail("the words are in another app")
        } catch {}
        XCTAssertTrue(system.postedKeys.isEmpty)
    }

    // MARK: - A sentence begun again

    private let half = "I will send you the report.", whole = "I will send you the report by Friday."

    /// The full stop is Ramble's own, and it goes. What the person has already stays.
    func testASentenceBegunAgainGoesOnBehindItsWords() async throws {
        _ = try await inserter.insertGoingOn("Hi Anna. " + half, into: target)
        let marks = try await inserter.insertGoingOn(whole, into: target)
        XCTAssertEqual(pasteboard.writtenTexts.last, " by Friday.")
        XCTAssertEqual(system.typedKeys, [.erase])
        XCTAssertEqual(marks.rest, " by Friday.")

        // And once more, from words of both.
        _ = try await inserter.insertGoingOn("The report by Friday or Monday", into: target)
        XCTAssertEqual(pasteboard.writtenTexts.last, " or Monday")
        XCTAssertEqual(system.typedKeys, [.erase, .erase])
    }

    /// Without "Add a space after each dictation" people type it themselves.
    func testASpaceTypedInBetweenIsKnown() async throws {
        _ = try await inserter.insertGoingOn(half, into: target)
        before.hear(aSpace: true)
        _ = try await inserter.insertGoingOn(whole, into: target)
        XCTAssertEqual(pasteboard.writtenTexts.last, " by Friday.")
        XCTAssertEqual(system.typedKeys, [.erase, .erase])
    }

    /// Whatever else has happened, the words go in as they were said.
    func testNothingIsTakenAwayWhereSomebodyElseMayHaveWritten() async throws {
        let mail = TargetApplication(bundleIdentifier: "com.apple.mail", processIdentifier: 7, localizedName: "Mail")
        let cases: [(String, () async throws -> Void)] = [
            ("a letter", { [before] in before!.hear(aSpace: false); before!.hear(aSpace: true) }),
            ("a key that nobody heard", { [system] in system!.typeALetter(at: .now + .milliseconds(200)) }),
            ("a click", { [system, target] in system!.click(target) }),
            ("Return", { [inserter, target] in try await inserter!.pressReturn(into: target) }),
            ("Undo", { [inserter, target] in try await inserter!.takeBack(from: target, writtenAt: .now) }),
            ("everything deleted", { [inserter] in inserter!.forgetTheWordsBefore() }),
            ("another app", { [system] in system!.setFrontmost(mail) }),
        ]
        for (what, happens) in cases {
            setUp()
            _ = try await inserter.insertGoingOn(half, into: target)
            try await happens()
            _ = try await inserter.insertGoingOn(whole, into: what == "another app" ? mail : target)
            XCTAssertEqual(pasteboard.writtenTexts, [half, whole], what)
            XCTAssertTrue(system.typedKeys.isEmpty, what)
        }
    }

    func testAnotherFieldOfTheSameAppIsAnotherPlace() async throws {
        nonisolated(unsafe) var isThere = true
        var first = target
        first.hasOriginalFocus = { isThere }
        _ = try await inserter.insertGoingOn(half, into: first)
        isThere = false
        _ = try await inserter.insertGoingOn(whole, into: target)
        XCTAssertEqual(pasteboard.writtenTexts, [half, whole])
    }

    /// The person asked for just these words.
    func testWordsPastedAgainGoInWhole() async throws {
        _ = try await inserter.insertGoingOn(half, into: target)
        try await inserter.insert(whole, into: target)
        XCTAssertEqual(pasteboard.writtenTexts, [half, whole])
    }

    // MARK: - Failures before writing to buffer

    /// Protected typing: a password field, a terminal with Secure Keyboard
    /// Entry, or an app that left secure input on after a password.
    ///
    /// It stops other apps from watching the keyboard. It does not stop a
    /// posted ⌘V: measured on macOS 27, the paste lands with secure input held
    /// by another process, by the app in front, and with a password field
    /// focused. So the paste is sent like any other, and the read says whether
    /// it landed. Refusing here used to fail every take for as long as some
    /// app forgot to let go.
    func testAPasteIsSentAndLandsWhileTypingIsProtected() async throws {
        let board = RealBoard(holding: "what the person copied")
        defer { board.release() }
        let reader = BoardReader(board: board.name)
        system.setSecureInput(true)
        system.onPost = { reader.read(after: .milliseconds(20)) }

        try await board.inserter(system: system).insert("DICTATED", into: target)

        XCTAssertEqual(reader.texts, ["DICTATED"])
        XCTAssertEqual(system.postedKeys.count, 1)
        XCTAssertEqual(board.contents, "what the person copied")
    }

    /// ⌘V went out, nobody read it, and typing is protected. That may be why,
    /// so the report says so: the app then offers a copy, and the person's own
    /// ⌘V is the way through whatever this macOS does with posted keys.
    func testAPasteNobodyReadsWhileTypingIsProtectedIsReportedAsProtected() async throws {
        let board = RealBoard(holding: "what the person copied")
        defer { board.release() }
        system.setSecureInput(true)

        await XCTAssertThrowsErrorAsync(
            try await board.inserter(system: system, readLimit: .milliseconds(150))
                .insert("DICTATED", into: target),
            expected: .secureInputActive
        )

        XCTAssertEqual(system.postedKeys.count, 1, "the paste was tried first")
        XCTAssertEqual(board.contents, "what the person copied")
    }

    func testScenario002() async {
        system.setTrusted(false)

        await XCTAssertThrowsErrorAsync(
            try await inserter.insert("hello", into: target),
            expected: TextInsertionError.accessibilityPermissionDenied
        )
        XCTAssertEqual(pasteboard.writtenTexts, [])
    }

    /// The receiving application was closed while recognition was in progress.
    ///
    /// You cannot insert “somewhere”: there is now an arbitrary window ahead, up to
    /// to someone else's password field. The buffer must remain untouched - otherwise
    /// a person loses what was copied where the pasting did not take place anyway.
    func testScenario003() async {
        system.setActivateResult(false)

        await XCTAssertThrowsErrorAsync(
            try await inserter.insert("hello", into: target),
            expected: TextInsertionError.targetUnavailable
        )
        XCTAssertEqual(pasteboard.writtenTexts, [])
        XCTAssertEqual(system.postedKeys.count, 0)
    }

    func testScenario004() async throws {
        try await inserter.insert("", into: target)

        XCTAssertEqual(pasteboard.writtenTexts, [])
        XCTAssertEqual(system.postedKeys.count, 0)
        XCTAssertEqual(log.entries, [])
    }

    // MARK: - Order

    func testScenario005() async throws {
        try await inserter.insert("hello", into: target)

        XCTAssertEqual(log.entries, ["activate", "pasteboard", "post", "restore"])
    }

    func testScenario006() async {
        await XCTAssertThrowsErrorAsync(
            try await inserter.insert("hello", into: nil),
            expected: TextInsertionError.targetUnavailable
        )
        XCTAssertEqual(log.entries, [])
    }

    // MARK: - Waiting for modifiers

    /// Our own ⌘V stays in the system's record of what is held until the person
    /// touches a modifier. The next paste must not wait for it.
    func testOurOwnCommandIsNotOneThePersonHolds() {
        let keys = OwnKeys()
        let command = CGEventFlags.maskCommand
        XCTAssertEqual(keys.withoutThem(command, at: 100, sinceAModifierChanged: 9), command)

        keys.note(command, at: 100)
        // The dictation key came up two seconds before the paste.
        XCTAssertEqual(keys.withoutThem(command, at: 101, sinceAModifierChanged: 3), [])
        XCTAssertEqual(keys.withoutThem([command, .maskAlphaShift], at: 101, sinceAModifierChanged: 3), .maskAlphaShift)
        // Pressed after it: that is the person.
        XCTAssertEqual(keys.withoutThem(command, at: 101, sinceAModifierChanged: 0.4), command)
        XCTAssertEqual(keys.withoutThem(.maskAlternate, at: 101, sinceAModifierChanged: 0.4), .maskAlternate)

        // Return, sent after the words, holds nothing.
        keys.note([], at: 102)
        XCTAssertEqual(keys.withoutThem(command, at: 103, sinceAModifierChanged: 5), command)
    }

    /// Fn must be in the wait mask.
    ///
    /// This is a hotkey available in settings. Without `.maskSecondaryFn`
    /// the wait would end while the key was still being held, and ⌘V would go to
    /// application as Fn+⌘V - that is, a completely different combination.
    func testScenario007() async {
        system.setHeldPlan([.maskSecondaryFn])

        await XCTAssertThrowsErrorAsync(
            try await inserter.insert("hello", into: target),
            expected: TextInsertionError.modifiersStillHeld
        )
        XCTAssertEqual(system.postedKeys.count, 0)
    }

    func testScenario008() async {
        system.setHeldPlan([.maskCommand])

        await XCTAssertThrowsErrorAsync(
            try await inserter.insert("hello", into: target),
            expected: TextInsertionError.modifiersStillHeld
        )
    }

    func testScenario009() async throws {
        // They held, they held, they let go.
        system.setHeldPlan([.maskSecondaryFn, .maskSecondaryFn, .maskSecondaryFn, []])

        try await inserter.insert("hello", into: target)

        XCTAssertEqual(system.heldModifiersCallCount, 4)
        XCTAssertEqual(system.postedKeys.count, 1)
    }

    func testScenario010() {
        // Separate direct check: the list is easy to “clean” without noticing that
        // this is the key that is assigned as a hot key.
        for flag in [
            CGEventFlags.maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn,
        ] {
            XCTAssertTrue(
                TextInserter.watchedModifiers.contains(flag),
                "there is no \(flag) in the wait mask"
            )
        }
    }

    // MARK: - Clicks

    func testScenario011() async throws {
        try await inserter.insert("hello", into: target)

        XCTAssertEqual(pasteboard.writtenTexts, ["hello"])
        XCTAssertEqual(system.postedKeys.count, 1)
        XCTAssertEqual(system.postedKeys.first?.keyCode, CGKeyCode(kVK_ANSI_V))
        XCTAssertEqual(system.postedKeys.first?.flags, .maskCommand)
    }

    /// ⌘V is a character shortcut, not a key position. On Dvorak the ANSI V
    /// key types ⌘K; the paste must use whatever key types "v" right now.
    func testPasteUsesTheKeyThatTypesVInTheCurrentLayout() async throws {
        system.setPasteKeyCode(47)

        try await inserter.insert("hello", into: target)

        XCTAssertEqual(system.postedKeys.first?.keyCode, 47)
        XCTAssertEqual(system.postedKeys.first?.flags, .maskCommand)
    }

    func testScenario012() async {
        pasteboard.setError(.clipboardWriteFailed)

        await XCTAssertThrowsErrorAsync(
            try await inserter.insert("hello", into: target),
            expected: TextInsertionError.clipboardWriteFailed
        )
        XCTAssertEqual(system.postedKeys.count, 0)
    }

    func testScenario013() async {
        let other = TargetApplication(
            bundleIdentifier: "com.apple.Terminal",
            processIdentifier: 999,
            localizedName: "Terminal"
        )
        pasteboard.onBegin = { [system] in system?.setFrontmost(other) }

        await XCTAssertThrowsErrorAsync(
            try await inserter.insert("hello", into: target),
            expected: TextInsertionError.targetChanged
        )

        XCTAssertEqual(system.postedKeys.count, 0)
        XCTAssertEqual(log.entries, ["activate", "pasteboard", "restore"])
    }

    /// Nobody read the paste and the person's clipboard could not be put back
    /// either: nothing landed, and that is what is said.
    func testScenario014() async {
        pasteboard.setReadMode(.never)
        pasteboard.setRestoreError(.clipboardWriteFailed)

        await XCTAssertThrowsErrorAsync(
            try await inserter.insert("hello", into: target),
            expected: TextInsertionError.clipboardRestoreFailed
        )

        XCTAssertEqual(system.postedKeys.count, 1, "Paste has already been posted")
    }

    func testScenario015() async {
        let inserter = try! XCTUnwrap(inserter)
        let system = try! XCTUnwrap(system)
        let log = try! XCTUnwrap(log)
        let target = target
        let task = Task {
            try await inserter.insert("hello", into: target)
        }
        let deadline = ContinuousClock.now + .seconds(60)
        while system.postedKeys.isEmpty, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(1))
        }
        XCTAssertEqual(system.postedKeys.count, 1, "the test must be canceled after Cmd+V")

        task.cancel()
        do {
            try await task.value
        } catch {
            XCTFail("Cancellation after Cmd+V must not turn a successful paste into a failure: \(error)")
        }

        XCTAssertEqual(log.entries, ["activate", "pasteboard", "post", "restore"])
    }

    func testScenario016() async throws {
        try await inserter.pressReturn()

        XCTAssertEqual(system.postedKeys.count, 1)
        XCTAssertEqual(system.postedKeys.first?.keyCode, CGKeyCode(kVK_Return))
        XCTAssertEqual(system.postedKeys.first?.flags, [])
    }

    func testGuardTracksTheOriginalFieldAcrossRapidTakes() async throws {
        // Only the fake field identifier changes, never PID or bundle.
        let fields = FakeInputSystem()
        for i in 1...20 {
            let start = TargetApplication(bundleIdentifier: "fixture", processIdentifier: 7, localizedName: "A")
            fields.setFrontmost(start)
            let take = target.guardingFocus {
                FocusReading.place(field: fields.frontmostApplication()?.localizedName, window: nil)
            }
            let ready = await take.hasOriginalFocus?()
            XCTAssertEqual(ready, true)
            if i.isMultiple(of: 2) {
                fields.setFrontmost(i.isMultiple(of: 4) ? nil : TargetApplication(
                    bundleIdentifier: "fixture", processIdentifier: 7, localizedName: "B"
                ))
                await XCTAssertThrowsErrorAsync(
                    try await inserter.insert("other", into: take), expected: TextInsertionError.targetChanged
                )
            } else {
                try await inserter.insert("take \(i)", into: take)
            }
        }
        XCTAssertEqual(pasteboard.writtenTexts, stride(from: 1, through: 19, by: 2).map { "take \($0)" })
        XCTAssertEqual(system.postedKeys.count, 10)
    }

    func testAppWithoutAnAccessibleFieldRetainsOrdinaryPaste() async throws {
        let take = target.guardingFocus { FocusReading<Int>.place(field: nil, window: nil) }
        try await inserter.insert("words", into: take)
        XCTAssertEqual(system.postedKeys.count, 1)
    }

    /// Terminals and editors that draw their own fields name only a window.
    /// Words spoken into one window never land in another of the same app.
    func testAppThatNamesOnlyItsWindowKeepsWordsInThatWindow() async throws {
        let fields = FakeInputSystem()
        fields.setFrontmost(TargetApplication(bundleIdentifier: nil, processIdentifier: 1, localizedName: "one"))
        let take = target.guardingFocus {
            FocusReading.place(field: nil, window: fields.frontmostApplication()?.localizedName)
        }
        try await inserter.insert("first", into: take)
        fields.setFrontmost(TargetApplication(bundleIdentifier: nil, processIdentifier: 1, localizedName: "two"))
        await XCTAssertThrowsErrorAsync(
            try await inserter.insert("second", into: take), expected: TextInsertionError.targetChanged
        )
        XCTAssertEqual(pasteboard.writtenTexts, ["first"])
    }

    /// A busy application that misses the first deadline used to lose its
    /// protection for the whole take: the words went to any field.
    func testABusyAppIsAskedAgainAndItsFieldIsThenProtected() async throws {
        let answers = Answers([.noAnswer, .noAnswer, .place(field: 1, window: 9), .place(field: 2, window: 9)])
        let take = target.guardingFocus(pause: .milliseconds(1)) { answers.next() }
        await XCTAssertThrowsErrorAsync(
            try await inserter.insert("words", into: take), expected: TextInsertionError.targetChanged
        )
        XCTAssertTrue(pasteboard.writtenTexts.isEmpty)
    }

    func testAnAppThatNeverAnswersIsJudgedByItsProcess() async throws {
        let take = target.guardingFocus(pause: .milliseconds(1)) { FocusReading<Int>.noAnswer }
        try await inserter.insert("words", into: take)
        XCTAssertEqual(system.postedKeys.count, 1)
    }

    func testTheOriginalPlaceDecides() {
        typealias Place = FocusReading<Int>
        XCTAssertTrue(Place.place(field: 1, window: 9).stillHolds(.place(field: 1, window: 9)))
        XCTAssertFalse(Place.place(field: 1, window: 9).stillHolds(.place(field: nil, window: 9)))
        XCTAssertFalse(Place.place(field: 1, window: 9).stillHolds(.noAnswer))
        XCTAssertTrue(Place.place(field: nil, window: 9).stillHolds(.place(field: 1, window: 9)))
        XCTAssertFalse(Place.place(field: nil, window: 9).stillHolds(.place(field: 1, window: 8)))
    }

    func testCancellationDuringFocusCheckDoesNotWrite() async throws {
        var original = target
        original.hasOriginalFocus = {
            withUnsafeCurrentTask { $0?.cancel() }
            return true
        }
        let input = try XCTUnwrap(inserter)
        let task = Task { [original] in try await input.insert("late", into: original) }
        do {
            try await task.value
            XCTFail("Cancelled delivery must not paste")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertTrue(pasteboard.writtenTexts.isEmpty)
        XCTAssertTrue(system.postedKeys.isEmpty)
    }

    func testSameAppChangedFieldRejectsPasteBeforeWriting() async {
        var original = target
        original.hasOriginalFocus = { false }
        await XCTAssertThrowsErrorAsync(
            try await inserter.insert("First", into: original), expected: TextInsertionError.targetChanged
        )
        XCTAssertTrue(pasteboard.writtenTexts.isEmpty)
        XCTAssertTrue(system.postedKeys.isEmpty)
    }

    func testSameAppChangedFieldDuringPasteRestoresWithoutPosting() async {
        var original = target
        original.hasOriginalFocus = { [pasteboard] in pasteboard?.writtenTexts.isEmpty == true }
        await XCTAssertThrowsErrorAsync(
            try await inserter.insert("First", into: original), expected: TextInsertionError.targetChanged
        )
        XCTAssertTrue(system.postedKeys.isEmpty)
        XCTAssertEqual(log.entries, ["activate", "pasteboard", "restore"])
    }

    func testSameAppChangedFieldAfterPasteRejectsReturn() async throws {
        var original = target
        original.hasOriginalFocus = { [system] in system?.postedKeys.isEmpty == true }
        try await inserter.insert("First", into: original)
        await XCTAssertThrowsErrorAsync(
            try await inserter.pressReturn(into: original), expected: TextInsertionError.targetChanged
        )
        XCTAssertEqual(system.postedKeys.map(\.keyCode), [CGKeyCode(kVK_ANSI_V)])
    }

    func testSameAppUnchangedFieldAllowsPasteAndReturn() async throws {
        var original = target
        original.hasOriginalFocus = { true }
        try await inserter.insert("First", into: original)
        try await inserter.pressReturn(into: original)
        XCTAssertEqual(system.postedKeys.map(\.keyCode), [CGKeyCode(kVK_ANSI_V), CGKeyCode(kVK_Return)])
    }

    // MARK: - The person has looked away

    private let browser = TargetApplication(
        bundleIdentifier: "com.apple.Safari", processIdentifier: 77, localizedName: "Safari"
    )

    /// Started in one app, read in another while speaking: the words and Return
    /// go to the first, and only then does the person get the second back.
    func testWordsLandWhereTheyWereStartedAndThePersonGetsTheirWindowBack() async throws {
        system.activatePutsInFront = true
        system.setFrontmost(browser)

        let marks = try await inserter.insertReportingMarks("hello", into: target)
        XCTAssertEqual(marks.lookedAt, browser)
        XCTAssertEqual(system.frontmostApplication(), target)
        try await inserter.pressReturn(into: target)
        await inserter.goBack(to: browser, from: target)

        XCTAssertEqual(system.frontmostApplication(), browser)
        XCTAssertEqual(system.postedKeys.map(\.keyCode), [CGKeyCode(kVK_ANSI_V), CGKeyCode(kVK_Return)])
    }

    /// They click into another app at the moment the words are ready. The app
    /// has the keyboard at once, and the system names the old one a little
    /// longer: ⌘V then landed where they had just clicked.
    func testAClickAMomentBeforeThePasteDoesNotGetTheWords() async throws {
        system.activatePutsInFront = true
        system.click(browser)

        let marks = try await inserter.insertReportingMarks("hello", into: target)

        XCTAssertEqual(system.receiversOfPosts, [target])
        XCTAssertEqual(marks.lookedAt, browser, "and they get the window they clicked back")
    }

    /// The report is heard on our main thread. While that is busy the system
    /// names the old app for longer than usual, so its next turn is waited for.
    func testAClickIsWaitedForWhileOurMainThreadIsBusy() async throws {
        system.activatePutsInFront = true
        DispatchQueue.main.async { Thread.sleep(forTimeInterval: 0.6) }
        system.clickHeardOnTheMainThread(browser)

        let marks = try await inserter.insertReportingMarks("hello", into: target)

        XCTAssertEqual(system.receiversOfPosts, [target])
        XCTAssertEqual(marks.lookedAt, browser)
    }

    /// The same click while the paste is on its way: the words are kept, with
    /// the person's clipboard back, and nothing is sent.
    func testAClickWhileThePasteIsPreparedKeepsTheWords() async {
        let browser = browser
        pasteboard.onBegin = { [system] in system?.click(browser) }

        await XCTAssertThrowsErrorAsync(
            try await inserter.insert("hello", into: target),
            expected: TextInsertionError.targetChanged
        )

        XCTAssertEqual(system.receiversOfPosts, [])
        XCTAssertEqual(log.entries, ["activate", "pasteboard", "restore"])
    }

    /// The field is asked after every other wait, and an app takes its time to
    /// answer. A click in that time counts as well.
    func testAClickWhileTheFieldIsAskedKeepsTheWords() async {
        let browser = browser, system = system!
        var place = target
        place.hasOriginalFocus = {
            if system.heldModifiersCallCount == 1 { system.click(browser) }
            return true
        }
        let target = place

        await XCTAssertThrowsErrorAsync(
            try await inserter.insert("hello", into: target),
            expected: TextInsertionError.targetChanged
        )
        XCTAssertEqual(system.receiversOfPosts, [])
    }

    /// Somebody who clicks on in the same window gets the words there.
    func testAClickInTheSameAppOnlyDelaysTheWords() async throws {
        system.click(target)
        let started = ContinuousClock.now

        try await inserter.insert("hello", into: target)

        XCTAssertEqual(system.receiversOfPosts, [target])
        XCTAssertGreaterThanOrEqual(started.duration(to: .now), .milliseconds(240))
    }

    /// Return sends a message, so it never goes to the app they just clicked.
    func testAClickBeforeReturnKeepsItOutOfTheOtherApp() async throws {
        try await inserter.insert("hello", into: target)
        system.click(browser)

        await XCTAssertThrowsErrorAsync(
            try await inserter.pressReturn(into: target),
            expected: TextInsertionError.targetChanged
        )
        XCTAssertEqual(system.receiversOfPosts, [target])
    }

    /// ⌘Tab: Command is held while the paste waits, and the other application
    /// is in front as soon as it comes up.
    func testCommandTabWhileThePasteWaitsKeepsTheWords() async {
        let browser = browser, system = system!
        system.setHeldPlan([.maskCommand, .maskCommand, []])
        system.onHeldModifiers = {
            guard system.heldModifiersCallCount == 3 else { return }
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { system.setFrontmost(browser) }
        }

        await XCTAssertThrowsErrorAsync(
            try await inserter.insert("hello", into: target),
            expected: TextInsertionError.targetChanged
        )
        XCTAssertEqual(system.receiversOfPosts, [])
    }

    func testNothingMovesForAPersonWhoStayed() async throws {
        let marks = try await inserter.insertReportingMarks("hello", into: target)
        XCTAssertNil(marks.lookedAt)
        XCTAssertEqual(log.entries, ["activate", "pasteboard", "post", "restore"])
    }

    /// They went to a third window while the words landed: they stay there.
    func testAPersonWhoMovedOnIsNotPulledBack() async throws {
        system.activatePutsInFront = true
        system.setFrontmost(browser)
        let marks = try await inserter.insertReportingMarks("hello", into: target)
        let notes = TargetApplication(bundleIdentifier: "com.apple.Notes", processIdentifier: 78, localizedName: "Notes")
        system.setFrontmost(notes)

        await inserter.goBack(to: try XCTUnwrap(marks.lookedAt), from: target)
        XCTAssertEqual(system.frontmostApplication(), notes)
    }

    // MARK: - The key is pressed while Ramble writes in another window

    /// The words of the first dictation go to the app it was begun in. Pressed
    /// at that moment, the key begins one for the app the person is in.
    func testAPressWhileTheWordsLandElsewhereIsForTheWindowThePersonIsIn() async throws {
        system.activatePutsInFront = true
        system.setFrontmost(browser)
        let place = PlaceOfAPress(system: system, visit: visit)
        system.onPost = { place.press() }

        let marks = try await inserter.insertReportingMarks("hello", into: target)
        place.press()
        try await inserter.pressReturn(into: target)
        place.press()
        await inserter.goBack(to: try XCTUnwrap(marks.lookedAt), from: target)
        place.press()

        XCTAssertEqual(place.found, [browser, browser, browser, browser, browser])
    }

    /// Two windows of one app: which app is in front says nothing here, only
    /// the place the person was in.
    func testAPressWhileTheWordsLandInAnotherWindowOfTheSameAppIsForTheirs() async throws {
        let keyboard = Keyboard(at: 1)
        var first = target
        first.hasOriginalFocus = { keyboard.at == 1 }
        first.raiseWindow = { keyboard.at = 1 }
        var second = target
        second.hasOriginalFocus = { keyboard.at == 2 }
        second.raiseWindow = { keyboard.at = 2 }
        keyboard.at = 2
        system.setFrontmost(second)
        let place = PlaceOfAPress(system: system, visit: visit)
        system.onPost = {
            XCTAssertEqual(keyboard.at, 1)
            place.press()
        }

        try await inserter.insert("hello", into: first)

        XCTAssertEqual(keyboard.at, 2, "they have their window back")
        let isTheirs = await place.found.first?.hasOriginalFocus?()
        XCTAssertEqual(isTheirs, true)
    }

    /// macOS says a moment late which application came to the front. Whoever
    /// presses the key in that moment means the new one.
    func testAPressRightAfterAChangeOfApplicationIsForTheNewOne() throws {
        let clock = SteppedClock()
        let front = ActiveApplicationSnapshot(visit: visit, now: { clock.now })
        front.cameToTheFront(target)
        let early = try XCTUnwrap(front.current())
        XCTAssertEqual(early, target)
        XCTAssertNil(early.reportedLate?())

        clock.advance(by: .milliseconds(60))
        front.cameToTheFront(browser)
        XCTAssertEqual(early.reportedLate?(), browser)
        let next = try XCTUnwrap(front.current())
        XCTAssertEqual(next, browser)

        clock.advance(by: ActiveApplicationSnapshot.reportedLate)
        front.cameToTheFront(target)
        XCTAssertNil(next.reportedLate?(), "they spoke there first and then went on")
        XCTAssertEqual(early.reportedLate?(), browser)
    }

    /// The first words are written right after the press: neither the window
    /// Ramble brings forward for them nor the way back moves the second ones.
    func testAWindowRambleBringsForwardCorrectsNoPress() throws {
        let clock = SteppedClock()
        let front = ActiveApplicationSnapshot(visit: visit, now: { clock.now })
        front.cameToTheFront(browser)
        let press = try XCTUnwrap(front.current())
        visit.stepBegan()
        visit.begin(in: target, from: browser)
        front.cameToTheFront(target)
        XCTAssertNil(press.reportedLate?())
        front.cameToTheFront(browser)
        XCTAssertNil(press.reportedLate?())
        visit.stepEnded()
    }

    /// Nobody was elsewhere: the app in front is the answer.
    func testAPressWhileThePersonStaysIsForTheAppInFront() async throws {
        let place = PlaceOfAPress(system: system, visit: visit)
        system.onPost = { place.press() }
        try await inserter.insert("hello", into: target)
        XCTAssertEqual(place.found, [target])
        XCTAssertNil(visit.placeOfThePerson(whileInFront: target))
    }

    /// The visit is over with the first other app that comes forward: whoever
    /// goes to the first window by themselves then dictates there.
    func testAVisitEndsWhenAnotherAppComesForward() {
        let notes = TargetApplication(bundleIdentifier: "com.apple.Notes", processIdentifier: 78, localizedName: "Notes")
        for next in [browser, notes] {
            visit.stepBegan()
            visit.begin(in: target, from: browser)
            // The person's own way to the browser, reported late.
            visit.cameToTheFront(browser)
            visit.cameToTheFront(target)
            XCTAssertEqual(visit.placeOfThePerson(whileInFront: target), browser)
            XCTAssertNil(visit.placeOfThePerson(whileInFront: notes), "a third app is where the person is")
            visit.cameToTheFront(next)
            XCTAssertNil(visit.placeOfThePerson(whileInFront: target))
            visit.stepEnded()
        }
    }

    /// A dictation that is given up brings nobody back: the person stays in the
    /// window in front, and a moment later their words belong there.
    func testAVisitThatWasGivenUpIsForgotten() {
        let clock = SteppedClock()
        let visit = WritingVisit(now: { clock.now })
        visit.stepBegan()
        visit.begin(in: target, from: browser)
        clock.advance(by: .seconds(4))
        XCTAssertEqual(visit.placeOfThePerson(whileInFront: target), browser, "it is still writing")
        visit.stepEnded()
        XCTAssertEqual(visit.placeOfThePerson(whileInFront: target), browser, "the way back begins now")
        clock.advance(by: WritingVisit.grace)
        XCTAssertNil(visit.placeOfThePerson(whileInFront: target))
    }

    /// The system kept the other app in front: not a letter goes there.
    func testWordsWaitWhenTheAppDoesNotComeForward() async {
        system.setFrontmost(browser)
        await XCTAssertThrowsErrorAsync(
            try await inserter.insert("hello", into: target), expected: TextInsertionError.targetChanged
        )
        XCTAssertTrue(pasteboard.writtenTexts.isEmpty)
        XCTAssertTrue(system.postedKeys.isEmpty)
    }

    /// Another window of the same app: the one they began in comes forward, and
    /// its field with it.
    func testTheWindowOfTheSameAppComesForward() async throws {
        let keyboard = Keyboard(at: 1)
        let take = target.guardingFocus(raise: { window in keyboard.at = window - 100 }) {
            FocusReading.place(field: keyboard.at, window: keyboard.at + 100)
        }
        let began = await take.hasOriginalFocus?()
        XCTAssertEqual(began, true)
        keyboard.at = 2

        let marks = try await inserter.insertReportingMarks("hello", into: take)
        XCTAssertEqual(keyboard.at, 1)
        XCTAssertEqual(marks.lookedAt, target)
        XCTAssertEqual(system.postedKeys.count, 1)
    }

    /// Another tab of the same window, or one that was closed: the window has
    /// come forward without its field, and the words wait.
    func testWordsWaitWhenTheWindowShowsAnotherTabAndThePersonGetsTheirsBack() async {
        system.activatePutsInFront = true
        system.setFrontmost(browser)
        let keyboard = Keyboard(at: 1)
        let take = target.guardingFocus(raise: { _ in }) { FocusReading.place(field: keyboard.at, window: 9) }
        _ = await take.hasOriginalFocus?()
        keyboard.at = 2

        await XCTAssertThrowsErrorAsync(
            try await inserter.insert("hello", into: take), expected: TextInsertionError.targetChanged
        )
        XCTAssertTrue(pasteboard.writtenTexts.isEmpty)
        XCTAssertTrue(system.postedKeys.isEmpty)
        XCTAssertEqual(system.frontmostApplication(), browser)
    }

    func testTerminalPermissionRevokedAfterPasteStopsOnlyTheReturn() async throws {
        let terminal = TargetApplication(bundleIdentifier: "com.apple.Terminal",
                                         processIdentifier: 303, localizedName: "Terminal")
        system.setFrontmost(terminal)
        inserter.currentSendItPolicy = { SendItTargetPolicy() }
        try await inserter.insert("echo hello", into: terminal)
        inserter.currentSendItPolicy = { SendItTargetPolicy(allowAllTerminals: false) }
        try await inserter.pressReturn(into: terminal)
        XCTAssertEqual(system.postedKeys.map(\.keyCode), [CGKeyCode(kVK_ANSI_V)])

        // A separate app permission still works, even without the broad switch.
        system.setFrontmost(target)
        inserter.currentSendItPolicy = {
            SendItTargetPolicy(enabledBundleIdentifiers: ["com.apple.TextEdit"], allowAllTerminals: false)
        }
        try await inserter.pressReturn(into: target)
        XCTAssertEqual(system.postedKeys.map(\.keyCode), [CGKeyCode(kVK_ANSI_V), CGKeyCode(kVK_Return)])
    }

    /// "Send it." presses Return where the paste went: both keys take the same
    /// route, so a panel over a terminal never gets the text while the terminal
    /// runs whatever was on its command line.
    func testReturnFollowsThePaste() async throws {
        try await inserter.insert("hello", into: target)
        try await inserter.pressReturn(into: target)

        XCTAssertEqual(
            system.postedKeys.map(\.keyCode),
            [CGKeyCode(kVK_ANSI_V), CGKeyCode(kVK_Return)]
        )
    }

    /// Return is irreversible. If the dictation's application is no longer in
    /// front, it is not pressed at all.
    func testReusedProcessIDCannotReceivePasteOrReturn() async {
        let replacement = TargetApplication(
            bundleIdentifier: "test.other", processIdentifier: target.processIdentifier, localizedName: "Other"
        )
        system.onHeldModifiers = { [system] in system?.setFrontmost(replacement) }
        await XCTAssertThrowsErrorAsync(
            try await inserter.insert("First", into: target), expected: TextInsertionError.targetChanged
        )
        await XCTAssertThrowsErrorAsync(
            try await inserter.pressReturn(into: target), expected: TextInsertionError.targetChanged
        )
        XCTAssertTrue(system.postedKeys.isEmpty)
    }

    func testReturnIsNotPressedOnceTheTargetIsNoLongerInFront() async {
        system.setFrontmost(
            TargetApplication(
                bundleIdentifier: "com.apple.Terminal",
                processIdentifier: 999,
                localizedName: "Terminal"
            )
        )

        await XCTAssertThrowsErrorAsync(
            try await inserter.pressReturn(into: target),
            expected: TextInsertionError.targetChanged
        )
        XCTAssertEqual(system.postedKeys.count, 0)
    }

    /// Return follows the paste, and the paste is sent while typing is
    /// protected, so Return is too.
    func testReturnIsPressedWhileTypingIsProtected() async throws {
        system.setSecureInput(true)

        try await inserter.pressReturn()

        XCTAssertEqual(system.postedKeys.count, 1)
    }

    func testScenario018() async {
        system.setTrusted(false)

        await XCTAssertThrowsErrorAsync(
            try await inserter.pressReturn(),
            expected: TextInsertionError.accessibilityPermissionDenied
        )
    }

    func testScenario019() async throws {
        let marks = try await inserter.insertReportingMarks("hello", into: target)

        let pasted = try XCTUnwrap(marks.pasteDispatchedAt)
        let read = try XCTUnwrap(marks.firstReadAt)
        let restored = try XCTUnwrap(marks.clipboardRestoredAt)
        XCTAssertLessThanOrEqual(pasted, read)
        XCTAssertLessThanOrEqual(read, restored)
        XCTAssertEqual(log.entries, ["activate", "pasteboard", "post", "restore"])
    }

    /// Two dictations one after another, as fast as a person can manage.
    ///
    /// What a person copied before dictation must survive both: this is their
    /// clipboard, and the application borrowed it for a moment.
    ///
    /// A real board here, and not a fake one: the whole point is in the ownership counter,
    /// and it belongs to the system, not to us.
    func testScenario020() async throws {
        let board = RealBoard(holding: "what the person copied")
        defer { board.release() }
        let reader = BoardReader(board: board.name)
        system.onPost = { reader.read(after: .milliseconds(5)) }

        let inserter = board.inserter(system: system)
        try await inserter.insert("DICTATION ONE", into: target)
        try await inserter.insert("DICTATION TWO", into: target)

        let texts = await reader.texts(count: 2)
        XCTAssertEqual(texts, ["DICTATION ONE", "DICTATION TWO"])
        XCTAssertEqual(board.contents, "what the person copied")
    }

    // MARK: - Read receipt

    /// The target reads the paste within milliseconds; the person's clipboard
    /// comes back a moment later instead of a fixed second.
    func testRestoresSoonAfterTheTargetReadsThePaste() async throws {
        let board = RealBoard(holding: "what the person copied")
        defer { board.release() }
        let reader = BoardReader(board: board.name)
        system.onPost = { reader.read(after: .milliseconds(20)) }

        let marks = try await board.inserter(
            system: system,
            readQuiet: TextInserter.readQuiet,
            readFloor: TextInserter.readFloor
        ).insertReportingMarks("DICTATED", into: target)

        XCTAssertEqual(reader.texts, ["DICTATED"])
        XCTAssertEqual(board.contents, "what the person copied")
        let pasted = try XCTUnwrap(marks.pasteDispatchedAt)
        let read = try XCTUnwrap(marks.firstReadAt)
        let restored = try XCTUnwrap(marks.clipboardRestoredAt)
        XCTAssertGreaterThanOrEqual(read.duration(to: restored), TextInserter.readQuiet)
        XCTAssertGreaterThanOrEqual(pasted.duration(to: restored), TextInserter.readFloor)
        // Loose on purpose: shared CI runners are slow. The harness measures the
        // real numbers; this only has to tell "soon" from the old fixed second.
        XCTAssertLessThan(pasted.duration(to: restored), .milliseconds(900))
    }

    /// A slow application that reads well after a second still pastes the
    /// dictation, not whatever the person had copied (VoiceInk #722).
    func testASlowTargetStillGetsTheDictationNotThePersonsClipboard() async throws {
        let board = RealBoard(holding: "what the person copied")
        defer { board.release() }
        let reader = BoardReader(board: board.name)
        system.onPost = { reader.read(after: .milliseconds(1500)) }

        try await board.inserter(system: system, readLimit: .seconds(3))
            .insert("DICTATED", into: target)

        let texts = await reader.texts(count: 1)
        XCTAssertEqual(texts, ["DICTATED"])
        XCTAssertEqual(board.contents, "what the person copied")
    }

    /// ⌘V went out and nothing ever read the clipboard: nothing was pasted.
    /// The person hears it, gets their clipboard back, and the dictation does
    /// not linger anywhere.
    func testAPasteNobodyReadsIsReportedAsNotLanded() async throws {
        let board = RealBoard(holding: "what the person copied")
        defer { board.release() }

        await XCTAssertThrowsErrorAsync(
            try await board.inserter(system: system, readLimit: .milliseconds(150))
                .insert("DICTATED", into: target),
            expected: .pasteNotRead
        )

        XCTAssertEqual(board.contents, "what the person copied")
        XCTAssertNotEqual(
            BoardReader(board: board.name).readNowReturning(),
            "DICTATED",
            "an unread dictation must not linger for a later reader"
        )
    }

    /// The person presses the dictation key while an unread paste waits:
    /// nothing has appeared, so they are trying again. The wait ends then,
    /// not at the limit, and the paste nobody read is reported with the
    /// person's clipboard back.
    func testAPressEndsTheWaitForAPasteNobodyReads() async throws {
        let board = RealBoard(holding: "what the person copied")
        defer { board.release() }
        let inserter = board.inserter(
            system: system,
            readFloor: .milliseconds(100),
            readLimit: .seconds(3)
        )
        system.onPost = {
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { inserter.endTheReadWait() }
        }

        let started = ContinuousClock.now
        await XCTAssertThrowsErrorAsync(
            try await inserter.insert("DICTATED", into: target),
            expected: .pasteNotRead
        )

        XCTAssertLessThan(started.duration(to: .now), .seconds(1), "the press ended the wait, not the limit")
        XCTAssertEqual(board.contents, "what the person copied")
    }

    /// Regression guard: a press just before ⌘V does not cut short a paste
    /// that is about to land. The target still has the floor to read it.
    func testAPressBeforeThePasteLeavesTheTargetTimeToRead() async throws {
        let board = RealBoard(holding: "what the person copied")
        defer { board.release() }
        let reader = BoardReader(board: board.name)
        let inserter = board.inserter(
            system: system,
            readQuiet: TextInserter.readQuiet,
            readFloor: .milliseconds(300),
            readLimit: .seconds(3)
        )
        system.onHeldModifiers = { inserter.endTheReadWait() }
        system.onPost = { reader.read(after: .milliseconds(20)) }

        try await inserter.insert("DICTATED", into: target)

        XCTAssertEqual(reader.texts, ["DICTATED"])
        XCTAssertEqual(board.contents, "what the person copied")
    }

    /// A read that lands after the last look but before the restore closes
    /// the transaction still counts: the words landed, and calling them lost
    /// would make the person insert them a second time from the menu.
    func testAReadJustBeforeTheRestoreStillCountsAsLanded() async throws {
        pasteboard.setReadMode(.duringRestore)
        let inserter = TextInserter(
            system: system,
            pasteboard: pasteboard,
            readQuiet: .zero,
            readFloor: .zero,
            readLimit: .milliseconds(50),
            operationLane: TextInsertionLane()
        )

        let marks = try await inserter.insertReportingMarks("hello", into: target)

        XCTAssertNotNil(marks.firstReadAt)
        XCTAssertEqual(log.entries, ["activate", "pasteboard", "post", "restore"])
    }

    /// Something that ignores the markers reads the board before the target
    /// does. The receipt is spent, but that is no reason to raise a false
    /// alarm or to snatch the text away from the target a moment later.
    func testAnEarlyReaderDoesNotCutTheTargetsPasteShort() async throws {
        let board = RealBoard(holding: "what the person copied")
        defer { board.release() }
        let watcher = BoardReader(board: board.name)
        let pastingApp = BoardReader(board: board.name)
        system.onHeldModifiers = { watcher.readNow() }
        system.onPost = { pastingApp.read(after: .milliseconds(100)) }
        // A floor far above the target's read keeps this about the rule, not
        // about how fast a shared CI runner serves the main queue.
        let floor = Duration.milliseconds(600)
        let limit = Duration.seconds(2)

        let marks = try await board.inserter(
            system: system,
            readQuiet: TextInserter.readQuiet,
            readFloor: floor,
            readLimit: limit
        ).insertReportingMarks("DICTATED", into: target)

        XCTAssertEqual(watcher.texts, ["DICTATED"])
        XCTAssertEqual(pastingApp.texts, ["DICTATED"], "the target still pastes the dictation")
        let pasted = try XCTUnwrap(marks.pasteDispatchedAt)
        let read = try XCTUnwrap(marks.firstReadAt)
        let restored = try XCTUnwrap(marks.clipboardRestoredAt)
        XCTAssertLessThan(read, pasted)
        XCTAssertGreaterThanOrEqual(pasted.duration(to: restored), floor)
        XCTAssertLessThan(pasted.duration(to: restored), limit, "an early read does not hold the text to the limit")
        XCTAssertEqual(board.contents, "what the person copied")
    }

    /// Another application copies while the paste waits for the modifiers, and
    /// ⌘V would put that copy into the person's field. The dictation goes on
    /// the board once more, and the copy comes back after it.
    func testACopyFromAnotherAppBeforeThePasteIsNotPasted() async throws {
        let board = RealBoard(holding: "what the person copied")
        defer { board.release() }
        let watcher = BoardReader(board: board.name)
        let pastingApp = BoardReader(board: board.name)
        let system = system!
        system.onHeldModifiers = {
            guard system.heldModifiersCallCount == 1 else { return }
            watcher.readNow()
            board.copy("other message")
        }
        system.onPost = { pastingApp.read(after: .milliseconds(20)) }

        try await board.inserter(system: system).insert("DICTATED", into: target)

        XCTAssertEqual(watcher.texts, ["DICTATED"])
        let texts = await pastingApp.texts(count: 1)
        XCTAssertEqual(texts, ["DICTATED"])
        XCTAssertEqual(system.postedKeys.count, 1)
        XCTAssertEqual(board.contents, "other message")
    }

    /// It copies again over the second try: no key at all. The words wait for
    /// the person, and what was copied stays where it is.
    func testNoKeyIsSentWhileAnotherAppKeepsCopying() async {
        let board = RealBoard(holding: "what the person copied")
        defer { board.release() }
        let watcher = BoardReader(board: board.name)
        system.onHeldModifiers = {
            watcher.readNow()
            board.copy("other message")
        }

        await XCTAssertThrowsErrorAsync(
            try await board.inserter(system: system).insert("DICTATED", into: target),
            expected: .clipboardWriteFailed
        )

        XCTAssertEqual(watcher.texts, ["DICTATED", "DICTATED"], "the words were tried twice")
        XCTAssertEqual(system.postedKeys.count, 0)
        XCTAssertEqual(board.contents, "other message")
    }

    /// The application serves the read from its main thread. Whatever runs
    /// after the insertion on the main actor (edit learning reads the focused
    /// field) must not start before the target has its text.
    func testInsertReturnsOnlyAfterTheTargetHasRead() async throws {
        let board = RealBoard(holding: "what the person copied")
        defer { board.release() }
        let reader = BoardReader(board: board.name)
        system.onPost = { reader.read(after: .milliseconds(40)) }

        let marks = try await board.inserter(system: system)
            .insertReportingMarks("DICTATED", into: target)
        let returned = ContinuousClock.now

        let read = try XCTUnwrap(marks.firstReadAt, "insert returned before the target read")
        XCTAssertLessThanOrEqual(read, returned)
        let texts = await reader.texts(count: 1)
        XCTAssertEqual(texts, ["DICTATED"])
    }

    /// The real route: another process pastes the way TextEdit does, through
    /// NSTextView.readSelection. Its read is served from this process's main
    /// thread, which an in-process read never exercises.
    func testAnotherProcessPastingThroughATextViewIsTheReceipt() async throws {
        let board = RealBoard(holding: "what the person copied")
        defer { board.release() }
        let otherApp = OtherProcessPaste(board: board.name)
        system.onPost = { otherApp.paste() }

        let marks = try await board.inserter(
            system: system,
            readQuiet: TextInserter.readQuiet,
            readFloor: TextInserter.readFloor,
            readLimit: .seconds(10)
        ).insertReportingMarks("DICTATED", into: target)

        XCTAssertEqual(otherApp.pasted(), "DICTATED")
        let read = try XCTUnwrap(marks.firstReadAt)
        let restored = try XCTUnwrap(marks.clipboardRestoredAt)
        XCTAssertGreaterThanOrEqual(read.duration(to: restored), TextInserter.readQuiet)
        XCTAssertEqual(board.contents, "what the person copied")
    }

    /// A save panel or alert of ours holds the main thread in the modal panel
    /// mode, a menu or a drag in the event tracking mode, while the person
    /// dictates into another application. The app has an NSApplication, which
    /// makes both of them common modes, so the target's read is served at
    /// once there too. (This bundle has no host app: without the line below,
    /// neither mode serves the read and the target waits for the panel.)
    func testAModalPanelOrMenuOfOursDoesNotHoldUpTheTargetsRead() async throws {
        await MainActor.run { _ = NSApplication.shared }
        for mode in [RunLoop.Mode.modalPanel, .eventTracking] {
            let board = RealBoard(holding: "what the person copied")
            defer { board.release() }
            let otherApp = OtherProcessPaste(board: board.name)
            let spin = MainThreadSpin(mode)
            system.onPost = {
                spin.start()
                otherApp.paste()
            }

            let inserter = board.inserter(
                system: system,
                readQuiet: TextInserter.readQuiet,
                readFloor: TextInserter.readFloor,
                readLimit: .seconds(10)
            )
            // The spin outlasts the read limit and ends only after the insert
            // returns, so a read that lands was served inside the mode.
            let marks: InsertionMarks
            do {
                marks = try await inserter.insertReportingMarks("DICTATED", into: target)
            } catch {
                await spin.stop()
                throw error
            }
            await spin.stop()

            XCTAssertEqual(otherApp.pasted(), "DICTATED", mode.rawValue)
            XCTAssertNotNil(marks.firstReadAt, mode.rawValue)
            XCTAssertEqual(board.contents, "what the person copied")
        }
    }

    /// Our main thread is busy past the read limit, so the target's read
    /// waits for it. Putting the person's clipboard back in the meantime would
    /// hand that read the person's clipboard: pasted where the dictation
    /// belongs, while we say nothing was. The read is served once the thread
    /// is free, within its turn, and the dictation lands.
    func testATargetWaitingForOurBusyMainThreadGetsTheDictation() async throws {
        await MainActor.run { _ = NSApplication.shared }
        let board = RealBoard(holding: "what the person copied")
        defer { board.release() }
        let otherApp = OtherProcessPaste(board: board.name)
        system.onPost = {
            DispatchQueue.main.async { Thread.sleep(forTimeInterval: 1.6) }
            otherApp.paste()
        }

        var outcome = "landed"
        do {
            _ = try await board.inserter(
                system: system,
                readQuiet: TextInserter.readQuiet,
                readFloor: TextInserter.readFloor,
                readLimit: .seconds(1)
            ).insertReportingMarks("DICTATED", into: target)
        } catch {
            outcome = "\(error)"
        }
        let pasted = otherApp.pasted()

        XCTAssertEqual(outcome, "landed")
        XCTAssertEqual(pasted, "DICTATED", "what the target pasted")
        XCTAssertEqual(board.contents, "what the person copied")
    }

    /// Our main thread stays busy long after the limit, and nobody reads.
    /// Waiting the stall out would outlive the clipboard snapshot and the
    /// controller's deadline: the person's clipboard would be deleted, with
    /// nobody left to say so. The main thread gets its turn limit; then the
    /// clipboard comes back whole and the paste counts as not read.
    func testAPasteNobodyReadsWhileOurMainThreadStaysBusyGivesTheClipboardBack() async throws {
        await MainActor.run { _ = NSApplication.shared }
        let board = RealBoard(holding: "what the person copied")
        defer { board.release() }
        let freed = expectation(description: "our main thread is free again")
        system.onPost = {
            DispatchQueue.main.async {
                Thread.sleep(forTimeInterval: 3)
                freed.fulfill()
            }
        }
        let inserter = TextInserter(
            system: system,
            pasteboard: HostOnlyPasteboard(name: board.name, snapshotLifetime: 2),
            readQuiet: TextInserter.readQuiet,
            readFloor: TextInserter.readFloor,
            readLimit: .milliseconds(300),
            operationLane: TextInsertionLane()
        )

        let started = ContinuousClock.now
        var outcome = "landed"
        do {
            try await inserter.insert("DICTATED", into: target)
        } catch {
            outcome = "\(error)"
        }
        let waited = started.duration(to: .now)
        await fulfillment(of: [freed], timeout: 10)

        XCTAssertEqual(outcome, "pasteNotRead")
        XCTAssertLessThan(waited, .milliseconds(300) + TextInserter.mainThreadTurnLimit + .milliseconds(400))
        XCTAssertEqual(board.contents, "what the person copied")
    }

    /// A panel or menu of ours runs its own loop on the main thread, and
    /// nobody reads the paste. The main thread still serves reads there, so
    /// the wait ends at the limit with the person's clipboard back; it does
    /// not sit out the panel.
    func testAPasteNobodyReadsWhileAPanelOfOursIsOpenEndsAtTheLimit() async throws {
        await MainActor.run { _ = NSApplication.shared }
        for mode in [RunLoop.Mode.modalPanel, .eventTracking] {
            let board = RealBoard(holding: "what the person copied")
            defer { board.release() }
            let spin = MainThreadSpin(mode)
            system.onPost = { spin.start() }

            let started = ContinuousClock.now
            var outcome = "landed"
            do {
                try await board.inserter(
                    system: system,
                    readQuiet: TextInserter.readQuiet,
                    readLimit: .milliseconds(300)
                ).insert("DICTATED", into: target)
            } catch {
                outcome = "\(error)"
            }
            let waited = started.duration(to: .now)
            await spin.stop()

            XCTAssertEqual(outcome, "pasteNotRead", mode.rawValue)
            XCTAssertLessThan(waited, .seconds(2), mode.rawValue)
            XCTAssertEqual(board.contents, "what the person copied", mode.rawValue)
        }
    }

    /// The controller's deadline cancels the insertion while it waits for the
    /// read. The person gets their clipboard back, the dictation never stays
    /// on the board, the lane is free, and the cancellation is not dressed up
    /// as a paste that landed.
    func testCancellingWhileWaitingForTheReadPutsTheClipboardBack() async throws {
        let board = RealBoard(holding: "what the person copied")
        defer { board.release() }
        let lane = TextInsertionLane()
        let inserter = board.inserter(system: system, readLimit: .seconds(5), operationLane: lane)
        let target = target
        let system = try XCTUnwrap(system)
        let task = Task { try await inserter.insert("DICTATED", into: target) }
        let posted = ContinuousClock.now + .seconds(60)
        while system.postedKeys.isEmpty, ContinuousClock.now < posted {
            try await Task.sleep(for: .milliseconds(1))
        }
        XCTAssertEqual(system.postedKeys.count, 1)

        task.cancel()
        do {
            try await task.value
            XCTFail("an unread paste that was cancelled is not a success")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }

        XCTAssertEqual(board.contents, "what the person copied")
        XCTAssertTrue(lane.tryAcquire(), "the lane is free again")
        lane.release()
    }

    /// A controller deadline can stop waiting while the actual WindowServer
    /// call is still blocked. A later dictation must not replace the clipboard
    /// underneath that old Cmd+V; it fails fast until the real call returns.
    func testTimedOutPasteOwnsTheProcessLaneUntilItsSystemPostReturns() async throws {
        let originalTarget = target
        let delayedSystem = DelayedPostInputSystem(frontmost: originalTarget)
        let pasteboard = FakePasteboard(log: CallLog())
        let lane = TextInsertionLane()
        let inserter = TextInserter(
            system: delayedSystem,
            pasteboard: pasteboard,
            readQuiet: .zero,
            readFloor: .zero,
            readLimit: .seconds(1),
            operationLane: lane
        )
        let first = Task {
            try await inserter.insert("FIRST", into: originalTarget)
        }

        XCTAssertEqual(delayedSystem.postEntered.wait(timeout: .now() + 1), .success)
        first.cancel()

        await XCTAssertThrowsErrorAsync(
            try await inserter.insert("SECOND", into: originalTarget),
            expected: .insertionInProgress
        )
        XCTAssertEqual(pasteboard.writtenTexts, ["FIRST"])

        delayedSystem.allowPost.signal()
        try await first.value

        delayedSystem.allowPost.signal()
        try await inserter.insert("THIRD", into: originalTarget)
        XCTAssertEqual(pasteboard.writtenTexts, ["FIRST", "THIRD"])
    }

    /// Restoring the person's clipboard is one destructive transaction: check
    /// ownership, clear our dictated item, then rewrite the snapshot. A second
    /// dictation must not enter after that clear and race its Cmd+V against the
    /// rewrite.
    func testRestoreOwnsTheProcessLaneAcrossClearAndRewrite() async throws {
        let gatedPasteboard = ClearThenRewriteGatedPasteboard(original: "ORIGINAL")
        let lane = TextInsertionLane()
        let inserter = TextInserter(
            system: system,
            pasteboard: gatedPasteboard,
            readQuiet: .zero,
            readFloor: .zero,
            readLimit: .seconds(1),
            operationLane: lane
        )
        let target = target

        let first = Task { try await inserter.insert("FIRST", into: target) }
        let clearDeadline = ContinuousClock.now + .seconds(60)
        while !gatedPasteboard.hasClearedRestore, ContinuousClock.now < clearDeadline {
            try await Task.sleep(for: .milliseconds(1))
        }
        XCTAssertTrue(
            gatedPasteboard.hasClearedRestore,
            "the test must pause inside restore after its destructive clear"
        )
        defer { gatedPasteboard.allowRestoreRewrite.signal() }

        for attempt in 0..<32 {
            await XCTAssertThrowsErrorAsync(
                try await inserter.insert("SECOND-\(attempt)", into: target),
                expected: .insertionInProgress
            )
        }
        XCTAssertEqual(gatedPasteboard.writtenTexts, ["FIRST"])
        XCTAssertEqual(system.postedKeys.count, 1, "later attempts must never dispatch Cmd+V")

        gatedPasteboard.allowRestoreRewrite.signal()
        try await first.value
        XCTAssertTrue(gatedPasteboard.hasFinishedRestore)
        XCTAssertEqual(gatedPasteboard.contents, "ORIGINAL")
    }

    func testDefaultReadLimitDetectsNoTextFieldUnderOneSecond() {
        XCTAssertEqual(TextInserter.readLimit, .milliseconds(700))
        XCTAssertLessThan(TextInserter.insertionDeadline, .seconds(5))
    }
}

/// Models the non-atomic system pasteboard sequence inside
/// `HostOnlyPasteboard.restoreSnapshot`: host-only clear, then snapshot write.
/// The gate makes the otherwise tiny corruption window deterministic.
private final class ClearThenRewriteGatedPasteboard: DictationPasteboard, @unchecked Sendable {
    let allowRestoreRewrite = DispatchSemaphore(value: 0)

    private let lock = NSLock()
    private var storedContents: String
    private var storedWrittenTexts: [String] = []
    private var snapshots: [(transaction: PasteboardTransaction, contents: String)] = []
    private var restoreWasCleared = false
    private var restoreWasFinished = false
    private var readAt: ContinuousClock.Instant?

    init(original: String) {
        storedContents = original
    }

    var contents: String {
        lock.withLock { storedContents }
    }

    var writtenTexts: [String] {
        lock.withLock { storedWrittenTexts }
    }

    var hasClearedRestore: Bool {
        lock.withLock { restoreWasCleared }
    }

    var hasFinishedRestore: Bool {
        lock.withLock { restoreWasFinished }
    }

    func beginHostOnlyWrite(_ text: String) throws -> PasteboardTransaction {
        let transaction = PasteboardTransaction()
        lock.withLock {
            snapshots.append((transaction, storedContents))
            storedContents = text
            storedWrittenTexts.append(text)
        }
        return transaction
    }

    /// The target reads at once.
    func firstRead(of transaction: PasteboardTransaction) -> ContinuousClock.Instant? {
        lock.withLock {
            if readAt == nil { readAt = .now }
            return readAt
        }
    }

    func stillHolds(_ transaction: PasteboardTransaction) -> Bool { true }

    func restore(_ transaction: PasteboardTransaction) throws {
        let snapshot = lock.withLock { () -> String? in
            guard let index = snapshots.firstIndex(where: { $0.transaction == transaction }) else {
                return nil
            }
            let snapshot = snapshots.remove(at: index).contents
            storedContents = ""
            restoreWasCleared = true
            return snapshot
        }
        guard let snapshot else { return }

        allowRestoreRewrite.wait()
        lock.withLock {
            storedContents = snapshot
            restoreWasFinished = true
        }
    }
}

private final class DelayedPostInputSystem: InputSystem, @unchecked Sendable {
    let postEntered = DispatchSemaphore(value: 0)
    let allowPost = DispatchSemaphore(value: 0)

    private let lock = NSLock()
    private var frontmost: TargetApplication?

    init(frontmost: TargetApplication?) {
        self.frontmost = frontmost
    }

    var isSecureInputEnabled: Bool { false }
    var isAccessibilityTrusted: Bool { true }

    func setFrontmost(_ target: TargetApplication?) {
        lock.withLock { frontmost = target }
    }

    func frontmostApplication() -> TargetApplication? {
        lock.withLock { frontmost }
    }

    func heldModifiers() -> CGEventFlags { [] }
    func activate(_ target: TargetApplication) async -> Bool { true }
    func pasteKeyCode() async -> CGKeyCode { CGKeyCode(kVK_ANSI_V) }

    func post(keyCode: CGKeyCode, flags: CGEventFlags) throws {
        postEntered.signal()
        _ = allowPost.wait(timeout: .now() + 2)
    }

    func typedKeys(for text: String) async -> [TypedKey] { [] }
    func type(_ key: TypedKey) async throws {}
}

/// An asynchronous analogue of `XCTAssertThrowsError` with checking a specific error.
func XCTAssertThrowsErrorAsync<T>(
    _ expression: @autoclosure () async throws -> T,
    expected: TextInsertionError,
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    do {
        _ = try await expression()
        XCTFail("an error \(expected) was expected, but there was none", file: file, line: line)
    } catch let error as TextInsertionError {
        XCTAssertEqual(error, expected, file: file, line: line)
    } catch {
        XCTFail("expected \(expected), arrived \(error)", file: file, line: line)
    }
}

/// A real named board holding what the person copied, and the inserter that
/// writes to it. Never the general pasteboard: a test must not touch what the
/// person copied at that moment.
private struct RealBoard {
    let name = "is.waiwai.dictation.tests.\(UUID().uuidString)"

    init(holding contents: String) {
        copy(contents)
    }

    /// What the person, or another application, copies.
    func copy(_ contents: String) {
        let board = NSPasteboard(name: NSPasteboard.Name(name))
        board.prepareForNewContents(with: .currentHostOnly)
        board.setString(contents, forType: .string)
    }

    var contents: String? {
        NSPasteboard(name: NSPasteboard.Name(name)).string(forType: .string)
    }

    func inserter(
        system: any InputSystem,
        readQuiet: Duration = .zero,
        readFloor: Duration = .zero,
        readLimit: Duration = .seconds(2),
        operationLane: TextInsertionLane = TextInsertionLane()
    ) -> TextInserter {
        TextInserter(
            system: system,
            pasteboard: HostOnlyPasteboard(name: name),
            readQuiet: readQuiet,
            readFloor: readFloor,
            readLimit: readLimit,
            operationLane: operationLane
        )
    }

    func release() {
        NSPasteboard(name: NSPasteboard.Name(name)).releaseGlobally()
    }
}

/// Plays the target application: reads the board's text from the main
/// thread, the way AppKit serves a paste.
private final class BoardReader: @unchecked Sendable {
    private let name: String
    private let lock = NSLock()
    private var stored: [String?] = []

    init(board name: String) {
        self.name = name
    }

    var texts: [String?] { lock.withLock { stored } }

    /// The reads so far, once `count` of them have finished on the main
    /// thread (or after a second): the receipt is noted inside the read, the
    /// text a moment after it.
    func texts(count: Int) async -> [String?] {
        for _ in 0..<12_000 where texts.count < count {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return texts
    }

    func read(after delay: Duration) {
        let seconds = Double(delay.components.seconds)
            + Double(delay.components.attoseconds) / 1e18
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { self.readNow() }
    }

    func readNow() {
        let text = readNowReturning()
        lock.withLock { stored.append(text) }
    }

    func readNowReturning() -> String? {
        NSPasteboard(name: NSPasteboard.Name(name)).string(forType: .string)
    }
}

/// Another process that pastes the board through NSTextView.readSelection,
/// TextEdit's own path. It reads a private named board and touches nothing
/// else: no window, no other application, no general pasteboard.
private final class OtherProcessPaste: @unchecked Sendable {
    private let process = Process()
    private let output = Pipe()
    private let exited = DispatchSemaphore(value: 0)

    init(board name: String) {
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-l", "JavaScript", "-e", """
            ObjC.import('AppKit');
            const view = $.NSTextView.alloc.initWithFrame($.NSMakeRect(0, 0, 400, 100));
            view.richText = true;
            view.readSelectionFromPasteboard($.NSPasteboard.pasteboardWithName('\(name)'))
                ? ObjC.unwrap(view.string) : 'nothing';
            """]
        process.standardOutput = output
        // Not waitUntilExit: it waits on the calling thread's run loop, and on
        // a Swift concurrency thread it can miss the exit and block forever.
        process.terminationHandler = { [exited] _ in exited.signal() }
    }

    func paste() {
        try? process.run()
    }

    func pasted() -> String {
        guard exited.wait(timeout: .now() + 10) == .success else { return "still pasting" }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Holds this process's main thread in one run-loop mode, the way a modal
/// panel or an open menu does, until told to stop.
private final class MainThreadSpin: @unchecked Sendable {
    private let mode: String
    private let lock = NSLock()
    private var stopped = false
    private var ended = false

    init(_ mode: RunLoop.Mode) {
        self.mode = mode.rawValue
    }

    func start() {
        DispatchQueue.main.async {
            let mode = RunLoop.Mode(self.mode)
            let limit = Date().addingTimeInterval(12)
            while !self.lock.withLock({ self.stopped }), Date() < limit {
                _ = RunLoop.main.run(mode: mode, before: Date().addingTimeInterval(0.01))
            }
            self.lock.withLock { self.ended = true }
        }
    }

    func stop() async {
        lock.withLock { stopped = true }
        while !lock.withLock({ ended }) {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

private final class ReportCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = 0
    var count: Int { lock.withLock { stored } }
    func record() { lock.withLock { stored += 1 } }
}

/// Windows App and Microsoft Remote Desktop: a posted ⌘V reaches the other
/// computer as a bare "v" (issue 236), so the text is typed there.
final class RemoteDesktopTypingTests: XCTestCase {
    private var log: CallLog!
    private var system: FakeInputSystem!
    private var pasteboard: FakePasteboard!
    private var inserter: TextInserter!

    private let remote = TargetApplication(
        bundleIdentifier: "com.microsoft.rdc.macos",
        processIdentifier: 4242,
        localizedName: "Windows App"
    )
    private let other = TargetApplication(
        bundleIdentifier: "com.apple.TextEdit",
        processIdentifier: 17,
        localizedName: "TextEdit"
    )

    override func setUp() {
        log = CallLog()
        system = FakeInputSystem(log: log)
        pasteboard = FakePasteboard(log: log)
        inserter = TextInserter(system: system, pasteboard: pasteboard, operationLane: TextInsertionLane())
        system.setFrontmost(remote)
    }

    private var typed: String { system.typedKeys.map { $0.text ?? "\n" }.joined() }

    func testTheTextIsTypedAndTheClipboardLeftAlone() async throws {
        let marks = try await inserter.insertReportingMarks("Привет, Anna! 👋", into: remote)

        XCTAssertEqual(typed, "Привет, Anna! 👋")
        XCTAssertEqual(system.postedKeys.count, 0, "no ⌘V, which would type a v")
        XCTAssertEqual(pasteboard.writtenTexts, [])
        XCTAssertNotNil(marks.pasteDispatchedAt)
        XCTAssertNil(marks.firstReadAt, "nothing says that it arrived")
    }

    func testOtherAppsStillGetAPaste() async throws {
        system.setFrontmost(other)

        try await inserter.insert("hello", into: other)

        XCTAssertEqual(system.typedKeys, [])
        XCTAssertEqual(pasteboard.writtenTexts, ["hello"])
    }

    /// The letters follow whatever is in front, so not one goes to the window
    /// the person switched to.
    func testTypingStopsWhenThePersonSwitchesAway() async {
        let system = system!, other = other
        system.onType = { if system.typedKeys.count == 3 { system.setFrontmost(other) } }

        await XCTAssertThrowsErrorAsync(
            try await inserter.insert("hello", into: remote), expected: .targetChanged
        )

        XCTAssertEqual(typed, "hel")
    }

    func testTypingWaitsWhileAShortcutKeyIsHeld() async throws {
        // Free before the first letter, ⌘ held before the second, then free.
        system.setHeldPlan([[], [], .maskCommand, .maskCommand, []])

        try await inserter.insert("ok", into: remote)

        XCTAssertEqual(typed, "ok")
        XCTAssertGreaterThanOrEqual(system.heldModifiersCallCount, 5)
    }

    func testACancelledTextStopsBetweenLetters() async {
        let system = system!, inserter = inserter!, remote = remote
        let task = Task { try await inserter.insert("hello", into: remote) }
        system.onType = { if system.typedKeys.count == 2 { task.cancel() } }

        do {
            try await task.value
            // The hook may be set after a very fast start; then nothing was cancelled.
            XCTAssertEqual(typed, "hello")
        } catch {
            XCTAssertTrue(error is CancellationError)
            XCTAssertEqual(typed, "he")
        }
    }

    func testOnlyATypedTextGetsTimeForItsLength() {
        XCTAssertEqual(inserter.extraTime(for: "hello", into: other), .zero)
        XCTAssertEqual(inserter.extraTime(for: "hello", into: nil), .zero)
        XCTAssertEqual(inserter.extraTime(for: "hello", into: remote), TextInserter.typedLetterLimit * 5)
    }

    func testALineBreakDoesNotSendTheMessage() {
        let line = TypedKey(keyCode: CGKeyCode(kVK_Return), shift: true, text: nil)

        XCTAssertEqual(
            TypedKey.keys(for: "a\r\nb\n", places: [:]),
            [TypedKey(keyCode: 0, shift: false, text: "a"), line, TypedKey(keyCode: 0, shift: false, text: "b"), line]
        )
    }

    /// A client that sends key positions gets the right ones, Shift included.
    func testLettersSitOnTheKeysOfTheLayoutInUse() throws {
        let abc = try XCTUnwrap(PasteKeyTests.layoutData("com.apple.keylayout.ABC"))
        XCTAssertEqual(
            TypedKey.keys(for: "aA1! ж", places: TypedKey.places(in: abc)),
            [
                TypedKey(keyCode: CGKeyCode(kVK_ANSI_A), shift: false, text: "a"),
                TypedKey(keyCode: CGKeyCode(kVK_ANSI_A), shift: true, text: "A"),
                TypedKey(keyCode: CGKeyCode(kVK_ANSI_1), shift: false, text: "1"),
                TypedKey(keyCode: CGKeyCode(kVK_ANSI_1), shift: true, text: "!"),
                TypedKey(keyCode: CGKeyCode(kVK_Space), shift: false, text: " "),
                TypedKey(keyCode: 0, shift: false, text: "ж"),
            ]
        )

        guard let russian = PasteKeyTests.layoutData("com.apple.keylayout.Russian") else {
            throw XCTSkip("no Russian layout on this Mac")
        }
        XCTAssertEqual(
            TypedKey.keys(for: "жЖ", places: TypedKey.places(in: russian)),
            [
                TypedKey(keyCode: CGKeyCode(kVK_ANSI_Semicolon), shift: false, text: "ж"),
                TypedKey(keyCode: CGKeyCode(kVK_ANSI_Semicolon), shift: true, text: "Ж"),
            ]
        )
    }
}

/// The key that types "v" with ⌘ held, read from the real layouts installed
/// with macOS. Nothing is switched: the layouts are only looked up.
final class PasteKeyTests: XCTestCase {
    func testThePasteKeyIsTheKeyThatTypesVOnRealLayouts() throws {
        let expected: [String: CGKeyCode] = [
            "com.apple.keylayout.ABC": 9,
            "com.apple.keylayout.Russian": 9,
            "com.apple.keylayout.DVORAK-QWERTYCMD": 9,
            "com.apple.keylayout.Dvorak": 47,
            "com.apple.keylayout.Dvorak-Right": 43,
            "com.apple.keylayout.Turkish": 8,
            "com.apple.keylayout.Turkish-Standard": 8,
        ]
        var missing: [String] = []
        for (identifier, keyCode) in expected.sorted(by: { $0.key < $1.key }) {
            guard let layout = Self.layoutData(identifier) else {
                missing.append(identifier)
                continue
            }
            XCTAssertEqual(
                PasteKey.keyCode(translating: PasteKey.characters(in: layout)),
                keyCode,
                identifier
            )
        }
        if !missing.isEmpty {
            throw XCTSkip("not installed on this Mac: \(missing.joined(separator: ", "))")
        }
    }

    /// On a German keyboard Z and Y have changed places.
    func testTheUndoKeyIsTheKeyThatTypesZ() {
        let german = PasteKey.keyCode(for: "z", ansi: CGKeyCode(kVK_ANSI_Z)) { $0 == 16 ? "z" : $0 == 6 ? "y" : "x" }
        XCTAssertEqual(german, 16)
        XCTAssertEqual(PasteKey.keyCode(for: "z", ansi: CGKeyCode(kVK_ANSI_Z)) { _ in "ж" }, CGKeyCode(kVK_ANSI_Z))
    }

    func testTheANSIVKeyWinsWhenItTypesV() {
        let keyCode = PasteKey.keyCode { $0 == 9 || $0 == 3 ? "v" : "x" }

        XCTAssertEqual(keyCode, 9)
    }

    func testALayoutWithNoVFallsBackToTheANSIVKey() {
        XCTAssertEqual(PasteKey.keyCode { _ in "ж" }, CGKeyCode(kVK_ANSI_V))
    }

    static func layoutData(_ identifier: String) -> CFData? {
        let filter = [kTISPropertyInputSourceID as String: identifier] as CFDictionary
        guard let sources = TISCreateInputSourceList(filter, true)?.takeRetainedValue()
            as? [TISInputSource],
            let source = sources.first,
            let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        return Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue()
    }
}

/// A restore that fails after the paste landed must still reach the person.
///
/// The words are in the target, so the insertion succeeded; what failed is
/// putting the person's own clipboard back. Thrown, it would read as "not
/// inserted"; swallowed, the person would silently lose what they had copied.
final class LandedPasteRestoreFailureTests: XCTestCase {
    private let target = TargetApplication(
        bundleIdentifier: "com.apple.TextEdit",
        processIdentifier: 4242,
        localizedName: "TextEdit"
    )

    func testScenario021() async throws {
        let log = CallLog()
        let system = FakeInputSystem(log: log)
        let pasteboard = FakePasteboard(log: log)
        system.setFrontmost(target)
        pasteboard.setRestoreError(.clipboardRestoreFailed)

        let reports = ReportCounter()
        let reporter = ClipboardRestoreReporter()
        reporter.onFailure { reports.record() }
        let inserter = TextInserter(
            system: system,
            pasteboard: pasteboard,
            readQuiet: .milliseconds(20),
            readFloor: .zero,
            readLimit: .seconds(1),
            restoreReporter: reporter,
            operationLane: TextInsertionLane()
        )

        let marks = try await inserter.insertReportingMarks("\u{043F}\u{0440}\u{0438}\u{0432}\u{0435}\u{0442}", into: target)

        XCTAssertNotNil(marks.pasteDispatchedAt, "the words landed: an insertion, not a failure")
        XCTAssertNil(marks.clipboardRestoredAt, "the clipboard did not come back")
        XCTAssertEqual(reports.count, 1, "losing the person's clipboard has to be said out loud")
    }

    /// A restore that works stays quiet: a warning after every dictation would
    /// be noise, and noise is how real warnings stop being read.
    func testScenario022() async throws {
        let log = CallLog()
        let system = FakeInputSystem(log: log)
        let pasteboard = FakePasteboard(log: log)
        system.setFrontmost(target)

        let reports = ReportCounter()
        let reporter = ClipboardRestoreReporter()
        reporter.onFailure { reports.record() }
        let inserter = TextInserter(
            system: system,
            pasteboard: pasteboard,
            readQuiet: .milliseconds(20),
            readFloor: .zero,
            readLimit: .seconds(1),
            restoreReporter: reporter,
            operationLane: TextInsertionLane()
        )

        _ = try await inserter.insertReportingMarks("\u{043F}\u{0440}\u{0438}\u{0432}\u{0435}\u{0442}", into: target)

        XCTAssertEqual(reports.count, 0)
    }
}

/// Hands out prepared answers in order, then repeats the last one.
/// Which field has the keyboard.
private final class Keyboard: @unchecked Sendable {
    private let lock = NSLock()
    private var field: Int

    init(at field: Int) { self.field = field }

    var at: Int {
        get { lock.withLock { field } }
        set { lock.withLock { field = newValue } }
    }
}

/// What a press of the key at this moment takes as its place: the app, as the
/// app keeps it ahead of the key, and the visit.
private final class PlaceOfAPress: @unchecked Sendable {
    private let lock = NSLock()
    private let system: FakeInputSystem
    private let visit: WritingVisit
    private var places: [TargetApplication] = []

    init(system: FakeInputSystem, visit: WritingVisit) {
        self.system = system
        self.visit = visit
    }

    var found: [TargetApplication] { lock.withLock { places } }

    func press() {
        guard let app = system.frontmostApplication() else { return }
        let front = TargetApplication(
            bundleIdentifier: app.bundleIdentifier,
            processIdentifier: app.processIdentifier,
            localizedName: app.localizedName
        )
        lock.withLock { places.append(visit.placeOfThePerson(whileInFront: front) ?? front) }
    }
}

/// A clock that moves only when it is told to.
private final class SteppedClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = ContinuousClock.now

    var now: ContinuousClock.Instant { lock.withLock { time } }
    func advance(by duration: Duration) { lock.withLock { time += duration } }
}

private final class Answers: @unchecked Sendable {
    private let lock = NSLock()
    private var left: [FocusReading<Int>]

    init(_ answers: [FocusReading<Int>]) { left = answers }

    func next() -> FocusReading<Int> {
        lock.withLock { left.count > 1 ? left.removeFirst() : left[0] }
    }
}
