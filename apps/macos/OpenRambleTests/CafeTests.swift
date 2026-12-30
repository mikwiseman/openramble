import AVFoundation
import DictationCore
import LocalASR
import XCTest

/// The café after the lesson: its two sounds, and what stands under the text.
@MainActor
final class CafeTests: XCTestCase {
    private var harness: AppHarness!

    override func setUp() async throws { harness = try AppHarness() }
    override func tearDown() async throws { harness.tearDown() }

    func testBothCafesAreInTheAppAndLoudEnough() {
        for language in [AppLanguage.english, .russian] {
            let cafe = CafeSound.recording(for: language)
            XCTAssertEqual(Double(cafe.count) / 16_000, 13, accuracy: 0.1, "\(language)")
            let loudness = (cafe.reduce(0) { $0 + $1 * $1 } / Float(max(cafe.count, 1))).squareRoot()
            XCTAssertEqual(loudness, 0.036, accuracy: 0.02, "\(language): the stranger sits at the next table")
        }
    }

    func testTheMixCanBePlayedWithoutAFile() throws {
        let step = 440 * 2 * Double.pi / 16_000
        let tone: [Float] = (0..<32_000).map { 2 * Float(sin(Double($0) * step)) }
        let player = try AVAudioPlayer(data: CafeSound.file(of: tone))
        XCTAssertEqual(player.duration, 2, accuracy: 0.01)
        XCTAssertEqual(player.numberOfChannels, 1)
        XCTAssertEqual(player.format.sampleRate, 16_000)
    }

    func testWhatStandsUnderTheText() {
        func other(_ without: String) -> (title: String, text: String)? {
            CafeVisit(withVoice: "Hello, my name is Ramble.", without: without, sound: []).other
        }
        XCTAssertNil(other("hello my name is Ramble"), "a comma is not worth showing")
        XCTAssertEqual(other(" . ")?.title, "If Ramble didn’t know your voice, it would write nothing.")
        XCTAssertEqual(other(" . ")?.text, "")
        XCTAssertEqual(other("Once upon a time. Hello.")?.title, "If Ramble didn’t know your voice, it would write this:")
        XCTAssertEqual(other("Once upon a time. Hello.")?.text, "Once upon a time. Hello.")
    }

    /// The model was never taught the name, and in Russian wrote "вам бал"
    /// for it, also in a quiet room.
    func testTheCafeShowsLinesWithoutTheNameRamble() {
        XCTAssertEqual(ReadLine.readAloudLines.count, 4)
        XCTAssertFalse(ReadLine.readAloudLines.prefix(2).contains { $0.contains("Ramble") })
    }

    func testThereIsNoCafeWithoutALesson() async {
        let state = harness.makeState()
        await state.refreshModelState()
        XCTAssertFalse(state.canVisitCafe)
        await state.visitCafe()
        XCTAssertNil(state.cafeVisit)
    }

    func testLeavingThePageForgetsTheCafe() {
        let state = harness.makeState()
        state.cafeVisit = CafeVisit(withVoice: "Hello.", without: "", sound: [0])
        state.forgetLesson()
        XCTAssertNil(state.cafeVisit)
    }

    func testWhatsNewCafeDemoWorksWithEveryoneHereAndDistinguishesFilterFailureFromShortSpeech() async throws {
        let originalLanguage = L10n.shared.language
        L10n.shared.language = .english
        defer { L10n.shared.language = originalLanguage }

        try harness.installModelMarker()
        try harness.installDiarizationModelMarker()
        let recognizer = ReadinessControlledRecognizer(hasSpeakerConditioning: true)
        await recognizer.setNextSamples([
            ASRResult(text: "Own words.", audioDuration: 5, processingDuration: 0),
            ASRResult(text: "Stranger and own words.", audioDuration: 5, processingDuration: 0),
        ])
        harness.recognizer = recognizer

        let state = harness.makeState()
        await state.refreshModelState()
        for _ in 0..<12_000 where !state.isEngineReady {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(state.isEngineReady)

        let unit = [Float](repeating: 1 / 16, count: VoiceLockGate.embeddingDimension)
        let profile = VoiceLockProfile(
            embedding: unit, enrolledSeconds: 15, sampleCount: 5, enrolledDeviceUID: nil
        )
        state.voiceLockProfiles = ["cafe-test": profile]
        state.voiceLockEnabled = false
        XCTAssertTrue(state.knowsVoice)
        XCTAssertFalse(state.isVoiceLockActive)

        let conditioning = try XCTUnwrap(SpeakerConditioning(ownerEmbedding: unit))
        state.personInSound = { _ in conditioning }

        let speech = MadeUpVoice.samples(seconds: 5, seed: 7)
        let ordinaryDictationVoice = await state.prepareSpeakerConditioningForCurrentTake(samples: speech)
        XCTAssertNil(ordinaryDictationVoice, "ordinary dictation still respects Everyone")

        let demo = WhatsNewCafeDemo()
        await demo.mix(speech, with: state)
        if case let .result(visit) = demo.phase {
            XCTAssertEqual(visit.withVoice, "Own words.")
            XCTAssertEqual(visit.other?.text, "Stranger and own words.")
        } else {
            XCTFail("expected café result with Everyone, got \(demo.phase)")
        }
        XCTAssertFalse(state.voiceLockEnabled, "café demo must not flip Everyone")

        // A voice-filter failure on a full clip must not be reported as too short.
        state.personInSound = { _ in nil }
        await demo.mix(speech, with: state)
        XCTAssertEqual(demo.phase, .failed)

        // Genuinely short or silent clips still report too short.
        await demo.mix(MadeUpVoice.samples(seconds: 1, seed: 7), with: state)
        XCTAssertEqual(demo.phase, .tooShort)

        await demo.mix([Float](repeating: 0, count: 80_000), with: state)
        XCTAssertEqual(demo.phase, .tooShort)
    }
}
