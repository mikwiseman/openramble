import AVFoundation
import CoreAudio
import DictationCore
import XCTest
@testable import DictationAudio

/// A take opens the microphone at its key-down, not before, and reads it the
/// way the device delivers it.
///
/// Building an AVAudioEngine graph after every key-down cost ~135 ms before
/// the device even started; a HAL I/O proc is live in ~48 ms. It hands over
/// the device's own format, interleaved and at the device's rate, which the
/// engine used to normalize for us. Opening it is a call into Core Audio that
/// can wedge, so it happens on the contained start lane and never on the
/// capture actor.
final class MicrophoneCaptureInputTests: XCTestCase {
    /// A microphone that records what it was asked to do.
    private final class FakeInput: CaptureInput, @unchecked Sendable {
        let format: AVAudioFormat
        private let lock = NSLock()
        private var handler: (@Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void)?
        private var onLost: (@Sendable () -> Void)?
        private var onFormatChanged: (@Sendable () -> Void)?
        private var startCount = 0
        private var stopCount = 0
        private var calls: [String] = []
        let handlerMayFollowStart: Bool
        let kind: MicrophoneKind
        /// Core Audio's start returns only then, while sound arrives already.
        let startGate: DispatchSemaphore?

        init(
            format: AVAudioFormat, handlerMayFollowStart: Bool = false, kind: MicrophoneKind = .builtIn,
            startGate: DispatchSemaphore? = nil
        ) {
            self.format = format
            self.handlerMayFollowStart = handlerMayFollowStart
            self.kind = kind
            self.startGate = startGate
        }

        var starts: Int { lock.withLock { startCount } }
        var stops: Int { lock.withLock { stopCount } }
        /// "install" and "start", in the order the take made them.
        var order: [String] { lock.withLock { calls } }

        func install(
            _ handler: @escaping @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void,
            onLost: @escaping @Sendable () -> Void
        ) {
            install(handler, onLost: onLost, onFormatChanged: onLost)
        }

        func install(
            _ handler: @escaping @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void,
            onLost: @escaping @Sendable () -> Void,
            onFormatChanged: @escaping @Sendable () -> Void
        ) {
            lock.withLock {
                self.handler = handler
                self.onLost = onLost
                self.onFormatChanged = onFormatChanged
                calls.append("install")
            }
        }

        func start() throws {
            lock.withLock {
                startCount += 1
                calls.append("start")
            }
            startGate?.wait()
        }

        func stop() {
            lock.withLock { stopCount += 1 }
        }

        func deliver(_ buffer: AVAudioPCMBuffer, sampleTime: AVAudioFramePosition) {
            let handler = lock.withLock { self.handler }
            handler?(buffer, AVAudioTime(sampleTime: sampleTime, atRate: format.sampleRate))
        }

        /// The device went away.
        func deviceLost() {
            let onLost = lock.withLock { self.onLost }
            onLost?()
        }

        /// The same device stayed alive but changed its stream format/rate.
        func formatChanged() {
            let onFormatChanged = lock.withLock { self.onFormatChanged }
            onFormatChanged?()
        }
    }

    /// Opens fake microphones. Can wedge one open call, fail some, or switch
    /// format across successive opens (e.g. Bluetooth A2DP -> HFP).
    private final class Opener: @unchecked Sendable {
        var format: AVAudioFormat
        var nextFormats: [AVAudioFormat] = []
        var handlerMayFollowStart = false
        var kind: MicrophoneKind = .builtIn
        var startGate: DispatchSemaphore?
        private let lock = NSLock()
        private var inputs: [Int: FakeInput] = [:]
        private var devices: [AudioDeviceID?] = []
        private var calls = 0
        private var wedgedCall: Int?
        private var wedge: DispatchSemaphore?
        private var failuresLeft = 0

        init(format: AVAudioFormat) {
            self.format = format
        }

        var openCalls: Int { lock.withLock { calls } }
        /// Every microphone opened so far, by the order its open was called.
        var opened: [FakeInput] {
            lock.withLock { inputs.keys.sorted().compactMap { inputs[$0] } }
        }
        func input(call: Int) -> FakeInput? { lock.withLock { inputs[call] } }
        /// The device each open asked for, in order.
        var requested: [AudioDeviceID?] { lock.withLock { devices } }

        func wedgeNextOpen(on semaphore: DispatchSemaphore) {
            lock.withLock {
                wedgedCall = calls + 1
                wedge = semaphore
            }
        }

        func failNextOpens(_ count: Int) {
            lock.withLock { failuresLeft = count }
        }

        func open(_ device: AudioDeviceID?) throws -> any CaptureInput {
            let (call, wedge, fails, chosenFormat): (Int, DispatchSemaphore?, Bool, AVAudioFormat) = lock.withLock {
                calls += 1
                devices.append(device)
                let fails = failuresLeft > 0
                if fails { failuresLeft -= 1 }
                let chosen = nextFormats.isEmpty ? format : nextFormats.removeFirst()
                return (calls, calls == wedgedCall ? self.wedge : nil, fails, chosen)
            }
            wedge?.wait()
            if fails { throw AudioCaptureError.engineUnavailable("no microphone") }
            let input = FakeInput(
                format: chosenFormat, handlerMayFollowStart: handlerMayFollowStart, kind: kind, startGate: startGate
            )
            lock.withLock { inputs[call] = input }
            return input
        }
    }

    /// The microphone setting, changed between takes.
    private final class Choice: @unchecked Sendable {
        private let lock = NSLock()
        private var value: AudioDeviceID?
        init(_ value: AudioDeviceID?) { self.value = value }
        var device: AudioDeviceID? {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
    }

    private final class FailureLog: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [(DictationSessionID, AudioCaptureError)] = []
        func append(_ session: DictationSessionID, _ error: AudioCaptureError) {
            lock.withLock { entries.append((session, error)) }
        }
        var all: [(DictationSessionID, AudioCaptureError)] { lock.withLock { entries } }
    }

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "capture-input-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// How a HAL I/O proc delivers the built-in microphone of many Macs.
    private let interleavedStereo = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 48_000,
        channels: 2,
        interleaved: true
    )!

    /// One I/O cycle of a 440 Hz tone, at 0.5 on the first channel and at
    /// `otherChannels` times that on the rest.
    private func cycle(
        from start: Int,
        frames: Int,
        format: AVAudioFormat,
        otherChannels: Float = 1
    ) -> AVAudioPCMBuffer {
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        let channels = Int(format.channelCount)
        let data = buffer.mutableAudioBufferList.pointee.mBuffers.mData!
            .assumingMemoryBound(to: Float.self)
        for frame in 0..<frames {
            let t = Double(start + frame) / format.sampleRate
            let value = Float(0.5 * sin(2 * Double.pi * 440 * t))
            for channel in 0..<channels {
                data[frame * channels + channel] = channel == 0 ? value : value * otherChannels
            }
        }
        return buffer
    }

    private func waitUntil(
        _ condition: () -> Bool,
        timeout: Duration = .seconds(60)
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("timed out")
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func testTheMicrophoneOpensAtTheKeyDownAndClosesWithTheTake() async throws {
        let opener = Opener(format: interleavedStereo)
        let capture = MicrophoneCapture(directory: directory, openInput: opener.open)
        XCTAssertTrue(opener.opened.isEmpty, "nothing may be open before the key-down")

        let session = DictationSessionID()
        let url = try await capture.startRecording(session: session, disposition: RecordingDisposition())
        XCTAssertEqual(opener.opened.count, 1)
        let input = try XCTUnwrap(opener.opened.first)
        XCTAssertEqual(input.starts, 1)
        XCTAssertEqual(input.stops, 0)

        input.deliver(cycle(from: 0, frames: 512, format: interleavedStereo), sampleTime: 0)
        let recording = try await capture.freezeRecording(session: session, expectedURL: url)
        _ = try? await recording.durableURL()

        try await waitUntil { input.stops == 1 }
        XCTAssertEqual(opener.opened.count, 1, "one take opens the microphone once")
    }

    /// A slow start means one thing on the built-in microphone and another on
    /// a headset switching into its call profile, and the journal could not
    /// tell them apart. A take says which kind of microphone it opened and
    /// the rate that device delivered, before the conversion to 16 kHz.
    func testATakeSaysWhichKindOfMicrophoneRecordedItAndAtWhatRate() async throws {
        let headset = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false
        )!
        let opener = Opener(format: headset)
        opener.kind = .bluetooth
        let capture = MicrophoneCapture(directory: directory, openInput: opener.open)
        let session = DictationSessionID()
        let url = try await capture.startRecording(session: session, disposition: RecordingDisposition())
        let input = try XCTUnwrap(opener.opened.first)
        input.deliver(cycle(from: 0, frames: 480, format: headset), sampleTime: 0)
        let recording = try await capture.freezeRecording(session: session, expectedURL: url)
        _ = try? await recording.durableURL()

        XCTAssertEqual(recording.microphone, TakeMicrophone(kind: .bluetooth, sampleRate: 24_000))
    }

    /// Core Audio's transports, as the four kinds the journal keeps. Both
    /// Bluetooth transports are one kind; whatever is not named is `other`,
    /// an unreadable transport included.
    func testADevicesTransportBecomesOneOfFourKinds() {
        XCTAssertEqual(MicrophoneKind(transport: kAudioDeviceTransportTypeBuiltIn), .builtIn)
        XCTAssertEqual(MicrophoneKind(transport: kAudioDeviceTransportTypeBluetooth), .bluetooth)
        XCTAssertEqual(MicrophoneKind(transport: kAudioDeviceTransportTypeBluetoothLE), .bluetooth)
        XCTAssertEqual(MicrophoneKind(transport: kAudioDeviceTransportTypeUSB), .usb)
        for transport in [
            kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeVirtual,
            kAudioDeviceTransportTypeThunderbolt, kAudioDeviceTransportTypeContinuityCaptureWireless,
            kAudioDeviceTransportTypeUnknown, 0,
        ] {
            XCTAssertEqual(MicrophoneKind(transport: transport), .other)
        }
    }

    /// The microphone is asked for at every key-down, not once when the
    /// capture is built: one chosen, plugged in or pulled out since the last
    /// take is the one the next take opens.
    func testEachTakeOpensTheMicrophoneChosenAtItsOwnKeyDown() async throws {
        let opener = Opener(format: interleavedStereo)
        let choice = Choice(41)
        let capture = MicrophoneCapture(
            directory: directory,
            preferredInputDevice: { choice.device },
            openInput: opener.open
        )

        for device: AudioDeviceID? in [41, nil, 42] {
            choice.device = device
            let session = DictationSessionID()
            let url = try await capture.startRecording(session: session, disposition: RecordingDisposition())
            let input = try XCTUnwrap(opener.opened.last)
            input.deliver(cycle(from: 0, frames: 512, format: interleavedStereo), sampleTime: 0)
            let recording = try await capture.freezeRecording(session: session, expectedURL: url)
            _ = try? await recording.durableURL()
        }

        XCTAssertEqual(opener.requested, [41, nil, 42])
    }

    func testInterleavedStereoAtFortyEightKilohertzBecomesSixteenKilohertzMono() async throws {
        let opener = Opener(format: interleavedStereo)
        let capture = MicrophoneCapture(directory: directory, openInput: opener.open)
        let session = DictationSessionID()
        let url = try await capture.startRecording(session: session, disposition: RecordingDisposition())
        let input = try XCTUnwrap(opener.opened.first)

        // One second, in the 512-frame cycles a HAL device uses.
        for start in stride(from: 0, to: 48_000, by: 512) {
            let frames = min(512, 48_000 - start)
            input.deliver(
                cycle(from: start, frames: frames, format: interleavedStereo),
                sampleTime: AVAudioFramePosition(start)
            )
        }
        let arrived = await capture.waitForFirstFrame()
        XCTAssertTrue(arrived)
        let recording = try await capture.freezeRecording(session: session, expectedURL: url)
        _ = try? await recording.durableURL()

        let samples = try XCTUnwrap(recording.samples)
        XCTAssertEqual(Double(samples.count), 16_000, accuracy: 64, "one second at 16 kHz")
        XCTAssertNotNil(recording.startupLatency)

        // The tone survives as itself: level of a 0.5 sine, and 440 cycles.
        let steady = samples.dropFirst(800).dropLast(800)
        let rms = (steady.reduce(0) { $0 + Double($1) * Double($1) } / Double(steady.count)).squareRoot()
        XCTAssertEqual(rms, 0.5 / 2.0.squareRoot(), accuracy: 0.02)
        let crossings = zip(steady, steady.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count
        let seconds = Double(steady.count) / 16_000
        XCTAssertEqual(Double(crossings) / seconds, 440, accuracy: 5)
    }

    /// The built-in microphone starts with a moment of sound and then a hole.
    /// Whoever shows a red dot waits for the room to come back, and the take
    /// keeps every sample from the first one on.
    func testAMicrophoneIsAwakeWhenTheRoomIsBackAndTheTakeKeepsTheWait() async throws {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        let opener = Opener(format: format)
        let capture = MicrophoneCapture(directory: directory, openInput: opener.open)
        for isRoomBack in [false, true] {
            let session = DictationSessionID()
            let url = try await capture.startRecording(session: session, disposition: RecordingDisposition())
            let waiting = Task { await capture.waitUntilAwake() }
            let input = try XCTUnwrap(opener.opened.last)
            let hole = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1_920)!
            hole.frameLength = 1_920
            memset(hole.floatChannelData![0], 0, 1_920 * MemoryLayout<Float>.size)
            input.deliver(cycle(from: 0, frames: 320, format: format), sampleTime: 0)
            input.deliver(hole, sampleTime: 320)
            if isRoomBack {
                input.deliver(cycle(from: 2_240, frames: 320, format: format), sampleTime: 2_240)
                let awake = await waiting.value
                XCTAssertTrue(awake)
            }
            let recording = try await capture.freezeRecording(session: session, expectedURL: url)
            _ = try? await recording.durableURL()
            let awake = await waiting.value
            XCTAssertEqual(awake, isRoomBack, "a take that ends first answers whoever still waits")
            XCTAssertEqual(recording.samples?.count, isRoomBack ? 2_560 : 2_240)
        }
    }

    /// A Bluetooth headset hands over digital zeros while switching from A2DP
    /// to HFP/SCO. Even after 800 ms of zeros, `waitUntilAwake` stays asleep
    /// until real audio arrives.
    func testBluetoothHeadsetStaysAsleepAcrossEightHundredMillisecondsOfZeros() async throws {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        let opener = Opener(format: format)
        opener.kind = .bluetooth
        let capture = MicrophoneCapture(directory: directory, openInput: opener.open)

        for hasAudio in [false, true] {
            let session = DictationSessionID()
            let url = try await capture.startRecording(session: session, disposition: RecordingDisposition())
            let waiting = Task { await capture.waitUntilAwake() }
            let input = try XCTUnwrap(opener.opened.last)
            let zeros = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 12_800)!
            zeros.frameLength = 12_800
            memset(zeros.floatChannelData![0], 0, 12_800 * MemoryLayout<Float>.size)
            input.deliver(zeros, sampleTime: 0)
            if hasAudio {
                input.deliver(cycle(from: 12_800, frames: 320, format: format), sampleTime: 12_800)
                let awake = await waiting.value
                XCTAssertTrue(awake)
            }
            let recording = try await capture.freezeRecording(session: session, expectedURL: url)
            _ = try? await recording.durableURL()
            let awake = await waiting.value
            XCTAssertEqual(awake, hasAudio, "Bluetooth SCO zeros alone must not wake the listening sign")
        }
    }

    /// While a call holds voice processing, a Mac's built-in microphones are
    /// three interleaved channels. AVAudioFormat will not describe more than
    /// two without a layout, so the I/O proc gave up on the device, and the
    /// engine it fell back to recorded exact silence: every word of a take
    /// dictated during a call was lost.
    func testThreeMicrophonesUnderACallAreHeardThroughTheFirst() async throws {
        let description = AudioStreamBasicDescription(
            mSampleRate: 48_000,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 12,
            mFramesPerPacket: 1,
            mBytesPerFrame: 12,
            mChannelsPerFrame: 3,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        let format = try XCTUnwrap(CaptureInputs.format(of: description), "the I/O proc describes three channels")
        XCTAssertEqual(format.channelCount, 3)
        XCTAssertTrue(format.isInterleaved)
        XCTAssertEqual(format.sampleRate, 48_000)

        let opener = Opener(format: format)
        let capture = MicrophoneCapture(directory: directory, openInput: opener.open)
        let session = DictationSessionID()
        let url = try await capture.startRecording(session: session, disposition: RecordingDisposition())
        let input = try XCTUnwrap(opener.opened.first)
        for start in stride(from: 0, to: 48_000, by: 512) {
            input.deliver(
                cycle(from: start, frames: min(512, 48_000 - start), format: format, otherChannels: 0.2),
                sampleTime: AVAudioFramePosition(start)
            )
        }
        let arrived = await capture.waitForFirstFrame()
        XCTAssertTrue(arrived)
        let recording = try await capture.freezeRecording(session: session, expectedURL: url)
        _ = try? await recording.durableURL()

        let samples = try XCTUnwrap(recording.samples)
        XCTAssertEqual(Double(samples.count), 16_000, accuracy: 64, "one second at 16 kHz")
        let steady = samples.dropFirst(800).dropLast(800)
        let rms = (steady.reduce(0) { $0 + Double($1) * Double($1) } / Double(steady.count)).squareRoot()
        XCTAssertEqual(rms, 0.5 / 2.0.squareRoot(), accuracy: 0.02, "the first microphone, as itself")
    }

    /// A call that turns voice processing on or off takes the built-in
    /// microphones between one channel and three under a reader that is
    /// already running. Every I/O cycle after that no longer fits the format
    /// the reader opened, and is dropped. A dictation take and the recorder
    /// ask this one question to learn that their stream is gone, and open
    /// the device again.
    func testAStreamWithOtherChannelsOrRateIsNoLongerTheOneOpened() throws {
        func stream(rate: Double, channels: UInt32) -> AudioStreamBasicDescription {
            AudioStreamBasicDescription(
                mSampleRate: rate,
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                mBytesPerPacket: 4 * channels,
                mFramesPerPacket: 1,
                mBytesPerFrame: 4 * channels,
                mChannelsPerFrame: channels,
                mBitsPerChannel: 32,
                mReserved: 0
            )
        }
        let mono = try XCTUnwrap(CaptureInputs.format(of: stream(rate: 48_000, channels: 1)))
        let underACall = try XCTUnwrap(CaptureInputs.format(of: stream(rate: 48_000, channels: 3)))

        XCTAssertTrue(CaptureInputs.isSameStream(stream(rate: 48_000, channels: 1), as: mono))
        XCTAssertTrue(CaptureInputs.isSameStream(stream(rate: 48_000, channels: 3), as: underACall))
        XCTAssertFalse(CaptureInputs.isSameStream(stream(rate: 48_000, channels: 3), as: mono), "a call starts")
        XCTAssertFalse(CaptureInputs.isSameStream(stream(rate: 48_000, channels: 1), as: underACall), "the call ends")
        XCTAssertFalse(CaptureInputs.isSameStream(stream(rate: 24_000, channels: 1), as: mono), "the rate moves")
        XCTAssertFalse(CaptureInputs.isSameStream(nil, as: mono), "a device that no longer answers")
    }

    /// Opening the device is a Core Audio call, and Core Audio calls wedge
    /// when coreaudiod is in trouble. Run on the capture actor, one wedged
    /// open held every later call behind it: the containment of that very
    /// take, and the next key-down's start.
    func testAMicrophoneThatNeverOpensDoesNotHoldTheNextTake() async throws {
        let wedge = DispatchSemaphore(value: 0)
        var wedgeReleased = false
        defer { if !wedgeReleased { wedge.signal() } }
        let opener = Opener(format: interleavedStereo)
        opener.wedgeNextOpen(on: wedge)
        let capture = MicrophoneCapture(directory: directory, openInput: opener.open)

        let stuck = DictationSessionID()
        let stuckStart = Task {
            try await capture.startRecording(session: stuck, disposition: RecordingDisposition())
        }
        try await waitUntil { opener.openCalls == 1 }

        let contained = expectation(description: "the wedged take is contained")
        Task {
            await capture.containRecording(session: stuck, expectedURL: nil)
            contained.fulfill()
        }
        let containment = await XCTWaiter.fulfillment(of: [contained], timeout: 1)
        if containment != .completed {
            // Open runs on the actor: let it go now, or the awaits below hang
            // instead of failing.
            XCTFail("a wedged open held the capture actor")
            wedge.signal()
            wedgeReleased = true
        }
        _ = try? await stuckStart.value

        let next = DictationSessionID()
        let started = expectation(description: "the next take starts")
        let nextStart = Task {
            defer { started.fulfill() }
            return try await capture.startRecording(session: next, disposition: RecordingDisposition())
        }
        await fulfillment(of: [started], timeout: 1)
        let url = try await nextStart.value
        let recording = try await capture.freezeRecording(session: next, expectedURL: url)
        _ = try? await recording.durableURL()

        // The wedged open finally returns, long after its take was contained.
        // Nobody owns that microphone: it must be closed, never started.
        wedge.signal()
        wedgeReleased = true
        try await waitUntil { opener.input(call: 1)?.stops == 1 }
        XCTAssertEqual(opener.input(call: 1)?.starts, 0, "a contained take's microphone never starts")
    }

    /// The watchdog and an interruption give a hanging start up and keep the take. The
    /// cancelled task can be there before the message that says so, and the sound that
    /// has arrived by then is kept all the same. A take that is deleted is not.
    func testASlowStartThatIsGivenUpKeepsItsSoundUnlessItIsDeleted() async throws {
        for isKept in [true, false] {
            let gate = DispatchSemaphore(value: 0)
            defer { gate.signal() }
            let place = directory.appending(path: "\(isKept)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            let opener = Opener(format: interleavedStereo)
            opener.startGate = gate
            let capture = MicrophoneCapture(directory: place, openInput: opener.open)
            let session = DictationSessionID(), disposition = RecordingDisposition()
            let start = Task { try await capture.startRecording(session: session, disposition: disposition) }
            try await waitUntil { opener.opened.first?.starts == 1 }
            let input = try XCTUnwrap(opener.opened.first)
            for n in 0..<100 {
                input.deliver(cycle(from: n * 480, frames: 480, format: interleavedStereo), sampleTime: Int64(n * 480))
            }
            if isKept { disposition.keepInBackground() } else { disposition.requestDelete() }
            start.cancel()
            _ = try? await start.value
            await capture.containRecording(session: session, expectedURL: nil)

            func seconds() -> Double {
                let files = (try? FileManager.default.contentsOfDirectory(at: place, includingPropertiesForKeys: nil)) ?? []
                return files.compactMap { try? AVAudioFile(forReading: $0) }
                    .map { Double($0.length) / $0.processingFormat.sampleRate }.max() ?? 0
            }
            if isKept {
                try await waitUntil { seconds() > 0.9 }
            } else {
                try await Task.sleep(for: .milliseconds(500))
                XCTAssertEqual(seconds(), 0)
            }
        }
    }

    /// A microphone that cannot be opened must give back everything its take
    /// reserved, or two such failures leave every later take refused with
    /// "previous microphone shutdowns are still in progress".
    func testAMicrophoneThatCannotOpenGivesBackItsShutdownSlot() async throws {
        let opener = Opener(format: interleavedStereo)
        opener.failNextOpens(3)
        let capture = MicrophoneCapture(directory: directory, openInput: opener.open)

        for _ in 0..<3 {
            do {
                _ = try await capture.startRecording(
                    session: DictationSessionID(),
                    disposition: RecordingDisposition()
                )
                XCTFail("the open was meant to fail")
            } catch {
                XCTAssertEqual(error as? AudioCaptureError, .engineUnavailable("no microphone"))
            }
        }

        let session = DictationSessionID()
        let url = try await capture.startRecording(session: session, disposition: RecordingDisposition())
        let recording = try await capture.freezeRecording(session: session, expectedURL: url)
        _ = try? await recording.durableURL()
    }

    /// The wait for the microphone ran out, so the take is kept. An answer that arrives
    /// before the capture has heard of that may not turn it into a deletion.
    func testALateAnswerDoesNotDeleteATakeThatWasKept() async throws {
        for isKept in [true, false] {
            for cancels in [false, true] {
                let answer = DispatchSemaphore(value: 0)
                let opener = Opener(format: interleavedStereo)
                opener.wedgeNextOpen(on: answer)
                opener.failNextOpens(1)
                let capture = MicrophoneCapture(directory: directory, openInput: opener.open)
                let disposition = RecordingDisposition()
                let start = Task { try await capture.startRecording(session: DictationSessionID(), disposition: disposition) }
                for _ in 0..<12_000 where opener.openCalls == 0 { try await Task.sleep(for: .milliseconds(5)) }
                XCTAssertEqual(opener.openCalls, 1)
                if isKept { XCTAssertTrue(disposition.keepInBackground()) }
                if cancels { start.cancel() } else { answer.signal() }
                if case .success = await start.result { XCTFail("no microphone was to open") }
                XCTAssertEqual(disposition.state, isKept ? .keepInBackground : .deleteRequested, "cancelled \(cancels)")
                if cancels { answer.signal() }
            }
        }
    }

    /// Without an engine there is no configuration-change notification for a
    /// microphone unplugged mid-take. The microphone itself says so, once,
    /// and only while its take is live.
    /// A microphone that can hold what it hears starts before its converter is
    /// built; the person is already speaking. One that cannot gets its
    /// handler first, as every take always did.
    func testAMicrophoneThatCanHoldAudioStartsBeforeItsHandler() async throws {
        for follows in [true, false] {
            let opener = Opener(format: interleavedStereo)
            opener.handlerMayFollowStart = follows
            let capture = MicrophoneCapture(directory: directory, openInput: opener.open)
            let session = DictationSessionID()
            let url = try await capture.startRecording(session: session, disposition: RecordingDisposition())
            let input = try XCTUnwrap(opener.opened.first)

            XCTAssertEqual(input.order, follows ? ["start", "install"] : ["install", "start"])
            input.deliver(cycle(from: 0, frames: 512, format: interleavedStereo), sampleTime: 0)
            let recording = try await capture.freezeRecording(session: session, expectedURL: url)
            _ = try? await recording.durableURL()
        }
    }

    /// A cycle the device never delivered is audio no take contains. It used
    /// to leave no trace anywhere; the recording now says how much is missing.
    func testCyclesTheDeviceSkippedAreCountedAsLostAudio() async throws {
        let opener = Opener(format: interleavedStereo)
        let capture = MicrophoneCapture(directory: directory, openInput: opener.open)
        let session = DictationSessionID()
        let url = try await capture.startRecording(session: session, disposition: RecordingDisposition())
        let input = try XCTUnwrap(opener.opened.first)

        // Ten cycles of 512 frames, the fourth and fifth never delivered.
        for index in 0..<10 where index != 3 && index != 4 {
            input.deliver(
                cycle(from: index * 512, frames: 512, format: interleavedStereo),
                sampleTime: AVAudioFramePosition(index * 512)
            )
        }
        _ = await capture.waitForFirstFrame()
        let recording = try await capture.freezeRecording(session: session, expectedURL: url)
        _ = try? await recording.durableURL()

        let lost = try XCTUnwrap(recording.lostAudio)
        XCTAssertEqual(lost / .seconds(1), 1_024.0 / 48_000, accuracy: 0.000_01)
    }

    /// macOS switches the microphone of a MacBook off for a moment when another program asks
    /// for voice processing, and hands out zeros as if nothing had happened.
    func testZerosInTheMiddleOfATakeAreCountedAsLostAudio() async throws {
        let opener = Opener(format: interleavedStereo)
        let capture = MicrophoneCapture(directory: directory, openInput: opener.open)
        let session = DictationSessionID()
        let url = try await capture.startRecording(session: session, disposition: RecordingDisposition())
        let input = try XCTUnwrap(opener.opened.first)
        for index in 0..<30 {
            let buffer = cycle(from: index * 512, frames: 512, format: interleavedStereo)
            if (10..<20).contains(index) {
                let sound = buffer.mutableAudioBufferList.pointee.mBuffers
                memset(sound.mData, 0, Int(sound.mDataByteSize))
            }
            input.deliver(buffer, sampleTime: AVAudioFramePosition(index * 512))
        }
        _ = await capture.waitForFirstFrame()
        let recording = try await capture.freezeRecording(session: session, expectedURL: url)
        _ = try? await recording.durableURL()

        let lost = try XCTUnwrap(recording.lostAudio)
        XCTAssertEqual(lost / .seconds(1), 5_120.0 / 48_000, accuracy: 0.001)
        XCTAssertTrue(recording.mayMissAWord)
    }

    /// A call brings three channels in the middle of a take, or takes them away: neither
    /// loses the microphone, for as long as the rate stays.
    func testAMicrophoneThatFollowsTheFirstChannelIsNotLostWhenTheirNumberChanges() throws {
        func stream(_ channels: UInt32, _ rate: Double = 48_000) -> AudioStreamBasicDescription {
            AudioStreamBasicDescription(
                mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 4 * channels,
                mFramesPerPacket: 1, mBytesPerFrame: 4 * channels, mChannelsPerFrame: channels, mBitsPerChannel: 32,
                mReserved: 0
            )
        }
        for channels in [UInt32(1), 3] {
            let opened = try XCTUnwrap(CaptureInputs.firstChannelFormat(of: stream(channels)))
            XCTAssertEqual(opened.channelCount, 1)
            for now in [UInt32(1), 3] {
                XCTAssertTrue(CaptureInputs.isSameStream(stream(now), as: opened, followsFirstChannel: true))
            }
            XCTAssertFalse(CaptureInputs.isSameStream(stream(1, 24_000), as: opened, followsFirstChannel: true))
            XCTAssertFalse(CaptureInputs.isSameStream(stream(3), as: opened), "others don't follow")
        }
        XCTAssertFalse(CaptureInputs.isSameStream(nil, as: try XCTUnwrap(CaptureInputs.firstChannelFormat(of: stream(1))), followsFirstChannel: true))
    }

    func testAContinuousTakeLostNothing() async throws {
        let opener = Opener(format: interleavedStereo)
        let capture = MicrophoneCapture(directory: directory, openInput: opener.open)
        let session = DictationSessionID()
        let url = try await capture.startRecording(session: session, disposition: RecordingDisposition())
        let input = try XCTUnwrap(opener.opened.first)
        for index in 0..<10 {
            input.deliver(
                cycle(from: index * 512, frames: 512, format: interleavedStereo),
                sampleTime: AVAudioFramePosition(index * 512)
            )
        }
        _ = await capture.waitForFirstFrame()
        let recording = try await capture.freezeRecording(session: session, expectedURL: url)
        _ = try? await recording.durableURL()

        XCTAssertEqual(recording.lostAudio, .zero)
    }

    func testAMicrophoneThatDiesMidTakeReportsALiveFailure() async throws {
        let failures = FailureLog()
        let opener = Opener(format: interleavedStereo)
        let capture = MicrophoneCapture(
            directory: directory,
            onFailure: { failures.append($0, $1) },
            openInput: opener.open
        )

        let session = DictationSessionID()
        let url = try await capture.startRecording(session: session, disposition: RecordingDisposition())
        let input = try XCTUnwrap(opener.opened.first)
        input.deviceLost()
        input.deviceLost()
        try await waitUntil { failures.all.count == 1 }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(failures.all.count, 1, "one loss, one report")
        XCTAssertEqual(failures.all.first?.0, session)
        XCTAssertEqual(failures.all.first?.1, .deviceDisconnected)
        let recording = try await capture.freezeRecording(session: session, expectedURL: url)
        _ = try? await recording.durableURL()

        // After its take is frozen, the microphone has nobody to tell.
        let next = DictationSessionID()
        let nextURL = try await capture.startRecording(session: next, disposition: RecordingDisposition())
        let nextInput = try XCTUnwrap(opener.opened.last)
        let nextRecording = try await capture.freezeRecording(session: next, expectedURL: nextURL)
        _ = try? await nextRecording.durableURL()
        nextInput.deviceLost()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(failures.all.count, 1)
    }

    func testBluetoothUsesHALAndIsNeverKeptAfterStop() {
        XCTAssertTrue(CaptureInputs.mayUseHAL(transport: kAudioDeviceTransportTypeBluetooth, inputStreamCount: 1))
        XCTAssertTrue(CaptureInputs.mayUseHAL(transport: kAudioDeviceTransportTypeBluetoothLE, inputStreamCount: 1))
        XCTAssertTrue(CaptureInputs.mayUseHAL(transport: kAudioDeviceTransportTypeBuiltIn, inputStreamCount: 1))
        XCTAssertFalse(CaptureInputs.mayUseHAL(transport: kAudioDeviceTransportTypeBluetooth, inputStreamCount: 0))
        XCTAssertFalse(CaptureInputs.mayUseHAL(transport: kAudioDeviceTransportTypeBuiltIn, inputStreamCount: 2))

        XCTAssertFalse(CaptureInputs.shouldKeepAfterStop(kind: .bluetooth),
                       "Bluetooth I/O procs must close at stop so AirPods exit HFP immediately")
        XCTAssertTrue(CaptureInputs.shouldKeepAfterStop(kind: .builtIn))
        XCTAssertTrue(CaptureInputs.shouldKeepAfterStop(kind: .usb))
    }

    /// Bluetooth headsets switch sample rate (48 kHz A2DP -> 24/16 kHz HFP) and
    /// built-in mics switch 1ch <-> 3ch when a call starts. Reopening the input
    /// in place preserves the live take instead of aborting dictation.
    func testFormatChangeMidTakeReopensInputAndKeepsRecording() async throws {
        let failures = FailureLog()
        let hfp24k = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!
        let opener = Opener(format: interleavedStereo)
        opener.kind = .bluetooth
        opener.nextFormats = [interleavedStereo, hfp24k]
        let capture = MicrophoneCapture(
            directory: directory,
            onFailure: { failures.append($0, $1) },
            openInput: opener.open
        )

        let session = DictationSessionID()
        let url = try await capture.startRecording(session: session, disposition: RecordingDisposition())
        let firstInput = try XCTUnwrap(opener.input(call: 1))

        // 0.5 s at 48 kHz stereo before HFP negotiates down to 24 kHz mono.
        for start in stride(from: 0, to: 24_000, by: 512) {
            firstInput.deliver(
                cycle(from: start, frames: min(512, 24_000 - start), format: interleavedStereo),
                sampleTime: AVAudioFramePosition(start)
            )
        }
        let changeBegan = ContinuousClock.now
        firstInput.formatChanged()
        try await waitUntil { opener.input(call: 2)?.starts == 1 }
        XCTAssertEqual(firstInput.stops, 1, "superseded input is stopped cleanly")

        let secondInput = try XCTUnwrap(opener.input(call: 2))
        let reopenWindow = changeBegan.duration(to: .now)
        // 0.5 s at 24 kHz mono on the reopened input (sampleTime restarts at 0).
        for start in stride(from: 0, to: 12_000, by: 480) {
            secondInput.deliver(
                cycle(from: start, frames: min(480, 12_000 - start), format: hfp24k),
                sampleTime: AVAudioFramePosition(start)
            )
        }

        let recording = try await capture.freezeRecording(session: session, expectedURL: url)
        _ = try? await recording.durableURL()
        try await waitUntil { secondInput.stops == 1 }

        XCTAssertTrue(failures.all.isEmpty, "format switch should not abort dictation: \(failures.all)")
        let samples = try XCTUnwrap(recording.samples)
        XCTAssertEqual(Double(samples.count), 16_000, accuracy: 256, "both halves preserved at 16 kHz")
        // Account for actual device downtime but never charge the 0.5 s sample-time reset.
        let loss = try XCTUnwrap(recording.lostAudio)
        XCTAssertGreaterThanOrEqual(loss, .zero)
        XCTAssertLessThanOrEqual(loss, reopenWindow)
        XCTAssertLessThan(loss, .milliseconds(500))
        XCTAssertEqual(recording.microphone, TakeMicrophone(kind: .bluetooth, sampleRate: 24_000))
    }

    /// Said during a pause means not in the take: neither in the samples that
    /// are recognized nor in the file, and not reported as lost sound either.
    func testAPausedTakeHoldsNothingSaidDuringThePause() async throws {
        let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        let failures = FailureLog()
        let opener = Opener(format: mono)
        let capture = MicrophoneCapture(
            directory: directory,
            onFailure: { failures.append($0, $1) },
            openInput: opener.open
        )
        let session = DictationSessionID()
        let url = try await capture.startRecording(session: session, disposition: RecordingDisposition())
        let input = try XCTUnwrap(opener.input(call: 1))
        func speak(from: Int, seconds: Int) {
            for start in stride(from: from, to: from + seconds * 16_000, by: 512) {
                input.deliver(
                    cycle(from: start, frames: min(512, from + seconds * 16_000 - start), format: mono),
                    sampleTime: AVAudioFramePosition(start)
                )
            }
        }

        speak(from: 0, seconds: 1)
        XCTAssertTrue(capture.setPaused(true))
        speak(from: 16_000, seconds: 3)
        XCTAssertTrue(capture.setPaused(false))
        speak(from: 64_000, seconds: 1)

        let recording = try await capture.freezeRecording(session: session, expectedURL: url)
        let file = try await recording.durableURL()
        XCTAssertTrue(failures.all.isEmpty, "a pause is not a failure: \(failures.all)")
        XCTAssertEqual(recording.lostAudio, .zero, "a pause is not lost sound")
        let samples = try XCTUnwrap(recording.samples)
        XCTAssertEqual(Double(samples.count), 2.4 * 16_000, accuracy: 256, "two seconds of speech and the seam")
        XCTAssertTrue(samples[17_000..<21_000].allSatisfy { $0 == 0 })
        XCTAssertEqual(try Data(contentsOf: file).count, 44 + samples.count * 2)
    }

    /// Simulates Bluetooth SCO disconnecting mid-take (`reason:719`): audio flows,
    /// then turns to bit-exact zeros. Capture automatically reopens once; if the
    /// reopened input stays digitally dead, it reports `.noAudioArriving` while
    /// preserving the prefix spoken before the drop.
    func testMidTakeDigitalSilenceReopensThenReportsNoAudioArriving() async throws {
        let failures = FailureLog()
        let hfp = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        let opener = Opener(format: hfp)
        opener.kind = .bluetooth
        let fastHealth = CaptureStreamHealth.Thresholds(
            startupNoFrames: 0.12,
            bluetoothStartupNoFrames: 0.12,
            midTakeNoFrames: 0.12,
            initialDigitalSilence: 0.12,
            bluetoothInitialDigitalSilence: 0.12,
            midTakeDigitalSilence: 0.10,
            maxRecoveryAttempts: 1,
            maxTotalRecoveryAttempts: 2
        )
        let capture = MicrophoneCapture(
            directory: directory,
            onFailure: { failures.append($0, $1) },
            openInput: opener.open,
            streamHealthThresholds: fastHealth,
            streamHealthPollInterval: .milliseconds(25)
        )

        let session = DictationSessionID()
        let url = try await capture.startRecording(session: session, disposition: RecordingDisposition())
        let firstInput = try XCTUnwrap(opener.input(call: 1))

        // Real audio first, then exact zeros (SCO dropped).
        firstInput.deliver(cycle(from: 0, frames: 1_600, format: hfp), sampleTime: 0)

        // Pump exact zeros on firstInput until capture triggers reopen.
        let pump1 = Task {
            let zeros = AVAudioPCMBuffer(pcmFormat: hfp, frameCapacity: 1_600)!
            zeros.frameLength = 1_600
            memset(zeros.floatChannelData![0], 0, 1_600 * MemoryLayout<Float>.size)
            var t: AVAudioFramePosition = 1_600
            while opener.openCalls < 2, !Task.isCancelled {
                firstInput.deliver(zeros, sampleTime: t)
                t += 1_600
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        try await waitUntil { opener.input(call: 2)?.starts == 1 }
        pump1.cancel()

        // Second input also delivers only exact zeros -> live failure.
        let secondInput = try XCTUnwrap(opener.input(call: 2))
        let pump2 = Task {
            let zeros = AVAudioPCMBuffer(pcmFormat: hfp, frameCapacity: 1_600)!
            zeros.frameLength = 1_600
            memset(zeros.floatChannelData![0], 0, 1_600 * MemoryLayout<Float>.size)
            var t: AVAudioFramePosition = 0
            while failures.all.isEmpty, !Task.isCancelled {
                secondInput.deliver(zeros, sampleTime: t)
                t += 1_600
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        try await waitUntil { failures.all.count == 1 }
        pump2.cancel()

        XCTAssertEqual(failures.all.first?.0, session)
        XCTAssertEqual(failures.all.first?.1, .noAudioArriving)

        let recording = try await capture.freezeRecording(session: session, expectedURL: url)
        _ = try? await recording.durableURL()
        XCTAssertGreaterThanOrEqual(recording.samples?.count ?? 0, 1_600, "speech before SCO drop is kept")
    }

    func testMidTakeDigitalSilenceRecoversWhenReopenedInputBringsBackAudio() async throws {
        let failures = FailureLog()
        let hfp = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        let opener = Opener(format: hfp)
        opener.kind = .bluetooth
        // Only the silence limit is under test, so only it is short. Once the
        // input has been reopened, the recovery budget is spent and any gap
        // without frames is a failure; on a slow machine the pauses between
        // this test's own deliveries passed 0.12 s and failed it. The limits
        // on a gap are therefore backstops of seconds, not part of the case.
        let fastHealth = CaptureStreamHealth.Thresholds(
            startupNoFrames: 10,
            bluetoothStartupNoFrames: 10,
            midTakeNoFrames: 10,
            initialDigitalSilence: 0.12,
            bluetoothInitialDigitalSilence: 0.12,
            midTakeDigitalSilence: 0.10,
            maxRecoveryAttempts: 1,
            maxTotalRecoveryAttempts: 2
        )
        let capture = MicrophoneCapture(
            directory: directory,
            onFailure: { failures.append($0, $1) },
            openInput: opener.open,
            streamHealthThresholds: fastHealth,
            streamHealthPollInterval: .milliseconds(25)
        )

        let session = DictationSessionID()
        let url = try await capture.startRecording(session: session, disposition: RecordingDisposition())
        let firstInput = try XCTUnwrap(opener.input(call: 1))
        firstInput.deliver(cycle(from: 0, frames: 1_600, format: hfp), sampleTime: 0)

        let pump = Task {
            let zeros = AVAudioPCMBuffer(pcmFormat: hfp, frameCapacity: 1_600)!
            zeros.frameLength = 1_600
            memset(zeros.floatChannelData![0], 0, 1_600 * MemoryLayout<Float>.size)
            var t: AVAudioFramePosition = 1_600
            while opener.openCalls < 2, !Task.isCancelled {
                firstInput.deliver(zeros, sampleTime: t)
                t += 1_600
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        try await waitUntil { opener.input(call: 2)?.starts == 1 }
        pump.cancel()

        // Reopened input delivers real speech -> take stays healthy with no failure.
        let secondInput = try XCTUnwrap(opener.input(call: 2))
        for i in 0..<8 {
            secondInput.deliver(cycle(from: i * 1_600, frames: 1_600, format: hfp), sampleTime: AVAudioFramePosition(i * 1_600))
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertTrue(failures.all.isEmpty)

        let recording = try await capture.freezeRecording(session: session, expectedURL: url)
        _ = try? await recording.durableURL()
        XCTAssertGreaterThanOrEqual(recording.samples?.count ?? 0, 1_600 * 9)
    }

    func testStalledInputWithZeroCallbacksReopensThenReportsNoAudioArriving() async throws {
        let failures = FailureLog()
        let hfp = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        let opener = Opener(format: hfp)
        opener.kind = .bluetooth
        let fastHealth = CaptureStreamHealth.Thresholds(
            startupNoFrames: 0.08,
            bluetoothStartupNoFrames: 0.08,
            midTakeNoFrames: 0.08,
            initialDigitalSilence: 0.08,
            bluetoothInitialDigitalSilence: 0.08,
            midTakeDigitalSilence: 0.08,
            maxRecoveryAttempts: 1,
            maxTotalRecoveryAttempts: 2
        )
        let capture = MicrophoneCapture(
            directory: directory,
            onFailure: { failures.append($0, $1) },
            openInput: opener.open,
            streamHealthThresholds: fastHealth,
            streamHealthPollInterval: .milliseconds(20)
        )

        let session = DictationSessionID()
        let url = try await capture.startRecording(session: session, disposition: RecordingDisposition())
        try await waitUntil { failures.all.count == 1 }
        XCTAssertEqual(opener.openCalls, 2, "attempted one automatic reopen before failing")
        XCTAssertEqual(failures.all.first?.0, session)
        XCTAssertEqual(failures.all.first?.1, .noAudioArriving)

        let recording = try await capture.freezeRecording(session: session, expectedURL: url)
        _ = try? await recording.durableURL()
    }
}
