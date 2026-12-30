import AVFoundation
import CoreAudio
import DictationCore
import XCTest
@testable import DictationAudio

final class SharedMicrophoneFeedTests: XCTestCase {
    private final class DirectFakeInput: CaptureInput, @unchecked Sendable {
        let format: AVAudioFormat
        let kind: MicrophoneKind
        private let lock = NSLock()
        private var handler: CaptureHandler?
        private var onLost: (@Sendable () -> Void)?
        private var onFormatChanged: (@Sendable () -> Void)?
        private var starts = 0
        private var stops = 0

        init(format: AVAudioFormat, kind: MicrophoneKind = .bluetooth) {
            self.format = format
            self.kind = kind
        }

        var startCount: Int { lock.withLock { starts } }
        var stopCount: Int { lock.withLock { stops } }

        func install(_ handler: @escaping CaptureHandler, onLost: @escaping @Sendable () -> Void) {
            install(handler, onLost: onLost, onFormatChanged: onLost)
        }

        func install(
            _ handler: @escaping CaptureHandler,
            onLost: @escaping @Sendable () -> Void,
            onFormatChanged: @escaping @Sendable () -> Void
        ) {
            lock.withLock {
                self.handler = handler
                self.onLost = onLost
                self.onFormatChanged = onFormatChanged
            }
        }

        func start() throws { lock.withLock { starts += 1 } }
        func stop() { lock.withLock { stops += 1 } }

        func deliver(_ samples: [Float], sampleTime: AVAudioFramePosition) {
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
            buffer.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer { src in
                buffer.floatChannelData![0].update(from: src.baseAddress!, count: samples.count)
            }
            let handler = lock.withLock { self.handler }
            handler?(buffer, AVAudioTime(sampleTime: sampleTime, atRate: format.sampleRate))
        }
    }

    private final class DirectOpener: @unchecked Sendable {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        private let lock = NSLock()
        private var openedInputs: [DirectFakeInput] = []
        private var requestedDevices: [AudioDeviceID?] = []

        var openCount: Int { lock.withLock { openedInputs.count } }
        var latest: DirectFakeInput? { lock.withLock { openedInputs.last } }
        var requested: [AudioDeviceID?] { lock.withLock { requestedDevices } }

        func open(_ device: AudioDeviceID?) throws -> any CaptureInput {
            let input = DirectFakeInput(format: format)
            lock.withLock {
                openedInputs.append(input)
                requestedDevices.append(device)
            }
            return input
        }
    }

    private var directory: URL!
    private var meetingDirectory: URL!

    override func setUpWithError() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "shared-mic-\(UUID().uuidString)", directoryHint: .isDirectory)
        directory = root.appending(path: "takes", directoryHint: .isDirectory)
        meetingDirectory = root.appending(path: "meeting", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory.deletingLastPathComponent())
    }

    private func tone(count: Int = 1_600, amplitude: Float = 0.4) -> [Float] {
        (0..<count).map { i in amplitude * sin(2 * Float.pi * 440 * Float(i) / 16_000) }
    }

    private func waitUntil(_ condition: () -> Bool, timeout: Duration = .seconds(60)) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("timed out")
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func testDictationSharesActiveMeetingMicrophoneWithoutOpeningSecondHardwareInput() async throws {
        let feed = SharedMicrophoneFeed()
        let meetingMic = ScriptedAudioSource()
        let meeting = MeetingCapture(
            directory: meetingDirectory,
            microphone: meetingMic,
            systemAudio: nil,
            probe: {},
            sharedMicrophoneFeed: feed
        )
        try await meeting.start()
        // Live audio proves the meeting microphone is healthy and active.
        meetingMic.deliver(tone())

        let directOpener = DirectOpener()
        let failures = UncheckedBox<[AudioCaptureError]>([])
        let dictation = MicrophoneCapture(
            directory: directory,
            onFailure: { _, error in failures.value.append(error) },
            openInput: { device in
                if let shared = feed.openSharedInput(for: device) { return shared }
                return try directOpener.open(device)
            }
        )

        let session = DictationSessionID()
        let url = try await dictation.startRecording(session: session, disposition: RecordingDisposition())
        XCTAssertEqual(directOpener.openCount, 0, "must reuse meeting microphone instead of opening a second Core Audio input")

        // Speak while both background recording and dictation run concurrently.
        for _ in 0..<5 { meetingMic.deliver(tone()) }
        let arrived = await dictation.waitForFirstFrame()
        XCTAssertTrue(arrived)

        let recording = try await dictation.freezeRecording(session: session, expectedURL: url)
        _ = try? await recording.durableURL()
        XCTAssertTrue(failures.value.isEmpty)
        XCTAssertEqual(recording.samples?.count, 1_600 * 5)

        // Meeting recording keeps running completely untouched after dictation ends.
        meetingMic.deliver(tone())
        let summary = try await meeting.stop()
        XCTAssertEqual(summary.frameCount, 1_600 * 7)
        XCTAssertTrue(summary.gaps.isEmpty)
    }

    func testStoppingBackgroundRecordingMidDictationHotSwapsToDirectHardwareWithoutDroppingWords() async throws {
        let feed = SharedMicrophoneFeed()
        let meetingMic = ScriptedAudioSource()
        let meeting = MeetingCapture(
            directory: meetingDirectory,
            microphone: meetingMic,
            systemAudio: nil,
            probe: {},
            sharedMicrophoneFeed: feed
        )
        try await meeting.start()
        meetingMic.deliver(tone())

        let directOpener = DirectOpener()
        let failures = UncheckedBox<[AudioCaptureError]>([])
        let dictation = MicrophoneCapture(
            directory: directory,
            onFailure: { _, error in failures.value.append(error) },
            openInput: { device in
                if let shared = feed.openSharedInput(for: device) { return shared }
                return try directOpener.open(device)
            }
        )

        let session = DictationSessionID()
        let url = try await dictation.startRecording(session: session, disposition: RecordingDisposition())
        XCTAssertEqual(directOpener.openCount, 0)

        // First half captured from the shared meeting feed.
        for _ in 0..<3 { meetingMic.deliver(tone()) }
        _ = await dictation.waitForFirstFrame()

        // User stops the background recording while still dictating.
        _ = try await meeting.stop()

        // Dictation seamlessly hot-swaps to direct hardware input.
        try await waitUntil { directOpener.openCount == 1 && directOpener.latest?.startCount == 1 }
        let direct = try XCTUnwrap(directOpener.latest)

        // Second half captured from the direct hardware input.
        for i in 0..<3 {
            direct.deliver(tone(), sampleTime: AVAudioFramePosition(i * 1_600))
        }

        let recording = try await dictation.freezeRecording(session: session, expectedURL: url)
        _ = try? await recording.durableURL()
        XCTAssertTrue(failures.value.isEmpty, "stopping meeting must not abort dictation: \(failures.value)")
        XCTAssertEqual(recording.samples?.count, 1_600 * 6, "both halves preserved seamlessly")
    }

    func testSilentDeadMeetingMicrophoneIsNotSharedWithDictation() async throws {
        let feed = SharedMicrophoneFeed()
        let meetingMic = ScriptedAudioSource()
        let meeting = MeetingCapture(
            directory: meetingDirectory,
            microphone: meetingMic,
            systemAudio: nil,
            probe: {},
            sharedMicrophoneFeed: feed
        )
        try await meeting.start()
        // Only bit-exact zeros arrived — meeting mic is digitally dead.
        meetingMic.deliver([Float](repeating: 0, count: 1_600))

        XCTAssertNil(feed.openSharedInput(for: nil), "never hand a digitally silent feed to dictation")
        _ = try await meeting.stop()
    }

    func testDifferentPinnedDeviceDoesNotShareMeetingMicrophone() {
        let feed = SharedMicrophoneFeed()
        let token = UUID()
        feed.publish(token: token, deviceID: { 42 }, kind: { .bluetooth })
        feed.deliver(token: token, block: MeetingAudioBlock(hostNanoseconds: nil, samples: tone()))

        XCTAssertNotNil(feed.openSharedInput(for: 42), "exact matching pinned device shares")
        XCTAssertNil(feed.openSharedInput(for: 99), "different pinned device opens directly")
        feed.unpublish(token: token)
    }
}
