import AppKit
import DictationCore
import XCTest

/// The small window as `AppState` drives it while an AI app asks.
@MainActor
private final class AskingOverlay: OverlayPresenting, WaitingWordsPresenting, QuestionPresenting {
    var onWaitingAction: (() -> Void)?
    var onWaitingLater: (() -> Void)?
    var onWaitingHoverChange: ((Bool) -> Void)?
    var onAnswer: (() -> Void)?
    var onNotNow: (() -> Void)?
    private(set) var asked: SpokenQuestion?
    private(set) var answered: SpokenQuestion?
    private(set) var outcomes: [TakeOutcome] = []

    nonisolated func present(_ state: DictationState, elapsed: TimeInterval) async {}
    nonisolated func dismiss() async {}
    nonisolated func presentNotice(_ notice: DictationNotice) async {}

    func setWaiting(_ waiting: WaitingWords?, key: DictationHotkey) {}
    func showOutcome(_ outcome: TakeOutcome) { outcomes.append(outcome) }
    func setKeyDown(_ down: Bool) {}
    func setQuestion(_ question: SpokenQuestion?, answered: SpokenQuestion?) {
        asked = question
        self.answered = answered
    }
}

/// An AI app asks, and a tap of the key answers it. The words go there and nowhere else, and every other
/// press of the key dictates into the app in front, as always.
@MainActor
final class AppStateQuestionTests: XCTestCase {
    private var harness: AppHarness!
    private var block: AskingOverlay!
    private var state: AppState!

    override func setUp() async throws {
        harness = try AppHarness()
        block = AskingOverlay()
        harness.overlayOverride = block
        harness.inserter.frontmost = TargetApplication(
            bundleIdentifier: "com.apple.Notes", processIdentifier: 42, localizedName: "Notes"
        )
        try harness.installModelMarker()
        state = harness.makeState()
        await state.refreshModelState()
    }

    override func tearDown() async throws { harness.tearDown() }

    private func until(_ what: String, line: UInt = #line, _ condition: () -> Bool) async throws {
        for _ in 0..<12_000 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("waited in vain for \(what)", line: line)
        throw CancellationError()
    }

    /// What `openramble listen --question` does.
    private func ask(_ text: String, asker: Int32 = ProcessInfo.processInfo.processIdentifier) throws -> Task<QuestionPost.Ending, any Error> {
        let post = try QuestionPost(support: AppPaths(root: harness.root).support())
        let question = try XCTUnwrap(SpokenQuestion(text, from: "Claude Code", asker: asker))
        let center = harness.keyboardNotifications
        return Task.detached {
            try await post.ask(question, for: .seconds(60), pickup: .seconds(60), tell: {
                center.post(name: Notification.Name(LocalNotice.question), object: question.id.uuidString)
            })
        }
    }

    private func press(for hold: Duration) async throws {
        let now = ContinuousClock.now
        harness.monitor.pressedAt = now
        harness.monitor.onPress?()
        try await until("the microphone") { state.dictationState == .listening }
        harness.monitor.releasedAt = now + hold
        harness.monitor.onRelease?()
    }

    private func endTheTake() async throws {
        state.controller?.stopHandsFree()
        try await until("the end of the take") { state.dictationState == .idle }
    }

    private func pasted() async -> [String] { await harness.inserter.insertedTexts }

    func testATapAnswersWhoeverAsked() async throws {
        let first = try ask("Green or blue?")
        try await until("the question") { block.asked != nil }
        let second = try ask("Ship it?")
        try await until("the second one") { state.questions.count == 2 }
        XCTAssertEqual(block.asked?.text, "Green or blue?")
        var opened = await harness.capture.startCount
        XCTAssertEqual(opened, 0, "nobody opens the microphone but the person")

        try await press(for: .milliseconds(100))
        XCTAssertEqual(state.dictationState, .listening, "the key is up, and they speak")
        XCTAssertEqual(block.answered?.text, "Green or blue?", "it says who hears this")
        try await endTheTake()
        let ending = try await first.value
        XCTAssertEqual(ending, .reply(.words("Ping test")))
        XCTAssertEqual(block.outcomes, [.answered("Claude Code", words: "Ping test")])
        XCTAssertEqual(state.history.map(\.appName), ["Claude Code"])
        XCTAssertNil(block.answered)

        // The next one is put off, and that opens no microphone either.
        XCTAssertEqual(block.asked?.text, "Ship it?")
        block.onNotNow?()
        let later = try await second.value
        XCTAssertEqual(later, .reply(.notNow))
        XCTAssertNil(block.asked)
        opened = await harness.capture.startCount
        XCTAssertEqual(opened, 1)
        let pasted = await pasted()
        XCTAssertEqual(pasted, [])
    }

    /// The question came up while they were about to dictate, or they have better things to do.
    func testEveryOtherPressDictatesIntoTheAppInFront() async throws {
        let asking = try ask("Green or blue?")
        defer { asking.cancel() }
        try await until("the question") { block.asked != nil }

        try await press(for: .milliseconds(420))
        try await until("the end of the take") { state.dictationState == .idle }
        var texts = await pasted()
        XCTAssertEqual(texts, ["Ping test"], "a short word, and the key was held for it")

        harness.monitor.onPress?()
        harness.monitor.onDoubleTap?()
        try await until("the microphone") { state.dictationState == .listening }
        XCTAssertNil(block.answered)
        try await endTheTake()
        texts = await pasted()
        XCTAssertEqual(texts, ["Ping test", "Ping test"])
        XCTAssertNotNil(block.asked, "it still waits")
    }

    /// Escape takes an answer back, and the question stands there again. Once nobody waits for the answer any
    /// more, words that are on their way stay with the person.
    func testAnAnswerThatNobodyGetsIsNotLost() async throws {
        let agent = Process()
        agent.executableURL = URL(fileURLWithPath: "/bin/sleep")
        agent.arguments = ["600"]
        try agent.run()
        defer { agent.terminate() }
        let asking = try ask("Green or blue?", asker: agent.processIdentifier)
        defer { asking.cancel() }
        try await until("the question") { block.asked != nil }

        block.onAnswer?()
        try await until("the microphone") { state.dictationState == .listening }
        harness.monitor.onEscape?()
        try await until("the end of the take") { state.dictationState == .idle }
        XCTAssertNil(block.answered)
        XCTAssertNotNil(block.asked)

        block.onAnswer?()
        try await until("the microphone") { state.dictationState == .listening }
        agent.terminate()
        try await until("the news of it") { state.questions.isEmpty }
        try await endTheTake()
        XCTAssertEqual(state.waitingWords?.words, "Ping test")
        XCTAssertNil(block.asked)
        XCTAssertEqual(block.outcomes, [])
        let texts = await pasted()
        XCTAssertEqual(texts, [])
    }
}
