import AVFoundation
import CoreAudio
import os
import XCTest
@testable import DictationAudio

/// The hand-off between the device's real-time thread and the capture.
///
/// What it must never do is the thing the dispatch queue it replaced did under
/// load: drop a cycle because the thread after it was late.
final class CaptureRingTests: XCTestCase {
    private let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!

    /// One I/O cycle as the HAL hands it over: its own memory and timestamp.
    private final class Cycle {
        var samples: [Float]
        var list = AudioBufferList()
        var time = AudioTimeStamp()

        init(value: Float, frames: Int = 512, sampleTime: Double) {
            samples = [Float](repeating: value, count: frames)
            time.mSampleTime = sampleTime
            time.mFlags = .sampleTimeValid
        }

        func write(into ring: CaptureRing) {
            samples.withUnsafeMutableBytes { bytes in
                list.mNumberBuffers = 1
                list.mBuffers = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(bytes.count),
                                            mData: bytes.baseAddress)
                ring.write(&list, at: &time)
            }
        }
    }

    private final class Received: @unchecked Sendable {
        private let lock = NSLock()
        private var cycles: [(first: Float, frames: Int, sampleTime: Double)] = []
        private var overflows = 0

        func add(_ buffer: AVAudioPCMBuffer, _ time: AVAudioTime) {
            let first = buffer.floatChannelData?[0][0] ?? .nan
            lock.withLock { cycles.append((first, Int(buffer.frameLength), Double(time.sampleTime))) }
        }

        func overflowed() { lock.withLock { overflows += 1 } }

        var all: [(first: Float, frames: Int, sampleTime: Double)] { lock.withLock { cycles } }
        var overflowCount: Int { lock.withLock { overflows } }
    }

    /// The handler the worker hands cycles to, installed when a test says so.
    private final class Slot: @unchecked Sendable {
        private let lock = NSLock()
        private var handler: CaptureHandler?
        func set(_ handler: @escaping CaptureHandler) { lock.withLock { self.handler = handler } }
        func get() -> CaptureHandler? { lock.withLock { handler } }
    }

    private func worker(_ ring: CaptureRing, into received: Received, installed: Bool = true) -> Slot {
        let slot = Slot()
        if installed { slot.set { received.add($0, $1) } }
        let thread = Thread {
            ring.run({ slot.get() }, onOverflow: { received.overflowed() })
        }
        thread.start()
        return slot
    }

    @MainActor
    func testFreezeDrainsAcceptedCyclesAndRejectsLateAudio() async throws {
        let ring = try XCTUnwrap(CaptureRing(format: format, framesPerCycle: 512))
        let received = Received()
        Cycle(value: 1, sampleTime: 0).write(into: ring)
        Cycle(value: 2, sampleTime: 512).write(into: ring)
        let seal = ring.sealForFreeze()
        XCTAssertFalse(seal.overflowed)
        Cycle(value: 3, sampleTime: 1024).write(into: ring)

        // The worker has not run yet. Freeze must include this backlog.
        let drain = try XCTUnwrap(seal.drain)
        _ = worker(ring, into: received)
        for await _ in drain {}
        XCTAssertEqual(received.all.map(\.first), [1, 2])
        ring.finish()
    }

    func testFreezeRemembersOverflowBeforeTheWorkerReportsIt() throws {
        let ring = try XCTUnwrap(CaptureRing(format: format, framesPerCycle: 512))
        for index in 0...ring.slotCount {
            Cycle(value: 1, sampleTime: Double(index * 512)).write(into: ring)
        }
        let seal = ring.sealForFreeze()
        XCTAssertTrue(seal.overflowed)
        let received = Received()
        _ = worker(ring, into: received)
        ring.finish()
        XCTAssertEqual(received.overflowCount, 1)
        XCTAssertEqual(received.all.count, ring.slotCount)
    }

    func testCyclesArriveInOrderWithTheirSamplesAndTimes() throws {
        let ring = try XCTUnwrap(CaptureRing(format: format, framesPerCycle: 512))
        let received = Received()
        _ = worker(ring, into: received)

        for index in 0..<50 {
            Cycle(value: Float(index), sampleTime: Double(index * 512)).write(into: ring)
        }
        ring.finish()

        let cycles = received.all
        XCTAssertEqual(cycles.count, 50)
        XCTAssertEqual(cycles.map(\.first), (0..<50).map(Float.init))
        XCTAssertEqual(cycles.map(\.sampleTime), (0..<50).map { Double($0 * 512) })
        XCTAssertTrue(cycles.allSatisfy { $0.frames == 512 })
    }

    /// The defect this exists for: a thread that is seconds late used to cost
    /// every cycle the device produced meanwhile. Now it costs only time.
    func testAWorkerThatStartsLateStillGetsEveryCycle() throws {
        let ring = try XCTUnwrap(CaptureRing(format: format, framesPerCycle: 512))
        let received = Received()
        for index in 0..<200 {
            Cycle(value: Float(index), sampleTime: Double(index * 512)).write(into: ring)
        }
        _ = worker(ring, into: received)
        ring.finish()

        XCTAssertEqual(received.all.map(\.first), (0..<200).map(Float.init))
        XCTAssertEqual(received.overflowCount, 0)
    }

    /// Past its capacity the ring says so, once, instead of recording a hole.
    func testOverflowIsReportedOnceAndWhatFitIsKept() throws {
        let ring = try XCTUnwrap(CaptureRing(format: format, framesPerCycle: 512))
        let received = Received()
        for index in 0..<(ring.slotCount + 10) {
            Cycle(value: Float(index), sampleTime: Double(index * 512)).write(into: ring)
        }
        _ = worker(ring, into: received)
        ring.finish()

        XCTAssertEqual(received.overflowCount, 1)
        XCTAssertTrue(ring.hasOverflowed, "the take is told what happened, not that the microphone is gone")
        XCTAssertEqual(received.all.map(\.first), (0..<ring.slotCount).map(Float.init))
    }

    /// About 2.7 s of a built-in microphone's 10.7 ms cycles, and a hard cap
    /// on memory for a device with many channels and long cycles.
    func testTheRingIsSizedByTimeAndCappedInMemory() throws {
        let microphone = try XCTUnwrap(CaptureRing(format: format, framesPerCycle: 512))
        XCTAssertEqual(microphone.slotCount, 253)

        let layout = try XCTUnwrap(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 32))
        let interface = AVAudioFormat(standardFormatWithSampleRate: 96_000, channelLayout: layout)
        let wide = try XCTUnwrap(CaptureRing(format: interface, framesPerCycle: 4_096))
        XCTAssertEqual(wide.slotCount, 16)
    }

    /// A device that starts before its handler exists holds what it hears:
    /// the cycles from before the install arrive first, in order.
    func testCyclesBeforeTheHandlerIsInstalledAreHeldNotDropped() throws {
        let ring = try XCTUnwrap(CaptureRing(format: format, framesPerCycle: 512))
        let received = Received()
        let slot = worker(ring, into: received, installed: false)
        for index in 0..<20 {
            Cycle(value: Float(index), sampleTime: Double(index * 512)).write(into: ring)
        }
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertTrue(received.all.isEmpty, "nothing is handed over before a handler exists")
        slot.set { received.add($0, $1) }
        for index in 20..<25 {
            Cycle(value: Float(index), sampleTime: Double(index * 512)).write(into: ring)
        }
        ring.finish()

        XCTAssertEqual(received.all.map(\.first), (0..<25).map(Float.init))
    }

    /// Installing a handler after startup cycles already landed in the ring
    /// wakes the worker immediately instead of stalling until the next HAL cycle.
    func testWakingAfterHandlerInstallDeliversHeldCyclesImmediately() throws {
        let ring = try XCTUnwrap(CaptureRing(format: format, framesPerCycle: 512))
        let received = Received()
        let slot = worker(ring, into: received, installed: false)
        for index in 0..<5 {
            Cycle(value: Float(index), sampleTime: Double(index * 512)).write(into: ring)
        }
        Thread.sleep(forTimeInterval: 0.03)
        XCTAssertTrue(received.all.isEmpty)

        slot.set { received.add($0, $1) }
        ring.wake()

        let deadline = Date().addingTimeInterval(0.5)
        while received.all.count < 5, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.005)
        }
        XCTAssertEqual(received.all.map(\.first), (0..<5).map(Float.init),
                       "held cycles must flush as soon as the handler is installed")
        ring.finish()
    }

    /// A start that fails before its handler arrives still lets the ring go.
    func testFinishingWithoutAHandlerReturns() throws {
        let ring = try XCTUnwrap(CaptureRing(format: format, framesPerCycle: 512))
        _ = worker(ring, into: Received(), installed: false)
        Cycle(value: 1, sampleTime: 0).write(into: ring)
        let finished = expectation(description: "finish returns")
        DispatchQueue.global().async {
            ring.finish()
            finished.fulfill()
        }
        wait(for: [finished], timeout: 2)
    }

    /// A start that fails and the stop after it both finish the ring; the
    /// second must not wait for a worker that has already gone.
    func testFinishingTwiceReturns() throws {
        let ring = try XCTUnwrap(CaptureRing(format: format, framesPerCycle: 512))
        _ = worker(ring, into: Received())
        ring.finish()
        let second = expectation(description: "second finish returns")
        DispatchQueue.global().async {
            ring.finish()
            second.fulfill()
        }
        wait(for: [second], timeout: 2)
    }

    /// Cycles larger than the device said it would deliver are cut to the
    /// slot, never written past it.
    func testAnOversizedCycleIsBoundedBySlotCapacity() throws {
        let ring = try XCTUnwrap(CaptureRing(format: format, framesPerCycle: 512))
        let received = Received()
        _ = worker(ring, into: received)
        Cycle(value: 1, frames: 4_096, sampleTime: 0).write(into: ring)
        ring.finish()

        XCTAssertEqual(received.all.map(\.frames), [1_024])
    }

    /// During a Bluetooth HFP switch or Voice Processing 1ch<->3ch transition,
    /// Core Audio can deliver a cycle whose channel count no longer matches the
    /// format the ring was built for before the property listener runs. Drop
    /// that misaligned cycle cleanly instead of copying garbage samples.
    func testMismatchedChannelTransitionCycleIsDroppedSafely() throws {
        let ring = try XCTUnwrap(CaptureRing(format: format, framesPerCycle: 512))
        let received = Received()
        _ = worker(ring, into: received)

        var badSamples = [Float](repeating: 1.0, count: 512 * 3)
        var list = AudioBufferList()
        var time = AudioTimeStamp()
        time.mSampleTime = 0
        time.mFlags = .sampleTimeValid
        badSamples.withUnsafeMutableBytes { bytes in
            list.mNumberBuffers = 1
            list.mBuffers = AudioBuffer(
                mNumberChannels: 3,
                mDataByteSize: UInt32(bytes.count),
                mData: bytes.baseAddress
            )
            ring.write(&list, at: &time)
        }
        Cycle(value: 0.25, frames: 512, sampleTime: 512).write(into: ring)
        ring.finish()

        XCTAssertEqual(received.all.count, 1)
        XCTAssertEqual(received.all.first?.first, 0.25)
    }

    /// Pause boundaries are stamped on the audio thread when each cycle enters
    /// the ring, so a delayed worker draining across Space retains speech caught
    /// before Space and excludes private speech caught during Space.
    func testRingStampsPauseBoundariesAtCaptureNotDequeue() throws {
        let ring = try XCTUnwrap(CaptureRing(format: format, framesPerCycle: 512))
        let gate = CapturePauseGate(seamSamples: 512)
        let initial = gate.attachStampSink { [weak ring] raw in ring?.setPauseStamp(raw) }
        ring.setPauseStamp(initial)

        // Write cycles across pause & resume BEFORE the worker starts draining.
        Cycle(value: 0.3, sampleTime: 0).write(into: ring)
        gate.setPaused(true)
        Cycle(value: -0.4, sampleTime: 512).write(into: ring)
        Cycle(value: -0.5, sampleTime: 1_024).write(into: ring)
        gate.setPaused(false)
        Cycle(value: 0.2, sampleTime: 1_536).write(into: ring)

        let admitted = OSAllocatedUnfairLock<[Float]>(initialState: [])
        let thread = Thread {
            ring.runStamped({
                { buffer, _, stamp in
                    guard let ptr = buffer.floatChannelData?[0] else { return }
                    let samples = Array(UnsafeBufferPointer(start: ptr, count: Int(buffer.frameLength)))
                    let kept = gate.admit(samples, at: stamp)
                    admitted.withLock { $0 += kept }
                }
            }, onOverflow: {})
        }
        thread.start()
        ring.finish()

        let out = admitted.withLock { $0 }
        XCTAssertEqual(out.count, 512 + 512 + 512)
        XCTAssertEqual(out.filter { $0 > 0.25 }.count, 512, "pre-pause speech kept")
        XCTAssertEqual(out.filter { $0 == 0 }.count, 512, "pause seam silence")
        XCTAssertEqual(out.filter { $0 < 0 }.count, 0, "private paused speech excluded")
        XCTAssertEqual(out.last ?? 0, 0.2, accuracy: 1e-4)
        XCTAssertEqual(gate.committedSampleCount, out.count)
    }

    /// AudioHardware.h allows a disabled stream to deliver `mData == nil` with
    /// nonzero `mDataByteSize`. Zero the destination slot so previous ring
    /// audio from an earlier rotation can never replay.
    func testNilDataWithValidByteCountCannotReplayOldAudio() throws {
        let ring = try XCTUnwrap(CaptureRing(format: format, framesPerCycle: 512))
        let received = Received()
        for n in 0..<ring.slotCount {
            Cycle(value: 0.25, sampleTime: Double(n * 512)).write(into: ring)
        }
        let handler: CaptureHandler = { buffer, time in
            received.add(buffer, time)
            guard Int(time.sampleTime) == (ring.slotCount - 1) * 512 else { return }
            for n in 0..<12 {
                var list = AudioBufferList()
                var stamp = AudioTimeStamp()
                stamp.mSampleTime = Double((ring.slotCount + n) * 512)
                stamp.mFlags = .sampleTimeValid
                list.mNumberBuffers = 1
                list.mBuffers = AudioBuffer(mNumberChannels: 1, mDataByteSize: 512 * 4, mData: nil)
                ring.write(&list, at: &stamp)
            }
            _ = ring.sealForFreeze()
        }
        ring.run({ handler }, onOverflow: { received.overflowed() })
        ring.finish()
        XCTAssertEqual(received.overflowCount, 0)
        XCTAssertEqual(received.all.prefix(ring.slotCount).filter { $0.first == 0.25 }.count, ring.slotCount)
        XCTAssertTrue(received.all.dropFirst(ring.slotCount).allSatisfy { $0.first == 0 })
    }

    func testRingHasOverflowedLatchesAfterOverflow() throws {
        let ring = try XCTUnwrap(CaptureRing(format: format, framesPerCycle: 512))
        XCTAssertFalse(ring.hasOverflowed)
        for n in 0..<(ring.slotCount + 2) {
            Cycle(value: 0.25, sampleTime: Double(n * 512)).write(into: ring)
        }
        XCTAssertTrue(ring.hasOverflowed)
        let sealed = ring.sealForFreeze()
        XCTAssertTrue(sealed.overflowed)
        // A sealed ring waits for its worker to drain every accepted cycle.
        let received = Received()
        _ = worker(ring, into: received)
        ring.finish()
        XCTAssertTrue(ring.hasOverflowed)
        XCTAssertEqual(received.all.count, ring.slotCount)
    }
}
