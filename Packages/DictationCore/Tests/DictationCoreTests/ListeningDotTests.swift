import XCTest
@testable import DictationCore

/// A microphone that has started and hears only what the test plays to it.
private actor WakingCapture: AudioCapturing {
    private(set) var stopCount = 0
    private(set) var abortCount = 0
    private var wake = MicrophoneWake()
    private var isAwake = false
    private var isRecording = false
    private var waiting: [CheckedContinuation<Bool, Never>] = []
    private var isMacOSBusy = false
    private var starts: [CheckedContinuation<Void, Never>] = []

    /// macOS is still changing the microphones after the dictation before: up to 0.9 s.
    func macOSIsBusy(_ busy: Bool) {
        isMacOSBusy = busy
        guard !busy else { return }
        starts.forEach { $0.resume() }
        starts = []
    }

    /// Sound of these levels in dBFS, 10 ms each.
    func hear(_ levels: [Double]) {
        for level in levels {
            let height = Float(pow(10, level / 20))
            if wake.hear(Array(repeating: height, count: MicrophoneWake.blockSamples)) {
                isAwake = true
                answer(true)
            }
        }
    }

    func startRecording() async throws -> URL {
        if isMacOSBusy { await withCheckedContinuation { starts.append($0) } }
        wake = MicrophoneWake()
        isAwake = false
        isRecording = true
        return URL(fileURLWithPath: "/tmp/waking-take.wav")
    }

    func waitUntilAwake() async -> Bool {
        if isAwake { return true }
        guard isRecording else { return false }
        return await withCheckedContinuation { waiting.append($0) }
    }

    func stopRecording() async throws -> (url: URL, duration: TimeInterval) {
        stopCount += 1
        isRecording = false
        answer(false)
        return (URL(fileURLWithPath: "/tmp/waking-take.wav"), 2)
    }

    func abortRecording() async {
        abortCount += 1
        isRecording = false
        answer(false)
    }

    private func answer(_ awake: Bool) {
        let waiting = waiting
        self.waiting = []
        for one in waiting { one.resume(returning: awake) }
    }
}

/// The panel says "listening" once the microphone hears, so whoever waits for
/// that loses no word. Nothing but the panel waits.
@MainActor
final class ListeningDotTests: XCTestCase {
    /// The built-in microphone in a quiet room: a moment of sound, nothing,
    /// and the room again from 180 ms on.
    private static let asleep: [Double] = [
        -64, -71, -82, -88, -96, -104, -114, -122, -129, -138, -147, -155,
        -162, -171, -180, -149, -112, -88,
    ]
    private static let room: [Double] = [-75, -67, -64, -63]

    private var capture: WakingCapture!
    private var inserter: FakeInserter!
    private var overlay: FakeOverlay!
    private var controller: DictationController!
    private var awakenings = 0

    override func setUp() async throws {
        capture = WakingCapture()
        inserter = FakeInserter()
        overlay = FakeOverlay()
        awakenings = 0
        controller = DictationController(
            capture: capture,
            transcribe: { _ in ASRResult(text: "hello", audioDuration: 2, processingDuration: 0.1) },
            inserter: inserter,
            overlay: overlay,
            sounds: FakeSounds()
        )
        controller.onMicrophoneAwake = { [weak self] in self?.awakenings += 1 }
    }

    private func settle() async {
        for _ in 0..<12 {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func begin(handsFree: Bool = false) async {
        controller.begin(handsFree: handsFree, isEnabled: true, isModelReady: true)
        await settle()
    }

    private func panel() async -> [DictationState] { await overlay.presentedStates }

    func testThePanelSaysListeningOnceTheMicrophoneHears() async {
        await begin()
        XCTAssertEqual(controller.state, .listening, "the take itself waits for nothing")
        await capture.hear(Self.asleep)
        await settle()
        var shown = await panel()
        XCTAssertEqual(shown, [.preparing])
        XCTAssertEqual(awakenings, 0)

        await capture.hear(Self.room)
        await settle()
        shown = await panel()
        XCTAssertEqual(shown, [.preparing, .listening])
        XCTAssertEqual(awakenings, 1)

        controller.stop()
        await settle()
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(inserted.count, 1)
        XCTAssertEqual(controller.state, .idle)
    }

    /// Right after a dictation the next one can begin late. Nobody may take that for listening:
    /// what is said before the sign is lost.
    func testALateStartNeverLooksLikeListening() async {
        await capture.macOSIsBusy(true)
        await begin()
        XCTAssertEqual(controller.state, .preparing)
        var shown = await panel()
        XCTAssertEqual(shown, [.preparing])

        await capture.macOSIsBusy(false)
        await settle()
        await capture.hear(Self.asleep)
        await settle()
        shown = await panel()
        XCTAssertEqual(shown, [.preparing], "the microphone is open and still hears nothing")
        XCTAssertEqual(awakenings, 0)

        await capture.hear(Self.room)
        await settle()
        shown = await panel()
        XCTAssertEqual(shown, [.preparing, .listening])
        XCTAssertEqual(awakenings, 1)
        controller.cancel()
        await settle()
    }

    func testAStopBeforeTheMicrophoneHearsEndsTheTakeAsAlways() async {
        await begin()
        await capture.hear(Array(Self.asleep.prefix(6)))
        controller.stop()
        XCTAssertEqual(controller.state, .transcribing)
        await settle()

        let shown = await panel()
        XCTAssertEqual(shown.first, .preparing)
        XCTAssertFalse(shown.contains(.listening), "the key is up: nobody may be asked to speak")
        XCTAssertTrue(shown.contains(.transcribing))
        let stops = await capture.stopCount
        let inserted = await inserter.insertedTexts
        XCTAssertEqual(stops, 1)
        XCTAssertEqual(inserted.count, 1)
        XCTAssertEqual(controller.state, .idle)
        XCTAssertEqual(awakenings, 0)
    }

    func testAPressShorterThanTheStartNeverShowsListening() async {
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        controller.stop()
        await settle()

        let shown = await panel()
        XCTAssertFalse(shown.contains(.listening))
        let stops = await capture.stopCount
        XCTAssertEqual(stops, 1)
        XCTAssertEqual(controller.state, .idle)
    }

    func testACancelBeforeTheMicrophoneHearsLeavesNothingBehind() async {
        await begin()
        await capture.hear(Array(Self.asleep.prefix(6)))
        controller.cancel()
        await settle()

        var shown = await panel()
        XCTAssertEqual(shown, [.preparing])
        let dismissals = await overlay.dismissCount
        let aborts = await capture.abortCount
        XCTAssertEqual(dismissals, 1)
        XCTAssertEqual(aborts, 1)
        XCTAssertEqual(controller.state, .idle)

        // The next take waits for its own microphone.
        await begin()
        shown = await panel()
        XCTAssertEqual(shown, [.preparing, .preparing])
        await capture.hear(Self.asleep + Self.room)
        await settle()
        shown = await panel()
        XCTAssertEqual(shown, [.preparing, .preparing, .listening])
        XCTAssertEqual(awakenings, 1)
        controller.cancel()
        await settle()
    }

    func testAMutedMicrophoneIsSaidToListenAfterTheLimit() async {
        await begin(handsFree: true)
        await capture.hear(Array(repeating: -.infinity, count: 39))
        await settle()
        var shown = await panel()
        XCTAssertEqual(shown, [.preparing])

        await capture.hear([-.infinity])
        await settle()
        shown = await panel()
        XCTAssertEqual(shown, [.preparing, .listening])

        controller.stopHandsFree()
        await settle()
        await controller.reaches(.idle)
        XCTAssertEqual(controller.state, .idle)
    }

    /// No frame ever comes. The panel keeps saying the microphone is being
    /// turned on, which is true, and the key ends the take.
    func testADeviceThatDeliversNothingCanBeStopped() async {
        await begin(handsFree: true)
        XCTAssertEqual(controller.state, .listening)
        controller.stopHandsFree()
        await settle()

        let shown = await panel()
        XCTAssertFalse(shown.contains(.listening))
        let stops = await capture.stopCount
        XCTAssertEqual(stops, 1)
        XCTAssertEqual(controller.state, .idle)
    }
}
