import XCTest
@testable import DictationCore

/// When the words of a running take are shown, and when looks may run for display.
final class LiveWordsPeekTests: XCTestCase {
    private let start = ContinuousClock.now

    func testSettingOffStartsQuietAndLooksOnlyAfterFirstPoint() {
        var peek = LiveWordsPeek(alwaysShows: false)
        XCTAssertEqual(peek.display, .none)
        XCTAssertFalse(peek.allowsLooks(at: start))
        XCTAssertNil(peek.nextDeadline)

        // First point turns looks on and shows words.
        let t1 = start + .seconds(5)
        XCTAssertTrue(peek.setPointed(true, at: t1))
        XCTAssertEqual(peek.display, .words)
        XCTAssertTrue(peek.allowsLooks(at: t1))
        XCTAssertNil(peek.nextDeadline)

        // Pointing again while already pointed does not re-trigger.
        XCTAssertFalse(peek.setPointed(true, at: t1 + .seconds(1)))
    }

    func testLeavingHidesWordsAtOnceAndLingersLooksForThreeSeconds() {
        var peek = LiveWordsPeek(alwaysShows: false)
        let t1 = start + .seconds(4)
        XCTAssertTrue(peek.setPointed(true, at: t1))

        // Pointer leaves: window shrinks immediately, looks linger for 3 seconds.
        let left = t1 + .seconds(2)
        XCTAssertFalse(peek.setPointed(false, at: left))
        XCTAssertEqual(peek.display, .none)
        XCTAssertTrue(peek.allowsLooks(at: left))
        XCTAssertTrue(peek.allowsLooks(at: left + .milliseconds(2_999)))
        XCTAssertEqual(peek.nextDeadline, left + LiveWordsPeek.linger)

        // Redundant leave while already away does not extend the 3-second deadline.
        XCTAssertFalse(peek.setPointed(false, at: left + .seconds(1)))
        XCTAssertEqual(peek.nextDeadline, left + LiveWordsPeek.linger)

        // Returning before 3 seconds cancels the deadline without re-enabling looks.
        let returned = left + .seconds(2)
        XCTAssertFalse(peek.setPointed(true, at: returned))
        XCTAssertEqual(peek.display, .words)
        XCTAssertTrue(peek.allowsLooks(at: returned))
        XCTAssertNil(peek.nextDeadline)

        // Leaving again and staying away for 3 seconds stops looks.
        let leftAgain = returned + .seconds(1)
        XCTAssertFalse(peek.setPointed(false, at: leftAgain))
        let expired = leftAgain + LiveWordsPeek.linger
        XCTAssertFalse(peek.allowsLooks(at: expired))
        peek.tick(at: expired)
        XCTAssertNil(peek.nextDeadline)

        // Pointing again later turns looks back on.
        let later = expired + .seconds(5)
        XCTAssertTrue(peek.setPointed(true, at: later))
        XCTAssertEqual(peek.display, .words)
        XCTAssertTrue(peek.allowsLooks(at: later))
    }

    func testSettingOnShowsAndLooksFromTheStartWithoutLingering() {
        var peek = LiveWordsPeek(alwaysShows: true)
        XCTAssertEqual(peek.display, .words)
        XCTAssertTrue(peek.allowsLooks(at: start))
        XCTAssertNil(peek.nextDeadline)

        XCTAssertFalse(peek.setPointed(true, at: start + .seconds(1)))
        XCTAssertFalse(peek.setPointed(false, at: start + .seconds(2)))
        XCTAssertEqual(peek.display, .words)
        XCTAssertTrue(peek.allowsLooks(at: start + .seconds(10)))
        XCTAssertNil(peek.nextDeadline)
    }

    func testCoverNeverAllowsLooksAndShowsNoteOnlyWhilePointed() {
        for cover in [LivePreviewCover.voiceLock, .coveredText] {
            for alwaysShows in [false, true] {
                var peek = LiveWordsPeek(alwaysShows: alwaysShows, cover: cover)
                XCTAssertEqual(peek.display, .none)
                XCTAssertFalse(peek.allowsLooks(at: start))

                XCTAssertFalse(peek.setPointed(true, at: start + .seconds(2)))
                XCTAssertEqual(peek.display, .covered(cover))
                XCTAssertFalse(peek.allowsLooks(at: start + .seconds(2)))
                XCTAssertNil(peek.nextDeadline)

                XCTAssertFalse(peek.setPointed(false, at: start + .seconds(4)))
                XCTAssertEqual(peek.display, .none)
                XCTAssertFalse(peek.allowsLooks(at: start + .seconds(4)))
                XCTAssertNil(peek.nextDeadline)
            }
        }
    }

    func testTurningCoverOnMidTakeStopsLooksAndLingerImmediately() {
        var peek = LiveWordsPeek(alwaysShows: false)
        peek.setPointed(true, at: start + .seconds(1))
        peek.setPointed(false, at: start + .seconds(2))
        XCTAssertNotNil(peek.nextDeadline)

        XCTAssertFalse(peek.setCover(.voiceLock, at: start + .seconds(3)))
        XCTAssertFalse(peek.allowsLooks(at: start + .seconds(3)))
        XCTAssertNil(peek.nextDeadline)
        XCTAssertEqual(peek.display, .none)

        peek.setPointed(true, at: start + .seconds(4))
        XCTAssertEqual(peek.display, .covered(.voiceLock))
        XCTAssertFalse(peek.allowsLooks(at: start + .seconds(4)))
    }

    func testTogglingAlwaysShowsMidTakeUpdatesLooksImmediately() {
        var peek = LiveWordsPeek(alwaysShows: true)
        XCTAssertFalse(peek.setAlwaysShows(false, at: start + .seconds(1)))
        XCTAssertEqual(peek.display, .none)
        XCTAssertFalse(peek.allowsLooks(at: start + .seconds(1)))
        XCTAssertNil(peek.nextDeadline)

        XCTAssertTrue(peek.setAlwaysShows(true, at: start + .seconds(2)))
        XCTAssertEqual(peek.display, .words)
        XCTAssertTrue(peek.allowsLooks(at: start + .seconds(2)))
    }

    func testStopEndsDisplayLooksAndLingerForGood() {
        var peek = LiveWordsPeek(alwaysShows: false)
        peek.setPointed(true, at: start + .seconds(1))
        peek.stop()
        XCTAssertEqual(peek.display, .none)
        XCTAssertFalse(peek.isPointedAt)
        XCTAssertFalse(peek.allowsLooks(at: start + .seconds(1)))
        XCTAssertNil(peek.nextDeadline)
        XCTAssertFalse(peek.setPointed(true, at: start + .seconds(2)))
        XCTAssertEqual(peek.display, .none)
    }

    func testResolvedDisplayRespectsStateSettingPointerAndCover() {
        // Setting off: words only while listening and pointed.
        XCTAssertEqual(
            LiveWordsShown.resolve(state: .listening, alwaysShows: false, isPointedAt: false, cover: nil, words: "Hello"),
            LiveWordsShown()
        )
        XCTAssertEqual(
            LiveWordsShown.resolve(state: .listening, alwaysShows: false, isPointedAt: true, cover: nil, words: "  Hello  "),
            LiveWordsShown(words: "Hello")
        )
        XCTAssertEqual(
            LiveWordsShown.resolve(state: .listening, alwaysShows: false, isPointedAt: true, cover: nil, words: "   "),
            LiveWordsShown()
        )
        // Take ends while pointer was there: never keeps words open when setting is off.
        XCTAssertEqual(
            LiveWordsShown.resolve(state: .transcribing, alwaysShows: false, isPointedAt: true, cover: nil, words: "Hello"),
            LiveWordsShown()
        )

        // Setting on: words show through listening and transcribing, even without pointing.
        XCTAssertEqual(
            LiveWordsShown.resolve(state: .listening, alwaysShows: true, isPointedAt: false, cover: nil, words: "Hello"),
            LiveWordsShown(words: "Hello")
        )
        XCTAssertEqual(
            LiveWordsShown.resolve(state: .transcribing, alwaysShows: true, isPointedAt: false, cover: nil, words: "Hello"),
            LiveWordsShown(words: "Hello")
        )
        XCTAssertEqual(
            LiveWordsShown.resolve(state: .preparing, alwaysShows: true, isPointedAt: true, cover: nil, words: "Hello"),
            LiveWordsShown()
        )

        // Covered: never shows dictated words; shows cover line only while listening and pointed.
        for cover in [LivePreviewCover.voiceLock, .coveredText] {
            for always in [false, true] {
                XCTAssertEqual(
                    LiveWordsShown.resolve(state: .listening, alwaysShows: always, isPointedAt: false, cover: cover, words: "Secret"),
                    LiveWordsShown()
                )
                XCTAssertEqual(
                    LiveWordsShown.resolve(state: .listening, alwaysShows: always, isPointedAt: true, cover: cover, words: "Secret"),
                    LiveWordsShown(words: nil, cover: cover)
                )
                XCTAssertEqual(
                    LiveWordsShown.resolve(state: .transcribing, alwaysShows: always, isPointedAt: true, cover: cover, words: "Secret"),
                    LiveWordsShown()
                )
            }
        }
    }
}
