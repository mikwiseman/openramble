import XCTest
@testable import DictationCore

@MainActor
final class ShortSpeechTests: XCTestCase {
    private var archived = 0
    private var notices: [DictationNotice] = []
    private var locked = false

    private nonisolated static func sound(_ milliseconds: Int, peak: Float = 0.015) -> [Float] {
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
        file: [Float]? = nil, interrupt: Bool = false
    ) async throws {
        archived = 0
        notices = []
        locked = false
        let ready = Gate()
        await ready.open()
        let capture = MilestoneCapture(
            samples: samples, duration: Double(milliseconds) / 1000, readable: ready, durable: ready
        )
        let inserter = FakeInserter()
        let controller = DictationController(
            capture: capture, transcribe: { _ in throw AudioCaptureError.notRecording },
            transcribeSamples: { _ in
                XCTAssertGreaterThanOrEqual(milliseconds, 350)
                return ASRResult(text: "", audioDuration: 1, processingDuration: 0.1, usedSpeakerConditioning: conditioned)
            }, readSamples: { _ in file ?? [] }, inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds()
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
        if interrupt { controller.preserveActiveRecording(reason: "Device removed") }
        else { controller.stop() }
        try await until { controller.state == .idle }
        let inserted = await inserter.insertedTexts
        XCTAssertTrue(inserted.isEmpty)
    }

    func testSpeechBelowTheEngineMinimumGoesToHistoryEvenInsideATap() async throws {
        for length in [120, 249, 250, 320] {
            try await take(Self.sound(length), milliseconds: length)
            XCTAssertEqual(archived, 1)
            XCTAssertEqual(notices.first?.wordsDidNotLand, true)
        }
    }

    func testWhispersAreKeptWithAndWithoutConditioning() async throws {
        for conditioned in [true, false] {
            for peak: Float in [0.015, 0.005, 0.0008] {
                try await take(Self.sound(1000, peak: peak), milliseconds: 1000, conditioned: conditioned)
                XCTAssertEqual(archived, 1)
                XCTAssertEqual(locked, conditioned)
            }
        }
    }

    func testFileOnlyFragmentAndInterruptedSpeechAreKept() async throws {
        try await take(nil, milliseconds: 210, file: Self.sound(210))
        XCTAssertEqual(archived, 1)
        try await take(Self.sound(320), milliseconds: 320, interrupt: true)
        XCTAssertEqual(archived, 1)
    }

    func testAnEmptyTapStillVanishes() async throws {
        try await take(Array(repeating: 0, count: 120 * 16), milliseconds: 120)
        XCTAssertEqual(archived, 0)
        XCTAssertTrue(notices.isEmpty)
    }
}
