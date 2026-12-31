import AVFoundation
import CoreVideo
import DictationAudio
import XCTest

/// Render the production playback graph into stereo PCM: checking pan or
/// channel counts alone would still pass while one ear stayed silent.
@MainActor
final class RecordingPlayerTests: XCTestCase {
    private var directory: URL!
    private var engine: AVAudioEngine!
    private var player: RecordingPlayer!
    private let rate = 16_000

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "recording-player-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        engine = AVAudioEngine()
        player = RecordingPlayer(engine: engine)
        let stereo = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 2))
        try engine.enableManualRenderingMode(.offline, format: stereo, maximumFrameCount: 1_024)
    }

    override func tearDown() async throws {
        player.unload()
        player = nil
        engine = nil
        try? FileManager.default.removeItem(at: directory)
    }

    /// Mic only, system only, then both. The same loud signal on both
    /// sources also catches a mix that adds them without clipping headroom.
    private func recording() throws -> URL {
        let writer = MeetingWriter(directory: directory)
        try writer.open()
        let tone = (0..<rate).map { Float(sin(Double($0) * 0.05)) * 0.9 }
        let silence = [Float](repeating: 0, count: rate)
        try writer.append(microphone: tone, system: silence)
        try writer.append(microphone: silence, system: tone)
        try writer.append(microphone: tone, system: tone)
        try writer.finish()
        return writer.audioURL
    }

    /// A sound of this length, loud to its end, in a file of its own.
    private func sound(_ name: String, seconds: Int) throws -> URL {
        let folder = directory.appending(path: name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let writer = MeetingWriter(directory: folder)
        try writer.open()
        let tone = (0..<(seconds * rate)).map { Float(sin(Double($0) * 0.05)) * 0.9 }
        try writer.append(microphone: tone, system: tone)
        try writer.finish()
        return writer.audioURL
    }

    /// Two seconds of a grey screen.
    private nonisolated static func film(in folder: URL) async throws -> URL {
        let writer = try ScreenMovieWriter(url: folder.appending(path: "film.mp4"), width: 320, height: 180)
        var made: CVPixelBuffer?
        let attributes: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]]
        CVPixelBufferCreate(kCFAllocatorDefault, 320, 180, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &made)
        let frame = try XCTUnwrap(made)
        let second = [Float](repeating: 0.1, count: 16_000)
        for index in 0..<2 {
            XCTAssertTrue(writer.appendVideo(frame, at: CMTime(value: CMTimeValue(index), timescale: 1)))
            XCTAssertTrue(writer.appendAudio(microphone: second, system: [], startFrame: index * 16_000))
        }
        try await writer.finish()
        return writer.outputURL
    }

    /// `dataPlayedBack` follows the output device's clock, which offline
    /// renders do not have, so an end is waited for on the real output, muted.
    private func playOnTheRealOutput() throws {
        engine.disableManualRenderingMode()
        guard engine.outputNode.outputFormat(forBus: 0).sampleRate > 0 else {
            throw XCTSkip("No audio output device")
        }
    }

    private func wait(_ time: Duration = .seconds(5), until done: () -> Bool) async throws {
        let deadline = ContinuousClock.now + time
        while !done(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    }

    private func render(seconds: Double) throws -> [[Float]] {
        let frames = Int(seconds * Double(rate))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 1_024))
        var result = [[Float](), [Float]()]
        var retries = 0
        while result[0].count < frames {
            let count = AVAudioFrameCount(min(1_024, frames - result[0].count))
            let status = try engine.renderOffline(count, to: buffer)
            if status == .cannotDoInCurrentContext, retries < 100 {
                retries += 1
                continue
            }
            XCTAssertEqual(status, .success)
            guard status == .success, buffer.frameLength > 0 else { break }
            for channel in 0..<2 {
                result[channel] += UnsafeBufferPointer(start: buffer.floatChannelData![channel], count: Int(buffer.frameLength))
            }
        }
        XCTAssertEqual(result[0].count, frames)
        return result
    }

    private func assertCentered(_ samples: [[Float]], file: StaticString = #filePath, line: UInt = #line) {
        let peak = samples[0].map(abs).max() ?? 0
        XCTAssertGreaterThan(peak, 0.2, "speech must be audible", file: file, line: line)
        XCTAssertLessThan(peak, 1, "simultaneous voices must not clip", file: file, line: line)
        let difference = zip(samples[0], samples[1]).map { abs($0 - $1) }.max() ?? 1
        XCTAssertLessThan(difference, 0.0001, "both ears must hear the same mix", file: file, line: line)
    }

    func testMicrophoneSystemAndBothPlayInBothEarsWithoutClipping() throws {
        player.load(id: UUID(), url: try recording())
        XCTAssertEqual(player.duration, 3, accuracy: 0.001)
        player.toggle()
        let audio = try render(seconds: 3)
        for second in 0..<3 {
            let range = (second * rate + 4_000)..<(second * rate + 12_000)
            assertCentered(audio.map { Array($0[range]) })
        }
    }

    /// Every page that opens loads its sound. On a Mac whose sound output did
    /// not answer the window stood still from then on.
    func testOnlyPlayAsksForTheSoundOutput() throws {
        let engine = AVAudioEngine()
        let player = RecordingPlayer(engine: engine)
        let own = engine.attachedNodes
        let url = try recording()
        player.load(id: UUID(), url: url)
        player.seek(to: 1.25)
        XCTAssertEqual(player.duration, 3, accuracy: 0.001)
        XCTAssertEqual(player.currentTime, 1.25, accuracy: 0.001)
        player.load(id: UUID(), url: url)
        player.unload()
        XCTAssertEqual(engine.attachedNodes, own, "the mixer and the output come with the first Play")
    }

    /// Play on a Mac whose sound output did not answer held the whole window,
    /// for minutes. What is pressed meanwhile counts, and nothing sounds after
    /// a pause.
    func testTheWindowLivesOnWhileTheOutputIsAsked() async throws {
        let answer = DispatchSemaphore(value: 0)
        let asked = expectation(description: "asked once"), answered = expectation(description: "answered")
        let engine = AVAudioEngine()
        let player = RecordingPlayer(engine: engine, speakers: Speakers { way in
            asked.fulfill()
            answer.wait()
            answered.fulfill()
            return false
        })
        player.load(id: UUID(), url: try recording())
        player.seek(to: 1)
        player.toggle()
        XCTAssertTrue(player.isPlaying)
        XCTAssertEqual(player.currentTime, 1)
        await fulfillment(of: [asked], timeout: 5)

        player.seek(to: 2)
        XCTAssertTrue(player.isPlaying)
        XCTAssertEqual(player.currentTime, 2)
        player.toggle()
        XCTAssertFalse(player.isPlaying)
        player.toggle()
        player.playSlice(range: 0.5..<1)
        XCTAssertTrue(player.isPlaying)
        XCTAssertEqual(player.currentTime, 0.5)
        player.pause()

        answer.signal()
        await fulfillment(of: [answered], timeout: 5)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(player.isPlaying, "the pause was the last word")
        XCTAssertFalse(player.failedToLoad, "nobody waits for a sound")
    }

    func testAnOutputThatDoesNotAnswerIsSaid() async throws {
        let answer = DispatchSemaphore(value: 0)
        defer { answer.signal() }
        let player = RecordingPlayer(engine: AVAudioEngine(), speakers: Speakers(patience: .milliseconds(50)) { _ in
            answer.wait()
            return false
        })
        player.load(id: UUID(), url: try recording())
        player.toggle()
        XCTAssertFalse(player.failedToLoad)
        try await wait { player.failedToLoad }
        XCTAssertTrue(player.failedToLoad)
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.currentTime, 0)
    }

    /// Headphones that come and go stop the sound the moment it runs. It is
    /// asked for again, and not for ever.
    func testAnOutputThatStopsAtOnceIsSaid() async throws {
        let player = RecordingPlayer(engine: AVAudioEngine(), speakers: Speakers(patience: .milliseconds(200)) { _ in
            Thread.sleep(forTimeInterval: 0.02)
            return true
        })
        player.load(id: UUID(), url: try recording())
        player.toggle()
        try await wait(.seconds(2)) { player.failedToLoad }
        XCTAssertTrue(player.failedToLoad)
        XCTAssertFalse(player.isPlaying)
    }

    /// The place that was asked for last is the one that is heard.
    func testASlowOutputStartsAtTheLastPlace() async throws {
        try playOnTheRealOutput()
        let answer = DispatchSemaphore(value: 0)
        let open = Speakers().open
        let engine = AVAudioEngine()
        engine.mainMixerNode.outputVolume = 0
        let player = RecordingPlayer(engine: engine, speakers: Speakers { way in
            answer.wait()
            return open(way)
        })
        defer { player.unload() }
        player.load(id: UUID(), url: try recording())
        player.toggle()
        player.seek(to: 2.75)
        // Another sound is opened before the first was heard.
        player.load(id: UUID(), url: try sound("whole", seconds: 2))
        player.seek(to: 1.75)
        player.toggle()
        answer.signal()
        answer.signal()
        try await wait { !player.isPlaying }
        XCTAssertFalse(player.isPlaying, "it was played to its end")
        XCTAssertFalse(player.failedToLoad)
        XCTAssertEqual(player.currentTime, 2)
    }

    func testPauseResumeAndSeekKeepPositionAndCenteredAudio() throws {
        player.load(id: UUID(), url: try recording())
        player.toggle()
        _ = try render(seconds: 0.25)
        player.pause()
        XCTAssertFalse(player.isPlaying)
        XCTAssertFalse(engine.isRunning, "a paused player should stop rendering")
        XCTAssertEqual(player.currentTime, 0.25, accuracy: 0.07)

        player.toggle()
        assertCentered(try render(seconds: 0.25))
        player.pause()
        XCTAssertEqual(player.currentTime, 0.5, accuracy: 0.07)

        player.seek(to: 1.25)
        XCTAssertEqual(player.currentTime, 1.25, accuracy: 0.001)
        XCTAssertFalse(player.isPlaying)
        player.toggle()
        assertCentered(try render(seconds: 0.25))
        player.pause()
        XCTAssertEqual(player.currentTime, 1.5, accuracy: 0.07)
    }

    /// Headphones can take a moment to wake up. Until they ask for sound the
    /// player has no time to show, and asking for it threw an exception.
    func testPausingBeforeTheFirstSoundWasAskedFor() async throws {
        player.load(id: UUID(), url: try recording())
        player.toggle()
        XCTAssertTrue(player.isPlaying)
        // Longer than a tick of its clock.
        try await Task.sleep(for: .milliseconds(250))
        player.pause()
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.currentTime, 0)

        player.toggle()
        _ = try render(seconds: 1)
        player.pause()
        XCTAssertEqual(player.currentTime, 1, accuracy: 0.15)
    }

    func testSeekingWhilePlayingAndPlayingAgainAtTheEnd() throws {
        player.load(id: UUID(), url: try recording())
        player.toggle()
        _ = try render(seconds: 0.1)
        player.seek(to: 2.25)
        XCTAssertTrue(player.isPlaying)
        assertCentered(try render(seconds: 0.25))
        player.seek(to: 50)
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.currentTime, 3)
        player.toggle()
        XCTAssertTrue(player.isPlaying)
        assertCentered(try render(seconds: 0.25))
        player.pause()
        XCTAssertEqual(player.currentTime, 0.25, accuracy: 0.07)
    }

    func testOldCompletionCannotFinishANewSelection() async throws {
        let url = try recording()
        player.load(id: UUID(), url: url)
        player.toggle()
        _ = try render(seconds: 0.1)
        let id = UUID()
        player.load(id: id, url: url)
        for _ in 0..<10 { await Task.yield() }
        XCTAssertEqual(player.loadedID, id)
        XCTAssertEqual(player.currentTime, 0)
        XCTAssertFalse(player.isPlaying)
        player.seek(to: 1)
        player.load(id: id, url: url)
        XCTAssertEqual(player.currentTime, 1, "re-rendering a view must not restart its recording")
    }

    func testFinishingStopsThePlayerAndPlayRestartsFromTheBeginning() async throws {
        // dataPlayedBack follows the output device's clock. Offline renders
        // deliberately have no such clock, so verify completion on the real
        // output, muted to keep the suite silent.
        engine.disableManualRenderingMode()
        guard engine.outputNode.outputFormat(forBus: 0).sampleRate > 0 else {
            throw XCTSkip("No audio output device")
        }
        player.load(id: UUID(), url: try recording())
        engine.mainMixerNode.outputVolume = 0
        player.seek(to: 2.75)
        player.toggle()
        let deadline = ContinuousClock.now + .seconds(60)
        while player.isPlaying, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(player.isPlaying)
        XCTAssertFalse(engine.isRunning)
        XCTAssertEqual(player.currentTime, 3)
        player.toggle()
        XCTAssertTrue(player.isPlaying)
        XCTAssertEqual(player.currentTime, 0)
        player.pause()
    }

    func testOutputChangeResumesAndAPausedPlayerStaysPaused() async throws {
        player.load(id: UUID(), url: try recording())
        player.seek(to: 1.25)
        player.toggle()
        engine.stop()
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: engine)
        XCTAssertTrue(player.isPlaying)
        XCTAssertTrue(engine.isRunning)
        assertCentered(try render(seconds: 0.25))
        player.pause()
        let pausedTime = player.currentTime
        // A device format change resets the graph, including scheduled audio.
        engine.stop()
        engine.reset()
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: engine)
        for _ in 0..<10 { await Task.yield() }
        XCTAssertFalse(player.isPlaying)
        XCTAssertFalse(engine.isRunning)
        XCTAssertEqual(player.currentTime, pausedTime, accuracy: 0.001)
        player.toggle()
        assertCentered(try render(seconds: 0.25))
        player.pause()
        XCTAssertEqual(player.currentTime, pausedTime + 0.25, accuracy: 0.07)
    }

    /// Nothing was left to play after a word that was heard again: the player
    /// said it played, and there was silence.
    func testPlayGoesOnAfterASlice() async throws {
        try playOnTheRealOutput()
        player.load(id: UUID(), url: try sound("whole", seconds: 3))
        engine.mainMixerNode.outputVolume = 0
        player.playSlice(range: 2.4..<2.6)
        XCTAssertTrue(player.isPlaying)
        try await wait { !player.isPlaying }
        XCTAssertFalse(player.isPlaying)
        XCTAssertFalse(engine.isRunning)
        XCTAssertEqual(player.currentTime, 2.6, accuracy: 0.001)

        player.toggle()
        XCTAssertTrue(player.isPlaying)
        try await wait { !player.isPlaying }
        XCTAssertFalse(player.isPlaying, "only a sound that is there comes to its end")
        XCTAssertEqual(player.currentTime, 3)
    }

    func testPlayStartsOverAfterASliceAtTheEnd() async throws {
        try playOnTheRealOutput()
        player.load(id: UUID(), url: try sound("whole", seconds: 3))
        engine.mainMixerNode.outputVolume = 0
        player.playSlice(range: 2.8..<3)
        try await wait { !player.isPlaying }
        XCTAssertEqual(player.currentTime, 3)
        player.toggle()
        XCTAssertTrue(player.isPlaying)
        XCTAssertEqual(player.currentTime, 0)
        player.pause()
    }

    /// A word that was cut short is no longer a word alone: Play goes on from
    /// there, past the end of the word.
    func testPlayGoesOnAfterAPauseInASlice() throws {
        player.load(id: UUID(), url: try sound("whole", seconds: 3))
        player.playSlice(range: 1..<1.5)
        _ = try render(seconds: 0.25)
        player.pause()
        XCTAssertEqual(player.currentTime, 1.25, accuracy: 0.07)
        player.toggle()
        let audio = try render(seconds: 1)
        assertCentered(audio.map { Array($0[(rate / 2)...]) })
        player.pause()
        XCTAssertEqual(player.currentTime, 2.25, accuracy: 0.07)
    }

    /// A dictation that was continued is the same one with another sound.
    func testTheSameOneInAnotherFileIsLoadedAgainAndStaysWhereItWas() throws {
        let id = UUID()
        player.load(id: id, url: try sound("before", seconds: 2))
        player.seek(to: 1)
        let longer = try sound("after", seconds: 3)
        player.load(id: id, url: longer)
        XCTAssertEqual(player.duration, 3, accuracy: 0.001)
        XCTAssertEqual(player.currentTime, 1, accuracy: 0.001)
        XCTAssertFalse(player.isPlaying)
        player.seek(to: 2.5)
        player.toggle()
        assertCentered(try render(seconds: 0.25))
        player.pause()

        // Another one starts at its beginning.
        player.load(id: UUID(), url: longer)
        XCTAssertEqual(player.currentTime, 0)
    }

    /// A recording found by its words opens at them. Its film says how long it
    /// is a moment later, and used to go back to its start then.
    func testAFilmOpensAtThePlaceThatWasAskedFor() async throws {
        let film = try await Self.film(in: directory)
        player.load(id: UUID(), url: try sound("whole", seconds: 3), videoURL: film)
        player.seek(to: 1.25)
        XCTAssertEqual(player.currentTime, 1.25, accuracy: 0.001)
        // The first film of a test program takes up to six seconds on a hosted Mac.
        try await wait(.seconds(30)) { player.duration < 2.5 && abs((player.videoPlayer?.currentTime().seconds ?? 0) - 1.25) < 0.05 }
        XCTAssertEqual(player.duration, 2, accuracy: 0.1, "the film is open")
        XCTAssertEqual(player.videoPlayer?.currentTime().seconds ?? 0, 1.25, accuracy: 0.05)
        XCTAssertEqual(player.currentTime, 1.25, accuracy: 0.05)
        XCTAssertFalse(player.isPlaying)
    }

    func testMissingAudioIsReportedAndUnloadingClearsIt() {
        player.load(id: UUID(), url: directory.appending(path: "missing.wav"))
        XCTAssertTrue(player.failedToLoad)
        player.toggle()
        XCTAssertFalse(player.isPlaying)
        player.unload()
        XCTAssertFalse(player.failedToLoad)
        XCTAssertNil(player.loadedID)
    }

    func testAnUnreadableFilmReleasesItsClockBeforePlayingSoundAlone() async throws {
        let film = directory.appending(path: "unfinished.mp4")
        try Data([0, 1, 2]).write(to: film)
        player.load(id: UUID(), url: try recording(), videoURL: film)
        XCTAssertNotNil(player.videoTimeObserver)
        try await wait(.seconds(30)) { player.videoFailedToLoad }
        XCTAssertTrue(player.videoFailedToLoad)
        XCTAssertNil(player.videoTimeObserver)
        XCTAssertNil(player.videoPlayer)
        XCTAssertEqual(player.duration, 3, accuracy: 0.001)
    }

    func testMissingVideoKeepsTheLocalAudioFallback() throws {
        player.load(
            id: UUID(),
            url: try recording(),
            videoURL: directory.appending(path: "missing.mp4")
        )
        XCTAssertTrue(player.videoFailedToLoad)
        XCTAssertFalse(player.failedToLoad)
        XCTAssertEqual(player.duration, 3, accuracy: 0.001)

        player.toggle()
        assertCentered(try render(seconds: 0.25))
        player.pause()
    }
}
