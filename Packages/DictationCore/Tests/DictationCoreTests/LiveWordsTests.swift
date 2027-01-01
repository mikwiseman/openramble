import XCTest
@testable import DictationCore

/// The words of a running take, shown beside the take and never in its way.
final class LiveWordsTests: XCTestCase {
    private static let second = 16_000

    /// "one two three", half a second each, as an engine would answer.
    private static func heard(_ text: String) -> ASRResult {
        ASRResult(
            text: text,
            words: text.split(separator: " ").enumerated().map { index, word in
                ASRResult.Word(text: String(word), start: Double(index) / 2, end: Double(index) / 2 + 0.5)
            },
            audioDuration: 0, processingDuration: 0
        )
    }

    @MainActor private final class Shown {
        private(set) var texts: [String] = []
        private(set) var updates: [String?] = []
        func add(_ text: String) { texts.append(text) }
        func record(_ text: String?) { updates.append(text) }
    }

    private static func audio(_ seconds: Double) -> [Float] { .init(repeating: 0.3, count: Int(seconds * 16_000)) }

    @MainActor
    func testALookThatStartsLaterCountsOnTheClockOfTheTake() async {
        let shown = Shown()
        let live = LiveWords(source: .init(looks: nil, look: { _ in Self.heard("small problem with it") })) { shown.add($0) }
        live.heard(Self.heard("I have a small problem"), in: Self.audio(3), baseOffset: 0)
        // The look begins 1.5 s into the take, where "small" was said.
        live.submit(.look(samples: Self.audio(2.5), baseOffset: 3 * Self.second / 2))
        await live.idle()
        XCTAssertEqual(shown.texts.last, "I have a small problem with it")
    }

    @MainActor
    func testTheTakeTakesTheEngineFromALook() async {
        let shown = Shown(), stopped = expectation(description: "the look stopped"), began = expectation(description: "began")
        let live = LiveWords(source: .init(looks: nil, look: { _ in
            began.fulfill()
            do { try await Task.sleep(for: .seconds(30)) } catch { stopped.fulfill(); throw error }
            return Self.heard("too late")
        })) { shown.add($0) }
        live.submit(.look(samples: Self.audio(2), baseOffset: 0))
        await fulfillment(of: [began], timeout: 5)
        live.submit(.startSpeculative(samples: Self.audio(3), baseOffset: 0))
        await fulfillment(of: [stopped], timeout: 5)
        live.heard(Self.heard("in time"), in: Self.audio(3), baseOffset: 0)
        await live.idle()
        XCTAssertEqual(shown.texts, ["in time"])
    }

    @MainActor
    func testNothingIsShownAfterTheKeyIsUp() async {
        let shown = Shown()
        let live = LiveWords(source: .init(looks: nil, look: { _ in Self.heard("a look") })) { shown.add($0) }
        live.submit(.look(samples: Self.audio(2), baseOffset: 0))
        live.heard(Self.heard("a pause"), in: Self.audio(2), baseOffset: 0)
        live.stop()
        live.heard(Self.heard("the end"), in: Self.audio(3), baseOffset: 0)
        live.submit(.look(samples: Self.audio(2), baseOffset: 0))
        await live.idle()
        XCTAssertEqual(shown.texts, [])
    }

    @MainActor
    func testPeekModeRunsNoLookUntilPointedAndStopsThreeSecondsAfterLeaving() async {
        let clock = HandClock()
        let shown = Shown()
        let looksEnabled = LockedBox<[Bool]>([])
        let lookCalls = LockedBox(0)
        let startedLateLook = expectation(description: "late look started")
        let cancelledLateLook = expectation(description: "late look cancelled when linger expires")

        let live = LiveWords(
            source: .init(looks: .betweenPauses, alwaysShows: false, look: { _ in
                let call = lookCalls.with { $0 += 1; return $0 }
                if call == 1 { return Self.heard("first peek words") }
                if call == 2 { return Self.heard("first peek words and more") }
                startedLateLook.fulfill()
                do { try await Task.sleep(for: .seconds(30)) } catch {
                    cancelledLateLook.fulfill()
                    throw error
                }
                return Self.heard("too late")
            }),
            clock: clock,
            onLooksChange: { allowed in looksEnabled.with { $0.append(allowed) } },
            show: { shown.record($0) }
        )

        // Before first point: looks are ignored, pause words wait quietly in memory.
        live.submit(.look(samples: Self.audio(2), baseOffset: 0))
        live.heard(Self.heard("before pointing"), in: Self.audio(2), baseOffset: 0)
        await live.idle()
        XCTAssertEqual(lookCalls.value, 0)
        XCTAssertEqual(shown.updates, [])
        XCTAssertEqual(looksEnabled.value, [])

        // Pointing turns looks on and shows already-heard pause words immediately.
        live.setPointed(true)
        XCTAssertEqual(looksEnabled.value, [true])
        XCTAssertEqual(shown.updates, ["before pointing"])

        live.submit(.look(samples: Self.audio(2), baseOffset: 2 * Self.second))
        await live.idle()
        XCTAssertEqual(lookCalls.value, 1)
        XCTAssertEqual(shown.updates.last, .some("before pointing first peek words"))

        // Pointer leaves: words hide immediately, looks keep running during 3 s linger.
        let leftAt = clock.now
        live.setPointed(false)
        XCTAssertEqual(shown.updates.last, .some(nil))
        XCTAssertEqual(looksEnabled.value, [true])
        await clock.hasSleeper(until: leftAt + LiveWordsPeek.linger)

        clock.advance(by: .seconds(2))
        live.submit(.look(samples: Self.audio(3), baseOffset: 2 * Self.second))
        await live.idle()
        XCTAssertEqual(lookCalls.value, 2)
        XCTAssertEqual(shown.updates.last, .some(nil), "linger look must not reopen the window while pointer is away")

        // Returning before 3 s shows the fresh words right away without stopping looks.
        live.setPointed(true)
        XCTAssertEqual(looksEnabled.value, [true])
        XCTAssertEqual(shown.updates.last, .some("before pointing first peek words and more"))

        // Leaving again starts a fresh 3 s linger; expiring cancels an in-flight look and turns looks off.
        let leftAgain = clock.now
        live.setPointed(false)
        await clock.hasSleeper(until: leftAgain + LiveWordsPeek.linger)
        live.submit(.look(samples: Self.audio(2), baseOffset: 4 * Self.second))
        await fulfillment(of: [startedLateLook], timeout: 5)
        clock.advance(by: LiveWordsPeek.linger)
        await fulfillment(of: [cancelledLateLook], timeout: 5)
        await untilTrue("looks turned off after linger") { @Sendable in looksEnabled.value == [true, false] }

        // Looks submitted after expiry are ignored.
        live.submit(.look(samples: Self.audio(2), baseOffset: 6 * Self.second))
        await live.idle()
        XCTAssertEqual(lookCalls.value, 3)
        live.stop()
    }

    @MainActor
    func testBatteryMacShowsPauseWordsOnPeekWithZeroLooks() async {
        let shown = Shown()
        let live = LiveWords(
            source: .init(looks: nil, alwaysShows: false, look: { _ in
                XCTFail("no look may run on battery")
                return Self.heard("never")
            }),
            show: { shown.record($0) }
        )
        live.heard(Self.heard("from a pause"), in: Self.audio(2), baseOffset: 0)
        await live.idle()
        XCTAssertEqual(shown.updates, [])

        live.setPointed(true)
        XCTAssertEqual(shown.updates, ["from a pause"])
        live.setPointed(false)
        XCTAssertEqual(shown.updates, ["from a pause", nil])
        live.stop()
    }
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ value: Value) { storage = value }

    var value: Value { lock.withLock { storage } }

    func with<T>(_ body: (inout Value) -> T) -> T {
        lock.withLock { body(&storage) }
    }
}
