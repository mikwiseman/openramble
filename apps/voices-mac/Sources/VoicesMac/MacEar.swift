import AppKit
import AVFoundation
import CoreAudio
import os

/// The Mac's microphone. On a MacBook that listens with its own, macOS gives the
/// three microphones one by one while voice processing is on, so it is switched
/// on and only its three raw channels are used. Everywhere else, and when macOS
/// doesn't give the three, it is the one channel that every app hears.
@MainActor
public final class MacEar: Ear {
    /// Measured on a MacBook Pro of 2024: each of the three is 28 dB quieter than the usual sound.
    private static let quieter = 28.0

    private var device = AudioDeviceID(0)
    private var proc: AudioDeviceIOProcID?
    /// What asks macOS for the three. It stays a moment after nobody listens any more, and whoever
    /// listens again by then takes it over.
    private var engine: AVAudioEngine?
    private var goes: Task<Void, Never>?
    private var hasThree = false
    /// Which opening this is. Whoever waits for macOS meanwhile may have been closed, or overtaken by the next one.
    private var turn = 0
    private var watches: [() -> Void] = []
    private let queue = DispatchQueue(label: "voices.ear", qos: .userInteractive)

    private let usesThree: Bool

    public init(usesThree: Bool = true) { self.usesThree = usesThree }

    public func open(hear: @escaping @Sendable (Data, Double) -> Void, lost: @escaping @MainActor () -> Void) async throws -> Shape {
        close()
        let mine = turn
        let isAllowed = await AVCaptureDevice.requestAccess(for: .audio)
        guard mine == turn else { throw EarTrouble.broken }
        guard isAllowed else { throw EarTrouble.notAllowed }
        guard let input = Self.defaultInput() else { throw EarTrouble.notFound }
        device = input
        if usesThree && Self.isBuiltIn(input) { await askForThree(mine) }
        guard mine == turn else { throw EarTrouble.broken }
        do {
            return try listen(hear: hear, lost: lost)
        } catch {
            close()
            throw error
        }
    }

    public func close() {
        turn += 1
        watches.forEach { $0() }
        watches = []
        if let proc {
            AudioDeviceStop(device, proc)
            AudioDeviceDestroyIOProcID(device, proc)
        }
        proc = nil
        hasThree = false
        stopVoiceProcessing()
    }

    // MARK: - The three microphones

    /// Only the wish counts: the engine never runs, and the voice processing never touches the
    /// sound. Ramble asks in the same way, see `ThreeMicCaptureInput.swift`.
    private func askForThree(_ mine: Int) async {
        goes?.cancel()
        goes = nil
        if engine == nil { startVoiceProcessing() }
        let gives = engine != nil ? await channels(become: { $0 > 1 }) : false
        guard mine == turn else { return }
        hasThree = gives
        if hasThree { return }
        stopVoiceProcessing()
        // Until the engine is gone: its going can tear a hole into what is heard meanwhile.
        await goes?.value
        _ = await channels(become: { $0 == 1 })
    }

    private func startVoiceProcessing() {
        autoreleasepool {
            let engine = AVAudioEngine()
            do {
                try engine.inputNode.setVoiceProcessingEnabled(true)
                // The music that somebody reads against must not get quieter.
                engine.inputNode.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
                engine.inputNode.isVoiceProcessingBypassed = true
                self.engine = engine
            } catch {}
        }
    }

    /// Letting go of the engine ends it, but not at once. When the Mac's sound goes to other
    /// headphones, macOS moves the engine there by itself, on threads of its own, and both at once
    /// ended Ramble before, see `MicrophoneOwner.untilDevicesSettle`. Nor must
    /// `setVoiceProcessingEnabled(false)` be called on the way: Ramble died in it.
    private func stopVoiceProcessing() {
        guard engine != nil, goes == nil else { return }
        goes = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self else { return }
            autoreleasepool { self.engine = nil }
            goes = nil
        }
    }

    /// Waits up to four seconds: a Mac needs a moment to change its microphones.
    private func channels(become isRight: (UInt32) -> Bool) async -> Bool {
        for _ in 0 ..< 80 {
            if let now = Self.format(of: device), isRight(now.mChannelsPerFrame) { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }

    // MARK: - Listening

    private func listen(hear: @escaping @Sendable (Data, Double) -> Void, lost: @escaping @MainActor () -> Void) throws -> Shape {
        let device = device
        guard let format = Self.format(of: device), format.mBitsPerChannel == 32, format.mFormatFlags & kAudioFormatFlagIsFloat != 0 else { throw EarTrouble.broken }
        let heard = Int(format.mChannelsPerFrame)
        let kept = hasThree ? heard : 1

        let once = Once { DispatchQueue.main.async { MainActor.assumeIsolated(lost) } }
        let row = OSAllocatedUnfairLock(initialState: Row())
        var made: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&made, device, queue) { @Sendable _, input, time, _, _ in
            let sound = Self.channels(of: input)
            // Another app has changed the microphone: what comes now has another shape.
            guard sound.count == heard else { return once.run() }
            let (place, frames) = (time.pointee.mSampleTime, sound[0].count)
            guard row.withLock({ $0.follows(at: place, frames: frames) }) else { return once.run() }
            hear(packed(Array(sound.prefix(kept))), AVAudioTime.seconds(forHostTime: time.pointee.mHostTime))
        }
        guard status == noErr, let made else { throw EarTrouble.broken }
        proc = made
        guard AudioDeviceStart(device, made) == noErr else { throw EarTrouble.broken }

        watch(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice) { if Self.defaultInput() != device { once.run() } }
        for selector in [kAudioDevicePropertyDeviceIsAlive, kAudioDevicePropertyNominalSampleRate] {
            watch(device, selector) { if !Self.isAlive(device) || Self.format(of: device)?.mSampleRate != format.mSampleRate { once.run() } }
        }
        let sleep = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in once.run() }
        watches.append { NSWorkspace.shared.notificationCenter.removeObserver(sleep) }
        return Shape(rate: Int(format.mSampleRate), channels: kept, lift: kept > 1 ? Self.quieter : 0)
    }

    private func watch(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ look: @escaping @Sendable () -> Void) {
        var address = Self.address(selector)
        let block: AudioObjectPropertyListenerBlock = { @Sendable _, _ in look() }
        guard AudioObjectAddPropertyListenerBlock(object, &address, .main, block) == noErr else { return }
        watches.append {
            var address = Self.address(selector)
            AudioObjectRemovePropertyListenerBlock(object, &address, .main, block)
        }
    }

    /// Every channel of every stream of the device.
    private nonisolated static func channels(of list: UnsafePointer<AudioBufferList>) -> [[Float]] {
        UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list)).flatMap { buffer -> [[Float]] in
            let count = Int(buffer.mNumberChannels)
            guard count > 0, let data = buffer.mData else { return [] }
            let frames = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size / count
            let samples = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: frames * count)
            return (0 ..< count).map { channel in (0 ..< frames).map { samples[$0 * count + channel] } }
        }
    }

    // MARK: - What the Mac has

    private nonisolated static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private nonisolated static func read<Value>(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress, into value: inout Value) -> Bool {
        var address = address
        var size = UInt32(MemoryLayout<Value>.size)
        return withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) == noErr }
    }

    private nonisolated static func defaultInput() -> AudioDeviceID? {
        var device = AudioDeviceID(kAudioObjectUnknown)
        guard read(AudioObjectID(kAudioObjectSystemObject), address(kAudioHardwarePropertyDefaultInputDevice), into: &device), device != kAudioObjectUnknown else { return nil }
        return device
    }

    private nonisolated static func isBuiltIn(_ device: AudioDeviceID) -> Bool {
        var transport: UInt32 = 0
        return read(device, address(kAudioDevicePropertyTransportType), into: &transport) && transport == kAudioDeviceTransportTypeBuiltIn
    }

    private nonisolated static func isAlive(_ device: AudioDeviceID) -> Bool {
        var alive: UInt32 = 0
        return read(device, address(kAudioDevicePropertyDeviceIsAlive), into: &alive) && alive != 0
    }

    private nonisolated static func format(of device: AudioDeviceID) -> AudioStreamBasicDescription? {
        var format = AudioStreamBasicDescription()
        return read(device, address(kAudioDevicePropertyStreamFormat, kAudioDevicePropertyScopeInput), into: &format) && format.mChannelsPerFrame > 0 ? format : nil
    }
}

/// Does something the first time it is asked to.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var work: (@Sendable () -> Void)?

    init(_ work: @escaping @Sendable () -> Void) { self.work = work }

    func run() {
        let work = lock.withLock { defer { self.work = nil }; return self.work }
        work?()
    }
}
