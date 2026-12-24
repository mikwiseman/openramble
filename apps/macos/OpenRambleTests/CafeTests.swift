import AVFoundation
import DictationCore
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
        // Said in steps: in one expression a slow Mac gives up on its types.
        let turn = 440 * 2 * Double.pi / 16_000
        let tone: [Float] = (0..<32_000).map { place in Float(sin(Double(place) * turn)) * 2 }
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
        XCTAssertEqual(other(" . ")?.title, "Without your voice it would write nothing.")
        XCTAssertEqual(other(" . ")?.text, "")
        XCTAssertEqual(other("Once upon a time. Hello.")?.title, "Without your voice it would write this:")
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
}
