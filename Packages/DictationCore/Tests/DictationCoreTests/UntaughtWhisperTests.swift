@testable import DictationCore
import Foundation
import XCTest

/// Whoever taught Ramble no voice whispers beside colleagues, too. The microphones are aimed at
/// them all the same, and only Voice Lock had kept the second model from reading what they heard.
@MainActor
final class UntaughtWhisperTests: XCTestCase {
    private actor Microphone: AudioCapturing {
        let signs: AimSigns?, pieces: [(range: Range<Int>, signs: AimSigns)]
        private let file = URL(fileURLWithPath: "/tmp/fake-take.wav")
        init(_ signs: AimSigns?, _ pieces: [(range: Range<Int>, signs: AimSigns)]) { (self.signs, self.pieces) = (signs, pieces) }
        func startRecording() async throws -> URL { file }
        func stopRecording() async throws -> (url: URL, duration: TimeInterval) { (file, 4) }
        func freezeRecording() async throws -> CapturedRecording {
            var recording = CapturedRecording(url: file, duration: 4, samples: [Float](repeating: 0.05, count: 64_000))
            (recording.aimSigns, recording.pieceSigns) = (signs, pieces)
            return recording
        }
        func abortRecording() async {}
    }

    /// The first signs decide whether a whisper teaches its voice, and somebody else may speak in the next piece.
    func testAWhisperTeachesItsVoiceOnlyFromItsOwnPiece() throws {
        let signs = try XCTUnwrap(AimSigns([0, 1, 0, 0, 0, 0]))
        var take = CapturedRecording(url: URL(fileURLWithPath: "/tmp/fake-take.wav"), duration: 4, samples: [0.1, 0.2, 0.3, 0.4])
        XCTAssertEqual(take.firstPiece, [0.1, 0.2, 0.3, 0.4], "aimed as a whole")
        take.pieceSigns = [(0..<3, signs), (3..<4, signs)]
        XCTAssertEqual(take.firstPiece, [0.1, 0.2, 0.3])
        take.pieceSigns = [(1..<3, signs), (3..<4, signs)]
        XCTAssertEqual(take.firstPiece, [0.2, 0.3], "the piece before it has no signs: nobody knows whose it is")
        take.pieceSigns = [(5..<9, signs)]
        XCTAssertNil(take.firstPiece)
        take.pieceSigns = [(0..<9, signs)]
        XCTAssertEqual(take.firstPiece, [0.1, 0.2, 0.3, 0.4], "never more than there is")
    }

    private struct Take {
        var typed: [String] = [], finished: [FinishedTake] = [], notices: [DictationNotice] = []
    }

    private func dictate(
        _ signs: [Double]?, first: String, second: String?, knowsVoice: Bool? = false, isLocked: Bool = false,
        expectsEnglish: Bool = true, following: String?? = nil, pieces: [(range: Range<Int>, signs: AimSigns)] = []
    ) async throws -> Take {
        let inserter = FakeInserter()
        let heard = ASRResult(text: first, audioDuration: 4, processingDuration: 0, usedSpeakerConditioning: isLocked)
        let controller = DictationController(
            capture: Microphone(signs.flatMap { AimSigns($0) }, pieces), transcribe: { _ in heard }, transcribeSamples: { _ in heard },
            inserter: inserter, overlay: FakeOverlay(), sounds: FakeSounds(),
            disposer: RecordingFileDisposer(remove: { _ in }, exists: { _ in false }, intentPersistence: { $0 })
        )
        if let second {
            var ear = SecondEarSource(taught: [], readers: [.english: { _, _ in nil }], isEnglish: { !$0.contains("nicht") })
            ear.limit = { _ in .seconds(10) }
            ear.sureEnglish = { _ in
                second.split(separator: " ").enumerated().map { index, word in
                    TwoReaders.Word(text: String(word), certainty: 0.99, start: Double(index), end: Double(index) + 0.4)
                }
            }
            // Whom the taught ones follow has no say here.
            ear.followingEnglish = { _, _ in "nobody asked for this" }
            if let following { ear.followingAWhisper = { _, _, _ in following } }
            controller.secondEar = { ear }
        }
        controller.expectsEnglish = expectsEnglish
        if let knowsVoice { controller.knowsVoice = { knowsVoice } }
        var out = Take()
        controller.onFinishedTake = { out.finished.append($0); return true }
        controller.onNotice = { out.notices.append($0) }
        controller.begin(handsFree: false, isEnabled: true, isModelReady: true)
        for _ in 0..<20_000 where controller.state != .listening { try await Task.sleep(for: .milliseconds(3)) }
        controller.stop()
        for _ in 0..<20_000 where controller.state != .idle { try await Task.sleep(for: .milliseconds(3)) }
        XCTAssertEqual(controller.state, .idle)
        out.typed = await inserter.insertedTexts.map { $0.trimmingCharacters(in: .whitespaces) }
        return out
    }

    private let besideOthers = [1.0, 0, 0, 0, 0, -0.5], alone = [0.0, 1, 0, 0, 0, -0.5]

    func testAWhisperIsWrittenByTheSecondOneWithoutAVoiceLesson() async throws {
        for signs in [besideOthers, alone] {
            let take = try await dictate(signs, first: "send the blue file today", second: "Send the new file today.")
            XCTAssertEqual(take.typed, ["Send the new file today."], "\(signs)")
            XCTAssertEqual(take.finished.map(\.holdReason), [nil])
            // The first one heard nothing at all.
            let missed = try await dictate(signs, first: "", second: "Send the new file today.")
            XCTAssertEqual(missed.typed, ["Send the new file today."], "\(signs)")
        }
    }

    /// Beside loud colleagues the second one writes them down as well. Once somebody has
    /// whispered here, it follows that voice, and the first one, which knows nobody, has no say.
    func testTheLastWhisperLeadsTheNext() async throws {
        let crowd = "Send the new file did you see it today."
        let led = try await dictate(besideOthers, first: "did you see the game last night we ship on Monday", second: crowd, following: "Send the new file today.")
        XCTAssertEqual(led.typed, ["Send the new file today."])
        XCTAssertEqual(led.finished.map(\.holdReason), [nil])
        let missed = try await dictate(besideOthers, first: "", second: crowd, following: "Send the new file today.")
        XCTAssertEqual(missed.typed, ["Send the new file today."])
    }

    /// It only leads: where nobody has whispered yet, or the voice isn't found in this one,
    /// everything is as without it, and nothing waits.
    func testNothingIsLostWhereTheLastWhisperDoesNotHelp() async throws {
        for following in [String?.none, "", "..."] {
            for first in ["send the blue file today", ""] {
                let take = try await dictate(besideOthers, first: first, second: "Send the new file today.", following: .some(following))
                XCTAssertEqual(take.typed, ["Send the new file today."], "\(first) \(following ?? "nobody")")
                XCTAssertEqual(take.finished.map(\.holdReason), [nil])
            }
        }
        // Alone in the room nobody asks whom to follow.
        let quiet = try await dictate(alone, first: "send the blue file today", second: "Send the new file today.", following: "Something else entirely here.")
        XCTAssertEqual(quiet.typed, ["Send the new file today."])
    }

    /// The voice that leads can be found in a part of the whisper only, or be a colleague's.
    /// Of a short sentence fewer than half of the words are no better reading, they are a loss.
    func testTheLastWhisperSwallowsNoHalfASentence() async throws {
        for following in ["today.", "file today."] {
            for first in ["send the blue file today", ""] {
                let take = try await dictate(besideOthers, first: first, second: "Send the new file today.", following: following)
                XCTAssertEqual(take.typed, ["Send the new file today."], following)
                XCTAssertEqual(take.finished.map(\.holdReason), [nil])
            }
        }
    }

    /// A soft voice beside three colleagues: the free reading is four parts of theirs and one of
    /// the person's. So a whole sentence counts, however much the others said.
    func testASoftWhisperStandsAgainstALoudRoom() async throws {
        let room = "did you see the game last night no I was at the office"
        let led = try await dictate(besideOthers, first: "", second: room + " send her the file today", following: "Send her the file today.")
        XCTAssertEqual(led.typed, ["Send her the file today."])
    }

    func testWhatIsNoEnglishWhisperGoesOnAsEver() async throws {
        let aloud = try await dictate([0, 0, 1, 0, 0, -0.5], first: "Send the blue file today.", second: "Send the new file today.")
        XCTAssertEqual(aloud.typed, ["Send the blue file today."])
        let german = try await dictate(besideOthers, first: "Schick das heute nicht mehr.", second: "Shake that hooter.")
        XCTAssertEqual(german.typed, ["Schick das heute nicht mehr."])
        let unaimed = try await dictate(nil, first: "Send the blue file today.", second: "Send the new file today.")
        XCTAssertEqual(unaimed.typed, ["Send the blue file today."])
        let without = try await dictate(besideOthers, first: "Send the blue file today.", second: nil)
        XCTAssertEqual(without.typed, ["Send the blue file today."])
        // A Lock that is on, but took no part in this take, isn't the same as none.
        for knows in [true, nil] {
            let known = try await dictate(besideOthers, first: "Send the blue file today.", second: "Send the new file today.", knowsVoice: knows)
            XCTAssertEqual(known.typed, ["Send the blue file today."])
        }
    }

    /// Colleagues talk and the person says nothing. In whatever language that is, and with or
    /// without a second model, their words don't go in by themselves.
    func testWordsThatNobodySaidToThisMacWaitForAClick() async throws {
        let nobody = [0.0, 0, 0.001, 0, 0.999, -60]
        for (first, second) in [("Did you see the game last night?", "Did you see it?"), ("Das war gestern nicht so.", "That was."), ("We ship on Monday.", nil)] {
            let take = try await dictate(nobody, first: first, second: second)
            XCTAssertEqual(take.typed, [], first)
            XCTAssertEqual(take.finished.map(\.text), [first])
            XCTAssertEqual(take.finished.map(\.holdReason), [.unverifiedWhisper])
            XCTAssertEqual(take.finished.map(\.isOtherVoice), [true], "nothing learns from it")
            XCTAssertEqual(take.notices.first?.recoverableText, first)
        }
        // Aimed piece by piece, a take over 30 seconds.
        func pieces(_ last: [Double]) throws -> [(range: Range<Int>, signs: AimSigns)] {
            try [(range: 0..<32_000, signs: XCTUnwrap(AimSigns(nobody))), (range: 32_000..<64_000, signs: XCTUnwrap(AimSigns(last)))]
        }
        let long = try await dictate(nil, first: "We ship on Monday.", second: nil, pieces: pieces(nobody))
        XCTAssertEqual(long.typed, [])
        let spoken = try await dictate(nil, first: "We ship on Monday.", second: nil, pieces: pieces([0, 0, 1, 0, 0, 0]))
        XCTAssertEqual(spoken.typed, ["We ship on Monday."])
    }

    /// In a very quiet room the network takes an ordinary voice for nobody now and then, never as
    /// surely. With no Lock to say otherwise, the words go in.
    func testADoubtTakesNoWords() async throws {
        for signs in [[0, 0, 0, 0.02, 0.98, -0.1], [0, 0, 0, 0.4, 0.6, -12]] {
            let take = try await dictate(signs, first: "Send the blue file today.", second: "Send the new file today.")
            XCTAssertEqual(take.typed, ["Send the blue file today."], "\(signs)")
            XCTAssertEqual(take.finished.map(\.holdReason), [nil])
        }
    }
}
