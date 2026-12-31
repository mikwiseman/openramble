import DictationCore
import XCTest

/// Words that Ramble isn't sure of are put in at once, and one click takes them back.
@MainActor
final class TakeBackTests: XCTestCase {
    private var harness: AppHarness!
    private var overlay: DictationOverlay!
    private let notes = TargetApplication(
        bundleIdentifier: "com.apple.Notes", processIdentifier: 42, localizedName: "Notes"
    )

    override func setUp() async throws {
        harness = try AppHarness()
        overlay = DictationOverlay(announcer: FakeAnnouncer())
        harness.overlayOverride = overlay
    }

    override func tearDown() async throws {
        await overlay.dismiss()
        harness.tearDown()
    }

    func testOneClickTakesThemBack() async throws {
        let state = harness.makeState(), block = overlay.shownTake
        state.offerToTakeBack(DictationSessionID(), from: notes)
        XCTAssertEqual(block.outcome, .unsure)
        XCTAssertNil(block.waiting, "nobody is asked before")

        block.triggerTakeBack()
        XCTAssertNil(block.outcome)
        try await wait { await self.harness.inserter.takenBack == [self.notes] }
        XCTAssertNil(state.lastNotice)
        block.triggerTakeBack()
        try await Task.sleep(for: .milliseconds(30))
        let times = await harness.inserter.takenBack.count
        XCTAssertEqual(times, 1)
    }

    /// The person's own sentence in that place is no correction of somebody else's.
    func testWordsTakenBackTeachTheDictionaryNothing() {
        let state = harness.makeState()
        harness.focusedField.value = "Call the contractor."
        state.editWatcher.beginWatching(inserted: "Call the contractor.") { _, _ in }
        state.offerToTakeBack(DictationSessionID(), from: notes)
        XCTAssertTrue(state.editWatcher.isWatching)
        overlay.shownTake.triggerTakeBack()
        XCTAssertFalse(state.editWatcher.isWatching)
    }

    /// Undo would take away what they typed.
    func testTheOfferEndsWhenSomebodyTypes() async throws {
        let state = harness.makeState()
        state.offerToTakeBack(DictationSessionID(), from: notes)
        harness.inserter.somebodyTyped = true
        try await wait { self.overlay.shownTake.outcome == nil }
        let taken = await harness.inserter.takenBack
        XCTAssertEqual(taken, [])
    }

    /// One key right after the paste, while the words still go into History.
    func testNothingIsOfferedWhereSomebodyHasGoneOn() async throws {
        let state = harness.makeState()
        harness.inserter.typedAt = ContinuousClock.now - .milliseconds(400)
        state.offerToTakeBack(DictationSessionID(), from: notes, pastedAt: ContinuousClock.now - .milliseconds(600))
        XCTAssertNil(overlay.shownTake.outcome)
        // Ramble's own ⌘V, which macOS counts a moment later.
        state.offerToTakeBack(DictationSessionID(), from: notes, pastedAt: ContinuousClock.now - .milliseconds(420))
        XCTAssertEqual(overlay.shownTake.outcome, .unsure)
    }

    func testARemoteDesktopLosesTheCommandKey() throws {
        let state = harness.makeState()
        state.offerToTakeBack(DictationSessionID(), from: TargetApplication(
            bundleIdentifier: "com.microsoft.rdc.macos", processIdentifier: 43, localizedName: "Windows App"
        ))
        XCTAssertNil(overlay.shownTake.outcome)
    }

    func testAFieldThatIsGoneIsSaid() async throws {
        let state = harness.makeState()
        await harness.inserter.setError(.targetChanged)
        state.offerToTakeBack(DictationSessionID(), from: notes)
        overlay.shownTake.triggerTakeBack()
        try await wait { state.lastNotice != nil }
        XCTAssertEqual(state.lastNotice?.message, "Click where the words are and press ⌘Z.")
    }

    /// ⌘Z does nothing in a terminal, and what is tried on a page of Ramble stands there to be read.
    func testWhereThereIsNothingToTakeBack() {
        let state = harness.makeState()
        state.offerToTakeBack(DictationSessionID(), from: nil)
        state.offerToTakeBack(DictationSessionID(), from: TargetApplication(
            bundleIdentifier: "com.apple.Terminal", processIdentifier: 9, localizedName: "Terminal"
        ))
        let tried = DictationSessionID()
        state.practise(tried, isForThePad: true)
        state.offerToTakeBack(tried, from: notes)
        XCTAssertNil(overlay.shownTake.outcome)
    }

    /// Whoever has the pointer on "Undo" is about to press it.
    func testItStaysUnderThePointer() async throws {
        let model = OverlayModel(announcer: FakeAnnouncer(), outcomeDuration: .milliseconds(60))
        model.showOutcome(.unsure)
        model.setTakeBackHovered(true)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(model.outcome, .unsure)
        model.setTakeBackHovered(false)
        try await wait { model.outcome == nil }

        // Beside the card the window takes no clicks and does not hear that the pointer went away.
        model.showOutcome(.unsure)
        model.setTakeBackHovered(true)
        model.pointerLeft()
        try await wait { model.outcome == nil }

        // Whatever else is said stays as long as it did, and has no button.
        let other = TakeOutcome.louderMicrophone("80%")
        model.showOutcome(other)
        model.triggerTakeBack()
        model.endTakeBack()
        XCTAssertEqual(model.outcome, other)
    }

    private func wait(
        _ condition: () async -> Bool, file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        let end = ContinuousClock.now + .seconds(60)
        while await !condition() {
            guard ContinuousClock.now < end else { return XCTFail("timed out", file: file, line: line) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}
