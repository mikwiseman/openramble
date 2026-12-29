import AVFoundation
import CoreAudio
import DictationCore
import os
import XCTest
@testable import DictationAudio

/// With the three microphones on, a take begins with the ordinary one. macOS needs
/// most of a second for the three, and the first words are said in it.
final class PressMicrophoneTests: XCTestCase {
    /// A device that gives every microphone opened on it the same cycles, at the same
    /// times, the way Core Audio does: a slow tone that tells every moment apart.
    private final class FakeDevice: @unchecked Sendable {
        static let rate = 48_000.0, frames = 512
        private let lock = NSLock()
        private var rings: [(ring: CaptureRing, channels: Int)] = []
        private var channels = 1
        private var cycle = 0
        private var thread: Thread?
        private var isRunning = true
        /// Cycles that come to nobody.
        var skipped: Range<Int> = 0..<0
        let start = LipMonotonicClock.hostTimeSeconds(for: mach_absolute_time())

        static func tone(_ time: Double) -> Float { 0.5 * Float(sin(2 * .pi * 3 * time)) }

        func add(_ ring: CaptureRing, channels: Int) { lock.withLock { rings.append((ring, channels)) } }
        func goOverToThree() { lock.withLock { channels = 3 } }
        var cycles: Int { lock.withLock { cycle } }

        func run() {
            let thread = Thread { [self] in
                while lock.withLock({ isRunning }) {
                    let due = start + Double(cycles + 1) * Double(Self.frames) / Self.rate
                    let now = LipMonotonicClock.hostTimeSeconds(for: mach_absolute_time())
                    if due > now { Thread.sleep(forTimeInterval: due - now) }
                    lock.withLock {
                        if !skipped.contains(cycle) { write() }
                        cycle += 1
                    }
                }
            }
            thread.qualityOfService = .userInteractive
            self.thread = thread
            thread.start()
        }

        func stop() { lock.withLock { isRunning = false } }

        private func write() {
            let first = cycle * Self.frames
            var sound = [Float](repeating: 0, count: Self.frames * channels)
            for i in 0..<Self.frames {
                let loud = Self.tone(Double(first + i) / Self.rate)
                sound[i * channels] = channels == 1 ? loud : loud / ThreeMicSettings.rawGain
            }
            var time = AudioTimeStamp()
            time.mFlags = [.hostTimeValid, .sampleTimeValid]
            time.mHostTime = AVAudioTime.hostTime(forSeconds: start + Double(first) / Self.rate)
            time.mSampleTime = Double(first)
            let bytes = UInt32(sound.count * 4), count = UInt32(channels)
            sound.withUnsafeMutableBytes { memory in
                var list = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(mNumberChannels: count, mDataByteSize: bytes, mData: memory.baseAddress)
                )
                for ring in rings { ring.ring.write(&list, at: &time) }
            }
        }
    }

    private class RingInput: @unchecked Sendable {
        let format: AVAudioFormat
        let ring: CaptureRing
        let device: FakeDevice
        let slot = HALCaptureInput.HandlerSlot()
        let starts = OSAllocatedUnfairLock(initialState: 0), stops = OSAllocatedUnfairLock(initialState: 0)

        init(device: FakeDevice, channels: Int) {
            var description = AudioStreamBasicDescription(
                mSampleRate: FakeDevice.rate, mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                mBytesPerPacket: UInt32(4 * channels), mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * channels),
                mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0
            )
            format = channels == 1
                ? AVAudioFormat(streamDescription: &description)!
                : AVAudioFormat(
                    streamDescription: &description,
                    channelLayout: AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels))
                )!
            ring = CaptureRing(format: format, framesPerCycle: FakeDevice.frames)!
            self.device = device
        }

        func start() throws {
            guard starts.withLock({ $0 += 1; return $0 }) == 1 else { return }
            let ring = ring, slot = slot
            Thread { ring.runStamped({ slot.getStamped() }, onOverflow: {}) }.start()
            device.add(ring, channels: Int(format.channelCount))
        }

        func stop() {
            guard stops.withLock({ $0 += 1; return $0 }) == 1, starts.withLock({ $0 }) > 0 else { return }
            ring.finish()
        }

        var handlerMayFollowStart: Bool { true }
        var kind: MicrophoneKind { .builtIn }

        func install(_ handler: @escaping CaptureHandler, onLost: @escaping @Sendable () -> Void) {
            slot.set(handler, onLost: onLost)
            ring.wake()
        }

        func install(
            _ handler: @escaping CaptureHandler,
            onLost: @escaping @Sendable () -> Void,
            onFormatChanged: @escaping @Sendable () -> Void
        ) {
            slot.set(handler, onLost: onLost, onFormatChanged: onFormatChanged)
            ring.wake()
        }

        func installStamped(
            _ handler: @escaping StampedCaptureHandler,
            onLost: @escaping @Sendable () -> Void,
            onFormatChanged: @escaping @Sendable () -> Void
        ) {
            slot.setStamped(handler, onLost: onLost, onFormatChanged: onFormatChanged)
            ring.wake()
        }
    }

    private final class Ordinary: RingInput, PressMicrophone, @unchecked Sendable {
        init(_ device: FakeDevice) { super.init(device: device, channels: 1) }
        func followTheFirstChannel() { ring.takeFirstChannel() }
        func handOverAll() { ring.handOverAll() }
    }

    private final class Three: RingInput, ThreeMicTaggedCaptureInput, @unchecked Sendable {
        let threeMicDeviceUID: String? = "BuiltInMic-UID"
        init(_ device: FakeDevice) { super.init(device: device, channels: 3) }
        func sealForFreeze() -> (drain: AsyncStream<Void>?, overflowed: Bool)? {
            slot.hasHandler ? ring.sealForFreeze() : nil
        }
    }

    /// The aim is on, and the take is what the first of the three hears.
    private struct Aims: ThreeMicCaptureProvider {
        func isEnabled() -> Bool { true }
        func openSession(sampleRate _: Int, channels _: Int) -> (any ThreeMicSession)? { nil }
        func voiceLockMarks(samples16k _: [Float], deviceUID _: String?) async -> ThreeMicMarks? { nil }
        func joinMode() -> ThreeMicJoinMode { .offline }
    }

    private func capture(_ open: @escaping @Sendable () -> (any CaptureInput)?) throws -> MicrophoneCapture {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appending(path: "press-microphone-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return MicrophoneCapture(
            directory: directory,
            openInput: { _ in throw AudioCaptureError.engineUnavailable("the take has a microphone") },
            threeMicProvider: Aims(),
            openThreeMicInput: { _, _, _ in open() }
        )
    }

    /// Every sample against what the room said in that moment: a missing or a doubled
    /// cycle moves all that follows.
    private func assertIsTheRoom(_ samples: [Float], file: StaticString = #filePath, line: UInt = #line) {
        var worst: (Float, Int) = (0, 0)
        for i in 32..<max(33, samples.count - 32) {
            let apart = abs(samples[i] - FakeDevice.tone(Double(i) / 16_000))
            if apart > worst.0 { worst = (apart, i) }
        }
        XCTAssertLessThan(worst.0, 0.02, "at sample \(worst.1) of \(samples.count)", file: file, line: line)
    }

    /// The three come 0.8 s after the press. The word said at the press is in the take,
    /// and nothing between it and the three is missing or there twice.
    func testAWordAtThePressIsInATakeWhoseThreeMicrophonesComeLate() async throws {
        let device = FakeDevice(), ordinary = Ordinary(device), three = Three(device)
        let opened = OSAllocatedUnfairLock<Int?>(initialState: nil)
        let capture = try capture {
            device.run()
            return try? PressOpening.open(ordinary) {
                // macOS goes over to three channels a little before they can be read.
                Thread.sleep(forTimeInterval: 0.7)
                device.goOverToThree()
                Thread.sleep(forTimeInterval: 0.1)
                opened.withLock { $0 = device.cycles }
                return three
            }
        }
        let pressed = ContinuousClock.now
        _ = try await capture.startRecording()
        XCTAssertGreaterThan(ContinuousClock.now - pressed, .milliseconds(790))
        try await Task.sleep(for: .milliseconds(600))
        device.stop()
        let recording = try await capture.freezeRecording()

        let samples = try XCTUnwrap(recording.samples)
        XCTAssertGreaterThan(try XCTUnwrap(opened.withLock { $0 }), 70, "the ordinary one was alone for so long")
        XCTAssertEqual(Double(samples.count) / 16_000, Double(device.cycles) * 512 / 48_000, accuracy: 0.012)
        assertIsTheRoom(samples)
        let latency = await capture.startupLatency()
        XCTAssertLessThan(try XCTUnwrap(latency), .milliseconds(120), "it is heard from the press")
        let first = await capture.firstFrameHostTimeSeconds()
        XCTAssertEqual(
            try XCTUnwrap(first), LipMonotonicClock.seconds(forHostClockSeconds: device.start), accuracy: 0.005
        )
        XCTAssertEqual(ordinary.stops.withLock { $0 }, 1)
        XCTAssertEqual(three.stops.withLock { $0 }, 1)
        _ = try? await recording.durableURL()
    }

    /// They don't come, or too late: the take stays with the microphone it began with.
    func testATakeWithoutTheThreeStaysWithItsMicrophone() async throws {
        for isTooLate in [false, true] {
            let device = FakeDevice(), ordinary = Ordinary(device), late = Three(device)
            let capture = try capture {
                device.run()
                return try? PressOpening.open(ordinary, limit: 0.3) {
                    Thread.sleep(forTimeInterval: isTooLate ? 0.6 : 0.1)
                    device.goOverToThree()
                    return isTooLate ? late : nil
                }
            }
            _ = try await capture.startRecording()
            try await Task.sleep(for: .milliseconds(700))
            device.stop()
            let recording = try await capture.freezeRecording()

            let samples = try XCTUnwrap(recording.samples)
            XCTAssertEqual(Double(samples.count) / 16_000, Double(device.cycles) * 512 / 48_000, accuracy: 0.012)
            assertIsTheRoom(samples)
            XCTAssertEqual(late.stops.withLock { $0 }, isTooLate ? 1 : 0, "those that came too late are closed again")
            XCTAssertEqual(ordinary.stops.withLock { $0 }, 1)
            _ = try? await recording.durableURL()
        }
    }

    /// A key let go before the three are there.
    func testAShortWordEndsBeforeTheThreeAreRead() async throws {
        let device = FakeDevice(), ordinary = Ordinary(device), three = Three(device)
        let capture = try capture {
            device.run()
            return try? PressOpening.open(ordinary) {
                Thread.sleep(forTimeInterval: 0.25)
                device.stop()
                Thread.sleep(forTimeInterval: 0.05)
                return three
            }
        }
        _ = try await capture.startRecording()
        let recording = try await capture.freezeRecording()

        let samples = try XCTUnwrap(recording.samples)
        XCTAssertEqual(Double(samples.count) / 16_000, Double(device.cycles) * 512 / 48_000, accuracy: 0.012)
        assertIsTheRoom(samples)
        _ = try? await recording.durableURL()
    }

    /// What nobody heard is silence of the same length, and is said.
    func testAHoleKeepsItsTimeAndIsSaid() {
        let sound = PressSound(), missing = OSAllocatedUnfairLock(initialState: 0.0)
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
        func hear(_ cycles: Range<Int>, _ value: Float) {
            for cycle in cycles {
                let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480)!
                buffer.frameLength = 480
                for i in 0..<480 { buffer.floatChannelData![0][i] = value }
                sound.hear(buffer, at: AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: 100 + Double(cycle) / 100)))
            }
        }
        hear(0..<20, 0.4)
        hear(25..<30, 0.4)
        let preRoll = ThreeMicColdStartPreRoll { sound.take(before: $0) }
        preRoll.setOnMissing { seconds in missing.withLock { $0 += seconds } }
        let heard = preRoll.takeNonOverlappingPrefix(beforeHostSeconds: 100.32)

        XCTAssertEqual(heard.samples16k.count, 5_120)
        XCTAssertEqual(heard.firstHostSeconds ?? 0, 100, accuracy: 1e-4)
        XCTAssertEqual(heard.samples16k[1_600], 0.4, accuracy: 0.01)
        XCTAssertEqual(heard.samples16k[3_600], 0, accuracy: 0.01)
        XCTAssertEqual(heard.samples16k[4_400], 0.4, accuracy: 0.01)
        XCTAssertEqual(missing.withLock { $0 }, 0.07, accuracy: 0.001)
        XCTAssertTrue(preRoll.takeNonOverlappingPrefix(beforeHostSeconds: nil).samples16k.isEmpty, "once")
    }
}
