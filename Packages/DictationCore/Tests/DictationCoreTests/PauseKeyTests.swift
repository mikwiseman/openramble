import XCTest
@testable import DictationCore

final class PauseKeyTests: XCTestCase {
    /// A Mac with a hands-free dictation under way and a text in front.
    private struct Desk {
        var key = PauseKey(), now: TimeInterval = 100
        var text = "", isPaused = false, pauses = 0, isDictating = true, isElsewhere = false

        mutating func press(_ what: PauseKey.Key, _ letter: String = "", after wait: TimeInterval) {
            now += wait
            var paused = isPaused, changes = 0
            let isDictating = isDictating, isElsewhere = isElsewhere
            let verdict = key.hears(what, at: now, isInTheSamePlace: { !isElsewhere }, toggle: {
                guard isDictating else { return false }
                paused.toggle()
                changes += 1
                return true
            })
            (isPaused, pauses) = (paused, pauses + changes)
            switch verdict {
            case .passes: text += letter
            case .isTaken: break
            case let .passesBehind(spaces): text += String(repeating: " ", count: spaces) + letter
            }
        }

        mutating func type(_ line: String, every wait: TimeInterval = 0.12) {
            for letter in line {
                letter == " " ? press(.space(isRepeat: false), " ", after: wait) : press(.writes, String(letter), after: wait)
            }
        }
    }

    func testWhoeverTypesDuringADictationKeepsEverySpace() {
        for wait in [0.03, 0.12, 0.4, 1.5, 4.0] {
            var desk = Desk()
            desk.type("prioritize our build", every: wait)
            XCTAssertEqual(desk.text, "prioritize our build", "a key every \(wait) s")
            XCTAssertEqual([desk.isPaused ? 1 : 0, desk.pauses], [0, 0])
        }
    }

    func testASpaceAlonePausesAndTheNextOneGoesOn() {
        var desk = Desk()
        desk.press(.space(isRepeat: false), " ", after: 3)
        XCTAssertTrue(desk.isPaused)
        desk.press(.space(isRepeat: false), " ", after: 40)
        XCTAssertFalse(desk.isPaused)
        desk.press(.space(isRepeat: false), " ", after: 0.3)
        XCTAssertTrue(desk.isPaused, "quickly, too")
        XCTAssertEqual(desk.text, "")

        desk.type("ok", every: 2)
        XCTAssertTrue(desk.isPaused, "the pause is there to do something else")
        desk.press(.space(isRepeat: false), " ", after: PauseKey.typing)
        XCTAssertFalse(desk.isPaused)
        XCTAssertEqual(desk.text, "ok")
    }

    /// Whoever paused to write something presses Space to go on, and again when nothing happens. The five
    /// seconds count from the last letter, not from every try.
    func testTheWayBackFromAPauseIsNotPutOffByTryingAgain() {
        var desk = Desk()
        desk.press(.space(isRepeat: false), " ", after: 3)
        desk.press(.writes, "x", after: 2)
        for wait in [1.5, 2, 2] { desk.press(.space(isRepeat: false), " ", after: wait) }
        XCTAssertFalse(desk.isPaused)
        XCTAssertEqual(desk.text, "x  ", "the last one was the key")

        // A row of spaces is typed, however long it gets.
        desk = Desk()
        desk.type("x")
        desk.type(String(repeating: " ", count: 40), every: 0.3)
        XCTAssertEqual([desk.pauses, desk.text.count], [0, 41])
    }

    /// The first space is typed after a thought. Its neighbours still belong to the same row
    /// when the last letter passes the five-second mark.
    func testATypedRowOfSpacesCanCrossTheEndOfTheTypingInterval() {
        var desk = Desk()
        desk.type("x")
        desk.press(.space(isRepeat: false), " ", after: PauseKey.typing - 0.1)
        desk.type("  ", every: 0.2)
        XCTAssertEqual(desk.text, "x   ")
        XCTAssertEqual(desk.pauses, 0)
    }

    /// A second dictation can listen already while the first is written, and can't be paused yet.
    func testASpaceThatCouldNotPauseDoesNotPutOffTheNext() {
        var desk = Desk()
        desk.isDictating = false
        desk.press(.space(isRepeat: false), " ", after: 3)
        desk.isDictating = true
        desk.press(.space(isRepeat: false), " ", after: 2)
        XCTAssertTrue(desk.isPaused)
    }

    /// While it is paused, a mail is written. Its spaces don't open the ear again.
    func testAPauseOutlastsWhatIsTypedInIt() {
        var desk = Desk()
        desk.press(.space(isRepeat: false), " ", after: 3)
        desk.type("see you at ten", every: 0.2)
        // The first letter came at once, so that Space belonged to it.
        XCTAssertEqual(desk.text, " see you at ten")
        XCTAssertFalse(desk.isPaused)

        desk = Desk()
        desk.press(.space(isRepeat: false), " ", after: 3)
        desk.now += 5
        desk.type("see you at ten", every: 0.2)
        XCTAssertEqual(desk.text, "see you at ten")
        XCTAssertTrue(desk.isPaused)
    }

    /// Nobody knows of the first Space before the letter comes. It lands in front of it, never behind.
    func testASpaceThatBeginsWhatIsTypedGoesBackInFrontOfTheLetter() {
        for wait in [0.01, 0.15, 0.9] {
            var desk = Desk()
            desk.text = "a"
            desk.type(" b", every: wait)
            XCTAssertEqual(desk.text, "a b")
            XCTAssertFalse(desk.isPaused)
            XCTAssertEqual(desk.pauses, 2)
        }
        var desk = Desk()
        desk.type("  b")
        XCTAssertEqual(desk.text, "  b", "two of them")
        XCTAssertEqual([desk.isPaused ? 1 : 0, desk.pauses], [0, 2])
    }

    func testAfterAMomentOrAnywhereElseItWasAPause() {
        var desk = Desk()
        desk.type(" ")
        desk.press(.writes, "b", after: PauseKey.soon)
        XCTAssertEqual(desk.text, "b")
        XCTAssertTrue(desk.isPaused)

        desk = Desk()
        desk.type(" ")
        desk.isElsewhere = true
        desk.press(.writes, "b", after: 0.2)
        XCTAssertEqual(desk.text, "b", "another window has nothing to do with it")
        XCTAssertTrue(desk.isPaused)

        desk = Desk()
        desk.type(" ")
        desk.press(.other, after: 0.1)
        desk.press(.writes, "b", after: 0.1)
        XCTAssertEqual(desk.text, "b", "⌘Tab or an arrow can have moved the cursor")
        XCTAssertTrue(desk.isPaused)
    }

    /// Paused in one window, a click into another, and there somebody types " y".
    func testASpaceDoesNotFollowIntoAnotherWindowWithTheNextOne() {
        var desk = Desk()
        desk.type(" ")
        desk.isElsewhere = true
        desk.press(.space(isRepeat: false), " ", after: 0.5)
        desk.isElsewhere = false
        desk.press(.writes, "y", after: 0.15)
        XCTAssertEqual(desk.text, " y")
        XCTAssertTrue(desk.isPaused, "the first one was a pause")
    }

    /// Held down, it would pause and go on many times a second.
    func testSpaceHeldDownIsOnePress() {
        var desk = Desk()
        desk.press(.space(isRepeat: false), " ", after: 3)
        for _ in 0..<20 { desk.press(.space(isRepeat: true), " ", after: 0.03) }
        XCTAssertEqual([desk.pauses, desk.text.count], [1, 0])

        desk = Desk()
        desk.type("a ")
        for _ in 0..<20 { desk.press(.space(isRepeat: true), " ", after: 0.03) }
        XCTAssertEqual([desk.pauses, desk.text.count], [0, 22])
    }

    func testWithNothingToPauseASpaceIsTyped() {
        var desk = Desk()
        desk.isDictating = false
        desk.type(" ")
        desk.press(.space(isRepeat: true), " ", after: 0.03)
        desk.type("b")
        XCTAssertEqual(desk.text, "  b")
    }
}
