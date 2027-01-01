import AVFoundation
import CoreAudio
import Darwin
import DictationCore
import os
import XCTest
@testable import DictationAudio

final class ThreeMicCaptureTests: XCTestCase {
    /// The take's own file. A take this short can be over before a busy disk has opened
    /// one: then it is held in memory only, and its file is written from there.
    private func takeFile(of recording: CapturedRecording) async throws -> URL {
        do {
            return try await recording.durableURL()
        } catch AudioCaptureError.writeFailed("recording durability is busy") {
            // The take before this one still settles on a slow disk. The file is whole and can be read.
            return try await recording.readableURL()
        } catch AudioCaptureError.writeFailed {
            // The disk was too busy for its file, so it's written from memory, as for History.
            let url = try await recording.materializedRecoveryURL()
            return try XCTUnwrap(url)
        }
    }

    private func makeTempDir() throws -> URL {
        let basePath = ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory()
        let dir = URL(fileURLWithPath: basePath, isDirectory: true)
            .appending(path: "three-mic-capture-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func hostTicks(from base: UInt64, addingSeconds delta: Double) -> UInt64 {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        let nanos = delta * 1e9
        let ticks = Int64((nanos * Double(max(1, info.denom)) / Double(max(1, info.numer))).rounded())
        return UInt64(bitPattern: Int64(bitPattern: base) &+ ticks)
    }

    private final class FakeMonoInput: CaptureInput, @unchecked Sendable {
        let format: AVAudioFormat
        let kind: MicrophoneKind
        private let lock = NSLock()
        private var handler: CaptureHandler?
        private var onLost: (@Sendable () -> Void)?
        private var onFormatChanged: (@Sendable () -> Void)?
        private var _starts = 0
        private var _stops = 0
        private var _routeWatchCount = 0
        private var _pauseStamp: UInt64 = 0

        init(sampleRate: Double = 16_000, kind: MicrophoneKind = .builtIn) {
            self.format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: sampleRate,
                channels: 1,
                interleaved: false
            )!
            self.kind = kind
        }

        var starts: Int { lock.withLock { _starts } }
        var stops: Int { lock.withLock { _stops } }
        var routeWatchCount: Int { lock.withLock { _routeWatchCount } }
        var attachedPauseStamp: UInt64 { lock.withLock { _pauseStamp } }

        func attachPauseStampTarget(_ register: (@escaping @Sendable (UInt64) -> Void) -> UInt64) {
            let initial = register { [weak self] raw in
                self?.lock.withLock { self?._pauseStamp = raw }
            }
            lock.withLock { _pauseStamp = initial }
        }

        func enableRouteChangeWatching(resolvePreferredDevice _: @escaping @Sendable () -> AudioDeviceID?) {
            lock.withLock { _routeWatchCount += 1 }
        }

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

        func start() throws { lock.withLock { _starts += 1 } }
        func stop() { lock.withLock { _stops += 1 } }

        func triggerFormatChanged() {
            lock.withLock { onFormatChanged }?()
        }

        func emit(value: Float, frames: Int, caughtAt hostTime: UInt64? = nil) {
            emit([Float](repeating: value, count: frames), caughtAt: hostTime)
        }

        func emit(_ samples: [Float], caughtAt hostTime: UInt64? = nil) {
            guard let h = lock.withLock({ handler }) else { return }
            h(buffer(samples), hostTime.map { AVAudioTime(hostTime: $0, sampleTime: 0, atRate: format.sampleRate) }
                ?? AVAudioTime(sampleTime: 0, atRate: format.sampleRate))
        }

        func buffer(_ samples: [Float]) -> AVAudioPCMBuffer {
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
            buffer.frameLength = AVAudioFrameCount(samples.count)
            for (i, sample) in samples.enumerated() { buffer.floatChannelData![0][i] = sample }
            return buffer
        }
    }

    private final class FakeThreeMicInput: ThreeMicTaggedCaptureInput, @unchecked Sendable {
        let format: AVAudioFormat
        let kind: MicrophoneKind = .builtIn
        let threeMicDeviceUID: String?
        let coldStartPreRoll: ThreeMicColdStartPreRoll?
        private let lock = NSLock()
        private var handler: CaptureHandler?
        private var onLost: (@Sendable () -> Void)?
        private var onFormatChanged: (@Sendable () -> Void)?
        private var _starts = 0
        private var _stops = 0
        private var _ringOverflowed = false
        private let refusesToStart: Bool

        init(
            sampleRate: Double = 48_000,
            interleaved: Bool = true,
            deviceUID: String = "BuiltInMic-UID",
            preRoll: ThreeMicColdStartPreRoll? = nil,
            refusesToStart: Bool = false
        ) {
            self.refusesToStart = refusesToStart
            let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 3)!
            var desc = AudioStreamBasicDescription(
                mSampleRate: sampleRate,
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: interleaved
                    ? (kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked)
                    : (kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved),
                mBytesPerPacket: interleaved ? 12 : 4,
                mFramesPerPacket: 1,
                mBytesPerFrame: interleaved ? 12 : 4,
                mChannelsPerFrame: 3,
                mBitsPerChannel: 32,
                mReserved: 0
            )
            self.format = AVAudioFormat(streamDescription: &desc, channelLayout: layout)!
            self.threeMicDeviceUID = deviceUID
            self.coldStartPreRoll = preRoll
        }

        var handlerMayFollowStart: Bool { true }
        var starts: Int { lock.withLock { _starts } }
        var stops: Int { lock.withLock { _stops } }
        var hasRingOverflowed: Bool {
            get { lock.withLock { _ringOverflowed } }
            set { lock.withLock { _ringOverflowed = newValue } }
        }

        func sealForFreeze() -> (drain: AsyncStream<Void>?, overflowed: Bool)? {
            hasRingOverflowed ? (nil, true) : nil
        }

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

        func start() throws {
            lock.withLock { _starts += 1 }
            if refusesToStart { throw AudioCaptureError.engineUnavailable("refused") }
        }
        func stop() { lock.withLock { _stops += 1 } }

        /// The values are as loud as the take gets them; the raw channels are far quieter.
        /// `room` is a tone of 1 kHz on the first microphone, 0 at every eighth sample of 16 kHz.
        func emitInterleaved(
            ch0: Float, ch1: Float, ch2: Float, frames: Int, room: Float = 0, caughtAt hostTime: UInt64? = nil
        ) {
            let ch0 = ch0 / ThreeMicSettings.rawGain, ch1 = ch1 / ThreeMicSettings.rawGain, ch2 = ch2 / ThreeMicSettings.rawGain
            emitRaw(ch0: ch0, ch1: ch1, ch2: ch2, frames: frames, room: room / ThreeMicSettings.rawGain, caughtAt: hostTime)
        }

        /// Emits raw channel values verbatim (e.g. a 3-channel USB interface already at line level).
        func emitRaw(ch0: Float, ch1: Float, ch2: Float, frames: Int, room: Float = 0, caughtAt hostTime: UInt64? = nil) {
            let step = 2 * Float.pi * 1_000 / Float(format.sampleRate)
            guard let h = lock.withLock({ handler }),
                  let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else {
                return
            }
            buf.frameLength = AVAudioFrameCount(frames)
            if format.isInterleaved {
                let abl = UnsafeMutableAudioBufferListPointer(buf.mutableAudioBufferList)
                if let ptr = abl[0].mData?.assumingMemoryBound(to: Float.self) {
                    for i in 0..<frames {
                        ptr[i * 3 + 0] = ch0 + room * sin(step * Float(i))
                        ptr[i * 3 + 1] = ch1
                        ptr[i * 3 + 2] = ch2
                    }
                }
            } else if let ptrs = buf.floatChannelData {
                for i in 0..<frames {
                    ptrs[0][i] = ch0 + room * sin(step * Float(i))
                    ptrs[1][i] = ch1
                    ptrs[2][i] = ch2
                }
            }
            let when = hostTime.map { AVAudioTime(hostTime: $0, sampleTime: 0, atRate: format.sampleRate) }
                ?? AVAudioTime(sampleTime: 0, atRate: format.sampleRate)
            h(buf, when)
        }

        func triggerFormatChanged() {
            lock.withLock { onFormatChanged }?()
        }

        /// Emits a raw buffer with an arbitrary format (e.g. sudden 16 kHz on a 48 kHz input).
        func emitMismatchedBuffer(sampleRate: Double, channels: Int, value: Float, frames: Int) {
            guard let h = lock.withLock({ handler }),
                  let layout = AVAudioChannelLayout(
                      layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels)
                  ) else { return }
            let mismatchFormat: AVAudioFormat?
            if channels > 2 {
                mismatchFormat = AVAudioFormat(
                    commonFormat: .pcmFormatFloat32,
                    sampleRate: sampleRate,
                    interleaved: false,
                    channelLayout: layout
                )
            } else {
                mismatchFormat = AVAudioFormat(
                    commonFormat: .pcmFormatFloat32,
                    sampleRate: sampleRate,
                    channels: AVAudioChannelCount(channels),
                    interleaved: false
                )
            }
            guard let fmt = mismatchFormat,
                  let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(frames)),
                  let ptrs = buf.floatChannelData else { return }
            buf.frameLength = AVAudioFrameCount(frames)
            let scaled = channels >= 2 ? (value / ThreeMicSettings.rawGain) : value
            for c in 0..<channels {
                for i in 0..<frames { ptrs[c][i] = scaled }
            }
            h(buf, AVAudioTime(sampleTime: 0, atRate: sampleRate))
        }
    }

    /// Causal live session double with exact 96 ms (1536 sample) latency,
    /// sum-of-channels join, Voice Lock mark capture, and injectable error.
    private final class MockLiveSession: ThreeMicLiveSession, @unchecked Sendable {
        let sampleRate: Int
        let channels: Int
        let latencySamples16k = ThreeMicSettings.liveLatencySamples16k

        private let lock = NSLock()
        private let failAfter16k: Int?
        private var decPhase = 0
        private var input16k = 0
        private var emittedRaw = 0
        private var skippedLatency = 0
        private var emittedAligned = 0
        private var queue: [Float] = []
        private var pending: [[Float]]
        private var pushedFDDT: [(firstStep: Int, steps: Int)] = []
        private var pushedMarks: Int = 0
        private var flushCount = 0
        private var refChannel = 0
        private var loudestRaw: Float = 0
        /// Everything that was joined, to be heard again half as loud. `nil`: it can't look back.
        private var all: [Float]?

        init(sampleRate: Int, channels: Int, failAfter16k: Int? = nil, looksBack: Bool = false) {
            self.sampleRate = sampleRate
            self.channels = channels
            self.failAfter16k = failAfter16k
            all = looksBack ? [] : nil
            self.pending = Array(repeating: [], count: channels)
        }

        var flushes: Int { lock.withLock { flushCount } }
        var fddtCalls: [(firstStep: Int, steps: Int)] { lock.withLock { pushedFDDT } }
        var markCount: Int { lock.withLock { pushedMarks } }
        var loudest: Float { lock.withLock { loudestRaw } }

        func processInterleaved(_ samples: UnsafeBufferPointer<Float>, frames: Int) -> [Float]? {
            guard frames >= 0, samples.count >= frames * channels else { return nil }
            var planar = Array(repeating: [Float](repeating: 0, count: frames), count: channels)
            for c in 0..<channels {
                for i in 0..<frames { planar[c][i] = samples[i * channels + c] }
            }
            return processPlanar(planar)
        }

        func processPlanar(_ planar: [[Float]]) -> [Float]? {
            lock.withLock {
                guard planar.count == channels, let frames = planar.first?.count else { return nil }
                if let failAfter16k, input16k >= failAfter16k { return nil }

                var dec = Array(repeating: [Float](), count: channels)
                if sampleRate == 48_000 {
                    for i in 0..<frames {
                        decPhase += 1
                        if decPhase < 3 { continue }
                        decPhase = 0
                        for c in 0..<channels { dec[c].append(planar[c][i]) }
                    }
                } else {
                    dec = planar
                }

                let added = dec[0].count
                for c in 0..<channels { pending[c].append(contentsOf: dec[c]) }
                input16k += added
                all?.append(contentsOf: (0..<added).map { at in dec.reduce(0) { $0 + $1[at] } })

                var rawOut: [Float] = []
                while pending[0].count >= 512 {
                    let ch0Peak = pending[0].prefix(512).reduce(Float(0)) { max($0, abs($1)) }
                    let ch1Peak = channels > 1 ? pending[1].prefix(512).reduce(Float(0)) { max($0, abs($1)) } : 0
                    if ch0Peak < 1e-7, ch1Peak > 1e-5 { refChannel = 1 } else if ch0Peak >= 1e-7 { refChannel = 0 }

                    for i in 0..<512 {
                        var sum: Float = 0
                        for c in 0..<channels { sum += pending[c][i] }
                        loudestRaw = max(loudestRaw, abs(sum))
                        queue.append(sum)
                    }
                    for c in 0..<channels { pending[c].removeFirst(512) }
                    for _ in 0..<512 {
                        if emittedRaw < latencySamples16k {
                            rawOut.append(0)
                        } else {
                            rawOut.append(queue.removeFirst())
                        }
                        emittedRaw += 1
                    }
                }
                let drop = min(latencySamples16k - skippedLatency, rawOut.count)
                skippedLatency += drop
                let out = drop > 0 ? Array(rawOut.dropFirst(drop)) : rawOut
                emittedAligned += out.count
                return out
            }
        }

        func joinedAgain(first samples: Int) -> [Float]? {
            lock.withLock {
                guard let all, samples <= min(all.count, ThreeMicLookBack.most) else { return nil }
                return all[..<samples].map { $0 / 2 }
            }
        }

        func flush() -> [Float]? {
            lock.withLock {
                flushCount += 1
                let count = pending[0].count
                for i in 0..<count {
                    var sum: Float = 0
                    for c in 0..<channels { sum += pending[c][i] }
                    loudestRaw = max(loudestRaw, abs(sum))
                    queue.append(sum)
                }
                for c in 0..<channels { pending[c].removeAll() }
                let remaining = max(0, input16k - emittedAligned)
                let tail = Array(queue.prefix(remaining))
                queue.removeAll()
                skippedLatency = latencySamples16k
                emittedAligned += tail.count
                return tail
            }
        }

        @discardableResult
        func pushMark(startSample16k: Int64, endSample16k: Int64, ownerProbability: Float) -> Bool {
            lock.withLock {
                guard endSample16k > startSample16k, ownerProbability.isFinite else { return false }
                pushedMarks += 1
                return true
            }
        }

        @discardableResult
        func pushFDDT(firstStep: Int, fddt: [Float]) -> Bool {
            lock.withLock {
                guard firstStep >= 0, fddt.count.isMultiple(of: 4) else { return false }
                if !fddt.isEmpty { pushedFDDT.append((firstStep, fddt.count / 4)) }
                return true
            }
        }

        func stats() -> ThreeMicLiveStats {
            lock.withLock {
                ThreeMicLiveStats(
                    activeChannelsMask: (1 << channels) - 1,
                    refChannel: refChannel,
                    usedVoiceLock: !pushedFDDT.isEmpty || pushedMarks > 0,
                    framesProcessed: emittedRaw / 512,
                    aimUpdates: 0,
                    channelDead: Array(repeating: false, count: channels),
                    channelClipped: Array(repeating: false, count: channels),
                    memoryBytes: 4_540_000
                )
            }
        }
    }

    /// Joins to the sum of the channels, so a joined sample is told from a heard one.
    private final class MockThreeMicProvider: ThreeMicCaptureProvider, ThreeMicSession, @unchecked Sendable {
        private let lock = NSLock()
        private let enabled: Bool
        private let mode: ThreeMicJoinMode
        private let liveFailAfter16k: Int?
        private let provideMarks: Bool
        private let looksBack: Bool
        private let whispers: Bool
        private let wantsThem: Bool
        /// What a take that was joined whole is said to be.
        private let signs: AimSigns?
        private var _heard: [(count: Int, signs: Int)] = []
        let joinsPieces: Bool
        private var _openSessionCalls = 0
        private var _openLiveSessionCalls = 0
        private var _joins: [(count: Int, rows: Int)] = []
        private var _loudest: Float = 0
        private var _lastLiveSession: MockLiveSession?
        private let markRouter = ThreeMicLiveMarkRouter()

        init(
            enabled: Bool,
            mode: ThreeMicJoinMode = .offline,
            liveFailAfter16k: Int? = nil,
            provideMarks: Bool = true,
            looksBack: Bool = false,
            whispers: Bool = false,
            joinsPieces: Bool = false,
            wantsThem: Bool = true,
            signs: AimSigns? = nil
        ) {
            self.signs = signs
            self.joinsPieces = joinsPieces
            self.wantsThem = wantsThem
            self.enabled = enabled
            self.mode = mode
            self.liveFailAfter16k = liveFailAfter16k
            self.provideMarks = provideMarks
            self.looksBack = looksBack
            self.whispers = whispers
        }

        var openSessionCalls: Int { lock.withLock { _openSessionCalls } }
        var openLiveSessionCalls: Int { lock.withLock { _openLiveSessionCalls } }
        var joins: [(count: Int, rows: Int)] { lock.withLock { _joins } }
        var lastLiveSession: MockLiveSession? { lock.withLock { _lastLiveSession } }
        var activeMarkTake: DictationSessionID? { markRouter.currentTake }
        /// Of the joined sound, before it is raised.
        var loudest: Float { lock.withLock { _loudest } }

        func isEnabled() -> Bool { enabled }
        func joinMode() -> ThreeMicJoinMode { mode }
        func wantsThreeMicrophones() -> Bool { wantsThem }
        func heard(_ samples: [Float], signs: [AimSigns]) {
            lock.withLock { _heard.append((samples.count, signs.count)) }
        }
        var heardTakes: [(count: Int, signs: Int)] { lock.withLock { _heard } }

        func openSession(sampleRate _: Int, channels _: Int) -> (any ThreeMicSession)? {
            lock.withLock { _openSessionCalls += 1 }
            return self
        }

        func openLiveSession(sampleRate: Int, channels: Int) -> (any ThreeMicLiveSession)? {
            let live = MockLiveSession(
                sampleRate: sampleRate, channels: channels, failAfter16k: liveFailAfter16k, looksBack: looksBack
            )
            lock.withLock {
                _openLiveSessionCalls += 1
                _lastLiveSession = live
            }
            return live
        }

        func registerLiveMarkConsumer(
            for session: DictationSessionID,
            _ consumer: @escaping @Sendable (_ firstStep: Int, _ fddt: [Float]) -> Void
        ) {
            markRouter.register(take: session, consumer: consumer)
        }

        func unregisterLiveMarkConsumer(for session: DictationSessionID) {
            markRouter.unregister(take: session)
        }

        @discardableResult
        func pushExternalMarks(for session: DictationSessionID, firstStep: Int, fddt: [Float]) -> Bool {
            markRouter.deliver(for: session, firstStep: firstStep, fddt: fddt)
        }

        func voiceLockMarks(samples16k: [Float], deviceUID _: String?) async -> ThreeMicMarks? {
            guard provideMarks else { return nil }
            return ThreeMicMarks(
                rows: [Float](repeating: 0.7, count: max(1, samples16k.count / 1280) * 4), isWhispered: whispers
            )
        }

        func joinedWithSigns(planar: [[Float]], fddt: [Float]?) -> (sound: [Float], signs: AimSigns?)? {
            joinOffline(planar: planar, fddt: fddt).map { ($0, signs) }
        }

        func joinOffline(planar: [[Float]], fddt: [Float]?) -> [Float]? {
            let count = planar[0].count / 3
            lock.withLock { _joins.append((count, (fddt?.count ?? 0) / 4)) }
            let joined: [Float] = (0..<count).map { frame in
                let at = frame * 3
                return planar[0][at] + planar[1][at] + planar[2][at]
            }
            lock.withLock { _loudest = max(_loudest, joined.max() ?? 0) }
            return joined
        }
    }

    private func threeMicCapture(
        _ input: FakeThreeMicInput, _ provider: MockThreeMicProvider, fallback: FakeMonoInput? = nil
    ) throws -> MicrophoneCapture {
        MicrophoneCapture(
            directory: try makeTempDir(),
            openInput: { _ in
                if fallback == nil { XCTFail("three microphones are there") }
                return fallback ?? FakeMonoInput()
            },
            threeMicProvider: provider,
            openThreeMicInput: { _, _, _ in input }
        )
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func increment() { lock.withLock { value += 1 } }
        var count: Int { lock.withLock { value } }
    }

    func testSwitchOffMakesZeroThreeMicCalls() async throws {
        let dir = try makeTempDir()
        let mono = FakeMonoInput()
        let threeMicOpenCalls = Counter()
        let provider = MockThreeMicProvider(enabled: false)

        let capture = MicrophoneCapture(
            directory: dir,
            openInput: { _ in mono },
            threeMicProvider: provider,
            openThreeMicInput: { _, _, _ in
                threeMicOpenCalls.increment()
                return FakeThreeMicInput()
            }
        )

        _ = try await capture.startRecording()
        mono.emit(value: 0.4, frames: 320)
        let recording = try await capture.freezeRecording()

        XCTAssertEqual(threeMicOpenCalls.count, 0, "switch off must not call three-mic opener")
        XCTAssertEqual(provider.openSessionCalls, 0, "switch off must not open a three-mic session")
        XCTAssertEqual(mono.starts, 1)
        XCTAssertEqual(recording.samples?.count, 320)
        XCTAssertEqual(recording.samples?.first ?? 0, 0.4, accuracy: 1e-4)
    }

    /// One microphone. A busy Mac hands the sound over late: what was said before the
    /// pause is in the take, and what was said in it is not, whenever it arrives.
    func testAPauseCutsWhereItWasPressedHoweverLateTheSoundArrives() async throws {
        let microphone = FakeMonoInput(sampleRate: 16_000)
        let capture = MicrophoneCapture(directory: try makeTempDir(), openInput: { _ in microphone })
        _ = try await capture.startRecording()
        let before = mach_absolute_time()
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertTrue(capture.setPaused(true))
        let paused = mach_absolute_time()
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertTrue(capture.setPaused(false))
        let after = mach_absolute_time()

        microphone.emit([Float](repeating: 0.3, count: 800), caughtAt: before)
        microphone.emit([Float](repeating: -0.5, count: 1_600), caughtAt: paused)
        microphone.emit([Float](repeating: 0.2, count: 800), caughtAt: after)
        let recording = try await capture.freezeRecording()
        let samples = try XCTUnwrap(recording.samples)
        XCTAssertEqual(samples.count, 3_200)
        XCTAssertTrue(samples.prefix(800).allSatisfy { $0 == 0.3 })
        XCTAssertTrue(samples.dropFirst(800).prefix(1_600).allSatisfy { $0 == 0 }, "what was said in the pause")
        XCTAssertTrue(samples.suffix(800).allSatisfy { $0 == 0.2 })
        _ = try await takeFile(of: recording)
    }

    /// It hears a microphone as it is and waits for nothing.
    func testALessonHasTheOrdinaryMicrophone() async throws {
        let mono = FakeMonoInput(), asked = Counter()
        let provider = MockThreeMicProvider(enabled: true, wantsThem: false)
        let capture = MicrophoneCapture(
            directory: try makeTempDir(), openInput: { _ in mono }, threeMicProvider: provider,
            openThreeMicInput: { _, _, _ in
                asked.increment()
                return FakeThreeMicInput()
            }
        )
        _ = try await capture.startRecording()
        mono.emit(value: 0.4, frames: 3_200)
        let recording = try await capture.freezeRecording()

        XCTAssertEqual(asked.count, 0)
        XCTAssertEqual(provider.openSessionCalls, 0)
        XCTAssertEqual(recording.samples?.count, 3_200)
        _ = try? await recording.durableURL()
        XCTAssertTrue(provider.heardTakes.isEmpty, "nobody was aimed at")
    }

    /// macOS shows the three microphones and then doesn't let them begin.
    func testATakeGoesOnWithTheOrdinaryMicrophoneWhenTheThreeRefuse() async throws {
        let mono = FakeMonoInput(), three = FakeThreeMicInput(refusesToStart: true)
        let provider = MockThreeMicProvider(enabled: true)
        let capture = try threeMicCapture(three, provider, fallback: mono)
        _ = try await capture.startRecording()
        mono.emit(value: 0.4, frames: 3_200)
        let recording = try await capture.freezeRecording()

        XCTAssertEqual([three.starts, mono.starts], [1, 1])
        XCTAssertGreaterThanOrEqual(three.stops, 1, "and gives them back")
        XCTAssertEqual(recording.samples?.count, 3_200)
        XCTAssertEqual(recording.samples?.first ?? 0, 0.4, accuracy: 1e-4)
        _ = try? await recording.durableURL()
    }

    /// The key is up while macOS is still being asked.
    func testNoMicrophoneBeginsForAPressThatIsOver() async throws {
        let mono = FakeMonoInput(), session = DictationSessionID()
        let isAsked = AsyncStream<Void>.makeStream(), answer = DispatchSemaphore(value: 0)
        let capture = MicrophoneCapture(
            directory: try makeTempDir(),
            openInput: { _ in
                isAsked.continuation.yield()
                answer.wait()
                return mono
            }
        )
        let start = Task { try await capture.startRecording(session: session, disposition: RecordingDisposition()) }
        for await _ in isAsked.stream { break }
        XCTAssertTrue(capture.callOffStart(of: session))
        answer.signal()
        do {
            _ = try await start.value
            XCTFail("it began")
        } catch {}
        XCTAssertEqual(mono.starts, 0)

        answer.signal()
        let next = DictationSessionID()
        _ = try await capture.startRecording(session: next, disposition: RecordingDisposition())
        XCTAssertFalse(capture.callOffStart(of: next), "this one listens")
        XCTAssertEqual(mono.starts, 1)
        await capture.abortRecording(session: next, expectedURL: nil)
    }

    /// Takes teach in the order in which they were said, and one thrown away teaches nothing.
    func testATakeThrownAwayTeachesNothing() async throws {
        let provider = MockThreeMicProvider(enabled: true, signs: AimSigns([1, 0, 0, 0, 0, 0])), input = UncheckedBox(FakeThreeMicInput())
        let capture = MicrophoneCapture(
            directory: try makeTempDir(), openInput: { _ in FakeMonoInput() }, threeMicProvider: provider,
            openThreeMicInput: { _, _, _ in input.value }
        )
        for (blocks, isThrownAway) in [(10, false), (12, true), (14, false)] {
            input.value = FakeThreeMicInput()
            let take = RecordingDisposition(), session = DictationSessionID()
            let url = try await capture.startRecording(session: session, disposition: take)
            for _ in 0..<blocks { input.value.emitInterleaved(ch0: 0.1, ch1: 0.2, ch2: 0.3, frames: 4_800) }
            if isThrownAway { take.markDeletedAfterWork() }
            let recording = try await capture.freezeRecording(session: session, expectedURL: url)
            _ = try? await recording.durableURL()
        }
        for _ in 0..<6_000 where provider.heardTakes.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(provider.heardTakes.map(\.count), [16_000, 22_400])
        XCTAssertEqual(provider.heardTakes.map(\.signs), [1, 1])
    }

    /// With the switch off a take is what one microphone's converter made of it, to
    /// the last sample: the recording, its file, the sound on its way and the pieces.
    func testWithTheSwitchOffATakeIsTheOneMicrophonesToTheLastSample() async throws {
        for (rate, provider) in [
            (48_000.0, nil), (48_000, MockThreeMicProvider(enabled: false)),
            (16_000, nil), (16_000, MockThreeMicProvider(enabled: false)),
        ] as [(Double, MockThreeMicProvider?)] {
            let input = FakeMonoInput(sampleRate: rate)
            let capture = MicrophoneCapture(
                directory: try makeTempDir(), openInput: { _ in input }, threeMicProvider: provider
            )
            let live = UncheckedBox<[Float]>([]), pieces = UncheckedBox<[Float]>([])
            await (capture as any AudioCapturing).setLiveAudioSink { live.value += $0 }
            await (capture as any AudioCapturing).setSegmentSink { pieces.value += $0 }
            let target = try XCTUnwrap(AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false
            ))
            let converter = try MicrophoneCapture.converter(
                from: input.format, to: target, factory: { AVAudioConverter(from: $0, to: $1) }
            )
            XCTAssertEqual(converter == nil, rate == 16_000)

            _ = try await capture.startRecording()
            var expected: [Float] = [], at = 0, noise: UInt64 = 7, silenceLeft = capture.pauseSeamSamples
            // Two sentences with a second of room between them; buffers of uneven sizes; a pause of the take.
            for turn in 0..<400 {
                let frames = [480, 512, 441, 1_024][turn % 4]
                let speaks = !(170..<290).contains(turn), isPaused = (60..<100).contains(turn)
                let sound: [Float] = (0..<frames).map { i in
                    noise = noise &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                    let hiss = Float(noise >> 40) / Float(1 << 24) - 0.5
                    return hiss * 0.002 + (speaks ? 0.3 * sin(Float(at + i) * 0.031) * abs(sin(Float(at + i) * 0.000_4)) : 0)
                }
                at += frames
                XCTAssertTrue(capture.setPaused(isPaused))
                input.emit(sound)
                let heard = try MicrophoneCapture.extractSamples(from: input.buffer(sound), using: converter, target: target)
                let kept = isPaused ? min(silenceLeft, heard.count) : 0
                silenceLeft -= kept
                expected += isPaused ? [Float](repeating: 0, count: kept) : heard
            }
            let recording = try await capture.freezeRecording()

            XCTAssertGreaterThan(expected.count, 60_000)
            XCTAssertEqual(recording.samples, expected, "\(rate)")
            XCTAssertEqual(live.value, expected, "\(rate)")
            XCTAssertTrue(expected.starts(with: pieces.value), "\(rate)")
            XCTAssertEqual(silenceLeft, 0)
            XCTAssertEqual(capture.recordedSampleCount, expected.count, "\(rate)")
            let url = try await takeFile(of: recording)
            let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
            let whole = try XCTUnwrap(AVAudioPCMBuffer(
                pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)
            ))
            try file.read(into: whole)
            XCTAssertEqual(whole.frameLength, AVAudioFrameCount(expected.count))
            let samples = try XCTUnwrap(whole.floatChannelData?[0])
            XCTAssertLessThan(zip(expected, UnsafeBufferPointer(start: samples, count: expected.count))
                .map { abs($0 - $1) }.max() ?? 1, 0.000_1, "\(rate)")
            XCTAssertEqual(provider?.openSessionCalls ?? 0, 0)
        }
    }

    func testIneligibleDeviceFallsBackSilentlyToTodayPath() async throws {
        let dir = try makeTempDir()
        let headset = FakeMonoInput(kind: .bluetooth)
        let threeMicOpenCalls = Counter()
        let provider = MockThreeMicProvider(enabled: true)

        let capture = MicrophoneCapture(
            directory: dir,
            openInput: { _ in headset },
            threeMicProvider: provider,
            openThreeMicInput: { _, _, _ in
                threeMicOpenCalls.increment()
                return nil // e.g. AirPods / Intel / active call / 1-ch mic
            }
        )

        _ = try await capture.startRecording()
        headset.emit(value: 0.3, frames: 400)
        let recording = try await capture.freezeRecording()

        XCTAssertEqual(threeMicOpenCalls.count, 1)
        XCTAssertEqual(provider.openSessionCalls, 0)
        XCTAssertEqual(headset.starts, 1)
        XCTAssertEqual(recording.samples?.count, 400)
    }

    /// Live words come from the first microphone, the finished take is the joined one.
    func testHearsTheFirstMicrophoneAndFinishesWithTheJoinedSound() async throws {
        let input = FakeThreeMicInput()
        let provider = MockThreeMicProvider(enabled: true)
        let capture = try threeMicCapture(input, provider)
        let heard = UncheckedBox<[Float]>([])
        await (capture as any AudioCapturing).setLiveAudioSink { heard.value += $0 }

        _ = try await capture.startRecording()
        for _ in 0..<10 { input.emitInterleaved(ch0: 0.1, ch1: 0.2, ch2: 0.3, frames: 4_800) }
        let recording = try await capture.freezeRecording()

        for _ in 0..<6_000 where heard.value.count < 12_000 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(heard.value.dropFirst(8_000).first ?? 0, 0.1, accuracy: 1e-3)
        XCTAssertEqual(recording.samples?.count, 16_000)
        XCTAssertEqual(recording.samples?[8_000] ?? 0, 0.6, accuracy: 1e-3)
        XCTAssertTrue(recording.isJoinedAtRelease)
        XCTAssertEqual(provider.joins.map(\.count), [16_000], "one join for a take without a pause")
        XCTAssertTrue(recording.holdsSeveralMicrophones)
        XCTAssertGreaterThan(provider.joins.first?.rows ?? 0, 0, "Voice Lock marks the owner")
    }

    /// The reading that begins at a pause may be the one that is pasted.
    func testAPauseIsReadFromTheJoinedSound() async throws {
        let input = FakeThreeMicInput()
        let provider = MockThreeMicProvider(enabled: true)
        let capture = try threeMicCapture(input, provider)
        let early = UncheckedBox<[Float]>([])
        await (capture as any AudioCapturing).setLiveSegmentSink {
            if case let .startSpeculative(samples, baseOffset) = $0, baseOffset == 0 { early.value = samples }
        }

        _ = try await capture.startRecording()
        for _ in 0..<30 { input.emitInterleaved(ch0: 0.1, ch1: 0.2, ch2: 0.3, frames: 4_800) }
        for _ in 0..<8 { input.emitInterleaved(ch0: 0, ch1: 0, ch2: 0, frames: 4_800) }
        let recording = try await capture.freezeRecording()

        let samples = try XCTUnwrap(recording.samples)
        XCTAssertGreaterThan(early.value.count, 24_000)
        XCTAssertEqual(early.value.dropFirst(8_000).first ?? 0, 0.6, accuracy: 1e-3, "read from one microphone")
        XCTAssertEqual(Array(samples.prefix(early.value.count)), early.value)
        XCTAssertEqual(recording.consumedSampleCount, 0)
    }

    /// An ordinary voice, a pause, more of it, a loud word, and the end: whoever hears
    /// the take must hear the same from three microphones as from one. The level drives
    /// the meter and ends a hands-free take.
    func testATakeSoundsTheSameWithThreeMicrophonesAsWithOne() async throws {
        struct NothingDrawn: Error {}
        let script: [(level: Float, tenths: Int)] = [(0.3, 30), (0.005, 5), (0.1, 130), (0.005, 9), (0.3, 20), (0.65, 3), (0.005, 5)]
        func hear(
            _ capture: MicrophoneCapture, _ levels: OSAllocatedUnfairLock<[Float]>, _ emit: (Float) -> Void
        ) async throws -> (levels: [Float], pieces: [String], kept: Float, take: CapturedRecording) {
            let pieces = UncheckedBox<[String]>([])
            await (capture as any AudioCapturing).setLiveSegmentSink {
                switch $0 {
                case let .startSpeculative(samples, baseOffset): pieces.value.append("pause \(baseOffset) \(samples.count)")
                case .cancelSpeculative: pieces.value.append("goes on")
                case let .commit(samples): pieces.value.append("cut \(samples.count)")
                default: break
                }
            }
            _ = try await capture.startRecording()
            for part in script {
                for _ in 0..<part.tenths {
                    // The meter leaves out what comes faster than it draws. It draws once for
                    // three pieces. Of a whole tenth at once, macOS's converter keeps a part back.
                    let drawn = levels.withLock(\.count)
                    for _ in 0..<3 { emit(part.level) }
                    for _ in 0..<60_000 where levels.withLock(\.count) == drawn { try await Task.sleep(for: .milliseconds(1)) }
                    guard levels.withLock(\.count) > drawn else { throw NothingDrawn() }
                }
            }
            let take = try await capture.freezeRecording()
            let file = try AVAudioFile(forReading: try await takeFile(of: take))
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(
                pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)
            ))
            try file.read(into: buffer)
            let kept = Array(UnsafeBufferPointer(
                start: try XCTUnwrap(buffer.floatChannelData)[0], count: Int(buffer.frameLength)
            ))
            XCTAssertGreaterThan(kept.count, 300_000)
            return (levels.withLock { $0 }, pieces.value, kept.dropFirst(16_000).first ?? 0, take)
        }

        let mono = FakeMonoInput(sampleRate: 48_000), levelsOfOne = OSAllocatedUnfairLock<[Float]>(initialState: [])
        let one = try await hear(
            MicrophoneCapture(
                directory: makeTempDir(), onSamples: { block in levelsOfOne.withLock { $0.append(block.reduce(0) { max($0, abs($1)) }) } },
                openInput: { _ in mono }
            ), levelsOfOne
        ) { mono.emit(value: $0, frames: 1_600) }
        let input = FakeThreeMicInput(), levelsOfThree = OSAllocatedUnfairLock<[Float]>(initialState: [])
        let three = try await hear(
            MicrophoneCapture(
                directory: makeTempDir(), onSamples: { block in levelsOfThree.withLock { $0.append(block.reduce(0) { max($0, abs($1)) }) } },
                openInput: { _ in FakeMonoInput() }, threeMicProvider: MockThreeMicProvider(enabled: true),
                openThreeMicInput: { _, _, _ in input }
            ), levelsOfThree
        ) { input.emitInterleaved(ch0: $0, ch1: 0, ch2: 0, frames: 1_600) }

        XCTAssertEqual(input.starts, 1)
        XCTAssertEqual(one.levels.count, three.levels.count)
        for (one, three) in zip(one.levels, three.levels) { XCTAssertEqual(one, three, accuracy: 1e-3) }
        XCTAssertGreaterThan(one.pieces.filter { $0.hasPrefix("cut") }.count, 0, "the script has a cut")
        XCTAssertEqual(one.pieces, three.pieces)
        XCTAssertEqual(one.kept, three.kept, accuracy: 1e-3)
        XCTAssertEqual(one.take.consumedSampleCount, three.take.consumedSampleCount)
        XCTAssertEqual(one.take.samples?.count, three.take.samples?.count)
        XCTAssertGreaterThan(three.take.consumedSampleCount, 0)
        XCTAssertFalse(three.take.isJoinedAtRelease, "read in pieces, so it stays the first microphone's")
        XCTAssertFalse(three.take.holdsSeveralMicrophones)
    }

    /// The join gets the raw channels. After it a loud voice is bent, never clipped.
    func testAVoiceTooLoudForTheRaiseIsBentAfterTheJoin() async throws {
        XCTAssertEqual(ThreeMicSettings.raised(-0.5 / ThreeMicSettings.rawGain), -0.5, accuracy: 1e-4)
        XCTAssertEqual(ThreeMicSettings.raised(1), 1, accuracy: 1e-4)
        let input = FakeThreeMicInput()
        let provider = MockThreeMicProvider(enabled: true)
        let capture = try threeMicCapture(input, provider)
        let heard = UncheckedBox<[Float]>([])
        await (capture as any AudioCapturing).setLiveAudioSink { heard.value += $0 }

        _ = try await capture.startRecording()
        for _ in 0..<10 { input.emitInterleaved(ch0: 0.9, ch1: 0.2, ch2: 0.1, frames: 4_800) }
        let recording = try await capture.freezeRecording()

        for _ in 0..<6_000 where heard.value.count < 12_000 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(heard.value.dropFirst(8_000).first ?? 0, 0.874, accuracy: 2e-3)
        XCTAssertEqual(recording.samples?[8_000] ?? 0, 0.979, accuracy: 2e-3)
        XCTAssertEqual(provider.loudest, 1.2 / ThreeMicSettings.rawGain, accuracy: 1e-4)
    }

    /// The raw channels go on during a pause of the take; what is said then is not in it.
    func testWhatIsSaidWhileTheTakeIsPausedStaysOut() async throws {
        let input = FakeThreeMicInput()
        let provider = MockThreeMicProvider(enabled: true)
        let capture = try threeMicCapture(input, provider)

        _ = try await capture.startRecording()
        for _ in 0..<5 { input.emitInterleaved(ch0: 0.1, ch1: 0.2, ch2: 0.3, frames: 4_800) }
        XCTAssertTrue(capture.setPaused(true))
        for _ in 0..<20 { input.emitInterleaved(ch0: 0.5, ch1: 0.5, ch2: 0.5, frames: 4_800) }
        XCTAssertTrue(capture.setPaused(false))
        for _ in 0..<5 { input.emitInterleaved(ch0: 0.1, ch1: 0.2, ch2: 0.3, frames: 4_800) }
        let recording = try await capture.freezeRecording()

        let samples = try XCTUnwrap(recording.samples)
        XCTAssertLessThan(samples.count, 24_000)
        // The converter lets its last few samples out when the sound goes on.
        XCTAssertLessThan(samples.count { abs($0) > 0.2 }, 1_600)
        XCTAssertTrue(provider.joins.isEmpty)
    }

    func testATakeOverTheLimitStaysTheFirstMicrophones() async throws {
        let input = FakeThreeMicInput()
        let provider = MockThreeMicProvider(enabled: true)
        let capture = try threeMicCapture(input, provider)

        _ = try await capture.startRecording()
        for _ in 0..<31 { input.emitInterleaved(ch0: 0.1, ch1: 0.2, ch2: 0.3, frames: 48_000) }
        let recording = try await capture.freezeRecording()

        let samples = try XCTUnwrap(recording.samples)
        XCTAssertGreaterThan(samples.count, 490_000)
        XCTAssertEqual(samples[8_000], 0.1, accuracy: 1e-3)
        XCTAssertTrue(provider.joins.isEmpty)
    }

    /// Forty seconds with one pause: a piece leaves at the pause, and nobody paused in the
    /// twenty seconds behind it. All of it is read from the joined sound.
    func testALongTakeIsJoinedPieceByPiece() async throws {
        let input = FakeThreeMicInput()
        let provider = MockThreeMicProvider(enabled: true, joinsPieces: true)
        let capture = try threeMicCapture(input, provider)
        let pieces = UncheckedBox<[[Float]]>([])
        await (capture as any AudioCapturing).setLiveSegmentSink { if case let .commit(samples) = $0 { pieces.value.append(samples) } }

        _ = try await capture.startRecording()
        for _ in 0..<200 { input.emitInterleaved(ch0: 0.1, ch1: 0.2, ch2: 0.3, frames: 4_800) }
        for _ in 0..<10 { input.emitInterleaved(ch0: 0, ch1: 0, ch2: 0, frames: 4_800) }
        for _ in 0..<200 { input.emitInterleaved(ch0: 0.1, ch1: 0.2, ch2: 0.3, frames: 4_800) }
        let recording = try await capture.freezeRecording()

        let samples = try XCTUnwrap(recording.samples), left = recording.consumedSampleCount
        XCTAssertEqual(samples.count, 41 * 16_000, "to the last moment that the channels have")
        XCTAssertEqual(pieces.value.map(\.count), [left], "one piece, and it is what was counted")
        XCTAssertGreaterThan(left, 20 * 16_000)
        XCTAssertEqual(pieces.value.first, Array(samples.prefix(left)), "the take holds what was read")
        for second in [0.5, 10, 19.5, 21.5, 30, 40.99] {
            XCTAssertEqual(samples[Int(second * 16_000)], 0.6, accuracy: 1e-3, "at \(second) s")
        }
        XCTAssertEqual(samples[Int(20.6 * 16_000)], 0, accuracy: 1e-3)
        XCTAssertTrue(recording.isJoinedAtRelease)
        XCTAssertTrue(recording.holdsSeveralMicrophones)
        XCTAssertNil(recording.aimSigns, "no sign is true of all of it")
        XCTAssertLessThanOrEqual(provider.joins.map(\.count).max() ?? 0, 30 * 16_000)
    }

    /// The first word, heard by one microphone while the MacBook went over to three, stays in
    /// front of a long take, and every moment behind it stays where it was said.
    func testTheFirstWordOpensALongTakeToo() async throws {
        let prefix = ThreeMicColdStartPreRoll()
        let input = FakeThreeMicInput(preRoll: prefix)
        let provider = MockThreeMicProvider(enabled: true, joinsPieces: true)
        let capture = try threeMicCapture(input, provider)
        let pieces = UncheckedBox<[[Float]]>([])
        await (capture as any AudioCapturing).setLiveSegmentSink { if case let .commit(samples) = $0 { pieces.value.append(samples) } }

        _ = try await capture.startRecording()
        prefix.append(samples16k: [Float](repeating: 0.35, count: 4_800), startHostSeconds: nil)
        for _ in 0..<200 { input.emitInterleaved(ch0: 0.1, ch1: 0.2, ch2: 0.3, frames: 4_800) }
        for _ in 0..<10 { input.emitInterleaved(ch0: 0, ch1: 0, ch2: 0, frames: 4_800) }
        for _ in 0..<200 { input.emitInterleaved(ch0: 0.1, ch1: 0.2, ch2: 0.3, frames: 4_800) }
        let recording = try await capture.freezeRecording()

        let samples = try XCTUnwrap(recording.samples), left = recording.consumedSampleCount
        XCTAssertEqual(samples.count, 4_800 + 41 * 16_000)
        XCTAssertGreaterThan(left, 20 * 16_000)
        XCTAssertEqual(pieces.value.first, Array(samples.prefix(left)), "the take holds what was read")
        XCTAssertEqual(samples[4_700], 0.35, accuracy: 0.002, "the first word")
        for second in [0.5, 10, 19.5, 21.5, 30, 40.99] {
            XCTAssertEqual(samples[4_800 + Int(second * 16_000)], 0.6, accuracy: 1e-3, "at \(second) s of the three")
        }
        XCTAssertEqual(samples[4_800 + Int(20.6 * 16_000)], 0, accuracy: 1e-3)
        XCTAssertLessThanOrEqual(provider.joins.map(\.count).max() ?? 0, 30 * 16_000)
    }

    /// Up to half a minute from which nothing has left it is joined as a whole, as ever.
    func testATakeUnderTheLimitIsStillJoinedAsAWhole() async throws {
        let input = FakeThreeMicInput()
        let provider = MockThreeMicProvider(enabled: true, joinsPieces: true)
        let capture = try threeMicCapture(input, provider)
        await (capture as any AudioCapturing).setLiveSegmentSink { _ in }

        _ = try await capture.startRecording()
        for _ in 0..<280 { input.emitInterleaved(ch0: 0.1, ch1: 0.2, ch2: 0.3, frames: 4_800) }
        let recording = try await capture.freezeRecording()

        XCTAssertEqual(recording.consumedSampleCount, 0)
        XCTAssertEqual(provider.joins.last?.count, 28 * 16_000)
        XCTAssertEqual(recording.samples?.count, 28 * 16_000)
        XCTAssertTrue(recording.pieceSigns.isEmpty)
    }

    /// The raw channels go on while a take is paused, so behind it they are no longer the
    /// take. What was joined before that has been read, and stays.
    func testBehindAPausedStretchALongTakeIsTheFirstMicrophones() async throws {
        let input = FakeThreeMicInput()
        let provider = MockThreeMicProvider(enabled: true, joinsPieces: true)
        let capture = try threeMicCapture(input, provider)
        await (capture as any AudioCapturing).setLiveSegmentSink { _ in }

        _ = try await capture.startRecording()
        for _ in 0..<200 { input.emitInterleaved(ch0: 0.1, ch1: 0.2, ch2: 0.3, frames: 4_800) }
        for _ in 0..<10 { input.emitInterleaved(ch0: 0, ch1: 0, ch2: 0, frames: 4_800) }
        // The piece has to be there before the microphones are given up.
        for _ in 0..<6_000 where provider.joins.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(capture.setPaused(true))
        input.emitInterleaved(ch0: 0.5, ch1: 0.5, ch2: 0.5, frames: 4_800)
        XCTAssertTrue(capture.setPaused(false))
        for _ in 0..<150 { input.emitInterleaved(ch0: 0.1, ch1: 0.2, ch2: 0.3, frames: 4_800) }
        let recording = try await capture.freezeRecording()

        let samples = try XCTUnwrap(recording.samples)
        XCTAssertEqual(samples[8_000], 0.6, accuracy: 1e-3)
        XCTAssertEqual(samples[30 * 16_000], 0.1, accuracy: 1e-3)
        XCTAssertGreaterThan(recording.consumedSampleCount, 0)
    }

    func testMidTakeFormatChangeGoesOnWithOneMicrophoneAndKeepsTheTake() async throws {
        let input = FakeThreeMicInput(interleaved: false)
        let fallback = FakeMonoInput(sampleRate: 16_000, kind: .bluetooth)
        let provider = MockThreeMicProvider(enabled: true)
        let capture = try threeMicCapture(input, provider, fallback: fallback)

        _ = try await capture.startRecording()
        input.emitInterleaved(ch0: 0.1, ch1: 0.2, ch2: 0.3, frames: 4_800)
        input.triggerFormatChanged()
        for _ in 0..<2_400 where fallback.starts == 0 { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(fallback.starts, 1)
        fallback.emit(value: 0.5, frames: 640)
        let recording = try await capture.freezeRecording()

        let samples = try XCTUnwrap(recording.samples)
        XCTAssertGreaterThan(samples.count, 1_200 + 640)
        XCTAssertEqual(samples[800], 0.1, accuracy: 1e-3)
        XCTAssertEqual(samples.last ?? 0, 0.5, accuracy: 1e-4)
        XCTAssertTrue(provider.joins.isEmpty)
    }

    // MARK: - Live-aim three-microphone streaming tests

    /// In live mode, the live audio sink, segmenter, frozen PCM, and kept WAV
    /// (used by History and "Read it again") all receive the same joined sound,
    /// with zero offline joins and `isJoinedAtRelease == false`.
    func testLiveThreeMicStreamsJoinedSoundToLiveSinksAndHistoryWAV() async throws {
        let input = FakeThreeMicInput()
        let provider = MockThreeMicProvider(enabled: true, mode: .live)
        let capture = try threeMicCapture(input, provider)
        let heard = OSAllocatedUnfairLock<[Float]>(initialState: [])
        let early = OSAllocatedUnfairLock<[Float]>(initialState: [])
        await (capture as any AudioCapturing).setLiveAudioSink { block in
            heard.withLock { $0.append(contentsOf: block) }
        }
        await (capture as any AudioCapturing).setLiveSegmentSink {
            if case let .startSpeculative(samples, baseOffset) = $0, baseOffset == 0 {
                early.withLock { $0 = samples }
            }
        }

        _ = try await capture.startRecording()
        // A loud room throughout 3.0 s of speech + 0.8 s pause. DC alone is quiet.
        for _ in 0..<30 { input.emitInterleaved(ch0: 0.5, ch1: 0.04, ch2: 0.06, frames: 4_800, room: 0.02) }
        for _ in 0..<8 { input.emitInterleaved(ch0: 0, ch1: 0, ch2: 0, frames: 4_800, room: 0.02) }
        let recording = try await capture.freezeRecording()

        let samples = try XCTUnwrap(recording.samples)
        XCTAssertEqual(samples.count, 38 * 1_600)
        XCTAssertFalse(recording.isJoinedAtRelease, "live-joined sound is not swapped at release")
        XCTAssertTrue(recording.holdsSeveralMicrophones)
        XCTAssertTrue(provider.joins.isEmpty, "zero offline joins in live mode")
        XCTAssertEqual(provider.openLiveSessionCalls, 1)
        XCTAssertEqual(provider.lastLiveSession?.flushes, 1, "only final <= 96 ms flushed at key")

        // The test joiner keeps every third 48 kHz frame, starting with
        // index 2. The same room tone must reach all four consumers.
        let joined: Float = 0.6 + 0.02 * sin(.pi / 12)
        let liveAudio = heard.withLock { $0 }
        XCTAssertEqual(liveAudio.count, samples.count)
        XCTAssertEqual(liveAudio[8_000], joined, accuracy: 1e-3)
        XCTAssertEqual(samples[8_000], joined, accuracy: 1e-3)
        let spec = early.withLock { $0 }
        XCTAssertGreaterThan(spec.count, 24_000)
        XCTAssertEqual(spec[8_000], joined, accuracy: 1e-3)
        XCTAssertEqual(Array(samples.prefix(spec.count)), spec)

        // On-disk WAV (what History keeps and "Read it again" uses) equals the exact joined sound
        let wavURL = try await takeFile(of: recording)
        let file = try AVAudioFile(forReading: wavURL)
        let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buf)
        let kept = Array(UnsafeBufferPointer(start: try XCTUnwrap(buf.floatChannelData?[0]), count: Int(buf.frameLength)))
        XCTAssertEqual(kept.count, samples.count)
        XCTAssertEqual(kept[8_000], joined, accuracy: 2e-3)
    }

    /// What is heard while the person speaks is joined as it comes; a reading that begins
    /// at a pause, and the finished take, get the same sound joined with what is known by then.
    func testAPauseAndTheKeyHearTheTakeAgain() async throws {
        let input = FakeThreeMicInput()
        let capture = try threeMicCapture(input, MockThreeMicProvider(enabled: true, mode: .live, looksBack: true))
        let heard = UncheckedBox<[Float]>([]), early = UncheckedBox<[Float]>([])
        await (capture as any AudioCapturing).setLiveAudioSink { heard.value += $0 }
        await (capture as any AudioCapturing).setLiveSegmentSink {
            if case let .startSpeculative(samples, baseOffset) = $0, baseOffset == 0 { early.value = samples }
        }

        _ = try await capture.startRecording()
        for _ in 0..<30 { input.emitInterleaved(ch0: 0.5, ch1: 0.04, ch2: 0.06, frames: 4_800, room: 0.02) }
        for _ in 0..<8 { input.emitInterleaved(ch0: 0, ch1: 0, ch2: 0, frames: 4_800, room: 0.02) }
        // The pause is read beside the take. A key that is up before that gets the
        // first sound here, and the app throws such an early reading away.
        for _ in 0..<6_000 where early.value.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let recording = try await capture.freezeRecording()

        let samples = try XCTUnwrap(recording.samples)
        XCTAssertEqual(samples.count, 38 * 1_600)
        XCTAssertEqual(samples[8_000], 0.3, accuracy: 0.02, "heard again")
        XCTAssertTrue(recording.isJoinedAtRelease)
        XCTAssertTrue(recording.holdsSeveralMicrophones)
        XCTAssertGreaterThan(early.value.count, 24_000)
        XCTAssertEqual(Array(samples.prefix(early.value.count)), early.value, "the take may end with this reading")
        for _ in 0..<6_000 where heard.value.count < samples.count { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(heard.value[8_000], 0.6, accuracy: 0.02, "the running sound is left alone")
    }

    /// With nothing to take away the finished take is one microphone's.
    func testSyntheticPauseIsSilentEvenWhenTheFirstMicrophoneIsRestored() async throws {
        let input = FakeThreeMicInput(sampleRate: 48_000)
        let capture = try threeMicCapture(input, MockThreeMicProvider(enabled: true, mode: .live))
        _ = try await capture.startRecording()
        for _ in 0..<5 { input.emitInterleaved(ch0: 0.5, ch1: 0.04, ch2: 0.06, frames: 4_800) }
        XCTAssertTrue(capture.setPaused(true))
        for _ in 0..<10 { input.emitInterleaved(ch0: 0.8, ch1: 0.5, ch2: 0.5, frames: 4_800) }
        XCTAssertTrue(capture.setPaused(false))
        for _ in 0..<5 { input.emitInterleaved(ch0: 0.5, ch1: 0.04, ch2: 0.06, frames: 4_800) }
        let recording = try await capture.freezeRecording()
        let samples = try XCTUnwrap(recording.samples)
        XCTAssertFalse(recording.holdsSeveralMicrophones)
        XCTAssertEqual(samples.count, 16_000 + capture.pauseSeamSamples)
        XCTAssertEqual(samples[4_000], 0.5, accuracy: 1e-3)
        XCTAssertEqual(samples[8_000..<(8_000 + capture.pauseSeamSamples)].filter { $0 != 0 }.count, 0)
        XCTAssertEqual(samples[samples.count - 4_000], 0.5, accuracy: 1e-3)
    }

    func testInAQuietRoomTheTakeIsReadFromOneMicrophone() async throws {
        let input = FakeThreeMicInput()
        let capture = try threeMicCapture(input, MockThreeMicProvider(enabled: true, mode: .live, looksBack: true))
        _ = try await capture.startRecording()
        for _ in 0..<30 { input.emitInterleaved(ch0: 0.5, ch1: 0.04, ch2: 0.06, frames: 4_800, room: 0.005) }
        let recording = try await capture.freezeRecording()
        XCTAssertEqual(recording.samples?.count, 48_000)
        XCTAssertEqual(recording.samples?[8_000] ?? 0, 0.5, accuracy: 0.01)
        XCTAssertFalse(recording.holdsSeveralMicrophones)
    }

    /// Voice Lock knows a whisper after a second. Pause, key and file get one microphone's sound.
    func testAWhisperedTakeIsReadFromOneMicrophone() async throws {
        for mode in [ThreeMicJoinMode.live, .offline] {
            let input = FakeThreeMicInput()
            let capture = try threeMicCapture(input, MockThreeMicProvider(enabled: true, mode: mode, looksBack: true, whispers: true))
            _ = try await capture.startRecording()
            for _ in 0..<30 {
                input.emitInterleaved(ch0: 0.5, ch1: 0.04, ch2: 0.06, frames: 4_800)
                try await Task.sleep(for: .milliseconds(5))
            }
            let recording = try await capture.freezeRecording()
            let samples = try XCTUnwrap(recording.samples)
            XCTAssertEqual(samples.count, 48_000, accuracy: 400)
            XCTAssertLessThan(samples[1_000...].map { abs($0 - 0.5) }.max() ?? 1, 1e-3, "\(mode)")
            XCTAssertFalse(recording.holdsSeveralMicrophones, "\(mode)")
        }
    }

    func testALongTakeHearsItsStartAgain() async throws {
        let input = FakeThreeMicInput()
        let capture = try threeMicCapture(input, MockThreeMicProvider(enabled: true, mode: .live, looksBack: true))
        _ = try await capture.startRecording()
        for _ in 0..<140 { input.emitInterleaved(ch0: 0.5, ch1: 0.04, ch2: 0.06, frames: 4_800, room: 0.02) }
        let recording = try await capture.freezeRecording()

        let samples = try XCTUnwrap(recording.samples)
        XCTAssertEqual(samples.count, 140 * 1_600)
        XCTAssertEqual(samples[159_000], 0.3, accuracy: 0.02)
        XCTAssertEqual(samples[161_000], 0.6, accuracy: 0.02)
        XCTAssertEqual(samples.last ?? 0, 0.6, accuracy: 0.03)
        for index in 1..<samples.count { XCTAssertLessThan(abs(samples[index] - samples[index - 1]), 0.05) }
        XCTAssertTrue(recording.holdsSeveralMicrophones)
    }

    /// A take that went on with a headset is not the joiner's alone.
    func testATakeThatChangedItsMicrophoneStaysAsItWasHeard() async throws {
        let input = FakeThreeMicInput(sampleRate: 48_000, interleaved: false)
        let fallback = FakeMonoInput(sampleRate: 16_000, kind: .bluetooth)
        let capture = try threeMicCapture(
            input, MockThreeMicProvider(enabled: true, mode: .live, looksBack: true), fallback: fallback
        )
        _ = try await capture.startRecording()
        for _ in 0..<10 { input.emitInterleaved(ch0: 0.5, ch1: 0.04, ch2: 0.06, frames: 4_800) }
        input.triggerFormatChanged()
        for _ in 0..<2_400 where fallback.starts == 0 { try await Task.sleep(for: .milliseconds(25)) }
        fallback.emit(value: 0.5, frames: 640)
        let recording = try await capture.freezeRecording()

        XCTAssertEqual(recording.samples?[8_000] ?? 0, 0.6, accuracy: 1e-3)
        XCTAssertFalse(recording.isJoinedAtRelease)
        XCTAssertTrue(recording.holdsSeveralMicrophones, "its first part is")
    }

    func testAHeadsetHandoffAfterAWhisperKeepsTheEarlierJoinOutOfVoiceLearning() async throws {
        let input = FakeThreeMicInput(sampleRate: 48_000, interleaved: false)
        let fallback = FakeMonoInput(sampleRate: 16_000, kind: .bluetooth)
        let provider = MockThreeMicProvider(enabled: true, mode: .live, looksBack: true, whispers: true)
        let capture = try threeMicCapture(input, provider, fallback: fallback)
        _ = try await capture.startRecording()
        for _ in 0..<15 { input.emitInterleaved(ch0: 0.5, ch1: 0.04, ch2: 0.06, frames: 4_800) }
        let live = try XCTUnwrap(provider.lastLiveSession)
        for _ in 0..<6_000 where live.fddtCalls.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(live.fddtCalls.isEmpty, "wait for the whispered mark")
        input.triggerFormatChanged()
        for _ in 0..<2_400 where fallback.starts == 0 { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertGreaterThan(fallback.starts, 0)
        fallback.emit(value: 0.5, frames: 640)
        let recording = try await capture.freezeRecording()
        XCTAssertEqual(recording.samples?[8_000] ?? 0, 0.6, accuracy: 1e-3)
        XCTAssertFalse(recording.isJoinedAtRelease)
        XCTAssertTrue(recording.holdsSeveralMicrophones, "its first part remained joined")
    }

    func testLiveThreeMicZeroPointFourSecondTakeAt16kAnd48k() async throws {
        for rate in [16_000.0, 48_000.0] {
            let input = FakeThreeMicInput(sampleRate: rate)
            let provider = MockThreeMicProvider(enabled: true, mode: .live)
            let capture = try threeMicCapture(input, provider)

            _ = try await capture.startRecording()
            let stepFrames = Int(rate / 10.0) // 0.1 s per emit
            // Keep the room loud but the last 10 ms constant, so the final
            // sample checks the join and not the phase of the test tone.
            for _ in 0..<3 {
                input.emitInterleaved(ch0: 0.5, ch1: 0.04, ch2: 0.06, frames: stepFrames, room: 0.02)
            }
            let tail = stepFrames / 10
            input.emitInterleaved(ch0: 0.5, ch1: 0.04, ch2: 0.06, frames: stepFrames - tail, room: 0.02)
            input.emitInterleaved(ch0: 0.5, ch1: 0.04, ch2: 0.06, frames: tail)
            let recording = try await capture.freezeRecording()

            let samples = try XCTUnwrap(recording.samples)
            XCTAssertEqual(samples.count, 6_400, "0.4 s take at \(rate) Hz")
            let tone: Float = rate == 48_000 ? 0.02 * sin(.pi / 12) : 0
            XCTAssertEqual(samples[3_200], 0.6 + tone, accuracy: 1e-3)
            XCTAssertEqual(samples.last ?? 0, 0.6, accuracy: 1e-3)
            XCTAssertFalse(recording.isJoinedAtRelease)
        }
    }

    func testLiveThreeMicJoinerErrorMidTakeContinuesWithOneMicWithoutGapOrClick() async throws {
        let input = FakeThreeMicInput(sampleRate: 48_000)
        // Error after 1.0 s (16_000 @ 16 kHz)
        let provider = MockThreeMicProvider(enabled: true, mode: .live, liveFailAfter16k: 16_000)
        let capture = try threeMicCapture(input, provider)

        _ = try await capture.startRecording()
        for _ in 0..<20 { input.emitInterleaved(ch0: 0.4, ch1: 0.05, ch2: 0.05, frames: 4_800) }
        let recording = try await capture.freezeRecording()

        let samples = try XCTUnwrap(recording.samples)
        XCTAssertEqual(samples.count, 32_000, "exact 2.0 s with zero gap and zero doubled stretch")
        XCTAssertEqual(samples[4_000], 0.5, accuracy: 2e-3, "joined sound before error stays")
        XCTAssertEqual(samples[24_000], 0.4, accuracy: 2e-3, "one-microphone sound continues after error")
        // Verify no abrupt click across the fallback seam
        for i in 12_000..<20_000 {
            XCTAssertLessThan(abs(samples[i] - samples[i - 1]), 0.15, "click at sample \(i)")
        }
    }

    func testLiveThreeMicMidTakeHeadsetFlushesTailAndContinuesWithoutGapOrClick() async throws {
        let input = FakeThreeMicInput(sampleRate: 48_000, interleaved: false)
        let fallback = FakeMonoInput(sampleRate: 16_000, kind: .bluetooth)
        let provider = MockThreeMicProvider(enabled: true, mode: .live)
        let capture = try threeMicCapture(input, provider, fallback: fallback)

        _ = try await capture.startRecording()
        // 0.1 s (1600 samples @ 16 kHz — still inside the 96 ms pre-roll!)
        input.emitInterleaved(ch0: 0.5, ch1: 0.04, ch2: 0.06, frames: 4_800)
        input.triggerFormatChanged()
        for _ in 0..<2_400 where fallback.starts == 0 { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(fallback.starts, 1)
        fallback.emit(value: -0.5, frames: 640)
        let recording = try await capture.freezeRecording()

        let samples = try XCTUnwrap(recording.samples)
        XCTAssertEqual(samples.count, 1_600 + 640, "flushed 100 ms joined + 40 ms headset with zero gap")
        XCTAssertEqual(samples[800], 0.6, accuracy: 1e-3, "pre-headset words kept as joined sound")
        XCTAssertLessThan(abs(samples[1_600] - samples[1_599]), 0.05, "no click at headset seam")
        XCTAssertEqual(samples.last ?? 0, -0.5, accuracy: 1e-4)
    }

    func testLiveThreeMicRateMismatchAndPauseAndExternalMarks() async throws {
        // 1. Mid-take 48 kHz -> 16 kHz mismatch keeps all prior joined audio and converts new buffer
        let mismatchInput = FakeThreeMicInput(sampleRate: 48_000)
        let mismatchProvider = MockThreeMicProvider(enabled: true, mode: .live)
        let mismatchCapture = try threeMicCapture(mismatchInput, mismatchProvider)
        _ = try await mismatchCapture.startRecording()
        for _ in 0..<5 { mismatchInput.emitInterleaved(ch0: 0.5, ch1: 0.04, ch2: 0.06, frames: 4_800) }
        mismatchInput.emitMismatchedBuffer(sampleRate: 16_000, channels: 3, value: 0.25, frames: 1_600)
        let mismatchRec = try await mismatchCapture.freezeRecording()
        let mismatchSamples = try XCTUnwrap(mismatchRec.samples)
        XCTAssertEqual(mismatchSamples.count, 5 * 1_600 + 1_600)
        XCTAssertEqual(mismatchSamples[2_000], 0.6, accuracy: 1e-3)
        XCTAssertEqual(mismatchSamples.last ?? 0, 0.25, accuracy: 2e-3)

        // 2. Paused speech stays out without giving up live three-mic joining
        let pauseInput = FakeThreeMicInput(sampleRate: 48_000)
        let pauseProvider = MockThreeMicProvider(enabled: true, mode: .live)
        let pauseCapture = try threeMicCapture(pauseInput, pauseProvider)
        _ = try await pauseCapture.startRecording()
        for _ in 0..<5 { pauseInput.emitInterleaved(ch0: 0.5, ch1: 0.04, ch2: 0.06, frames: 4_800, room: 0.02) }
        XCTAssertEqual(pauseCapture.recordedSampleCount, 5 * 1_600, "where the camera's pictures are cut")
        XCTAssertTrue(pauseCapture.setPaused(true))
        for _ in 0..<10 { pauseInput.emitInterleaved(ch0: 0.5, ch1: 0.5, ch2: 0.5, frames: 4_800) }
        XCTAssertTrue(pauseCapture.setPaused(false))
        for _ in 0..<5 { pauseInput.emitInterleaved(ch0: 0.5, ch1: 0.04, ch2: 0.06, frames: 4_800, room: 0.02) }
        let pauseRec = try await pauseCapture.freezeRecording()
        let pauseSamples = try XCTUnwrap(pauseRec.samples)
        XCTAssertTrue(pauseRec.holdsSeveralMicrophones, "a synthetic pause must not make a loud room quiet")
        // The first moment of the pause is silence, as with one microphone.
        XCTAssertEqual(pauseSamples.count, 10 * 1_600 + pauseCapture.pauseSeamSamples)
        XCTAssertEqual(pauseCapture.recordedSampleCount, pauseSamples.count)
        let seam = 5 * 1_600..<5 * 1_600 + pauseCapture.pauseSeamSamples
        XCTAssertEqual(pauseSamples[seam].filter { $0 != 0 }.count, 0)
        XCTAssertEqual((pauseSamples[..<seam.lowerBound] + pauseSamples[seam.upperBound...]).filter { abs($0 - 0.6) > 0.05 }.count, 0)

        // 3. External Voice Lock marks (e.g. from VoiceCleaner) reach pushFDDT live
        let markInput = FakeThreeMicInput(sampleRate: 16_000)
        let markProvider = MockThreeMicProvider(enabled: true, mode: .live, provideMarks: false)
        let markCapture = try threeMicCapture(markInput, markProvider)
        let markSession = DictationSessionID()
        _ = try await markCapture.startRecording(session: markSession)
        for _ in 0..<10 { markInput.emitInterleaved(ch0: 0.3, ch1: 0, ch2: 0, frames: 1_600) }
        XCTAssertTrue(markProvider.pushExternalMarks(for: markSession, firstStep: 0, fddt: [Float](repeating: 0.8, count: 12 * 4)))
        _ = try await markCapture.freezeRecording()
        XCTAssertEqual(markProvider.lastLiveSession?.fddtCalls.first?.firstStep, 0)
        XCTAssertEqual(markProvider.lastLiveSession?.fddtCalls.first?.steps, 12)
    }

    func testLiveThreeMicTenMinuteTakeOverflowsToJoinedDiskWAVWithBoundedMemory() async throws {
        let input = FakeThreeMicInput(sampleRate: 16_000)
        let provider = MockThreeMicProvider(enabled: true, mode: .live, provideMarks: false)
        let capture = try threeMicCapture(input, provider)

        _ = try await capture.startRecording()
        // Give the background WAVWriter open a moment so disk streaming is attached before overflow.
        try await Task.sleep(for: .milliseconds(50))
        // 600 s at 16 kHz in 5 s blocks (120 emits), pacing lightly so FrameSink's 64-slot queue never saturates.
        for idx in 0..<120 {
            input.emitInterleaved(ch0: 0.3, ch1: 0, ch2: 0, frames: 80_000)
            if idx % 8 == 7 { try await Task.sleep(for: .milliseconds(5)) }
        }
        let recording = try await capture.freezeRecording()

        XCTAssertNil(recording.samples, "past 5-minute PCM cap, memory drops and disk WAV owns the take")
        XCTAssertEqual(recording.duration, 600.0, accuracy: 0.01)
        let wavURL = try await takeFile(of: recording)
        let file = try AVAudioFile(forReading: wavURL)
        XCTAssertEqual(Int(file.length), 600 * 16_000)
    }

    // MARK: - Live boundary & recovery safety tests

    private final class DrainingThreeMicInput: ThreeMicTaggedCaptureInput, @unchecked Sendable {
        let raw = FakeThreeMicInput(sampleRate: 16_000)
        let stopped = OSAllocatedUnfairLock(initialState: false)
        let drained = AsyncStream<Void>.makeStream()
        let manualDrain: Bool
        init(manualDrain: Bool = false) { self.manualDrain = manualDrain }
        let permit = DispatchSemaphore(value: 0)
        var format: AVAudioFormat { raw.format }
        var kind: MicrophoneKind { .builtIn }
        var threeMicDeviceUID: String? { raw.threeMicDeviceUID }
        var handlerMayFollowStart: Bool { true }
        func install(_ handler: @escaping CaptureHandler, onLost: @escaping @Sendable () -> Void) {
            raw.install(handler, onLost: onLost)
        }
        func install(
            _ handler: @escaping CaptureHandler,
            onLost: @escaping @Sendable () -> Void,
            onFormatChanged: @escaping @Sendable () -> Void
        ) {
            raw.install(handler, onLost: onLost, onFormatChanged: onFormatChanged)
        }
        func start() throws { try raw.start() }
        func sealForFreeze() -> (drain: AsyncStream<Void>?, overflowed: Bool)? {
            permit.signal()
            return (drained.stream, false)
        }
        func stop() {
            stopped.withLock { $0 = true }
            if manualDrain { return }
            _ = permit.wait(timeout: .now() + .seconds(2))
            raw.emitInterleaved(ch0: 0.3, ch1: 0, ch2: 0, frames: 512)
            drained.continuation.finish()
            raw.stop()
        }
    }

    func testKeyUpDuringOldRingDrainPreservesAllPendingSpeechOnDiskAndMemory() async throws {
        let input = DrainingThreeMicInput()
        defer { input.permit.signal() }
        let provider = MockThreeMicProvider(enabled: true, mode: .live)
        let capture = MicrophoneCapture(
            directory: try makeTempDir(),
            openInput: { _ in FakeMonoInput() },
            threeMicProvider: provider,
            openThreeMicInput: { _, _, _ in input }
        )
        _ = try await capture.startRecording()
        input.raw.emitInterleaved(ch0: 0.1, ch1: 0, ch2: 0, frames: 6_400)
        input.raw.triggerFormatChanged()
        for _ in 0..<12_000 where !input.stopped.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        guard input.stopped.withLock({ $0 }) else { return XCTFail("reopen never started") }
        let rec = try await capture.freezeRecording()
        input.permit.signal()
        let pcm = try XCTUnwrap(rec.samples)
        XCTAssertEqual(pcm.count, 6_912)
        XCTAssertEqual(pcm.last ?? 0, 0.3, accuracy: 0.001)
        XCTAssertEqual(provider.lastLiveSession?.flushes, 1)
        let url = try await takeFile(of: rec)
        let file = try AVAudioFile(forReading: url)
        XCTAssertEqual(Int(file.length), 6_912)
    }

    func testTheNextMicrophoneDoesNotResetThePauseOfADrainingTake() async throws {
        let first = DrainingThreeMicInput(manualDrain: true), second = FakeThreeMicInput(sampleRate: 16_000)
        defer { first.drained.continuation.finish() }
        let capture = MicrophoneCapture(
            directory: try makeTempDir(), openInput: { _ in FakeMonoInput() },
            threeMicProvider: MockThreeMicProvider(enabled: true, mode: .live),
            openThreeMicInput: { _, _, _ in
                if first.stopped.withLock({ $0 }) { return second }
                return first
            }
        )
        _ = try await capture.startRecording()
        first.raw.emitInterleaved(ch0: 0.1, ch1: 0, ch2: 0, frames: 6_400)
        XCTAssertTrue(capture.setPaused(true))
        let paused = mach_absolute_time()
        let freezing = Task { try await capture.freezeRecording() }
        let limit = ContinuousClock.now + .seconds(5)
        while !first.stopped.withLock({ $0 }), ContinuousClock.now < limit { await Task.yield() }
        guard first.stopped.withLock({ $0 }) else { return XCTFail("first input still running") }

        _ = try await capture.startRecording()
        second.emitInterleaved(ch0: 0.2, ch1: 0, ch2: 0, frames: 6_400)
        first.raw.emitInterleaved(ch0: -0.5, ch1: 0, ch2: 0, frames: 512, caughtAt: paused)
        first.drained.continuation.finish()
        let old = try await freezing.value
        XCTAssertEqual(capture.recordedSampleCount, 6_400)
        let new = try await capture.freezeRecording()
        let samples = try XCTUnwrap(old.samples)
        XCTAssertEqual(samples.count, 6_912)
        XCTAssertTrue(samples.suffix(512).allSatisfy { $0 == 0 })
        XCTAssertEqual(new.samples?.last ?? 0, 0.2, accuracy: 0.001)
    }

    func testTechnicalKeepIncludesPendingLiveJoinerTailOnDiskWithSingleFlush() async throws {
        for count in [1_600, 6_400] {
            let dir = try makeTempDir()
            let session = DictationSessionID()
            let raw = FakeThreeMicInput(sampleRate: 16_000)
            let provider = MockThreeMicProvider(enabled: true, mode: .live)
            let capture = MicrophoneCapture(
                directory: dir,
                openInput: { _ in FakeMonoInput() },
                threeMicProvider: provider,
                openThreeMicInput: { _, _, _ in raw }
            )
            let url = try await capture.startRecording(session: session)
            raw.emitInterleaved(ch0: 0.3, ch1: 0, ch2: 0, frames: count)
            await capture.containRecording(session: session, expectedURL: url)
            for _ in 0..<12_000 where capture.hasPendingPreservation {
                try await Task.sleep(for: .milliseconds(5))
            }
            let urls = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            let lengths = urls.compactMap { try? AVAudioFile(forReading: $0).length }
            // Red once on a very busy Mac, with no file to read. Next time it says which half was late.
            let seen = "count=\(count), still writing: \(capture.hasPendingPreservation), \(urls.map(\.lastPathComponent))"
            XCTAssertEqual(lengths.max(), AVAudioFramePosition(count), seen)
            XCTAssertEqual(provider.lastLiveSession?.flushes, 1, seen)
        }
    }

    func testMismatchMatchesDiskAndMemoryOnBothSidesOfSeam() async throws {
        let input = FakeThreeMicInput(sampleRate: 48_000)
        let capture = try threeMicCapture(input, MockThreeMicProvider(enabled: true, mode: .live))
        _ = try await capture.startRecording()
        input.emitInterleaved(ch0: 0.5, ch1: 0.04, ch2: 0.06, frames: 24_000)
        input.emitMismatchedBuffer(sampleRate: 16_000, channels: 3, value: 0.25, frames: 1_600)
        let rec = try await capture.freezeRecording()
        let pcm = try XCTUnwrap(rec.samples)
        let url = try await takeFile(of: rec)
        let file = try AVAudioFile(forReading: url)
        let b = try XCTUnwrap(AVAudioPCMBuffer(
            pcmFormat: file.processingFormat,
            frameCapacity: AVAudioFrameCount(file.length)
        ))
        try file.read(into: b)
        let channel = try XCTUnwrap(b.floatChannelData?[0])
        guard Int(b.frameLength) == pcm.count, pcm.count == 9_600 else {
            return XCTFail("incorrect sample count (\(b.frameLength) vs \(pcm.count))")
        }
        let maxDifference = pcm.indices.map { abs(pcm[$0] - channel[$0]) }.max() ?? 0
        XCTAssertLessThan(maxDifference, 0.002)
        XCTAssertEqual(pcm[7_000], 0.6, accuracy: 0.002)
        XCTAssertEqual(pcm[9_599], 0.25, accuracy: 0.002)
    }

    func testSwitchOffMatchesNoProviderBitForBit() async throws {
        func captureSamples(_ provider: MockThreeMicProvider?, at rate: Double) async throws -> [Float] {
            let mic = FakeMonoInput(sampleRate: rate)
            let capture = MicrophoneCapture(
                directory: try makeTempDir(),
                openInput: { _ in mic },
                threeMicProvider: provider,
                openThreeMicInput: { _, _, _ in XCTFail("disabled opener"); return nil }
            )
            _ = try await capture.startRecording()
            for i in 0..<30 {
                if i == 9 { XCTAssertTrue(capture.setPaused(true)) }
                if i == 17 { XCTAssertTrue(capture.setPaused(false)) }
                mic.emit(value: Float(i - 15) / 32, frames: 511 + i)
            }
            let saved = try await capture.freezeRecording()
            _ = try await takeFile(of: saved)
            return try XCTUnwrap(saved.samples)
        }
        for rate in [16_000.0, 48_000.0] {
            let provider = MockThreeMicProvider(enabled: false, mode: .live)
            let plain = try await captureSamples(nil, at: rate)
            let disabled = try await captureSamples(provider, at: rate)
            XCTAssertEqual(plain.map(\.bitPattern), disabled.map(\.bitPattern))
            XCTAssertEqual(provider.openLiveSessionCalls, 0)
        }
    }

    func testTakeScopedMarksIgnoreOldTakeAndKeepNewTakeRegistered() async throws {
        let provider = MockThreeMicProvider(enabled: true, mode: .live, provideMarks: false)
        let inputA = FakeThreeMicInput(sampleRate: 16_000)
        let inputB = FakeThreeMicInput(sampleRate: 16_000)
        let nextInput = OSAllocatedUnfairLock<Int>(initialState: 0)
        let capture = MicrophoneCapture(
            directory: try makeTempDir(),
            openInput: { _ in FakeMonoInput() },
            threeMicProvider: provider,
            openThreeMicInput: { _, _, _ in
                let idx = nextInput.withLock { $0 += 1; return $0 - 1 }
                return idx == 0 ? inputA : inputB
            }
        )

        let sessionA = DictationSessionID()
        _ = try await capture.startRecording(session: sessionA)
        inputA.emitInterleaved(ch0: 0.3, ch1: 0, ch2: 0, frames: 3_200)
        _ = try await capture.freezeRecording()

        let sessionB = DictationSessionID()
        _ = try await capture.startRecording(session: sessionB)
        inputB.emitInterleaved(ch0: 0.3, ch1: 0, ch2: 0, frames: 3_200)
        // Late marks for take A must be dropped and must not reach take B.
        XCTAssertFalse(provider.pushExternalMarks(for: sessionA, firstStep: 0, fddt: [Float](repeating: 0.9, count: 40)))
        XCTAssertTrue(provider.lastLiveSession?.fddtCalls.isEmpty ?? false)
        // Late unregister for take A must not remove take B's registration.
        provider.unregisterLiveMarkConsumer(for: sessionA)
        XCTAssertEqual(provider.activeMarkTake, sessionB)
        XCTAssertTrue(provider.pushExternalMarks(for: sessionB, firstStep: 0, fddt: [Float](repeating: 0.2, count: 16)))
        XCTAssertEqual(provider.lastLiveSession?.fddtCalls.first?.steps, 4)
        _ = try await capture.freezeRecording()
    }

    private final class UntypedRawThreeMicCallInput: CaptureInput, @unchecked Sendable {
        let raw: FakeThreeMicInput
        let kind: MicrophoneKind
        var format: AVAudioFormat { raw.format }
        var handlerMayFollowStart: Bool { false }

        init(sampleRate: Double = 16_000, kind: MicrophoneKind = .builtIn) {
            self.raw = FakeThreeMicInput(sampleRate: sampleRate, interleaved: false)
            self.kind = kind
        }

        func install(_ handler: @escaping CaptureHandler, onLost: @escaping @Sendable () -> Void) {
            raw.install(handler, onLost: onLost)
        }
        func install(
            _ handler: @escaping CaptureHandler,
            onLost: @escaping @Sendable () -> Void,
            onFormatChanged: @escaping @Sendable () -> Void
        ) {
            raw.install(handler, onLost: onLost, onFormatChanged: onFormatChanged)
        }
        func start() throws { try raw.start() }
        func stop() { raw.stop() }
    }

    /// Model the ordinary HAL opener returning the built-in 3-ch raw array while
    /// a call keeps Voice Processing on: enabled takes raise the raw fallback
    /// level once, while switch-off or external mics stay untouched.
    func testCallFallbackStillExposesRawBuiltInChannelsAndAppliesGainOnce() async throws {
        // 1. Mid-take fallback from 3-mic to ordinary built-in 3-ch raw HAL input.
        let old = FakeThreeMicInput(sampleRate: 16_000)
        let next = UntypedRawThreeMicCallInput(sampleRate: 16_000, kind: .builtIn)
        let capture = MicrophoneCapture(
            directory: try makeTempDir(),
            openInput: { _ in next },
            threeMicProvider: MockThreeMicProvider(enabled: true, mode: .live),
            openThreeMicInput: { _, _, _ in old }
        )
        _ = try await capture.startRecording()
        old.emitInterleaved(ch0: 0.28, ch1: 0, ch2: 0, frames: 6_400)
        old.triggerFormatChanged()
        for _ in 0..<30_000 where next.raw.starts == 0 { try await Task.sleep(for: .milliseconds(2)) }
        guard next.raw.starts == 1 else { return XCTFail("replacement not started") }
        next.raw.emitInterleaved(ch0: 0.28, ch1: 0, ch2: 0, frames: 3_200)
        let recording = try await capture.freezeRecording()
        let samples = try XCTUnwrap(recording.samples)
        XCTAssertEqual(samples.count, 9_600)
        XCTAssertEqual(samples[5_000], 0.28, accuracy: 0.002)
        XCTAssertEqual(samples[8_000], 0.28, accuracy: 0.002)
        _ = try await takeFile(of: recording)

        // 2. Initial fallback with three-mic enabled on raw built-in 3-ch also raises once.
        let initialCall = UntypedRawThreeMicCallInput(sampleRate: 16_000, kind: .builtIn)
        let initialCapture = MicrophoneCapture(
            directory: try makeTempDir(),
            openInput: { _ in initialCall },
            threeMicProvider: MockThreeMicProvider(enabled: true, mode: .live),
            openThreeMicInput: { _, _, _ in nil }
        )
        _ = try await initialCapture.startRecording()
        initialCall.raw.emitInterleaved(ch0: 0.28, ch1: 0, ch2: 0, frames: 3_200)
        let initialRec = try await initialCapture.freezeRecording()
        XCTAssertEqual(initialRec.samples?[1_600] ?? 0, 0.28, accuracy: 0.002)
        _ = try await takeFile(of: initialRec)

        // 3. Switch off leaves the exact same raw 3-ch input unboosted.
        let disabledCall = UntypedRawThreeMicCallInput(sampleRate: 16_000, kind: .builtIn)
        let disabledCapture = MicrophoneCapture(
            directory: try makeTempDir(),
            openInput: { _ in disabledCall },
            threeMicProvider: MockThreeMicProvider(enabled: false, mode: .live),
            openThreeMicInput: { _, _, _ in nil }
        )
        _ = try await disabledCapture.startRecording()
        disabledCall.raw.emitInterleaved(ch0: 0.28, ch1: 0, ch2: 0, frames: 3_200)
        let disabledRec = try await disabledCapture.freezeRecording()
        XCTAssertEqual(disabledRec.samples?[1_600] ?? 0, 0.28 / ThreeMicSettings.rawGain, accuracy: 0.001)
        _ = try await takeFile(of: disabledRec)
    }

    func testRingOverflowLatchesAndFailsNormalFreezeInsteadOfReopeningSilently() async throws {
        let input = FakeThreeMicInput(sampleRate: 16_000)
        let replacement = FakeMonoInput(sampleRate: 16_000)
        let failureSeen = OSAllocatedUnfairLock<AudioCaptureError?>(initialState: nil)
        let capture = MicrophoneCapture(
            directory: try makeTempDir(),
            onFailure: { _, err in failureSeen.withLock { $0 = err } },
            openInput: { _ in replacement },
            threeMicProvider: MockThreeMicProvider(enabled: true, mode: .live),
            openThreeMicInput: { _, _, _ in input }
        )
        _ = try await capture.startRecording()
        input.emitInterleaved(ch0: 0.2, ch1: 0.2, ch2: 0.2, frames: 6_400)
        input.hasRingOverflowed = true
        // Even if a format change fires right after overflow, reopen must latch
        // overflow as loss instead of masking the hole with a fresh input.
        input.triggerFormatChanged()
        for _ in 0..<12_000 where failureSeen.withLock({ $0 == nil }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(failureSeen.withLock { $0 }, .soundLost)
        XCTAssertEqual(replacement.starts, 0)

        do {
            _ = try await capture.freezeRecording()
            XCTFail("normal freeze must not return a silently truncated take after ring overflow")
        } catch let error as AudioCaptureError {
            XCTAssertEqual(error, .soundLost)
        }
    }

    func testVideoClockStartsAtAdmittedMonoEvenWhenOnlyTheArrayHasATimestamp() async throws {
        for timed in [false, true] {
            let prefix = ThreeMicColdStartPreRoll()
            let input = FakeThreeMicInput(preRoll: prefix)
            let provider = MockThreeMicProvider(enabled: true, mode: .live)
            let capture = try threeMicCapture(input, provider)
            let session = DictationSessionID()
            _ = try await capture.startRecording(session: session)
            let firstArrayTick = mach_absolute_time()
            let arrayTime = LipMonotonicClock.seconds(forHostTime: firstArrayTick)
            let monoStart = LipMonotonicClock.hostTimeSeconds(for: firstArrayTick) - 0.34
            prefix.append(samples16k: [Float](repeating: 0.35, count: 4_800), startHostSeconds: timed ? monoStart : nil)
            input.emitInterleaved(ch0: 0.3, ch1: 0, ch2: 0, frames: 4_800, caughtAt: firstArrayTick)
            for _ in 0..<6_000 {
                if await capture.firstFrameHostTimeSeconds() != nil { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            let recording = try await capture.freezeRecording()
            XCTAssertEqual(recording.samples?.count, 4_800 + 1_600)
            _ = try await takeFile(of: recording)
            guard case let .arrived(start) = await capture.firstFrame(for: session) else {
                return XCTFail("the camera needs the first frame of this take")
            }
            // Prefer a measured first timestamp even if negotiation left a gap.
            // Otherwise the retained 300 ms puts array sample zero at 300 ms.
            XCTAssertEqual(try XCTUnwrap(start), arrayTime - (timed ? 0.34 : 0.30), accuracy: 0.010)
        }
    }

    func testColdStartPreRollPrependsFirstWordAndWakesListeningBarOnRawSound() async throws {
        let preRoll = ThreeMicColdStartPreRoll()
        preRoll.append(samples16k: [Float](repeating: 0.35, count: 1_600), startHostSeconds: nil)
        let input = FakeThreeMicInput(sampleRate: 16_000, preRoll: preRoll)
        let provider = MockThreeMicProvider(enabled: true, mode: .live)
        let capture = try threeMicCapture(input, provider)

        _ = try await capture.startRecording()
        // Only 1,280 frames (80 ms): joined output is still empty (latency = 1,536),
        // yet pre-roll + raw reference wakes the listening bar immediately!
        input.emitInterleaved(ch0: 0.3, ch1: 0, ch2: 0, frames: 1_280)
        let awake = await capture.waitUntilAwake()
        XCTAssertTrue(awake)

        let recording = try await capture.freezeRecording()
        let samples = try XCTUnwrap(recording.samples)
        XCTAssertEqual(samples.count, 1_600 + 1_280)
        XCTAssertEqual(samples[400], 0.35, accuracy: 0.002, "cold-start first word prepended")
        XCTAssertEqual(samples.last ?? 0, 0.3, accuracy: 0.005, "joined live audio follows seamlessly")
        _ = try await takeFile(of: recording)
    }

    /// With the aim the channels are joined at a pause and at the end. The first word, said
    /// while the MacBook went over to three channels, opens the take there too, and only once.
    func testTheFirstWordOpensATakeThatIsJoinedAtItsEnd() async throws {
        for timed in [false, true] {
            let prefix = ThreeMicColdStartPreRoll()
            let input = FakeThreeMicInput(preRoll: prefix)
            let provider = MockThreeMicProvider(enabled: true)
            let capture = try threeMicCapture(input, provider)
            let heard = UncheckedBox<[Float]>([]), early = UncheckedBox<[Float]>([])
            await (capture as any AudioCapturing).setLiveAudioSink { heard.value += $0 }
            await (capture as any AudioCapturing).setLiveSegmentSink {
                if case let .startSpeculative(samples, baseOffset) = $0, baseOffset == 0 { early.value = samples }
            }
            let session = DictationSessionID()
            _ = try await capture.startRecording(session: session)
            let firstArrayTick = mach_absolute_time()
            let arrayTime = LipMonotonicClock.seconds(forHostTime: firstArrayTick)
            // With a time of its own, 40 ms of it are the array's already.
            prefix.append(
                samples16k: [Float](repeating: 0.35, count: timed ? 5_440 : 4_800),
                startHostSeconds: timed ? LipMonotonicClock.hostTimeSeconds(for: firstArrayTick) - 0.30 : nil
            )
            for block in 0..<27 {
                input.emitInterleaved(
                    ch0: 0.1, ch1: 0.2, ch2: 0.3, frames: 4_800, caughtAt: block == 0 ? firstArrayTick : nil
                )
            }
            for _ in 0..<8 { input.emitInterleaved(ch0: 0, ch1: 0, ch2: 0, frames: 4_800) }
            for _ in 0..<6_000 {
                if await capture.firstFrameHostTimeSeconds() != nil { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            let recording = try await capture.freezeRecording()

            let samples = try XCTUnwrap(recording.samples)
            XCTAssertEqual(samples.count, 4_800 + 35 * 1_600)
            XCTAssertEqual(samples[4_700], 0.35, accuracy: 0.002, "the first word")
            XCTAssertEqual(samples[4_800 + 8_000], 0.6, accuracy: 1e-3, "and the joined sound after it")
            XCTAssertTrue(recording.isJoinedAtRelease)
            XCTAssertEqual(provider.joins.last?.count, 35 * 1_600, "the array is joined without it")
            XCTAssertGreaterThan(early.value.count, 24_000)
            XCTAssertEqual(Array(samples.prefix(early.value.count)), early.value, "read the same at the pause")
            XCTAssertEqual(heard.value.dropFirst(4_700).first ?? 0, 0.35, accuracy: 0.002)
            XCTAssertEqual(heard.value.dropFirst(4_800 + 8_000).first ?? 0, 0.1, accuracy: 1e-3)

            let file = try AVAudioFile(forReading: try await takeFile(of: recording))
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(
                pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)
            ))
            try file.read(into: buffer)
            XCTAssertGreaterThan(buffer.frameLength, 4_800 + 32_000)
            XCTAssertEqual(try XCTUnwrap(buffer.floatChannelData)[0][4_700], 0.35, accuracy: 0.002, "in the file")
            guard case let .arrived(start) = await capture.firstFrame(for: session) else {
                return XCTFail("the camera needs the first frame of this take")
            }
            XCTAssertEqual(try XCTUnwrap(start), arrayTime - 0.30, accuracy: 0.010)
        }
    }

    /// A short word can be over before the array's first cycle, or a headset comes in its place.
    func testAWordSaidBeforeTheArrayStartsIsKeptWithoutIt() async throws {
        for goesOn in [false, true] {
            let prefix = ThreeMicColdStartPreRoll()
            let input = FakeThreeMicInput(preRoll: prefix)
            let headset = FakeMonoInput(kind: .bluetooth)
            let provider = MockThreeMicProvider(enabled: true)
            let capture = try threeMicCapture(input, provider, fallback: headset)

            _ = try await capture.startRecording()
            prefix.append(samples16k: [Float](repeating: 0.35, count: 4_800), startHostSeconds: nil)
            if goesOn {
                input.triggerFormatChanged()
                for _ in 0..<2_400 where headset.starts == 0 { try await Task.sleep(for: .milliseconds(25)) }
                XCTAssertEqual(headset.starts, 1)
                headset.emit(value: 0.2, frames: 1_600)
            }
            let recording = try await capture.freezeRecording()

            let samples = try XCTUnwrap(recording.samples)
            XCTAssertEqual(samples.count, 4_800 + (goesOn ? 1_600 : 0))
            XCTAssertEqual(samples[400], 0.35, accuracy: 0.002)
            XCTAssertEqual(samples.last ?? 0, goesOn ? 0.2 : 0.35, accuracy: 0.002)
            XCTAssertTrue(provider.joins.isEmpty)
            _ = try await takeFile(of: recording)
        }
    }

    func testColdStartCleanerRowsCannotMoveAWhisperToTheWrongArrayStep() async throws {
        for whispered in [false, true] {
            // The cleaner hears 300 ms of mono before array step zero. It cannot
            // express that offset in whole 80 ms rows.
            let prefix = ThreeMicColdStartPreRoll()
            prefix.append(samples16k: [Float](repeating: 0.35, count: 4_800), startHostSeconds: nil)
            let input = FakeThreeMicInput(preRoll: prefix)
            let provider = MockThreeMicProvider(enabled: true, mode: .live, looksBack: true, whispers: whispered)
            let capture = try threeMicCapture(input, provider)
            let heard = OSAllocatedUnfairLock<Int>(initialState: 0)
            await (capture as any AudioCapturing).setLiveAudioSink { block in
                heard.withLock { $0 += block.count }
            }
            let session = DictationSessionID()
            _ = try await capture.startRecording(session: session)
            let live = try XCTUnwrap(provider.lastLiveSession)
            for _ in 0..<9 {
                input.emitInterleaved(ch0: 0.5, ch1: 0.04, ch2: 0.06, frames: 4_800, room: 0.02)
            }
            for _ in 0..<6_000 where heard.withLock({ $0 < 16_000 }) {
                try await Task.sleep(for: .milliseconds(10))
            }
            let heardCount = heard.withLock { $0 }
            XCTAssertGreaterThanOrEqual(heardCount, 16_000, "the cleaner can already make its first check")
            XCTAssertLessThan(heardCount - 4_800, 16_000, "the array cannot yet make its first check")
            let rows = [Float](repeating: 0.8, count: (heardCount / 1_280) * 4)
            XCTAssertTrue(provider.pushExternalMarks(for: session, firstStep: 0, fddt: rows), "delivered to this take")
            XCTAssertTrue(live.fddtCalls.isEmpty, "whole-take rows cannot aim a later array window")

            for _ in 0..<6 {
                input.emitInterleaved(ch0: 0.5, ch1: 0.04, ch2: 0.06, frames: 4_800, room: 0.02)
            }
            for _ in 0..<6_000 where live.fddtCalls.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(live.fddtCalls.first?.firstStep, 0, "the array must make its own first check")
            let recording = try await capture.freezeRecording()
            let samples = try XCTUnwrap(recording.samples)
            XCTAssertEqual(samples.count, 4_800 + 15 * 1_600)
            XCTAssertEqual(samples[400], 0.35, accuracy: 0.002)
            XCTAssertEqual(samples[4_800 + 8_000], whispered ? 0.5 : 0.3, accuracy: 0.025)
            XCTAssertEqual(recording.holdsSeveralMicrophones, !whispered)
            _ = try await takeFile(of: recording)
        }
    }

    // MARK: - Mid-take AirPods / headset / interface handoff tests

    /// Requirement 1, 3, 5: Switching from built-in 3-mic to AirPods drains and
    /// flushes the joiner once, closes it, preserves any real time gap as digital
    /// silence of the exact same length (never an overlap), does not raise AirPods
    /// by the built-in array factor, and keeps PCM, disk WAV, pause ledger,
    /// live audio, and segmenter on one clock.
    func testMidTakeAirPodsSwitchPreservesGapSilenceNeverOverlapsAndKeepsOneClock() async throws {
        // Part A: real 300 ms time gap across switch -> 4,800 silence samples.
        let threeMic = FakeThreeMicInput(sampleRate: 48_000)
        let airPods = FakeMonoInput(sampleRate: 16_000, kind: .bluetooth)
        let provider = MockThreeMicProvider(enabled: true, mode: .live, provideMarks: false)
        let threeMicOpens = Counter()
        let liveAudio = OSAllocatedUnfairLock<[Float]>(initialState: [])
        let capture = MicrophoneCapture(
            directory: try makeTempDir(),
            openInput: { _ in airPods },
            threeMicProvider: provider,
            openThreeMicInput: { _, _, _ in
                threeMicOpens.increment()
                return threeMic
            }
        )
        await (capture as any AudioCapturing).setLiveAudioSink { block in
            liveAudio.withLock { $0.append(contentsOf: block) }
        }

        let session = DictationSessionID()
        _ = try await capture.startRecording(session: session)
        let base = mach_absolute_time()
        // 1.0 s on 3-mic: [0.00, 1.00) in 100 ms blocks (4,800 frames @ 48 kHz = 1,600 @ 16 kHz)
        for i in 0..<10 {
            threeMic.emitInterleaved(
                ch0: 0.5, ch1: 0.04, ch2: 0.06, frames: 4_800,
                caughtAt: hostTicks(from: base, addingSeconds: Double(i) * 0.1)
            )
        }
        // Pre-seam Voice Lock marks delivered before switch aim the joiner.
        XCTAssertTrue(provider.pushExternalMarks(for: session, firstStep: 0, fddt: [Float](repeating: 0.8, count: 10 * 4)))
        XCTAssertEqual(provider.lastLiveSession?.fddtCalls.first?.steps, 10)

        // AirPods connect!
        threeMic.triggerFormatChanged()
        for _ in 0..<12_000 where airPods.starts == 0 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(airPods.starts, 1)
        XCTAssertEqual(airPods.routeWatchCount, 1, "replacement watches for subsequent route changes")
        XCTAssertEqual(threeMic.stops, 1)
        XCTAssertEqual(provider.lastLiveSession?.flushes, 1, "joiner flushed once at seam")
        XCTAssertNil(provider.activeMarkTake, "joiner unregistered live marks and closed")
        XCTAssertFalse(provider.pushExternalMarks(for: session, firstStep: 10, fddt: [Float](repeating: 0.8, count: 4)))

        // AirPods delivers first buffer after a 300 ms real gap: [1.30, 1.40) at level 0.25 (unraised!).
        airPods.emit(value: 0.25, frames: 1_600, caughtAt: hostTicks(from: base, addingSeconds: 1.30))
        let rec = try await capture.freezeRecording()
        let samples = try XCTUnwrap(rec.samples)

        // Exact layout: 16,000 joined + 4,800 gap silence (300 ms) + 1,600 AirPods = 22,400.
        XCTAssertEqual(samples.count, 16_000 + 4_800 + 1_600)
        XCTAssertEqual(threeMicOpens.count, 1)
        XCTAssertEqual(provider.openLiveSessionCalls, 1)
        XCTAssertEqual(provider.lastLiveSession?.flushes, 1, "never flushed twice at release")
        XCTAssertEqual(capture.recordedSampleCount, samples.count, "same pause ledger clock")
        XCTAssertEqual(liveAudio.withLock { $0 }, samples, "live cleaner/audio sink matches PCM sample for sample")
        XCTAssertEqual(samples[8_000], 0.6, accuracy: 0.002, "pre-seam joined audio stays at its original index")
        XCTAssertTrue(samples[16_000..<(16_000 + 4_800)].allSatisfy { $0 == 0 }, "300 ms gap stays digital silence")
        XCTAssertEqual(samples.last ?? 0, 0.25, accuracy: 0.001, "AirPods is NOT raised by built-in array factor")
        XCTAssertLessThan(abs(samples[16_000 + 4_800]), 0.05, "click-free entry after gap silence")

        // Same disk WAV matches PCM sample for sample.
        let wavURL = try await takeFile(of: rec)
        let file = try AVAudioFile(forReading: wavURL)
        XCTAssertEqual(Int(file.length), samples.count)

        // Part B: overlapping host timestamps across switch -> trimmed cleanly, NEVER an overlap.
        let threeMicOverlap = FakeThreeMicInput(sampleRate: 16_000)
        let airPodsOverlap = FakeMonoInput(sampleRate: 16_000, kind: .bluetooth)
        let overlapCapture = MicrophoneCapture(
            directory: try makeTempDir(),
            openInput: { _ in airPodsOverlap },
            threeMicProvider: MockThreeMicProvider(enabled: true, mode: .live, provideMarks: false),
            openThreeMicInput: { _, _, _ in threeMicOverlap }
        )
        _ = try await overlapCapture.startRecording()
        let t0 = mach_absolute_time()
        // 0.4 s on 3-mic: [0.00, 0.40) -> 6,400 samples
        threeMicOverlap.emitInterleaved(ch0: 0.3, ch1: 0, ch2: 0, frames: 6_400, caughtAt: t0)
        threeMicOverlap.triggerFormatChanged()
        for _ in 0..<12_000 where airPodsOverlap.starts == 0 { try await Task.sleep(for: .milliseconds(5)) }
        // AirPods delivers [0.35, 0.45) (50 ms = 800 samples overlap with 3-mic!)
        airPodsOverlap.emit(value: 0.22, frames: 1_600, caughtAt: hostTicks(from: t0, addingSeconds: 0.35))
        let overlapRec = try await overlapCapture.freezeRecording()
        let overlapSamples = try XCTUnwrap(overlapRec.samples)
        XCTAssertEqual(overlapSamples.count, 6_400 + 800, "overlapping 50 ms trimmed; never duplicated")
        XCTAssertEqual(overlapSamples[6_399], 0.3, accuracy: 0.005)
        XCTAssertEqual(overlapSamples.last ?? 0, 0.22, accuracy: 0.002)
        _ = try await takeFile(of: overlapRec)
    }

    /// Requirements 2 & 3: Switch from 3-mic built-in -> 3-ch USB interface (NOT raised!) ->
    /// second change back to built-in microphones (channel zero raised once, joiner NEVER starts again!).
    func testSecondChangeBackToBuiltInUsesChannelZeroRaisedOnceWithoutRestartingJoiner() async throws {
        let initial3Mic = FakeThreeMicInput(sampleRate: 16_000)
        let usbInterface = UntypedRawThreeMicCallInput(sampleRate: 16_000, kind: .usb)
        let backToBuiltInRaw3Ch = UntypedRawThreeMicCallInput(sampleRate: 16_000, kind: .builtIn)
        let backToBuiltIn1Ch = FakeMonoInput(sampleRate: 16_000, kind: .builtIn)

        let replacementIndex = OSAllocatedUnfairLock<Int>(initialState: 0)
        let threeMicOpens = Counter()
        let provider = MockThreeMicProvider(enabled: true, mode: .live, provideMarks: false)
        let capture = MicrophoneCapture(
            directory: try makeTempDir(),
            openInput: { _ in
                let idx = replacementIndex.withLock { $0 += 1; return $0 - 1 }
                switch idx {
                case 0: return usbInterface
                case 1: return backToBuiltInRaw3Ch
                default: return backToBuiltIn1Ch
                }
            },
            threeMicProvider: provider,
            openThreeMicInput: { _, _, _ in
                threeMicOpens.increment()
                return initial3Mic
            }
        )

        _ = try await capture.startRecording()
        // 1. Joined 3-mic: 0.1 + 0.15 + 0.2 = 0.45
        initial3Mic.emitInterleaved(ch0: 0.35, ch1: 0.05, ch2: 0.05, frames: 3_200)

        // 2. Switch #1: 3-channel USB interface (already at line level 0.18 -> must NOT be raised by 28x!)
        initial3Mic.triggerFormatChanged()
        for _ in 0..<12_000 where usbInterface.raw.starts == 0 { try await Task.sleep(for: .milliseconds(5)) }
        usbInterface.raw.emitRaw(ch0: 0.18, ch1: 0.9, ch2: 0.9, frames: 1_600)

        // 3. Switch #2: Unplug USB -> back to built-in raw 3-ch -> channel 0 raised ONCE, ch1/ch2 ignored!
        usbInterface.raw.triggerFormatChanged()
        for _ in 0..<12_000 where backToBuiltInRaw3Ch.raw.starts == 0 { try await Task.sleep(for: .milliseconds(5)) }
        backToBuiltInRaw3Ch.raw.emitInterleaved(ch0: 0.28, ch1: 0.9, ch2: 0.9, frames: 1_600)

        // 4. Switch #3: Built-in settles to normal 1-ch (macOS-boosted 0.31) -> NOT double-raised!
        backToBuiltInRaw3Ch.raw.triggerFormatChanged()
        for _ in 0..<12_000 where backToBuiltIn1Ch.starts == 0 { try await Task.sleep(for: .milliseconds(5)) }
        backToBuiltIn1Ch.emit(value: 0.31, frames: 1_600)

        let rec = try await capture.freezeRecording()
        let samples = try XCTUnwrap(rec.samples)
        XCTAssertEqual(threeMicOpens.count, 1, "joiner never reopens within the same take")
        XCTAssertEqual(provider.openLiveSessionCalls, 1)
        XCTAssertEqual(provider.lastLiveSession?.flushes, 1)
        XCTAssertEqual(samples.count, 3_200 + 1_600 + 1_600 + 1_600)
        XCTAssertEqual(samples[1_600], 0.45, accuracy: 0.005, "initial joined 3-mic")
        XCTAssertEqual(samples[3_200 + 800], 0.18, accuracy: 0.002, "3-ch USB interface NOT raised by built-in factor")
        XCTAssertEqual(samples[4_800 + 800], 0.28, accuracy: 0.003, "built-in raw 3-ch takes ch0 raised once")
        XCTAssertEqual(samples[6_400 + 800], 0.31, accuracy: 0.002, "built-in 1-ch stays at macOS level (not double-raised)")
        _ = try await takeFile(of: rec)
    }

    /// Requirement 4: Transient open errors recover within the reopen schedule;
    /// permanent errors or wedged opens fail within the allowed deadline and
    /// preserve all pre-seam joined speech for Retry without leaking the mic.
    func testNewDeviceOpenTransientRetryAndBoundedFailurePreserveSpeechForRetry() async throws {
        // Case A: Transient error on attempt 0 recovers on attempt 1.
        let micA = FakeThreeMicInput(sampleRate: 16_000)
        let airPodsA = FakeMonoInput(sampleRate: 16_000, kind: .bluetooth)
        let attemptsA = Counter()
        let failuresA = OSAllocatedUnfairLock<[AudioCaptureError]>(initialState: [])
        let captureA = MicrophoneCapture(
            directory: try makeTempDir(),
            onFailure: { _, err in failuresA.withLock { $0.append(err) } },
            openInput: { _ in
                attemptsA.increment()
                if attemptsA.count == 1 {
                    throw AudioCaptureError.engineUnavailable("AirPods settling")
                }
                return airPodsA
            },
            threeMicProvider: MockThreeMicProvider(enabled: true, mode: .live, provideMarks: false),
            openThreeMicInput: { _, _, _ in micA },
            reopenSchedule: CaptureReopenSchedule(
                deadline: .milliseconds(500),
                retryDelays: [.milliseconds(15), .milliseconds(30)]
            )
        )
        _ = try await captureA.startRecording()
        micA.emitInterleaved(ch0: 0.2, ch1: 0.2, ch2: 0.2, frames: 3_200)
        micA.triggerFormatChanged()
        for _ in 0..<12_000 where airPodsA.starts == 0 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(attemptsA.count, 2)
        XCTAssertTrue(failuresA.withLock { $0.isEmpty })
        airPodsA.emit(value: 0.3, frames: 1_600)
        let recA = try await captureA.freezeRecording()
        XCTAssertEqual(recA.samples?.count, 4_800)
        _ = try await takeFile(of: recA)

        // Case B: Wedged open exceeds reopen deadline -> reports .deviceDisconnected,
        // preserves all pre-seam joined speech (including 96 ms tail), and stops late mic.
        let micB = FakeThreeMicInput(sampleRate: 16_000)
        let wedgedMic = FakeMonoInput(sampleRate: 16_000, kind: .bluetooth)
        let wedge = DispatchSemaphore(value: 0)
        defer { wedge.signal() }
        let failuresB = OSAllocatedUnfairLock<[AudioCaptureError]>(initialState: [])
        let providerB = MockThreeMicProvider(enabled: true, mode: .live, provideMarks: false)
        let dirB = try makeTempDir()
        let captureB = MicrophoneCapture(
            directory: dirB,
            onFailure: { _, err in failuresB.withLock { $0.append(err) } },
            openInput: { _ in
                _ = wedge.wait(timeout: .now() + .seconds(5))
                return wedgedMic
            },
            threeMicProvider: providerB,
            openThreeMicInput: { _, _, _ in micB },
            reopenSchedule: CaptureReopenSchedule(deadline: .milliseconds(80), retryDelays: [])
        )
        let sessionB = DictationSessionID()
        let urlB = try await captureB.startRecording(session: sessionB)
        micB.emitInterleaved(ch0: 0.3, ch1: 0, ch2: 0, frames: 4_800)
        micB.triggerFormatChanged()
        for _ in 0..<12_000 where failuresB.withLock({ $0.isEmpty }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(failuresB.withLock { $0 }, [.deviceDisconnected])
        // App preserves active take for Retry via containRecording.
        await captureB.containRecording(session: sessionB, expectedURL: urlB)
        for _ in 0..<12_000 where captureB.hasPendingPreservation { try await Task.sleep(for: .milliseconds(5)) }
        let savedLengths = try FileManager.default.contentsOfDirectory(at: dirB, includingPropertiesForKeys: nil)
            .compactMap { try? AVAudioFile(forReading: $0).length }
        XCTAssertEqual(savedLengths.max(), AVAudioFramePosition(4_800), "all pre-seam joined speech preserved for Retry")
        XCTAssertEqual(providerB.lastLiveSession?.flushes, 1)

        // When the wedged open eventually returns, the mic is stopped immediately and never started.
        wedge.signal()
        for _ in 0..<12_000 where wedgedMic.stops == 0 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(wedgedMic.starts, 0)
        XCTAssertEqual(wedgedMic.stops, 1)
    }

    /// Requirement 6: Release / sleep in the middle of a device switch returns promptly
    /// with all pre-seam joined speech intact and never leaks the replacement mic.
    func testReleaseAndSleepInMiddleOfDeviceSwitchKeepAllSpeechAndStopLateMic() async throws {
        let mic = FakeThreeMicInput(sampleRate: 16_000)
        let lateAirPods = FakeMonoInput(sampleRate: 16_000, kind: .bluetooth)
        let openEntered = AsyncStream<Void>.makeStream()
        let releaseOpen = DispatchSemaphore(value: 0)
        defer { releaseOpen.signal() }
        let provider = MockThreeMicProvider(enabled: true, mode: .live, provideMarks: false)
        let capture = MicrophoneCapture(
            directory: try makeTempDir(),
            openInput: { _ in
                openEntered.continuation.yield(())
                openEntered.continuation.finish()
                _ = releaseOpen.wait(timeout: .now() + .seconds(5))
                return lateAirPods
            },
            threeMicProvider: provider,
            openThreeMicInput: { _, _, _ in mic }
        )

        _ = try await capture.startRecording()
        mic.emitInterleaved(ch0: 0.4, ch1: 0.05, ch2: 0.05, frames: 6_400)
        mic.triggerFormatChanged()
        for await _ in openEntered.stream {}

        // Key release (or Mac sleep -> stopRecordingForSleep -> freezeRecording) arrives while open is blocked!
        let rec = try await capture.freezeRecording()
        let samples = try XCTUnwrap(rec.samples)
        XCTAssertEqual(samples.count, 6_400)
        XCTAssertEqual(samples[3_200], 0.5, accuracy: 0.005)
        XCTAssertEqual(provider.lastLiveSession?.flushes, 1)
        let wavURL = try await takeFile(of: rec)
        XCTAssertEqual(Int(try AVAudioFile(forReading: wavURL).length), 6_400)

        releaseOpen.signal()
        for _ in 0..<12_000 where lateAirPods.stops == 0 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(lateAirPods.starts, 0)
        XCTAssertEqual(lateAirPods.stops, 1)
    }

    /// Requirement 6: Escape in the middle of a device switch aborts immediately,
    /// deletes the file, never leaks the late replacement mic, and keeps zero audio.
    func testEscapeInMiddleOfDeviceSwitchAbortsCleanlyAndStopsLateMic() async throws {
        let dir = try makeTempDir()
        let mic = FakeThreeMicInput(sampleRate: 16_000)
        let lateAirPods = FakeMonoInput(sampleRate: 16_000, kind: .bluetooth)
        let openEntered = AsyncStream<Void>.makeStream()
        let releaseOpen = DispatchSemaphore(value: 0)
        defer { releaseOpen.signal() }
        let capture = MicrophoneCapture(
            directory: dir,
            openInput: { _ in
                openEntered.continuation.yield(())
                openEntered.continuation.finish()
                _ = releaseOpen.wait(timeout: .now() + .seconds(5))
                return lateAirPods
            },
            threeMicProvider: MockThreeMicProvider(enabled: true, mode: .live, provideMarks: false),
            openThreeMicInput: { _, _, _ in mic }
        )

        let session = DictationSessionID()
        let url = try await capture.startRecording(session: session)
        mic.emitInterleaved(ch0: 0.2, ch1: 0.2, ch2: 0.2, frames: 4_800)
        mic.triggerFormatChanged()
        for await _ in openEntered.stream {}

        await capture.abortRecording(session: session, expectedURL: url)
        releaseOpen.signal()
        for _ in 0..<12_000 where lateAirPods.stops == 0 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(lateAirPods.starts, 0)
        XCTAssertEqual(lateAirPods.stops, 1)
    }

    /// Requirement 6: Spacebar pause right in the middle of a device switch keeps
    /// one pause ledger, initializes the new device's ring with the paused stamp,
    /// excludes private speech spoken on the new device during the pause, and
    /// resumes cleanly.
    func testPauseInMiddleOfDeviceSwitchKeepsSamePauseLedgerAndExcludesPausedSpeech() async throws {
        let mic = FakeThreeMicInput(sampleRate: 16_000)
        let airPods = FakeMonoInput(sampleRate: 16_000, kind: .bluetooth)
        let openEntered = AsyncStream<Void>.makeStream()
        let releaseOpen = DispatchSemaphore(value: 0)
        defer { releaseOpen.signal() }
        let capture = MicrophoneCapture(
            directory: try makeTempDir(),
            openInput: { _ in
                openEntered.continuation.yield(())
                openEntered.continuation.finish()
                _ = releaseOpen.wait(timeout: .now() + .seconds(5))
                return airPods
            },
            threeMicProvider: MockThreeMicProvider(enabled: true, mode: .live, provideMarks: false),
            openThreeMicInput: { _, _, _ in mic }
        )

        _ = try await capture.startRecording()
        mic.emitInterleaved(ch0: 0.3, ch1: 0, ch2: 0, frames: 4_800)
        mic.triggerFormatChanged()
        for await _ in openEntered.stream {}

        // Pause in the middle of the device switch!
        XCTAssertTrue(capture.setPaused(true))
        releaseOpen.signal()
        for _ in 0..<12_000 where airPods.starts == 0 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(CapturePauseStamp(rawValue: airPods.attachedPauseStamp).isPaused,
                      "new device ring initialized with active pause stamp")

        // Private speech spoken on AirPods while paused: capped to pauseSeamSamples of silence, never admitted.
        airPods.emit(value: -0.6, frames: 12_800)
        XCTAssertTrue(capture.setPaused(false))
        airPods.emit(value: 0.25, frames: 3_200)

        let rec = try await capture.freezeRecording()
        let samples = try XCTUnwrap(rec.samples)
        XCTAssertEqual(samples.count, 4_800 + capture.pauseSeamSamples + 3_200)
        XCTAssertEqual(capture.recordedSampleCount, samples.count)
        XCTAssertEqual(samples.filter { $0 < -0.05 }.count, 0, "no private paused speech leaked across switch")
        XCTAssertEqual(samples.last ?? 0, 0.25, accuracy: 0.002)
        _ = try await takeFile(of: rec)
    }

    /// Requirement 6: A second route change arriving while the first reopen is still
    /// executing is queued and executed immediately afterwards instead of dropped.
    func testSecondChangeArrivingDuringFirstReopenIsQueuedNotDropped() async throws {
        final class ReentrantFormatChangeInput: CaptureInput, @unchecked Sendable {
            let inner: FakeMonoInput
            let onStartExtra: @Sendable () -> Void
            var format: AVAudioFormat { inner.format }
            var kind: MicrophoneKind { inner.kind }

            init(inner: FakeMonoInput, onStartExtra: @escaping @Sendable () -> Void) {
                self.inner = inner
                self.onStartExtra = onStartExtra
            }

            func install(_ handler: @escaping CaptureHandler, onLost: @escaping @Sendable () -> Void) {
                inner.install(handler, onLost: onLost)
            }
            func install(
                _ handler: @escaping CaptureHandler,
                onLost: @escaping @Sendable () -> Void,
                onFormatChanged: @escaping @Sendable () -> Void
            ) {
                inner.install(handler, onLost: onLost, onFormatChanged: onFormatChanged)
            }
            func start() throws {
                try inner.start()
                // Trigger a second route change BEFORE `start()` returns and BEFORE
                // `finishReopenActiveInput` runs on the actor, guaranteeing `isReopeningInput == true`.
                inner.triggerFormatChanged()
                onStartExtra()
            }
            func stop() { inner.stop() }
        }

        let initial = FakeThreeMicInput(sampleRate: 16_000)
        let airPodsRaw = FakeMonoInput(sampleRate: 16_000, kind: .bluetooth)
        let airPods = ReentrantFormatChangeInput(inner: airPodsRaw) {
            Thread.sleep(forTimeInterval: 0.03)
        }
        let backToBuiltIn = FakeMonoInput(sampleRate: 16_000, kind: .builtIn)
        let idxBox = OSAllocatedUnfairLock<Int>(initialState: 0)
        let capture = MicrophoneCapture(
            directory: try makeTempDir(),
            openInput: { _ in
                let idx = idxBox.withLock { $0 += 1; return $0 - 1 }
                return idx == 0 ? airPods : backToBuiltIn
            },
            threeMicProvider: MockThreeMicProvider(enabled: true, mode: .live, provideMarks: false),
            openThreeMicInput: { _, _, _ in initial }
        )

        _ = try await capture.startRecording()
        initial.emitInterleaved(ch0: 0.3, ch1: 0, ch2: 0, frames: 3_200)
        initial.triggerFormatChanged()

        for _ in 0..<12_000 where backToBuiltIn.starts == 0 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(airPodsRaw.starts, 1)
        XCTAssertEqual(airPodsRaw.stops, 1)
        XCTAssertEqual(backToBuiltIn.starts, 1)
        backToBuiltIn.emit(value: 0.3, frames: 1_600)

        let rec = try await capture.freezeRecording()
        let samples = try XCTUnwrap(rec.samples)
        XCTAssertEqual(samples.count, 3_200 + 1_600)
        XCTAssertEqual(samples.last ?? 0, 0.3, accuracy: 0.002)
        _ = try await takeFile(of: rec)
    }

    /// Requirement 6: With the three-microphone switch off or with a single
    /// microphone (no provider), capture never enables three-mic route watching,
    /// does not insert synthetic seam silence, and produces sample-for-sample
    /// identical output to the single-microphone baseline.
    func testSwitchOffAndSingleMicRemainSampleForSampleIdentical() async throws {
        func runTake(provider: (any ThreeMicCaptureProvider)?) async throws -> (samples: [Float], lost: Duration, routeWatches: Int) {
            let first = FakeMonoInput(sampleRate: 16_000, kind: .builtIn)
            let second = FakeMonoInput(sampleRate: 16_000, kind: .bluetooth)
            let idx = OSAllocatedUnfairLock<Int>(initialState: 0)
            let capture = MicrophoneCapture(
                directory: try makeTempDir(),
                openInput: { _ in
                    let i = idx.withLock { $0 += 1; return $0 - 1 }
                    return i == 0 ? first : second
                },
                threeMicProvider: provider
            )
            _ = try await capture.startRecording()
            let t0 = mach_absolute_time()
            first.emit(value: 0.21, frames: 1_600, caughtAt: t0)
            first.triggerFormatChanged()
            for _ in 0..<12_000 where second.starts == 0 { try await Task.sleep(for: .milliseconds(5)) }
            // Even with a host timestamp jump, switch-off / single-mic keeps legacy behavior (no synthetic gap).
            second.emit(value: 0.33, frames: 1_600, caughtAt: hostTicks(from: t0, addingSeconds: 0.40))
            let rec = try await capture.freezeRecording()
            let samples = try XCTUnwrap(rec.samples)
            _ = try await takeFile(of: rec)
            return (samples, rec.lostAudio ?? .zero, first.routeWatchCount + second.routeWatchCount)
        }

        let singleMic = try await runTake(provider: nil)
        let switchOff = try await runTake(provider: MockThreeMicProvider(enabled: false, mode: .live))
        XCTAssertEqual(singleMic.samples, switchOff.samples, "switch off must equal single-mic sample for sample")
        XCTAssertEqual(singleMic.samples.count, 3_200)
        // The clock of the reopening, as before; no gap is written for it.
        XCTAssertLessThan(singleMic.lost, .milliseconds(100))
        XCTAssertLessThan(switchOff.lost, .milliseconds(100))
        XCTAssertEqual(singleMic.routeWatches, 0)
        XCTAssertEqual(switchOff.routeWatches, 0)
    }

    /// "Only me" wants the three microphones of the MacBook. A take that begins on a headset is
    /// the take it always was, also when the headset goes and another microphone takes over.
    func testATakeThatBeginsOnAHeadsetIsAsWithoutTheThreeMicrophones() async throws {
        func runTake(provider: (any ThreeMicCaptureProvider)?) async throws -> (samples: [Float], routeWatches: Int, several: Bool) {
            let first = FakeMonoInput(sampleRate: 16_000, kind: .bluetooth)
            let second = FakeMonoInput(sampleRate: 16_000, kind: .builtIn)
            let idx = OSAllocatedUnfairLock<Int>(initialState: 0)
            let capture = MicrophoneCapture(
                directory: try makeTempDir(),
                openInput: { _ in
                    let i = idx.withLock { $0 += 1; return $0 - 1 }
                    return i == 0 ? first : second
                },
                threeMicProvider: provider,
                openThreeMicInput: { _, _, _ in nil }
            )
            _ = try await capture.startRecording()
            let t0 = mach_absolute_time()
            first.emit(value: 0.21, frames: 1_600, caughtAt: t0)
            first.triggerFormatChanged()
            for _ in 0..<12_000 where second.starts == 0 { try await Task.sleep(for: .milliseconds(5)) }
            second.emit(value: 0.33, frames: 1_600, caughtAt: hostTicks(from: t0, addingSeconds: 0.40))
            let recording = try await capture.freezeRecording()
            let samples = try XCTUnwrap(recording.samples)
            _ = try await takeFile(of: recording)
            return (samples, first.routeWatchCount + second.routeWatchCount, recording.holdsSeveralMicrophones)
        }

        let without = try await runTake(provider: nil)
        let wanted = try await runTake(provider: MockThreeMicProvider(enabled: true, mode: .offline))
        XCTAssertEqual(without.samples, wanted.samples)
        XCTAssertEqual(wanted.samples.count, 3_200)
        XCTAssertEqual(wanted.routeWatches, 0)
        XCTAssertFalse(wanted.several)
    }
}

/// The engine that opens the three microphones is stopped and let go. Switching its
/// voice processing off on the way made macOS build one more audio unit for an engine
/// that was about to go away, and the app died in it after a very short press.
final class ThreeMicEngineHolderTests: XCTestCase {
    private final class FakeEngine: ThreeMicEngine, @unchecked Sendable {
        let calls: OSAllocatedUnfairLock<[String]>
        init(_ calls: OSAllocatedUnfairLock<[String]>) { self.calls = calls }
        func stop() { calls.withLock { $0.append("stop") } }
        deinit { calls.withLock { $0.append("gone") } }
    }

    func testClosingStopsTheEngineOnceAndLetsGoOfIt() {
        let calls = OSAllocatedUnfairLock<[String]>(initialState: [])
        let holder = ThreeMicEngineHolder(FakeEngine(calls))
        XCTAssertEqual(calls.withLock { $0 }, [])

        holder.close()

        // Gone before anything else happens: that is what gives the microphone back.
        XCTAssertEqual(calls.withLock { $0 }, ["stop", "gone"])
        holder.close()
        XCTAssertEqual(calls.withLock { $0 }, ["stop", "gone"])
    }

    func testClosingFromManyThreadsAtOnceStopsItOnce() {
        for _ in 0..<200 {
            let calls = OSAllocatedUnfairLock<[String]>(initialState: [])
            let holder = ThreeMicEngineHolder(FakeEngine(calls))
            DispatchQueue.concurrentPerform(iterations: 8) { _ in holder.close() }
            XCTAssertEqual(calls.withLock { $0 }.filter { $0 == "stop" }.count, 1)
            XCTAssertEqual(calls.withLock { $0 }.last, "gone")
        }
    }

    /// Nothing in this package may switch voice processing off again.
    func testVoiceProcessingIsNeverSwitchedOff() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Sources/DictationAudio")
        let files = try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 5)
        for file in files {
            for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
            where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
                XCTAssertFalse(line.contains("setVoiceProcessingEnabled(false)"), file.lastPathComponent)
            }
        }
    }
}
