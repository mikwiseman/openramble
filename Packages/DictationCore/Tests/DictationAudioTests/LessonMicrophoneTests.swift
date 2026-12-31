import CoreAudio
@testable import DictationAudio
import XCTest

/// A lesson that a dictation runs through.
@MainActor
final class LessonMicrophoneTests: XCTestCase {
    private final class Source: MeetingAudioSource, @unchecked Sendable {
        private let lock = NSLock()
        private var onBlock: (@Sendable (MeetingAudioBlock) -> Void)?
        private var onFailure: (@Sendable (MeetingSourceFailure) -> Void)?
        private var _starts = 0, _onMain = false, _refusals = 0, _device: AudioDeviceID = 7
        var deviceName: String? { nil }
        var starts: Int { lock.withLock { _starts } }
        var wasOnMain: Bool { lock.withLock { _onMain } }
        var isOpen: Bool { lock.withLock { onBlock != nil } }
        var device: AudioDeviceID {
            get { lock.withLock { _device } }
            set { lock.withLock { _device = newValue } }
        }
        func refuse(_ times: Int) { lock.withLock { _refusals = times } }

        func start(
            onBlock: @escaping @Sendable (MeetingAudioBlock) -> Void,
            onFailure: @escaping @Sendable (MeetingSourceFailure) -> Void
        ) throws {
            let isMain = Thread.isMainThread
            try lock.withLock {
                _starts += 1
                _onMain = _onMain || isMain
                guard self.onBlock == nil else { throw MeetingSourceFailure.startFailed("already running") }
                if _refusals > 0 {
                    _refusals -= 1
                    throw MeetingSourceFailure.unavailable("not yet")
                }
                (self.onBlock, self.onFailure) = (onBlock, onFailure)
            }
        }

        func stop() { lock.withLock { (onBlock, onFailure) = (nil, nil) } }

        func say(_ sample: Float) { lock.withLock { onBlock }?(MeetingAudioBlock(hostNanoseconds: nil, samples: [sample], inputUID: nil)) }
        func fail(_ failure: MeetingSourceFailure, times: Int = 1) {
            let tell = lock.withLock { onFailure }
            for _ in 0..<times { tell?(failure) }
        }
    }

    private final class Heard: @unchecked Sendable {
        private let lock = NSLock()
        private var _all: [Float] = []
        var all: [Float] { lock.withLock { _all } }
        func append(_ samples: [Float]) { lock.withLock { _all += samples } }
    }

    private let source = Source(), heard = Heard()

    private func lesson() -> LessonMicrophone {
        LessonMicrophone(source, input: source.device, selectedInput: { [source] in source.device }, pause: 0.01)
    }

    private func start(_ lesson: LessonMicrophone) async throws {
        try await lesson.start { [heard] in heard.append($0.samples) }
    }

    private func wait(_ what: String, until isTrue: () -> Bool) async {
        for _ in 0..<12_000 where !isTrue() { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(isTrue(), what)
    }

    func testALessonGoesOnWhenADictationEndsUnderIt() async throws {
        let lesson = lesson()
        try await start(lesson)
        source.say(1)
        source.fail(.configurationChanged, times: 2)
        await wait("open again") { source.starts == 2 && source.isOpen }
        source.say(2)
        XCTAssertEqual(heard.all, [1, 2])
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(source.starts, 2, "one change, told twice")
        XCTAssertFalse(source.wasOnMain, "the window doesn't wait for macOS")
        lesson.stop()
        await wait("closed") { !source.isOpen }
    }

    func testItTriesAgainWhenMacOSRefusesAtFirst() async throws {
        let lesson = lesson()
        try await start(lesson)
        source.refuse(2)
        source.fail(.configurationChanged)
        await wait("open again") { source.isOpen && source.starts == 4 }
        source.refuse(100)
        source.fail(.configurationChanged)
        await wait("given up") { source.starts == 4 + LessonMicrophone.tries }
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(source.starts, 4 + LessonMicrophone.tries)
        XCTAssertFalse(source.isOpen)
        lesson.stop()
    }

    func testAnotherMicrophoneTeachesNothing() async throws {
        let lesson = lesson()
        try await start(lesson)
        source.device = 8
        source.fail(.configurationChanged)
        await wait("closed") { !source.isOpen }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(source.starts, 1, "the new microphone must never open")
        lesson.stop()
    }

    func testSwitchWhileMeasuringTheInputDoesNotOpenAnotherMicrophone() async throws {
        let lesson = lesson()
        XCTAssertEqual(lesson.inputDeviceID, 7)
        source.device = 8
        do {
            try await start(lesson)
            XCTFail("the input changed before the lesson began")
        } catch { XCTAssertTrue(error is MeetingSourceFailure) }
        XCTAssertEqual(source.starts, 0)
    }

    func testAStoppedLessonNeverOpensItAgain() async throws {
        let lesson = lesson()
        try await start(lesson)
        lesson.stop()
        source.say(3)
        source.fail(.configurationChanged)
        await wait("closed") { !source.isOpen }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(source.starts, 1)
        XCTAssertEqual(heard.all, [], "no sound after the end")

        let early = self.lesson()
        early.stop()
        do {
            try await start(early)
            XCTFail("it was over before it began")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(source.starts, 1)
    }

    func testAMicrophoneThatCantBeOpenedIsSaid() async {
        source.refuse(1)
        do {
            try await start(lesson())
            XCTFail("nobody can hear anything")
        } catch { XCTAssertEqual(error as? MeetingSourceFailure, .unavailable("not yet")) }
    }
}
