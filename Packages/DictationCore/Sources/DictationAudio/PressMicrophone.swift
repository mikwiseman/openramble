import AVFoundation
import DictationCore
import Foundation
import os

/// The ordinary microphone of a take that is to be aimed: it listens from the
/// press on, until the three microphones are there.
protocol PressMicrophone: CaptureInput {
    /// Before `start`. macOS may go over to several channels under it: it then
    /// goes on with the first of them, in this take and in the next ones.
    func followTheFirstChannel()
    /// Closes its ear, and returns when its handler has all it heard.
    func handOverAll()
    /// Closes its ear. The stream ends when its handler has all it heard.
    func sealForFreeze() -> (drain: AsyncStream<Void>?, overflowed: Bool)?
    var hasOverflowed: Bool { get }
}

/// The microphone of a take that is to be aimed.
///
/// macOS needs most of a second for the three microphones, and nobody waits for
/// that: the take begins with the ordinary one, like every other, and the three
/// are opened beside it. Until it is settled who goes on, it holds what the
/// ordinary one hears. Then either the three take over, at the sample, or, when
/// they don't come in time, the key is let go or the take is paused before, the
/// take stays with the ordinary one, which misses nothing either.
///
/// The take's converter and joiner are made once that is settled, see `begin`.
final class PressInput: ThreeMicTaggedCaptureInput, @unchecked Sendable {
    typealias Prepare = @Sendable (any CaptureInput) throws -> Void
    typealias Opener = @Sendable () -> (any ThreeMicTaggedCaptureInput)?

    /// How long a take waits for the three.
    static let limit: Double = 2.0

    /// One at a time: an opening that macOS holds on to holds up no take, only
    /// the three of the next ones.
    private static let opening = DispatchQueue(label: "is.waiwai.dictation.three-mic-open", qos: .userInteractive)
    private static let settling = DispatchQueue(
        label: "is.waiwai.dictation.three-mic-settle", qos: .userInteractive, attributes: .concurrent
    )

    private let ordinary: any PressMicrophone
    private let limit: Double
    private let held = HeldSound()
    private let slot = HALCaptureInput.HandlerSlot()
    private let isStopped = OnceFlag()
    /// Left once a handler is installed, or never will be.
    private let settled = DispatchGroup()

    private let lock = NSLock()
    private var openThree: Opener?
    private var prepare: Prepare?
    private var onFailed: (@Sendable () -> Void)?
    private var isWaiting = false
    private var isOver = false
    private var three: (any ThreeMicTaggedCaptureInput)?
    private var preRoll: ThreeMicColdStartPreRoll?
    private var stampSinks: [@Sendable (UInt64) -> Void] = []
    private var stamp: UInt64 = 0

    init(ordinary: any PressMicrophone, limit: Double = PressInput.limit, three: @escaping Opener) {
        self.ordinary = ordinary
        self.limit = limit
        openThree = three
        ordinary.followTheFirstChannel()
    }

    /// Once, right after `start`. `hears` gets every cycle the take still holds, so
    /// that the person sees at once that they are heard; `prepare` is given this
    /// input when it is settled, and installs the take's handler.
    func begin(
        prepare: @escaping Prepare, hears: @escaping CaptureHandler, onFailed: @escaping @Sendable () -> Void
    ) {
        settled.enter()
        let open: Opener? = lock.withLock {
            (self.prepare, self.onFailed, isWaiting) = (prepare, onFailed, true)
            defer { openThree = nil }
            return openThree
        }
        held.whileHeld(hears)
        let held = held, slot = slot
        ordinary.installStamped(
            { held.hear($0, at: $1, stamp: $2) },
            onLost: { slot.reportLost(.deviceRemoved) },
            onFormatChanged: { slot.reportLost(.formatChanged) }
        )
        Self.opening.async { [self] in
            guard isStillWanted, let three = open?() else { return settle(on: nil) }
            // The key may be up again by now: then they aren't even started.
            guard isStillWanted, Self.start(three), take(three) else {
                three.stop()
                return settle(on: nil)
            }
        }
        Self.settling.asyncAfter(deadline: .now() + limit) { [weak self] in self?.settle(on: nil) }
    }

    private var isStillWanted: Bool { lock.withLock { isWaiting && !isOver } }

    private static func start(_ three: any ThreeMicTaggedCaptureInput) -> Bool {
        do { try three.start() } catch { return false }
        return true
    }

    private func settle(on three: (any ThreeMicTaggedCaptureInput)?) { _ = take(three) }

    /// `false`: it was settled before, or the key is up and the three come too late.
    @discardableResult
    private func take(_ three: (any ThreeMicTaggedCaptureInput)?) -> Bool {
        let (prepare, onFailed): (Prepare?, (@Sendable () -> Void)?) = lock.withLock {
            guard isWaiting, three == nil || !isOver else { return (nil, nil) }
            isWaiting = false
            self.three = three
            if let three { preRoll = beginning(before: three) }
            defer { (self.prepare, self.onFailed) = (nil, nil) }
            return (self.prepare, self.onFailed)
        }
        guard let prepare else { return false }
        defer { settled.leave() }
        three?.attachPauseStampTarget(follow)
        do { try prepare(self) } catch { onFailed?() }
        return true
    }

    /// What the ordinary one heard until the three's first cycle. Both read the
    /// same device, so the two sounds meet at the sample: no gap and nothing twice.
    private func beginning(before three: any ThreeMicTaggedCaptureInput) -> ThreeMicColdStartPreRoll {
        let spare = three.coldStartPreRoll, ordinary = ordinary, held = held
        return ThreeMicColdStartPreRoll { before in
            ordinary.handOverAll()
            let heard = held.sound(before: before)
            guard heard.samples16k.isEmpty, let spare else {
                spare?.discard()
                return heard
            }
            return spare.takeNonOverlappingPrefix(beforeHostSeconds: before)
        }
    }

    private var taken: (any ThreeMicTaggedCaptureInput)? { lock.withLock { three } }

    var format: AVAudioFormat { taken?.format ?? ordinary.format }
    var kind: MicrophoneKind { ordinary.kind }
    var threeMicDeviceUID: String? { taken?.threeMicDeviceUID }
    /// Sound that either of them lost is missing in the take.
    var hasRingOverflowed: Bool { ordinary.hasOverflowed || taken?.hasRingOverflowed == true }
    var coldStartPreRoll: ThreeMicColdStartPreRoll? { lock.withLock { preRoll } }
    var handlerMayFollowStart: Bool { true }

    /// A take has one place where its pauses go in, and here they go on to both.
    func attachPauseStampTarget(_ register: (@escaping @Sendable (UInt64) -> Void) -> UInt64) {
        let now = register { [weak self] in self?.pauses($0) }
        ordinary.attachPauseStampTarget(follow)
        pauses(now)
    }

    private func follow(_ sink: @escaping @Sendable (UInt64) -> Void) -> UInt64 {
        lock.withLock {
            stampSinks.append(sink)
            return stamp
        }
    }

    private func pauses(_ stamp: UInt64) {
        let (sinks, isWaiting): ([@Sendable (UInt64) -> Void], Bool) = lock.withLock {
            self.stamp = max(self.stamp, stamp)
            return (stampSinks, self.isWaiting)
        }
        for sink in sinks { sink(stamp) }
        // Each held cycle knows whether it was said in the pause.
        if isWaiting, CapturePauseStamp(rawValue: stamp).isPaused {
            Self.settling.async { [weak self] in self?.settle(on: nil) }
        }
    }

    func enableRouteChangeWatching(resolvePreferredDevice: @escaping @Sendable () -> AudioDeviceID?) {
        guard lock.withLock({ three == nil && !isOver }) else { return }
        ordinary.enableRouteChangeWatching(resolvePreferredDevice: resolvePreferredDevice)
    }

    func install(_ handler: @escaping CaptureHandler, onLost: @escaping @Sendable () -> Void) {
        install(handler, onLost: onLost, onFormatChanged: onLost)
    }

    func install(
        _ handler: @escaping CaptureHandler,
        onLost: @escaping @Sendable () -> Void,
        onFormatChanged: @escaping @Sendable () -> Void
    ) {
        installStamped({ buffer, time, _ in handler(buffer, time) }, onLost: onLost, onFormatChanged: onFormatChanged)
    }

    /// For `prepare`.
    func installStamped(
        _ handler: @escaping StampedCaptureHandler,
        onLost: @escaping @Sendable () -> Void,
        onFormatChanged: @escaping @Sendable () -> Void
    ) {
        if let three = taken { return three.installStamped(handler, onLost: onLost, onFormatChanged: onFormatChanged) }
        held.giveAll(to: handler)
        // The ordinary one may have been lost meanwhile: now it matters.
        slot.setStamped(handler, onLost: onLost, onFormatChanged: onFormatChanged)
    }

    /// The key is up: from here on nothing more is heard, also while the three
    /// are still being opened. What was heard goes into the take first.
    func sealForFreeze() -> (drain: AsyncStream<Void>?, overflowed: Bool)? {
        // From here on nobody takes over any more, and who took over a moment ago may
        // still be without its handler: it takes nothing more either.
        let last = lock.withLock {
            isOver = true
            return self.three
        }
        let three = last?.sealForFreeze()
        if three == nil { last?.closeWrites() }
        let ordinary = ordinary.sealForFreeze(), hasLost = hasRingOverflowed
        if settled.wait(timeout: .now()) == .success {
            guard let last else { return ordinary }
            return ((three ?? last.sealForFreeze())?.drain, hasLost)
        }
        let (stream, end) = AsyncStream<Void>.makeStream()
        Task.detached(priority: .userInitiated) { [self] in
            if let drain = ordinary?.drain { for await _ in drain {} }
            settle(on: nil)
            settled.notify(queue: Self.settling) {
                guard let drain = three?.drain ?? last?.sealForFreeze()?.drain else { return end.finish() }
                Task.detached(priority: .userInitiated) {
                    for await _ in drain {}
                    end.finish()
                }
            }
        }
        return (stream, hasLost)
    }

    func start() throws { try ordinary.start() }

    /// The take may go on with another microphone, or be kept: what was held goes
    /// into it first. The ordinary one may be kept for the next take, which mustn't
    /// be stopped here.
    func stop() {
        guard isStopped.claim() else { return }
        settle(on: nil)
        settled.wait()
        ordinary.stop()
        taken?.stop()
    }
}

/// What the ordinary microphone hears until it is settled who goes on with the take.
final class HeldSound: @unchecked Sendable {
    private struct Cycle {
        let buffer: AVAudioPCMBuffer, time: AVAudioTime, stamp: CapturePauseStamp?
    }

    private let lock = NSLock()
    private var cycles: [Cycle] = []
    private var seconds = 0.0
    private var handler: StampedCaptureHandler?
    private var whileHeld: CaptureHandler?

    func whileHeld(_ hears: @escaping CaptureHandler) { lock.withLock { whileHeld = hears } }

    /// From one thread. The buffer is the ring's, and only for now.
    func hear(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime, stamp: CapturePauseStamp?) {
        let hears: CaptureHandler? = lock.withLock {
            if let handler {
                handler(buffer, time, stamp)
                return nil
            }
            guard seconds < PressSound.mostSeconds, let copy = Self.copy(buffer) else { return nil }
            cycles.append(Cycle(buffer: copy, time: time, stamp: stamp))
            seconds += Double(buffer.frameLength) / buffer.format.sampleRate
            return whileHeld
        }
        hears?(buffer, time)
    }

    /// The ordinary microphone keeps the take: all it heard, in its order, and from
    /// now on every cycle as it comes.
    func giveAll(to handler: @escaping StampedCaptureHandler) {
        lock.withLock {
            for cycle in cycles { handler(cycle.buffer, cycle.time, cycle.stamp) }
            (cycles, whileHeld) = ([], nil)
            self.handler = handler
        }
    }

    /// The three keep it: what came before their first cycle.
    func sound(before: Double?) -> ThreeMicColdStartPreRoll.Snapshot {
        let cycles: [Cycle] = lock.withLock {
            defer { (self.cycles, whileHeld, seconds) = ([], nil, PressSound.mostSeconds) }
            return self.cycles
        }
        let sound = PressSound()
        for cycle in cycles { sound.hear(cycle.buffer, at: cycle.time) }
        return sound.take(before: before)
    }

    private static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: max(1, buffer.frameLength)) else { return nil }
        copy.frameLength = buffer.frameLength
        let from = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let to = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for (from, to) in zip(from, to) {
            guard let source = from.mData, let target = to.mData else { return nil }
            memcpy(target, source, Int(min(from.mDataByteSize, to.mDataByteSize)))
        }
        return copy
    }
}

/// One microphone's sound, cycle by cycle and in the device's own clock, so that
/// it can end exactly where another one begins.
final class PressSound: @unchecked Sendable {
    /// Two cycles this near belong together: Core Audio's clock wavers at a start.
    private static let near = 0.005
    static let mostSeconds = 6.0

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
