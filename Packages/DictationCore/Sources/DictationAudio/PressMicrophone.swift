import AVFoundation
import DictationCore
import Foundation
import os

/// The ordinary microphone of a take that is to be aimed: it listens from the
/// press on, until the three microphones are there.
protocol PressMicrophone: CaptureInput {
    /// Before `start`. macOS may go over to several channels under it: it then
    /// goes on with the first of them.
    func followTheFirstChannel()
    /// Closes its ear, and returns when its handler has all it heard.
    func handOverAll()
}

/// Opens the three microphones beside one that already listens.
enum PressOpening {
    /// How long a take waits for the three. After that it stays with the
    /// microphone it began with, which holds what it hears for longer than this.
    static let limit: Double = 2.0

    private static let queue = DispatchQueue(label: "is.waiwai.dictation.three-mic-open", qos: .userInteractive)
    /// An opening that macOS holds on to must not hold up the next takes as well.
    private static let isOpening = OSAllocatedUnfairLock(initialState: false)

    private enum Outcome {
        case none, there(any ThreeMicTaggedCaptureInput), tooLate
    }

    /// Both microphones it may return are running and hold what they hear until a
    /// handler is installed. Throws only when the ordinary one can't start.
    static func open(
        _ ordinary: any PressMicrophone,
        limit: Double = limit,
        three: @escaping @Sendable () -> (any ThreeMicTaggedCaptureInput)?
    ) throws -> any CaptureInput {
        ordinary.followTheFirstChannel()
        try ordinary.start()
        guard let three = openInTime(limit, three) else { return ordinary }
        return FromThePressInput(ordinary: ordinary, three: three)
    }

    private static func started(
        _ three: (any ThreeMicTaggedCaptureInput)?
    ) -> (any ThreeMicTaggedCaptureInput)? {
        do {
            try three?.start()
            return three
        } catch {
            three?.stop()
            return nil
        }
    }

    private static func openInTime(
        _ limit: Double, _ open: @escaping @Sendable () -> (any ThreeMicTaggedCaptureInput)?
    ) -> (any ThreeMicTaggedCaptureInput)? {
        let isFree = isOpening.withLock { isOpening in
            defer { isOpening = true }
            return !isOpening
        }
        guard isFree else { return nil }
        let outcome = OSAllocatedUnfairLock(initialState: Outcome.none)
        let done = DispatchSemaphore(value: 0)
        queue.async {
            let three = started(open())
            let isLate = outcome.withLock { outcome in
                if case .tooLate = outcome { return true }
                if let three { outcome = .there(three) }
                return false
            }
            if isLate { three?.stop() }
            isOpening.withLock { $0 = false }
            done.signal()
        }
        _ = done.wait(timeout: .now() + limit)
        return outcome.withLock { outcome in
            if case let .there(three) = outcome { return three }
            outcome = .tooLate
            return nil
        }
    }
}

/// The three microphones, and what the ordinary one heard until their first
/// cycle. Both read the same device, so the two sounds meet at the sample: no
/// gap and nothing twice.
final class FromThePressInput: ThreeMicTaggedCaptureInput, @unchecked Sendable {
    let coldStartPreRoll: ThreeMicColdStartPreRoll?
    private let ordinary: any PressMicrophone
    private let three: any ThreeMicTaggedCaptureInput
    private let isStopped = OnceFlag()

    init(ordinary: any PressMicrophone, three: any ThreeMicTaggedCaptureInput) {
        self.ordinary = ordinary
        self.three = three
        let sound = PressSound()
        ordinary.installStamped({ buffer, time, _ in sound.hear(buffer, at: time) }, onLost: {}, onFormatChanged: {})
        let spare = three.coldStartPreRoll
        coldStartPreRoll = ThreeMicColdStartPreRoll { before in
            ordinary.handOverAll()
            let heard = sound.take(before: before)
            guard heard.samples16k.isEmpty, let spare else {
                spare?.discard()
                return heard
            }
            return spare.takeNonOverlappingPrefix(beforeHostSeconds: before)
        }
    }

    var format: AVAudioFormat { three.format }
    var kind: MicrophoneKind { three.kind }
    var threeMicDeviceUID: String? { three.threeMicDeviceUID }
    var hasRingOverflowed: Bool { three.hasRingOverflowed }
    var handlerMayFollowStart: Bool { true }

    func attachPauseStampTarget(_ register: (@escaping @Sendable (UInt64) -> Void) -> UInt64) {
        three.attachPauseStampTarget(register)
    }

    func install(_ handler: @escaping CaptureHandler, onLost: @escaping @Sendable () -> Void) {
        three.install(handler, onLost: onLost)
    }

    func install(
        _ handler: @escaping CaptureHandler,
        onLost: @escaping @Sendable () -> Void,
        onFormatChanged: @escaping @Sendable () -> Void
    ) {
        three.install(handler, onLost: onLost, onFormatChanged: onFormatChanged)
    }

    func installStamped(
        _ handler: @escaping StampedCaptureHandler,
        onLost: @escaping @Sendable () -> Void,
        onFormatChanged: @escaping @Sendable () -> Void
    ) {
        three.installStamped(handler, onLost: onLost, onFormatChanged: onFormatChanged)
    }

    func sealForFreeze() -> (drain: AsyncStream<Void>?, overflowed: Bool)? { three.sealForFreeze() }

    /// Both run since they were opened.
    func start() throws {}

    /// The ordinary one may be kept for the next take, which mustn't be stopped here.
    func stop() {
        guard isStopped.claim() else { return }
        ordinary.stop()
        three.stop()
    }
}

/// One microphone's sound, cycle by cycle and in the device's own clock, so that
/// it can end exactly where another one begins.
final class PressSound: @unchecked Sendable {
    /// Two cycles this near belong together: Core Audio's clock wavers at a start.
    private static let near = 0.005
    private static let mostSeconds = 6.0

    private let lock = NSLock()
    private var samples: [Float] = []
    private var rate = 0.0
    /// Where a cycle began: its time, and its first sample here.
    private var cycles: [(time: Double, first: Int)] = []
    private var missing = 0

    func hear(_ buffer: AVAudioPCMBuffer, at when: AVAudioTime) {
        let count = Int(buffer.frameLength), rate = buffer.format.sampleRate
        guard count > 0, rate > 0, let heard = buffer.floatChannelData?[0] else { return }
        let time: Double? = when.isHostTimeValid && when.hostTime > 0
            ? LipMonotonicClock.hostTimeSeconds(for: when.hostTime) : nil
        lock.withLock {
            if self.rate == 0 { self.rate = rate }
            guard self.rate == rate, samples.count < Int(Self.mostSeconds * rate) else { return }
            var twice = 0
            if let time {
                if let last = cycles.last {
                    let apart = time - last.time - Double(samples.count - last.first) / rate
                    if apart > Self.near { addSilence(apart) }
                    if apart < -Self.near { twice = min(count, Int((-apart * rate).rounded())) }
                }
                if twice < count { cycles.append((time + Double(twice) / rate, samples.count)) }
            }
            samples.append(contentsOf: UnsafeBufferPointer(start: heard + twice, count: count - twice))
        }
    }

    /// All of it, or what came before `before`, at 16 kHz. What is missing in
    /// between is silence, so that everything after it keeps its time.
    func take(before: Double?) -> ThreeMicColdStartPreRoll.Snapshot {
        lock.withLock {
            defer { samples = [] }
            if let before, let cycle = cycles.last(where: { $0.time <= before }) {
                let end = cycle.first + Int(((before - cycle.time) * rate).rounded())
                if end <= samples.count {
                    samples.removeLast(samples.count - end)
                } else {
                    let apart = Double(end - samples.count) / rate
                    if apart > Self.near { addSilence(apart) }
                }
            } else if before != nil, !cycles.isEmpty {
                samples = []
            }
            guard !samples.isEmpty else { return .init(samples16k: [], firstHostSeconds: nil) }
            return .init(
                samples16k: Self.at16k(samples, from: rate),
                firstHostSeconds: cycles.first.map { $0.time - Double($0.first) / rate },
                missingSeconds: Double(missing) / rate
            )
        }
    }

    private func addSilence(_ seconds: Double) {
        let count = min(Int((seconds * rate).rounded()), Int(Self.mostSeconds * rate) - samples.count)
        guard count > 0 else { return }
        samples.append(contentsOf: repeatElement(0, count: count))
        missing += count
    }

    /// The converter every other take has, over the whole of it at once.
    private static func at16k(_ samples: [Float], from rate: Double) -> [Float] {
        guard rate != 16_000 else { return samples }
        let count = Int((Double(samples.count) * 16_000 / rate).rounded())
        if let from = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
           let to = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
           let converter = AVAudioConverter(from: from, to: to),
           let input = AVAudioPCMBuffer(pcmFormat: from, frameCapacity: AVAudioFrameCount(samples.count)),
           let output = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: AVAudioFrameCount(count + 64)),
           let source = input.floatChannelData?[0], let made = output.floatChannelData?[0] {
            source.update(from: samples, count: samples.count)
            input.frameLength = AVAudioFrameCount(samples.count)
            let once = OnceFlag()
            let status = converter.convert(to: output, error: nil) { _, status in
                let isFirst = once.claim()
                status.pointee = isFirst ? .haveData : .endOfStream
                return isFirst ? input : nil
            }
            if status != .error, output.frameLength > 0 {
                let got = min(count, Int(output.frameLength))
                return Array(UnsafeBufferPointer(start: made, count: got)) + [Float](repeating: 0, count: count - got)
            }
        }
        let plain = ThreeMicColdStartPreRoll(maxSamples16k: count + 1)
        plain.appendRawMono(samples, sampleRate: rate, startHostSeconds: nil)
        return plain.takeNonOverlappingPrefix(beforeHostSeconds: nil).samples16k
    }
}
