import AppKit
import DictationCore
import XCTest

private final class KeyClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = ContinuousClock.now
    var now: ContinuousClock.Instant { lock.withLock { time } }
    func advance(_ ms: Int) { lock.withLock { time += .milliseconds(ms) } }
}

@MainActor
final class KeyDestinationTests: XCTestCase {
    private let a = TargetApplication(bundleIdentifier: "test.a", processIdentifier: 24_001, localizedName: nil)
    private let b = TargetApplication(bundleIdentifier: "test.b", processIdentifier: 24_002, localizedName: nil)
    private let c = TargetApplication(bundleIdentifier: "test.c", processIdentifier: 24_003, localizedName: nil)

    private func resolved(_ original: TargetApplication?) -> TargetApplication? {
        guard let place = original?.reportedLate?() ?? original, place.requiresExplicitPaste?() != true else { return nil }
        return place
    }

    func testSwitchAfterThePressCannotInheritItEvenWhenTheKeyArrivesLast() {
        for delay in [1, 60, 100, 249, 250, 500] {
            let clock = KeyClock()
            let front = ActiveApplicationSnapshot(visit: nil, now: { clock.now })
            front.cameToTheFront(a)
            clock.advance(30)
            let at = clock.now
            let early = front.current(at: at, recipient: a.processIdentifier)
            clock.advance(delay)
            front.cameToTheFront(b)
            clock.advance(350)
            let deliveredLate = front.current(at: at, recipient: a.processIdentifier)
            XCTAssertEqual(resolved(early), a)
            XCTAssertEqual(resolved(deliveredLate), a)
            XCTAssertNil(resolved(front.current(at: at, recipient: nil)))
            XCTAssertEqual(resolved(front.current(at: clock.now, recipient: nil)), b)
        }
    }

    func testOnlyTheRecipientCanCorrectAStaleCache() {
        let clock = KeyClock()
        let front = ActiveApplicationSnapshot(visit: nil, now: { clock.now })
        front.cameToTheFront(a)
        let key = front.current(at: clock.now, recipient: b.processIdentifier)
        XCTAssertNil(resolved(key))
        clock.advance(60)
        front.cameToTheFront(b)
        XCTAssertEqual(resolved(key), b)
        clock.advance(40)
        front.cameToTheFront(c)
        XCTAssertEqual(resolved(key), b)
    }

    func testUncertainSwitchEvenBackToAProducesNoActivationPasteOrReturn() async throws {
        let clock = KeyClock()
        let front = ActiveApplicationSnapshot(visit: nil, now: { clock.now })
        front.cameToTheFront(a)
        let key = try XCTUnwrap(front.current(at: clock.now, recipient: nil))
        clock.advance(100)
        front.cameToTheFront(b)
        clock.advance(10)
        front.cameToTheFront(a)
        XCTAssertNil(resolved(key))

        let system = FakeInputSystem()
        system.setFrontmost(a)
        let pasteboard = FakePasteboard()
        let inserter = TextInserter(system: system, pasteboard: pasteboard)
        for place in [key, key.reportedLate?() ?? key] {
            do {
                try await inserter.insert("Test", into: place)
                XCTFail("The words must wait")
            } catch { XCTAssertEqual(error as? TextInsertionError, .targetChanged) }
            do {
                try await inserter.pressReturn(into: place)
                XCTFail("Return must wait too")
            } catch { XCTAssertEqual(error as? TextInsertionError, .targetChanged) }
        }
        XCTAssertTrue(system.log.entries.isEmpty)
        XCTAssertTrue(pasteboard.writtenTexts.isEmpty)
        XCTAssertTrue(system.postedKeys.isEmpty)
    }

    func testTheWindowRambleRaisesForWritingDoesNotStealThePress() {
        let clock = KeyClock()
        let visit = WritingVisit(now: { clock.now })
        let front = ActiveApplicationSnapshot(visit: visit, now: { clock.now })
        front.cameToTheFront(a)
        visit.stepBegan()
        visit.begin(in: b, from: a)
        front.cameToTheFront(b)
        let at = clock.now
        let key = front.current(at: at, recipient: b.processIdentifier)
        clock.advance(40)
        front.cameToTheFront(a)
        visit.stepEnded()
        XCTAssertEqual(resolved(key), a)
        XCTAssertNil(resolved(front.current(at: at, recipient: b.processIdentifier)))
    }

    func testMonitorCarriesTheOriginalTimestampAndRecipientThroughTheCallback() throws {
        let source = FakeHotkeyEventSource()
        let keys = GlobalHotkeyMonitor(source: source)
        keys.start()
        defer { keys.stop() }
        var at: ContinuousClock.Instant?
        var recipient: Int32?
        keys.onPress = { [weak keys] in
            at = keys?.pressedAt
            recipient = keys?.pressRecipient
        }
        let start = ContinuousClock.now
        source.sendFlags(HotkeyEvent(
            keyCode: keys.hotkey.keyCode, rawFlags: keys.hotkey.sideMask,
            at: Date(timeIntervalSinceNow: -0.6), recipient: a.processIdentifier
        ))
        XCTAssertEqual(recipient, a.processIdentifier)
        XCTAssertLessThan(try XCTUnwrap(at), start - .milliseconds(500))
    }
}
