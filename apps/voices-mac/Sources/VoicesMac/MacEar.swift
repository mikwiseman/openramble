import AppKit
import AVFoundation
import CoreAudio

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
    private var engine: AVAudioEngine?
    private var watches: [() -> Void] = []
    private let queue = DispatchQueue(label: "voices.ear", qos: .userInteractive)

    public init() {}

    public func open(hear: @escaping @Sendable (Data, Double) -> Void, lost: @escaping @MainActor () -> Void) async throws -> Shape {
        close()
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw EarTrouble.notAllowed }
        guard let input = Self.defaultInput() else { throw EarTrouble.notFound }
        device = input
        if Self.isBuiltIn(input) { await askForThree() }
        do {
            return try listen(hear: hear, lost: lost)
        } catch {
            close()
            throw error
        }
    }

    public func close() {
        watches.forEach { $0() }
        watches = []
        if let proc {
            AudioDeviceStop(device, proc)
            AudioDeviceDestroyIOProcID(device, proc)
        }
        proc = nil
        stopVoiceProcessing()
    }

    // MARK: - The three microphones

    private func askForThree() async {
        let engine = AVAudioEngine()
        self.engine = engine
        do {
            try engine.inputNode.setVoiceProcessingEnabled(true)
            // The music that somebody reads against must not get quieter.
            engine.inputNode.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
            // The engine runs only when somebody takes its sound. What it hears is not used.
            engine.inputNode.installTap(onBus: 0, bufferSize: 4_800, format: nil) { @Sendable _, _ in }
            engine.prepare()
            engine.inputNode.isVoiceProcessingBypassed = true
            try engine.start()
        } catch {
            return stopVoiceProcessing()
        }
        if await channels(become: { $0 > 1 }) { return }
        stopVoiceProcessing()
        _ = await channels(become: { $0 == 1 })
    }

    private func stopVoiceProcessing() {
        guard let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        try? engine.inputNode.setVoiceProcessingEnabled(false)
        self.engine = nil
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
        let kept = engine == nil ? 1 : heard

        let once = Once { DispatchQueue.main.async { MainActor.assumeIsolated(lost) } }
        var made: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&made, device, queue) { @Sendable _, input, time, _, _ in
            let sound = Self.channels(of: input)
            // Another app has changed the microphone: what comes now has another shape.
            guard sound.count == heard else { return once.run() }
            hear(packed(Array(sound.prefix(kept))), AVAudioTime.seconds(forHostTime: time.pointee.mHostTime))
        }
        guard status == noErr, let made else { throw EarTrouble.broken }
        proc = made
        guard AudioDeviceStart(device, made) == noErr else { throw EarTrouble.broken }

        watch(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice) { if Self.defaultInput() != device { once.run() } }
        for selector in [kAudioDevicePropertyDeviceIsAlive, kAudioDevicePropertyNominalSampleRate] {
            watch(device, selector) { if Self.format(of: device)?.mSampleRate != format.mSampleRate { once.run() } }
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
