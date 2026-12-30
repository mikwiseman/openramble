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
        let deadline = ContinuousClock.now + .seconds(60)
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
        file: [Float]? = nil, interrupt: Bool = false, held: Duration? = nil,
        keyDown: Duration = .zero, handsFree: Bool = false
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
            }, readSamples: { _ in file ?? [] }, inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(),
            recoveryForegroundGrace: .seconds(20)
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
        if keyDown > .zero { try await Task.sleep(for: keyDown) }
        if interrupt { controller.preserveActiveRecording(reason: "Device removed") }
        else if handsFree {
            controller.promoteToHandsFree()
            controller.stopHandsFree()
        } else if let held {
            let up = ContinuousClock.now
            controller.stop(releasedAt: up, pressedAt: up - held)
        } else { controller.stop() }
        try await until { controller.state == .idle }
        let inserted = await inserter.insertedTexts
        XCTAssertTrue(inserted.isEmpty)
    }

    /// A tap leaves no row in History and no message, however loud the room was.
    func testATouchedKeyLeavesNothingEvenWithSound() async throws {
        for length in [120, 249] {
            for peak: Float in [0.0008, 0.015, 0.3] {
                for held: Duration? in [nil, .milliseconds(400), .milliseconds(1_400)] {
                    try await take(Self.sound(length, peak: peak), milliseconds: length, held: held)
                    XCTAssertEqual(archived, 0, "\(length) \(peak)")
                    XCTAssertTrue(notices.isEmpty, "\(length) \(peak)")
                }
            }
        }
        try await take(Self.sound(320), milliseconds: 320, held: .milliseconds(249))
        XCTAssertTrue(notices.isEmpty)
    }

    func testAShortTakeWithSoundAsksForALongerHold() async throws {
        let hint = DictationNotice(kind: .info, message: "Too short. Hold the key a little longer.")
        for length in [250, 300, 349] {
            for peak: Float in [0.0008, 0.015, 0.3] {
                try await take(Self.sound(length, peak: peak), milliseconds: length, held: .milliseconds(length))
                XCTAssertEqual(archived, 0)
                XCTAssertEqual(notices, [hint], "\(length) \(peak)")
            }
        }
        try await take(Self.sound(300), milliseconds: 300, held: .milliseconds(1_499))
        XCTAssertEqual(notices, [hint])
        try await take(nil, milliseconds: 300, file: Self.sound(300))
        XCTAssertEqual(notices, [hint])
        try await take(nil, milliseconds: 300)
        XCTAssertTrue(notices.isEmpty)
        try await take(Self.sound(350, peak: 0.3), milliseconds: 350)
        XCTAssertEqual(archived, 1)
        XCTAssertFalse(notices.contains(hint))
    }

    func testStoppingHandsFreeNeverAsksForALongerHold() async throws {
        try await take(Self.sound(300, peak: 0.3), milliseconds: 300, handsFree: true)
        XCTAssertTrue(notices.isEmpty)
        XCTAssertEqual(archived, 0)
    }

    /// The microphone opened late: the hold counts from the key.
    func testAShortPieceOfALongHoldGoesToHistory() async throws {
        for length in [120, 249, 250, 320] {
            try await take(Self.sound(length), milliseconds: length, held: .milliseconds(1_500))
            XCTAssertEqual(archived, 1)
            XCTAssertEqual(notices.first?.wordsDidNotLand, true)
        }
    }

    func testWhispersAreKeptAfterARealHoldAndWhereTheLockLeftThemOut() async throws {
        for peak: Float in [0.015, 0.005, 0.0008] {
            for conditioned in [true, false] {
                try await take(Self.sound(1600, peak: peak), milliseconds: 1600, conditioned: conditioned)
                XCTAssertEqual(archived, 1)
                XCTAssertEqual(locked, conditioned)
            }
            try await take(Self.sound(1000, peak: peak), milliseconds: 1000, conditioned: true)
            XCTAssertEqual(archived, 1)
        }
    }

    func testAQuietRoomAfterAShortHoldIsSilence() async throws {
        for peak: Float in [0.015, 0.005, 0.0008] {
            try await take(Self.sound(1000, peak: peak), milliseconds: 1000)
            XCTAssertEqual(archived, 0)
            XCTAssertEqual(notices.map(\.kind), [.warning])
        }
        try await take(Self.sound(1000, peak: 0.05), milliseconds: 1000)
        XCTAssertEqual(archived, 1)
    }

    /// A word said very softly is under the level of speech, too. It is no silence, whether
    /// the key was down for one second or for two.
    func testAWordSaidVerySoftlyIsKeptAfterAShortHold() async throws {
        var word = Self.sound(1000, peak: 0.0008)
        for i in 5_000..<9_800 { word[i] *= 5 }
        try await take(word, milliseconds: 1000)
        XCTAssertEqual(archived, 1)
        XCTAssertEqual(notices.map(\.message), ["Too quiet to hear. The recording is in Ramble."])
        XCTAssertEqual(notices.map(\.kind), [.info])

        // A key that clicks is no word.
        var click = Self.sound(1000, peak: 0.0008)
        for i in 5_000..<5_800 { click[i] *= 20 }
        try await take(click, milliseconds: 1000)
        XCTAssertEqual(archived, 0)
    }

    /// The recording is short because the microphone opened late. Without a time
    /// from the keyboard the hold counts from the start of the take.
    func testTheHoldCountsFromTheKeyWhenTheMicrophoneOpensLate() async throws {
        try await take(Self.sound(210, peak: 0.05), milliseconds: 210, keyDown: .milliseconds(1_600))
        XCTAssertEqual(archived, 1)
    }

    func testSoundWithoutWordsIsKeptWithAndWithoutConditioning() async throws {
        for conditioned in [true, false] {
            try await take(Self.sound(1000, peak: 0.05), milliseconds: 1000, conditioned: conditioned, held: .seconds(1))
            XCTAssertEqual(archived, 1)
            XCTAssertEqual(locked, conditioned)
        }
    }

    func testFileOnlyFragmentAndInterruptedSpeechAreKept() async throws {
        try await take(nil, milliseconds: 210, file: Self.sound(210), held: .seconds(2))
        XCTAssertEqual(archived, 1)
        try await take(Self.sound(320), milliseconds: 320, interrupt: true)
        XCTAssertEqual(archived, 1)
        XCTAssertEqual(notices.map(\.message), ["Device removed"])
    }

    func testThePhysicalHoldDecidesDespiteTheDoubleTapTimerAndALateStart() async throws {
        let blank = [Float](repeating: 0, count: 5120)
        try await take(blank, milliseconds: 320, held: .milliseconds(249))
        XCTAssertTrue(notices.isEmpty)
        try await take([], milliseconds: 0, held: .milliseconds(250))
        XCTAssertEqual(notices.first?.reason, .silentInput)
        try await take(Self.sound(320), milliseconds: 320, held: .milliseconds(1_700))
        XCTAssertEqual(archived, 1)
    }

    func testOnlyAnEmptyTapVanishes() async throws {
        for length in [120, 249, 250, 320] {
            try await take(Array(repeating: 0, count: length * 16), milliseconds: length)
            XCTAssertEqual(archived, 0)
            XCTAssertEqual(notices.compactMap(\.reason), length < 250 ? [] : [.silentInput])
            XCTAssertEqual(notices.count, length < 250 ? 0 : 1)
        }
    }
}
