import XCTest
@testable import DictationCore

@MainActor
final class ShortSpeechTests: XCTestCase {
    private var archived = 0
    private var notices: [DictationNotice] = []
    private var locked = false

    private nonisolated static func sound(_ milliseconds: Int, peak: Float) -> [Float] {
        (0..<(milliseconds * 16)).map { peak * sin(Float($0) * 0.27) }
    }

    private func until(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("The take did not finish")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    private func take(
        _ samples: [Float]?, milliseconds: Int, conditioned: Bool = false,
        file: [Float]? = nil, held: TimeInterval = 0, keyDown: Duration = .zero, interrupt: Bool = false
    ) async throws {
        archived = 0
        notices = []
        locked = false
        let ready = Gate()
        await ready.open()
        let clock = SteppedDate()
        let capture = MilestoneCapture(
            samples: samples, duration: Double(milliseconds) / 1000, readable: ready, durable: ready
        )
        let inserter = FakeInserter()
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw AudioCaptureError.notRecording },
            transcribeSamples: { _ in
                XCTAssertGreaterThanOrEqual(milliseconds, 350)
                return ASRResult(text: "", audioDuration: 1, processingDuration: 0.1, usedSpeakerConditioning: conditioned)
            }, readSamples: { _ in file ?? [] }, inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(),
            now: { clock.now }
        )
        controller.historyEndsWithApp = { false }
        controller.onNotice = { self.notices.append($0) }
        controller.onTakeFinished = { text, url, _, leftOut, _ in
            XCTAssertTrue(text.isEmpty)
            XCTAssertEqual(url, capture.fileURL)
            self.archived += 1
            self.locked = leftOut
            return true
        }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        try await until { controller.state == .listening }
        clock.advance(held)
        if keyDown > .zero { try await Task.sleep(for: keyDown) }
        if interrupt { controller.preserveActiveRecording(reason: "Device removed") }
        else { controller.stop() }
        try await until { controller.state == .idle }
        let inserted = await inserter.insertedTexts
        XCTAssertTrue(inserted.isEmpty)
    }

    /// A real microphone always hears the room. A touched key leaves no row in
    /// History and no message, however loud the room was.
    func testATouchedKeyLeavesNothingEvenWithSound() async throws {
        for length in [120, 249, 250, 320] {
            for peak: Float in [0.002, 0.3] {
                try await take(Self.sound(length, peak: peak), milliseconds: length, held: 0.4)
                XCTAssertEqual(archived, 0)
                XCTAssertTrue(notices.isEmpty)
            }
        }
    }

    func testAShortPieceOfALongHoldGoesToHistory() async throws {
        for length in [120, 249, 250, 320] {
            try await take(Self.sound(length, peak: 0.05), milliseconds: length, held: 2)
            XCTAssertEqual(archived, 1)
            XCTAssertEqual(notices.first?.wordsDidNotLand, true)
        }
        try await take(nil, milliseconds: 210, file: Self.sound(210, peak: 0.05), held: 2)
        XCTAssertEqual(archived, 1)
    }

    /// The recording is short because the microphone opened late, so the hold
    /// counts from the key.
    func testTheHoldCountsFromTheKeyWhenTheMicrophoneOpensLate() async throws {
        try await take(Self.sound(210, peak: 0.05), milliseconds: 210, keyDown: .milliseconds(1_600))
        XCTAssertEqual(archived, 1)
    }

    func testAQuietRoomAfterALongHoldIsAnInputThatGaveNothing() async throws {
        try await take(Self.sound(210, peak: 0.002), milliseconds: 210, held: 2)
        XCTAssertEqual(archived, 0)
        XCTAssertEqual(notices.map(\.reason), [.silentInput])
    }

    /// The model writes speech down at far lower peaks. A take that gave it no
    /// word and never got louder than this heard the room.
    func testAQuietRoomIsNotKept() async throws {
        for peak: Float in [0.0008, 0.005, 0.015] {
            try await take(Self.sound(1000, peak: peak), milliseconds: 1000, held: 1)
            XCTAssertEqual(archived, 0)
            XCTAssertEqual(notices.map(\.kind), [.warning])
        }
    }

    func testSoundWithoutWordsIsKeptWithAndWithoutConditioning() async throws {
        for conditioned in [true, false] {
            try await take(Self.sound(1000, peak: 0.05), milliseconds: 1000, conditioned: conditioned, held: 1)
            XCTAssertEqual(archived, 1)
            XCTAssertEqual(locked, conditioned)
        }
    }

    func testAnInterruptedPieceIsKept() async throws {
        try await take(Self.sound(320, peak: 0.05), milliseconds: 320, interrupt: true)
        XCTAssertEqual(archived, 1)
    }

    func testAnEmptyTapStillVanishes() async throws {
        try await take(Array(repeating: 0, count: 120 * 16), milliseconds: 120)
        XCTAssertEqual(archived, 0)
        XCTAssertTrue(notices.isEmpty)
    }
}
