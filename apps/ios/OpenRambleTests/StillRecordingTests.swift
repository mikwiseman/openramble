import AVFoundation
import XCTest
@testable import OpenRamble

/// A long take asks "Still recording?" after two quiet minutes, stops itself
/// only when nobody answers, keeps the part with sound, and one tap goes on.
@MainActor
final class StillRecordingTests: XCTestCase {
    func testNobodyAnsweringStopsKeepsTheSoundAndOffersToContinue() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        app.watchesQuietWhileRecording = false
        rig.recorder.seconds = 30
        await app.start()
        let id = try XCTUnwrap(app.recordingID)

        await app.observeQuiet(at: 3, heard: true)
        await app.observeQuiet(at: 60, heard: false)
        XCTAssertNil(app.notice, "a minute of quiet is not worth a question")
        await app.observeQuiet(at: 130, heard: false)
        XCTAssertEqual(app.notice, .stillRecording)
        await app.observeQuiet(at: 400, heard: false)
        XCTAssertTrue(app.isRecording, "it waits five minutes for an answer")
        await app.observeQuiet(at: 430, heard: false)

        XCTAssertFalse(app.isRecording)
        let take = try XCTUnwrap(rig.store.take(id))
        XCTAssertEqual(take.duration, 5, accuracy: 0.01, "the last sound plus two seconds")
        let audio = try XCTUnwrap(rig.store.audioURL(for: take))
        XCTAssertEqual(Double(try AVAudioFile(forReading: audio).length) / 16_000, 5, accuracy: 0.01)
        XCTAssertEqual(app.notice, .quietStop(id))

        await app.continueAfterQuietStop(id)
        XCTAssertTrue(app.isRecording)
        XCTAssertNil(app.notice)
        await app.finish()
    }

    /// Ten minutes of pause are not ten minutes of quiet: the recording once
    /// stopped itself a second after Resume.
    func testAPauseIsNotQuiet() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        app.watchesQuietWhileRecording = false
        await app.start()
        let began = Date.now
        await app.observeQuiet(at: app.quietClock(at: began.addingTimeInterval(80)), heard: true)
        await app.observeQuiet(at: app.quietClock(at: began.addingTimeInterval(201)), heard: false)
        XCTAssertEqual(app.notice, .stillRecording)

        app.pauseRecording(at: began.addingTimeInterval(210))
        app.resumeRecording(at: began.addingTimeInterval(810))
        XCTAssertEqual(app.quietClock(at: began.addingTimeInterval(811)), 211, accuracy: 1)
        await app.observeQuiet(at: app.quietClock(at: began.addingTimeInterval(811)), heard: false)
        XCTAssertTrue(app.isRecording)
        XCTAssertNil(app.notice)
        // It asks again two quiet minutes later, and waits for the answer.
        await app.observeQuiet(at: app.quietClock(at: began.addingTimeInterval(931)), heard: false)
        XCTAssertEqual(app.notice, .stillRecording)
        XCTAssertTrue(app.isRecording)
        await app.finish()
    }

    func testKeepGoingHidesTheQuestionAndAnAnswerIsNeverFollowedByAStop() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        app.watchesQuietWhileRecording = false
        await app.start()
        await app.observeQuiet(at: 1, heard: true)
        await app.observeQuiet(at: 125, heard: false)
        XCTAssertEqual(app.notice, .stillRecording)
        app.keepRecording()
        XCTAssertNil(app.notice)
        await app.observeQuiet(at: 400, heard: false)
        XCTAssertTrue(app.isRecording)
        await app.finish()
    }

    /// VoiceOver's voice would reach the open microphone and count as sound,
    /// which takes the question back. Everything else there is to say is said.
    func testVoiceOverSaysEveryNoticeExceptTheQuestion() {
        XCTAssertNil(Dictation.Notice.stillRecording.spoken)
        let others: [Dictation.Notice] = [.copied, .microphoneDenied, .discardUndo, .message("Nothing new heard."), .quietStop(UUID())]
        for notice in others {
            XCTAssertNotEqual(notice.spoken ?? "", "", "\(notice)")
        }
    }

    func testSoundTakesTheQuestionBack() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        app.watchesQuietWhileRecording = false
        await app.start()
        await app.observeQuiet(at: 1, heard: true)
        await app.observeQuiet(at: 125, heard: false)
        XCTAssertEqual(app.notice, .stillRecording)
        await app.observeQuiet(at: 126, heard: true)
        XCTAssertNil(app.notice)
        await app.finish()
    }

    /// Stopping, by any way, takes the question away.
    func testStoppingTakesTheQuestionAway() async throws {
        let rig = await Rig(autoCopy: { _ in })
        defer { rig.clean() }
        let app = rig.dictation
        app.watchesQuietWhileRecording = false
        await app.start()
        await app.observeQuiet(at: 1, heard: true)
        await app.observeQuiet(at: 125, heard: false)
        await app.finish()
        XCTAssertNotEqual(app.notice, .stillRecording)
    }

    func testCuttingAWaveKeepsItsStartAndPlays() throws {
        let url = URL.temporaryDirectory.appending(path: "cut-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try WaveFileWriter(url: url)
        try writer.append(speech(seconds: 2).map(WaveFileWriter.stored))
        try writer.append(quiet(seconds: 8).map(WaveFileWriter.stored))
        writer.close()
        XCTAssertEqual(try WaveFileWriter.cut(url, keepingSeconds: 3), 3, accuracy: 0.001)
        let file = try AVAudioFile(forReading: url)
        XCTAssertEqual(file.length, 48_000)
        XCTAssertEqual(try WaveFileWriter.cut(url, keepingSeconds: 90), 3, accuracy: 0.001, "a cut past the end changes nothing")
    }
}
