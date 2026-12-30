import AVFoundation
import DictationCore
import XCTest
@testable import DictationAudio

/// A source that delivers what the test says, when the test says.
final class ScriptedAudioSource: MeetingAudioSource, @unchecked Sendable {
    private let lock = NSLock()
    private var onBlock: (@Sendable (MeetingAudioBlock) -> Void)?
    private var onFailure: (@Sendable (MeetingSourceFailure) -> Void)?
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var recoveryCount = 0
    /// Thrown by the next `start`, as a tap without permission would not —
    /// but a tap on a Mac too old for taps, or one Core Audio refuses, does.
    var startError: MeetingSourceFailure?
    var deviceName: String? { "Scripted" }

    func start(
        onBlock: @escaping @Sendable (MeetingAudioBlock) -> Void,
        onFailure: @escaping @Sendable (MeetingSourceFailure) -> Void
    ) throws {
        lock.lock()
        defer { lock.unlock() }
        if let startError { throw startError }
        startCount += 1
        self.onBlock = onBlock
        self.onFailure = onFailure
    }

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        stopCount += 1
        onBlock = nil
    }

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return onBlock != nil
    }

    func deliver(_ samples: [Float], hostNanoseconds: UInt64? = nil, inputUID: String? = nil) {
        lock.lock()
        let block = onBlock
        lock.unlock()
        block?(MeetingAudioBlock(hostNanoseconds: hostNanoseconds, samples: samples, inputUID: inputUID))
    }

    func fail(_ failure: MeetingSourceFailure) {
        lock.lock()
        let handler = onFailure
        lock.unlock()
        handler?(failure)
    }

    func prepareForRecovery() {
        lock.lock()
        recoveryCount += 1
        lock.unlock()
    }
}

final class AlignedAudioSink: MeetingAudioBlockSink, @unchecked Sendable {
    struct Block: Equatable {
        let microphone: [Float]
        let system: [Float]
        let startFrame: Int
    }

    private let lock = NSLock()
    private(set) var anchors: [(hostNanoseconds: UInt64, frame: Int)] = []
    private(set) var blocks: [Block] = []

    func receive(microphone: [Float], system: [Float], startFrame: Int) {
        lock.lock()
        blocks.append(Block(microphone: microphone, system: system, startFrame: startFrame))
        lock.unlock()
    }

    func anchor(hostNanoseconds: UInt64, frame: Int) {
        lock.lock()
        anchors.append((hostNanoseconds, frame))
        lock.unlock()
    }
}

final class MeetingCaptureTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "meeting-capture-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func constant(_ value: Float, _ count: Int) -> [Float] {
        [Float](repeating: value, count: count)
    }

    private func readChannels(_ url: URL) throws -> (left: [Float], right: [Float]) {
        let file = try AVAudioFile(forReading: url)
        let buffer = try XCTUnwrap(
            AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
        )
        try file.read(into: buffer)
        let data = try XCTUnwrap(buffer.floatChannelData)
        let count = Int(buffer.frameLength)
        return (
            Array(UnsafeBufferPointer(start: data[0], count: count)),
            Array(UnsafeBufferPointer(start: data[1], count: count))
        )
    }

    private func waitUntil(_ condition: @escaping () -> Bool, timeout: Duration = .seconds(60)) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now > deadline { XCTFail("timed out waiting"); return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func testInputFollowsActualSamplesAcrossAPauseAndAReturnToTheFirstMic() async throws {
        let mic = ScriptedAudioSource()
        let capture = MeetingCapture(directory: directory, microphone: mic, systemAudio: nil)
        try await capture.start()
        mic.deliver(constant(0.5, 4_000), inputUID: "a")
        mic.deliver(constant(0.5, 1_000), inputUID: "a")
        XCTAssertEqual(capture.microphoneUIDs(in: 0..<5_000), ["a"])
        try await capture.pause()
        try await capture.resume()
        mic.deliver(constant(0.4, 4_000), inputUID: "b")
        mic.deliver(constant(0.4, 3_000), inputUID: "a")
        mic.deliver(constant(0.2, 1_000))
        _ = try await capture.stop()
        // Lookup is delayed until after all the inputs have closed.
        XCTAssertEqual(capture.microphoneUIDs(in: 0..<5_000), ["a"])
        XCTAssertEqual(capture.microphoneUIDs(in: 5_000..<9_000), ["b"])
        XCTAssertEqual(capture.microphoneUIDs(in: 4_999..<5_001), ["a", "b"])
        XCTAssertEqual(capture.microphoneUIDs(in: 9_000..<12_000), ["a"])
        XCTAssertEqual(capture.microphoneUIDs(in: 11_999..<13_000), ["a", nil])
    }

    func testSpeakerSwitchIncludesInputStillInTheJitterWindow() async throws {
        let mic = ScriptedAudioSource()
        let capture = MeetingCapture(directory: directory, microphone: mic, systemAudio: nil)
        try await capture.start()
        // A quarter second is shorter than the aligner's hold. Switching
        // to Everyone now must not give away the first word at frame zero.
        mic.deliver(constant(0.5, 4_000))
        XCTAssertEqual(capture.recordedThrough, 4_000)
        let written = await capture.frameCount
        XCTAssertEqual(written, 0)
        mic.deliver(constant(0.5, 8_000))
        XCTAssertEqual(capture.recordedThrough, 12_000)
        try await capture.pause()
        XCTAssertEqual(capture.recordedThrough, 12_000)
        try await capture.resume()
        mic.deliver(constant(0.5, 800))
        XCTAssertEqual(capture.recordedThrough, 12_800)
        let summary = try await capture.stop()
        XCTAssertEqual(summary.frameCount, 12_800)
    }

    func testAVoiceNoteRecordsTheMicrophoneLeftAndSilenceRight() async throws {
        let microphone = ScriptedAudioSource()
        let capture = MeetingCapture(directory: directory, microphone: microphone, systemAudio: nil)
        try await capture.start()
        let started = await capture.state
        XCTAssertEqual(started, .recording)
        for _ in 0..<3 { microphone.deliver(constant(0.5, 1_600)) }
        let summary = try await capture.stop()

        XCTAssertEqual(summary.frameCount, 4_800)
        XCTAssertEqual(summary.duration, 0.3, accuracy: 0.0001)
        XCTAssertFalse(summary.systemAudio.wasRequested)
        XCTAssertEqual(summary.endReason, .stoppedByUser)
        XCTAssertEqual(summary.microphoneDeviceName, "Scripted")
        XCTAssertEqual(microphone.stopCount, 1)
        let ended = await capture.state
        XCTAssertEqual(ended, .stopped)

        let audio = try readChannels(await capture.audioURL)
        XCTAssertEqual(audio.left.count, 4_800)
        XCTAssertEqual(audio.left[100], 0.5, accuracy: 0.001)
        XCTAssertEqual(audio.right[100], 0, accuracy: 0.001)
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appending(path: "peaks.bin").path))
    }

    func testAlignedAudioSinkUsesTheWAVClockAfterAppend() async throws {
        let microphone = ScriptedAudioSource()
        let system = ScriptedAudioSource()
        let sink = AlignedAudioSink()
        let capture = MeetingCapture(
            directory: directory,
            microphone: microphone,
            systemAudio: system,
            probe: {},
            audioSink: sink
        )
        try await capture.start()
        microphone.deliver(constant(0.25, 1_600))
        system.deliver(constant(-0.5, 1_600))
        _ = try await capture.stop()

        XCTAssertEqual(sink.anchors.count, 1)
        XCTAssertEqual(sink.anchors.first?.frame, 0)
        XCTAssertEqual(sink.blocks.map(\.startFrame), [0])
        XCTAssertEqual(sink.blocks.first?.microphone.count, 1_600)
        XCTAssertEqual(try XCTUnwrap(sink.blocks.first?.system.first), -0.5, accuracy: 0.001)
    }

    func testScreenOnlyCaptureAdvancesASilentTimelineWithoutHardware() async throws {
        let sink = AlignedAudioSink()
        let capture = MeetingCapture(
            directory: directory,
            microphone: nil,
            systemAudio: nil,
            probe: {},
            audioSink: sink
        )
        try await capture.start()
        try await Task.sleep(for: .milliseconds(230))
        let summary = try await capture.stop()

        // As long as the time that passed, however late the timer was.
        XCTAssertGreaterThanOrEqual(summary.frameCount, 230 * 16)
        XCTAssertFalse(summary.microphoneEverDeliveredBuffers)
        XCTAssertFalse(sink.blocks.isEmpty)
        XCTAssertTrue(sink.blocks.allSatisfy { block in
            block.microphone.allSatisfy { $0 == 0 } && block.system.allSatisfy { $0 == 0 }
        })
    }

    func testTwoSourcesLandOnTheirOwnChannels() async throws {
        let microphone = ScriptedAudioSource()
        let system = ScriptedAudioSource()
        let capture = MeetingCapture(directory: directory, microphone: microphone, systemAudio: system, probe: {})
        try await capture.start()
        for _ in 0..<4 {
            microphone.deliver(constant(0.5, 800))
            system.deliver(constant(-0.5, 800))
        }
        let summary = try await capture.stop()

        XCTAssertEqual(summary.frameCount, 3_200)
        XCTAssertTrue(summary.systemAudio.wasRequested)
        XCTAssertTrue(summary.systemAudio.everDeliveredBuffers)
        XCTAssertTrue(summary.systemAudio.everDeliveredAudio)
        let audio = try readChannels(await capture.audioURL)
        XCTAssertEqual(audio.left[1_000], 0.5, accuracy: 0.001)
        XCTAssertEqual(audio.right[1_000], -0.5, accuracy: 0.001)
    }

    func testASilentSystemSideIsAliveButNotAudible() async throws {
        let microphone = ScriptedAudioSource()
        let system = ScriptedAudioSource()
        let capture = MeetingCapture(directory: directory, microphone: microphone, systemAudio: system, probe: {})
        try await capture.start()
        microphone.deliver(constant(0.3, 1_600))
        system.deliver(constant(0, 1_600))
        let summary = try await capture.stop()
        XCTAssertTrue(summary.systemAudio.everDeliveredBuffers, "buffers arrived — the tap is alive")
        XCTAssertFalse(summary.systemAudio.everDeliveredAudio, "but nobody said anything")
        let health = await capture.health(of: .system)
        XCTAssertNotNil(health.lastBlockAt)
        XCTAssertNil(health.lastAudibleAt)
    }

    func testASilentMicrophoneIsAliveButNotAudible() async throws {
        let microphone = ScriptedAudioSource()
        let system = ScriptedAudioSource()
        let capture = MeetingCapture(directory: directory, microphone: microphone, systemAudio: system, probe: {})
        try await capture.start()
        microphone.deliver(constant(0, 1_600))
        system.deliver(constant(0.3, 1_600))
        let summary = try await capture.stop()
        XCTAssertTrue(summary.microphoneEverDeliveredBuffers, "buffers arrived — the engine is alive")
        XCTAssertFalse(summary.microphoneEverDeliveredAudio, "but the person was not in them")
        XCTAssertTrue(summary.systemAudio.everDeliveredAudio)
        let health = await capture.health(of: .microphone)
        XCTAssertNotNil(health.lastBlockAt)
        XCTAssertNil(health.lastAudibleAt)
        let audio = try readChannels(await capture.audioURL)
        XCTAssertEqual(audio.left[100], 0, accuracy: 0.001)
        XCTAssertEqual(audio.right[100], 0.3, accuracy: 0.001)
    }

    func testHostTimedBlocksFromTwoClocksStayAligned() async throws {
        let microphone = ScriptedAudioSource()
        let system = ScriptedAudioSource()
        let capture = MeetingCapture(directory: directory, microphone: microphone, systemAudio: system, probe: {})
        try await capture.start()
        let anchor = UInt64(AVAudioTime.seconds(forHostTime: mach_absolute_time()) * 1_000_000_000)
        let blockNanoseconds: UInt64 = 100_000_000
        // The system side arrives 30 ms "late" by its own clock every block;
        // that is jitter, and the count must win over it.
        for i in 0..<5 {
            let at = anchor + UInt64(i) * blockNanoseconds
            microphone.deliver(constant(0.5, 1_600), hostNanoseconds: at)
            system.deliver(constant(-0.5, 1_600), hostNanoseconds: at + 30_000_000)
        }
        let summary = try await capture.stop()
        // The first block may land a few frames after zero (the anchor was
        // taken just before), so the file is 8 000 frames plus a little; the
        // system side's first block anchors 30 ms later than the microphone's
        // and stays there, which is the count winning over jitter.
        XCTAssertGreaterThanOrEqual(summary.frameCount, 8_000)
        XCTAssertLessThan(summary.frameCount, 8_000 + 1_600)
        let audio = try readChannels(await capture.audioURL)
        XCTAssertEqual(audio.left[4_000], 0.5, accuracy: 0.001)
        XCTAssertEqual(audio.right[4_000], -0.5, accuracy: 0.001)
        // Both sides start a little after zero (the anchor was taken before
        // the sources came up); the system side's first block anchors 30 ms
        // after the microphone's and stays there.
        let firstLeft = try XCTUnwrap(audio.left.firstIndex { abs($0) > 0.1 })
        let firstRight = try XCTUnwrap(audio.right.firstIndex { abs($0) > 0.1 })
        XCTAssertEqual(firstRight - firstLeft, 480, accuracy: 100, "the system side sits where its own clock put it")
        XCTAssertEqual(summary.gaps, [], "jitter is not a gap")
    }

    func testPauseStopsTheSourcesAndResumeStartsThemAgain() async throws {
        let microphone = ScriptedAudioSource()
        let capture = MeetingCapture(directory: directory, microphone: microphone, systemAudio: nil)
        try await capture.start()
        microphone.deliver(constant(0.5, 1_600))
        try await capture.pause()
        let paused = await capture.state
        XCTAssertEqual(paused, .paused)
        XCTAssertEqual(microphone.stopCount, 1)
        XCTAssertFalse(microphone.isRunning, "nothing is captured while paused")
        let pendingFlushed = await capture.frameCount
        XCTAssertEqual(pendingFlushed, 1_600, "the pause flushed what was pending")

        try await capture.resume()
        XCTAssertEqual(microphone.startCount, 2)
        microphone.deliver(constant(0.5, 1_600))
        let summary = try await capture.stop()
        XCTAssertEqual(summary.frameCount, 3_200)
        XCTAssertEqual(summary.pauses.count, 1)
    }

    func testStopAndPauseAreRefusedBeforeStartAndStartIsRefusedTwice() async throws {
        let capture = MeetingCapture(directory: directory, microphone: ScriptedAudioSource(), systemAudio: nil)
        await XCTAssertThrowsErrorAsync(try await capture.stop())
        await XCTAssertThrowsErrorAsync(try await capture.pause())
        try await capture.start()
        await XCTAssertThrowsErrorAsync(try await capture.start())
        _ = try await capture.stop()
    }

    func testAMicrophoneConfigurationChangeRestartsItAndRecordsTheGap() async throws {
        let microphone = ScriptedAudioSource()
        let capture = MeetingCapture(directory: directory, microphone: microphone, systemAudio: nil)
        try await capture.start()
        microphone.deliver(constant(0.5, 1_600))
        microphone.fail(.configurationChanged)
        try await waitUntil { microphone.startCount == 2 }
        // Silence while the device was away, then audio again.
        microphone.deliver(constant(0.5, 1_600))
        let summary = try await capture.stop()
        XCTAssertEqual(summary.frameCount, 3_200)
        XCTAssertEqual(summary.gaps.count, 1)
        XCTAssertEqual(summary.gaps.first?.channel, .microphone)
        XCTAssertEqual(summary.gaps.first?.reason, .microphoneUnavailable)
    }

    func testRefusesToStartWhenTheDiskIsNearlyFull() async throws {
        let capture = MeetingCapture(
            directory: directory,
            microphone: ScriptedAudioSource(),
            systemAudio: nil,
            freeBytes: { _ in 100 * 1_024 * 1_024 }
        )
        await XCTAssertThrowsErrorAsync(try await capture.start()) { error in
            XCTAssertEqual(error as? MeetingCapture.Failure, .diskFull)
        }
    }

    func testTheDiskFillingMidRecordingStopsItCleanlyWithTheReasonKept() async throws {
        let microphone = ScriptedAudioSource()
        let free = UncheckedBox<Int64>(10 * 1_024 * 1_024 * 1_024)
        let reported = UncheckedBox<MeetingCapture.Failure?>(nil)
        let capture = MeetingCapture(
            directory: directory,
            microphone: microphone,
            systemAudio: nil,
            onFailure: { reported.value = $0 },
            freeBytes: { _ in free.value }
        )
        try await capture.start()
        free.value = 50 * 1_024 * 1_024
        // The disk is looked at once a minute of audio; deliver past that plus
        // the jitter window the aligner holds back.
        for _ in 0..<610 { microphone.deliver(constant(0.1, 1_600)) }
        // Ten seconds, not two: a minute of audio through the writer, the
        // segmenters and the gate is real work, and this test is about the
        // reason kept, not about speed on a loaded machine.
        try await waitUntil({ reported.value == .diskFull }, timeout: .seconds(10))
        let summary = try await capture.stop()
        XCTAssertEqual(summary.endReason, .diskFull)
        XCTAssertGreaterThan(summary.frameCount, 0, "what reached disk before the stop is kept")
        let audio = try readChannels(await capture.audioURL)
        XCTAssertEqual(audio.left.count, summary.frameCount, "and the file is whole")
    }

    func testADiskThatFillsAtThePauseIsSaidAndTheRecordingDoesNotGoOn() async throws {
        let microphone = ScriptedAudioSource()
        let free = UncheckedBox<Int64>(10 * 1_024 * 1_024 * 1_024)
        let reported = UncheckedBox<MeetingCapture.Failure?>(nil)
        let capture = MeetingCapture(
            directory: directory,
            microphone: microphone,
            systemAudio: nil,
            onFailure: { reported.value = $0 },
            freeBytes: { _ in free.value }
        )
        try await capture.start()
        free.value = 50 * 1_024 * 1_024
        // Exactly a minute. The aligner holds the end of it back, so the look
        // at the disk comes with the block that the pause writes.
        for _ in 0..<600 { microphone.deliver(constant(0.1, 1_600)) }
        try await capture.pause()
        await XCTAssertThrowsErrorAsync(try await capture.resume()) { error in
            XCTAssertEqual(error as? MeetingCapture.Failure, .diskFull)
        }
        XCTAssertFalse(microphone.isRunning, "nothing listens for words that can't be kept")
        try await waitUntil({ reported.value == .diskFull }, timeout: .seconds(10))
        let summary = try await capture.stop()
        XCTAssertEqual(summary.endReason, .diskFull)
        XCTAssertEqual(summary.frameCount, 960_000, "what was said before the pause is kept")
    }

    func testLevelsArePublishedForTheMeters() async throws {
        let microphone = ScriptedAudioSource()
        let seen = UncheckedBox<[MeetingCapture.Levels]>([])
        let capture = MeetingCapture(
            directory: directory,
            microphone: microphone,
            systemAudio: nil,
            onLevels: { seen.value.append($0) }
        )
        try await capture.start()
        microphone.deliver(constant(0.7, 1_600))
        microphone.deliver(constant(0.1, 1_600))
        _ = try await capture.stop()
        XCTAssertEqual(seen.value.count, 2)
        XCTAssertEqual(seen.value.first?.microphone, 0.7)
        XCTAssertEqual(seen.value.first?.system, 0)
        let current = await capture.levels
        XCTAssertEqual(current.microphone, 0.1)
    }
}

private func XCTAssertThrowsErrorAsync<T>(
    _ expression: @autoclosure () async throws -> T,
    _ handler: (Error) -> Void = { _ in },
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    do {
        _ = try await expression()
        XCTFail("expected an error", file: file, line: line)
    } catch {
        handler(error)
    }
}

extension MeetingCaptureTests {
    /// Segments name frames that are on disk, per channel, cut inside silence
    /// — and the tail at stop comes out too.
    func testSpeechIsHandedOutAsSegmentsThatIndexTheFile() async throws {
        let microphone = ScriptedAudioSource()
        let system = ScriptedAudioSource()
        let segments = UncheckedBox<[MeetingSegmentRef]>([])
        let capture = MeetingCapture(
            directory: directory,
            microphone: microphone,
            systemAudio: system,
            segmentParameters: .init(
                speech: SpeechSegmenter.Parameters(minimumSegment: .seconds(2)),
                hardCap: .seconds(20)
            ),
            onSegment: { segments.value.append($0) },
            probe: {}
        )
        try await capture.start()
        // Three seconds of speech on the microphone, a one-second pause,
        // two more seconds; the other side stays silent throughout.
        for _ in 0..<30 { microphone.deliver(constant(0.5, 1_600)); system.deliver(constant(0, 1_600)) }
        for _ in 0..<10 { microphone.deliver(constant(0, 1_600)); system.deliver(constant(0, 1_600)) }
        for _ in 0..<20 { microphone.deliver(constant(0.5, 1_600)); system.deliver(constant(0, 1_600)) }
        let summary = try await capture.stop()

        let all = segments.value
        XCTAssertEqual(all.map(\.channel), [.microphone, .microphone], "the silent side costs nothing")
        XCTAssertEqual(all[0].startFrame, 0)
        XCTAssertGreaterThan(all[0].frameCount, 48_000, "the cut is inside the pause, after the speech")
        XCTAssertLessThan(all[0].frameCount, 64_000)
        XCTAssertEqual(all[1].startFrame, all[0].endFrame, "segments abut")
        XCTAssertEqual(all[1].endFrame, summary.frameCount, "the tail runs to the end of the file")

        // And the frames a segment names are readable from the file, as the
        // audio that was delivered.
        let reader = MeetingPCMWindowReader(url: await capture.audioURL)
        let tail = try reader.read(all[1])
        XCTAssertEqual(tail.last ?? 0, 0.5, accuracy: 0.001)
    }

    func testAPauseFlushesTheTailAsASegment() async throws {
        let microphone = ScriptedAudioSource()
        let segments = UncheckedBox<[MeetingSegmentRef]>([])
        let capture = MeetingCapture(
            directory: directory,
            microphone: microphone,
            systemAudio: nil,
            onSegment: { segments.value.append($0) }
        )
        try await capture.start()
        for _ in 0..<20 { microphone.deliver(constant(0.5, 1_600)) }
        try await capture.pause()
        XCTAssertEqual(segments.value.count, 1)
        XCTAssertEqual(segments.value[0].frameCount, 32_000)
        try await capture.resume()
        for _ in 0..<5 { microphone.deliver(constant(0, 1_600)) }
        _ = try await capture.stop()
        XCTAssertEqual(segments.value.count, 1, "silence after the pause is not a segment")
    }
}

extension MeetingCaptureTests {
    func testTheProbePlaysWhenTheOtherSideIsCapturedAndNotForAVoiceNote() async throws {
        let probes = UncheckedBox(0)
        let note = MeetingCapture(
            directory: directory, microphone: ScriptedAudioSource(), systemAudio: nil, probe: { probes.value += 1 }
        )
        try await note.start()
        _ = try await note.stop()
        XCTAssertEqual(probes.value, 0, "nothing to prove for a microphone-only recording")

        let meeting = MeetingCapture(
            directory: directory.appending(path: "b"),
            microphone: ScriptedAudioSource(),
            systemAudio: ScriptedAudioSource(),
            probe: { probes.value += 1 }
        )
        try await meeting.start()
        _ = try await meeting.stop()
        XCTAssertEqual(probes.value, 1)
    }

    func testAnOutputRouteChangeRestartsTheTapProbesAgainAndRecordsTheGap() async throws {
        let microphone = ScriptedAudioSource()
        let system = ScriptedAudioSource()
        let probes = UncheckedBox(0)
        let capture = MeetingCapture(
            directory: directory, microphone: microphone, systemAudio: system, probe: { probes.value += 1 }
        )
        try await capture.start()
        microphone.deliver(constant(0.5, 1_600))
        system.deliver(constant(-0.5, 1_600))
        system.fail(.configurationChanged)
        try await waitUntil { system.startCount == 2 }
        XCTAssertEqual(probes.value, 2, "the new route is asked whether it can be heard")
        microphone.deliver(constant(0.5, 1_600))
        system.deliver(constant(-0.5, 1_600))
        let summary = try await capture.stop()
        XCTAssertEqual(summary.gaps.map(\.reason), [.systemAudioRouteChange])
        XCTAssertEqual(summary.gaps.first?.channel, .system)
        XCTAssertEqual(summary.systemAudio.outputTransport, "Scripted", "the route's transport travels with the file")
    }
}

extension MeetingCaptureTests {
    /// A tap that will not start costs the other side, never the recording.
    func testATapThatCannotStartLeavesTheMicrophoneRecordingAndSaysSo() async throws {
        let microphone = ScriptedAudioSource()
        let system = ScriptedAudioSource()
        system.startError = .startFailed("the audio tap could not be created (-1)")
        let failures = UncheckedBox<[MeetingCapture.Failure]>([])
        let capture = MeetingCapture(
            directory: directory,
            microphone: microphone,
            systemAudio: system,
            onFailure: { failures.value.append($0) },
            probe: {}
        )
        try await capture.start()
        let started = await capture.state
        XCTAssertEqual(started, .recording, "the microphone records regardless")
        XCTAssertEqual(failures.value, [.systemAudio(.startFailed("the audio tap could not be created (-1)"))])
        microphone.deliver(constant(0.5, 1_600))
        let summary = try await capture.stop()
        XCTAssertEqual(summary.frameCount, 1_600)
        XCTAssertTrue(summary.systemAudio.wasRequested)
        XCTAssertFalse(summary.systemAudio.everDeliveredBuffers)
        XCTAssertEqual(summary.gaps.map(\.channel), [.system], "the missing side is a gap for the whole recording")
    }

    func testAMicrophoneThatCannotStartOnAMeetingLeavesTheOtherSideRecording() async throws {
        let microphone = ScriptedAudioSource()
        let system = ScriptedAudioSource()
        microphone.startError = .startFailed("another app has exclusive access to the microphone")
        let failures = UncheckedBox<[MeetingCapture.Failure]>([])
        let capture = MeetingCapture(
            directory: directory.appending(path: "mic-down", directoryHint: .isDirectory),
            microphone: microphone,
            systemAudio: system,
            onFailure: { failures.value.append($0) },
            probe: {}
        )
        try await capture.start()
        let started = await capture.state
        XCTAssertEqual(started, .recording, "the other side records regardless")
        XCTAssertEqual(
            failures.value,
            [.microphone(.startFailed("another app has exclusive access to the microphone"))]
        )
        system.deliver(constant(0.5, 1_600))
        let summary = try await capture.stop()
        XCTAssertEqual(summary.frameCount, 1_600)
        XCTAssertFalse(summary.microphoneEverDeliveredAudio)
        XCTAssertTrue(summary.systemAudio.everDeliveredAudio)
        XCTAssertEqual(summary.gaps.map(\.channel), [.microphone])
    }

    func testAMicrophoneThatCannotStartOnAVoiceNoteRefusesToStart() async throws {
        let microphone = ScriptedAudioSource()
        microphone.startError = .startFailed("unavailable")
        let capture = MeetingCapture(directory: directory, microphone: microphone, systemAudio: nil)
        await XCTAssertThrowsErrorAsync(try await capture.start()) { error in
            XCTAssertEqual(error as? MeetingCapture.Failure, .microphone(.startFailed("unavailable")))
        }
    }

    func testFailedStartClosesTheSourcesAndFinishesTheWriter() async throws {
        let microphone = ScriptedAudioSource()
        microphone.startError = .startFailed("unavailable")
        let capture = MeetingCapture(directory: directory, microphone: microphone, systemAudio: nil)

        await XCTAssertThrowsErrorAsync(try await capture.start())

        let state = await capture.state
        XCTAssertEqual(state, .idle, "a failed start remains retryable after closing resources")
        XCTAssertGreaterThan(microphone.stopCount, 0, "even a partly started source is closed")
        let file = try AVAudioFile(forReading: await capture.audioURL)
        XCTAssertEqual(file.length, 0)
    }

    func testRecoveringTheMicrophoneRestartsItOnceOnTheDefaultDevice() async throws {
        let microphone = ScriptedAudioSource()
        let capture = MeetingCapture(directory: directory, microphone: microphone, systemAudio: nil)
        try await capture.start()
        microphone.deliver(constant(0, 1_600))
        await capture.recoverMicrophone()
        XCTAssertEqual(microphone.recoveryCount, 1)
        XCTAssertEqual(microphone.startCount, 2)
        XCTAssertEqual(microphone.stopCount, 1)
        microphone.deliver(constant(0.5, 1_600))
        await capture.recoverMicrophone()
        XCTAssertEqual(microphone.recoveryCount, 1, "a second recovery is a no-op")
        XCTAssertEqual(microphone.startCount, 2)
        let summary = try await capture.stop()
        XCTAssertTrue(summary.microphoneEverDeliveredAudio)
        XCTAssertEqual(summary.gaps.map(\.reason), [.microphoneUnavailable])
    }

    func testSystemAudioTapDetectsBluetoothProfileFormatChanges() {
        guard #available(macOS 14.2, *) else { return }
        let a2dp = SystemAudioTapSource.NativeFormat(sampleRate: 48_000, channels: 2, interleaved: true)
        let same = SystemAudioTapSource.NativeFormat(sampleRate: 48_000, channels: 2, interleaved: true)
        let hfp24k = SystemAudioTapSource.NativeFormat(sampleRate: 24_000, channels: 2, interleaved: true)
        let hfp16kMono = SystemAudioTapSource.NativeFormat(sampleRate: 16_000, channels: 1, interleaved: false)
        let nonInterleaved = SystemAudioTapSource.NativeFormat(sampleRate: 48_000, channels: 2, interleaved: false)

        XCTAssertFalse(SystemAudioTapSource.formatChanged(opened: a2dp, current: same))
        XCTAssertTrue(SystemAudioTapSource.formatChanged(opened: a2dp, current: hfp24k), "A2DP -> HFP rate drop")
        XCTAssertTrue(SystemAudioTapSource.formatChanged(opened: a2dp, current: hfp16kMono), "A2DP -> HFP mono")
        XCTAssertTrue(SystemAudioTapSource.formatChanged(opened: a2dp, current: nonInterleaved), "interleaving flip")
    }

    /// AirPods A2DP<->HFP renegotiation fires bursts of Core Audio property
    /// notifications and can transiently refuse start for a fraction of a second.
    /// Coalescing avoids 20-gap storms, and bounded retry revives the channel
    /// instead of permanently losing the other side of the call.
    func testRapidRouteChangesCoalesceAndRetryTransientStartFailure() async throws {
        final class TransientFailingSource: MeetingAudioSource, @unchecked Sendable {
            private let lock = NSLock()
            private var onBlock: (@Sendable (MeetingAudioBlock) -> Void)?
            private var onFailure: (@Sendable (MeetingSourceFailure) -> Void)?
            private var starts = 0
            private var stops = 0
            private var failuresOnStart: Int
            var startCount: Int { lock.withLock { starts } }
            var stopCount: Int { lock.withLock { stops } }
            var deviceName: String? { "bluetooth" }

            init(failRestartCount: Int) {
                self.failuresOnStart = failRestartCount
            }

            func start(
                onBlock: @escaping @Sendable (MeetingAudioBlock) -> Void,
                onFailure: @escaping @Sendable (MeetingSourceFailure) -> Void
            ) throws {
                try lock.withLock {
                    starts += 1
                    if starts > 1, failuresOnStart > 0 {
                        failuresOnStart -= 1
                        throw MeetingSourceFailure.startFailed("transient bluetooth switch")
                    }
                    self.onBlock = onBlock
                    self.onFailure = onFailure
                }
            }

            func stop() {
                lock.withLock {
                    stops += 1
                    onBlock = nil
                    onFailure = nil
                }
            }

            func deliver(_ samples: [Float]) {
                let handler = lock.withLock { onBlock }
                handler?(MeetingAudioBlock(hostNanoseconds: nil, samples: samples))
            }

            func triggerConfigChange() {
                let handler = lock.withLock { onFailure }
                handler?(.configurationChanged)
            }
        }

        let microphone = ScriptedAudioSource()
        let system = TransientFailingSource(failRestartCount: 1)
        let failures = UncheckedBox<[MeetingCapture.Failure]>([])
        let probes = UncheckedBox(0)
        let capture = MeetingCapture(
            directory: directory,
            microphone: microphone,
            systemAudio: system,
            onFailure: { failures.value.append($0) },
            probe: { probes.value += 1 },
            routeRestartDelay: .milliseconds(30),
            routeRestartRetryDelays: [.milliseconds(30), .milliseconds(30)]
        )
        try await capture.start()
        microphone.deliver(constant(0.5, 1_600))
        system.deliver(constant(-0.5, 1_600))

        // Burst of 5 route changes from a single Bluetooth profile switch.
        for _ in 0..<5 {
            system.triggerConfigChange()
        }
        // Start #1 (initial), Start #2 (transient failure), Start #3 (succeeds).
        try await waitUntil { system.startCount == 3 && probes.value == 2 }
        XCTAssertTrue(failures.value.isEmpty, "transient switch error should retry, not fail permanently")

        microphone.deliver(constant(0.5, 1_600))
        system.deliver(constant(-0.5, 1_600))
        let summary = try await capture.stop()
        XCTAssertEqual(summary.gaps.count, 1, "burst coalesces into a single gap")
        XCTAssertEqual(summary.gaps.first?.reason, .systemAudioRouteChange)
    }

    func testRecoverSystemAudioRestartsTapProbesAndRespectsCooldown() async throws {
        let microphone = ScriptedAudioSource()
        let system = ScriptedAudioSource()
        let probes = UncheckedBox(0)
        let capture = MeetingCapture(
            directory: directory,
            microphone: microphone,
            systemAudio: system,
            probe: { probes.value += 1 },
            recoveryCooldown: .milliseconds(60)
        )
        try await capture.start()
        XCTAssertEqual(probes.value, 1)

        await capture.recoverSystemAudio()
        XCTAssertEqual(system.startCount, 2)
        XCTAssertEqual(system.stopCount, 1)
        XCTAssertEqual(probes.value, 2)

        // Immediate duplicate within cooldown is ignored.
        await capture.recoverSystemAudio()
        XCTAssertEqual(system.startCount, 2)

        // After cooldown, a later silent episode can recover again.
        try await Task.sleep(for: .milliseconds(80))
        await capture.recoverSystemAudio()
        XCTAssertEqual(system.startCount, 3)
        XCTAssertEqual(probes.value, 3)

        _ = try await capture.stop()
    }

    func testChannelHealthTracksNonZeroNoiseFloorSeparatelyFromAudibleSpeech() async throws {
        let microphone = ScriptedAudioSource()
        let capture = MeetingCapture(directory: directory, microphone: microphone, systemAudio: nil)
        try await capture.start()

        microphone.deliver(constant(0, 1_600))
        var silentHealth = await capture.health(of: .microphone)
        for _ in 0..<12_000 where !silentHealth.everDeliveredBuffers {
            try await Task.sleep(for: .milliseconds(5))
            silentHealth = await capture.health(of: .microphone)
        }
        XCTAssertTrue(silentHealth.everDeliveredBuffers)
        XCTAssertFalse(silentHealth.everDeliveredAudio)
        XCTAssertNil(silentHealth.lastNonZeroAt, "bit-exact zeros are not live hardware noise")

        // Low-level room noise (below audibleThreshold 0.0005, above 0).
        microphone.deliver(constant(0.0001, 1_600))
        var quietRoomHealth = await capture.health(of: .microphone)
        for _ in 0..<12_000 where quietRoomHealth.lastNonZeroAt == nil {
            try await Task.sleep(for: .milliseconds(5))
            quietRoomHealth = await capture.health(of: .microphone)
        }
        XCTAssertFalse(quietRoomHealth.everDeliveredAudio, "still below speech/audible floor")
        XCTAssertNotNil(quietRoomHealth.lastNonZeroAt, "live mic noise floor proves hardware is alive")

        _ = try await capture.stop()
    }
}

extension MeetingCaptureTests {
    /// The speakers leaking into the microphone are not the person speaking:
    /// the other side's sentence is one segment on its own channel, not two.
    func testTheOtherSideLeakingIntoTheMicrophoneIsNotSegmentedAsYou() async throws {
        let microphone = ScriptedAudioSource()
        let system = ScriptedAudioSource()
        let segments = UncheckedBox<[MeetingSegmentRef]>([])
        let capture = MeetingCapture(
            directory: directory,
            microphone: microphone,
            systemAudio: system,
            segmentParameters: .init(speech: SpeechSegmenter.Parameters(minimumSegment: .seconds(2))),
            onSegment: { segments.value.append($0) },
            probe: {}
        )
        try await capture.start()
        // Three seconds of the other side, leaking into the microphone at
        // half the level and 30 ms late — well above the speech floor on its
        // own, and a copy of the other side rather than a voice of its own.
        var state: UInt64 = 42
        let speech: [Float] = (0..<48_000).map { _ in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (Float(state >> 40) / Float(1 << 24) * 2 - 1) * 0.3
        }
        let echo: [Float] = (0..<48_000).map { $0 < 480 ? 0 : speech[$0 - 480] * 0.5 }
        for block in 0..<30 {
            let range = (block * 1_600)..<((block + 1) * 1_600)
            microphone.deliver(Array(echo[range]))
            system.deliver(Array(speech[range]))
        }
        for _ in 0..<10 {
            microphone.deliver(constant(0, 1_600))
            system.deliver(constant(0, 1_600))
        }
        _ = try await capture.stop()
        XCTAssertEqual(segments.value.map(\.channel), [.system], "the leak did not become a You paragraph")
    }

    /// Every remote sentence starts after silence, and the gate can only
    /// match once some of it has been heard: the frames before that must
    /// still be told silence, or the sentence comes back as a paragraph.
    func testAnEchoThatStartsAfterSilenceIsNotSegmentedAsYouEither() async throws {
        let microphone = ScriptedAudioSource()
        let system = ScriptedAudioSource()
        let segments = UncheckedBox<[MeetingSegmentRef]>([])
        let capture = MeetingCapture(
            directory: directory,
            microphone: microphone,
            systemAudio: system,
            segmentParameters: .init(speech: SpeechSegmenter.Parameters(minimumSegment: .seconds(2))),
            onSegment: { segments.value.append($0) },
            probe: {}
        )
        try await capture.start()
        // Three seconds of the other side, leaking into the microphone at
        // half the level and 30 ms late — well above the speech floor on its
        // own, and a copy of the other side rather than a voice of its own.
        var state: UInt64 = 42
        let speech: [Float] = (0..<48_000).map { _ in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (Float(state >> 40) / Float(1 << 24) * 2 - 1) * 0.3
        }
        let echo: [Float] = (0..<48_000).map { $0 < 480 ? 0 : speech[$0 - 480] * 0.5 }
        // A second of nothing first, then the leak in the small blocks real
        // sources deliver: the first of them arrive before there is anything
        // to match against, and used to slip through.
        for _ in 0..<10 {
            microphone.deliver(constant(0, 1_600))
            system.deliver(constant(0, 1_600))
        }
        var start = 0
        while start < 48_000 {
            let range = start..<min(start + 512, 48_000)
            microphone.deliver(Array(echo[range]))
            system.deliver(Array(speech[range]))
            start = range.upperBound
        }
        for _ in 0..<10 {
            microphone.deliver(constant(0, 1_600))
            system.deliver(constant(0, 1_600))
        }
        _ = try await capture.stop()
        XCTAssertEqual(segments.value.map(\.channel), [.system], "the leak did not become a You paragraph")
    }
}
