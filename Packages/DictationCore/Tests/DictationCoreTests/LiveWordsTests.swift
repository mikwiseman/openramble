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
        func add(_ text: String) { texts.append(text) }
    }

    private static func audio(_ seconds: Double) -> [Float] { .init(repeating: 0.3, count: Int(seconds * 16_000)) }

    @MainActor
    func testLooksAndPausesAddToOneText() async {
        let shown = Shown()
        let live = LiveWords(source: .init(looks: nil, look: { _ in Self.heard("I have a small") })) { shown.add($0) }
        // Heard up to 2.5 s; a cut through speech, and the words end at 2.0.
        live.submit(.look(samples: Self.audio(2.5), baseOffset: 0))
        await live.idle()
        live.heard(Self.heard("I have a small problem."), in: Self.audio(3), baseOffset: 0)
        await live.idle()
        XCTAssertEqual(shown.texts, ["I have a small", "I have a small problem"])
    }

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
    func testOneLookAtATime() async {
        let looks = UncheckedBox(0)
        let live = LiveWords(source: .init(looks: nil, look: { _ in
            looks.value += 1
            try await Task.sleep(for: .milliseconds(100))
            return Self.heard("")
        })) { _ in }
        for _ in 0..<5 { live.submit(.look(samples: Self.audio(2), baseOffset: 0)) }
        await live.idle()
        XCTAssertEqual(looks.value, 1, "a slow Mac is not asked for the next look before the last one is read")
        live.submit(.look(samples: Self.audio(2), baseOffset: 0))
        await live.idle()
        XCTAssertEqual(looks.value, 2)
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
    func testAFailedLookIsOnlyALookLess() async {
        let shown = Shown()
        let live = LiveWords(source: .init(looks: nil, look: { _ in throw ASREngineError.modelsNotLoaded })) { shown.add($0) }
        live.submit(.look(samples: Self.audio(2), baseOffset: 0))
        live.heard(Self.heard("still here"), in: Self.audio(2), baseOffset: 0)
        await live.idle()
        XCTAssertEqual(shown.texts, ["still here"])
    }

    @MainActor
    func testWordsThatMayNotBeSeenNeverAppear() async {
        let shown = Shown()
        let live = LiveWords(source: .init(
            looks: nil,
            look: { _ in Self.heard("mine theirs mine") },
            allowed: { _, words in words.filter { $0.text != "theirs" } }
        )) { shown.add($0) }
        live.submit(.look(samples: Self.audio(3), baseOffset: 0))
        await live.idle()
        live.heard(Self.heard("mine theirs mine theirs"), in: Self.audio(3), baseOffset: 0)
        await live.idle()
        XCTAssertEqual(shown.texts, ["mine mine"])
    }
}
