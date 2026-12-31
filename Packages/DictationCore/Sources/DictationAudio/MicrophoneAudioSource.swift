import AVFoundation
import CoreAudio
import Darwin
import DictationCore
import Foundation

/// Whether another process has hogged the input device.
///
/// Core Audio hog mode is the only true exclusive lock. A conferencing app
/// that uses Voice Processing I/O does not set it: the microphone stays
/// shared, as three channels on a Mac's built-in microphones. This is the
/// case we can name before we start.
enum MicrophoneHogState: Equatable {
    case free
    case thisProcess
    case otherProcess(pid_t)

    static func interpret(hogPID: pid_t, selfPID: pid_t) -> MicrophoneHogState {
        guard hogPID >= 0 else { return .free }
        return hogPID == selfPID ? .thisProcess : .otherProcess(hogPID)
    }
}

/// The microphone, as a long-running source.
///
/// A HAL I/O proc on the input device, not `AVAudioEngine.inputNode`. The
/// engine tap starts without error and delivers zeros when the headset is in
/// HFP. Adding an I/O proc is the documented way a second client shares an
/// input. While a conferencing app holds Voice Processing I/O, a Mac's
/// built-in microphones are three channels, recorded through the first like
/// every other input. (The silence once blamed on the engine there came from
/// a converter that mapped none of the three.) Hog mode is the one case that
/// still refuses, and that refusal is an error rather than an hour of silence.
///
/// `MicrophoneCapture` is not reused: that actor is built around a two-second
/// take racing insertion and Escape, and its process-wide gates would fail a
/// dictation that overlapped a long recording.
public final class MicrophoneAudioSource: MeetingAudioSource, @unchecked Sendable {
    public static let sampleRate: Double = 16_000

    private let lock = NSLock()
    private var preferredInputDeviceID: AudioDeviceID?
    private let watchesDefaultForLesson: Bool
    private var name: String?
    private var runningDeviceID: AudioDeviceID?
    private var runningKind: MicrophoneKind = .other
    private var session: Session = .idle
    private var seat: MicrophoneOwner.Seat?
    private var defaultInputListener: AudioObjectPropertyListenerBlock?
    private var deviceListener: AudioObjectPropertyListenerBlock?
    private var listenedDevice: AudioDeviceID?
    private let ioQueue = DispatchQueue(label: "is.waiwai.dictation.meeting-microphone")

    private enum Session {
        case idle
        case hal(device: AudioDeviceID, procID: AudioDeviceIOProcID)
        case engine(AVAudioEngine, observer: NSObjectProtocol)
    }

    public convenience init(preferredInputDeviceID: AudioDeviceID? = nil) {
        self.init(preferredInputDeviceID: preferredInputDeviceID, watchesDefaultForLesson: false)
    }

    /// A lesson on System default pins its first device, but still needs to know
    /// when the default moves away from it.
    init(preferredInputDeviceID: AudioDeviceID?, watchesDefaultForLesson: Bool) {
        self.preferredInputDeviceID = preferredInputDeviceID
        self.watchesDefaultForLesson = watchesDefaultForLesson
    }

    public var deviceName: String? {
        lock.lock()
        defer { lock.unlock() }
        return name
    }

    /// The Core Audio input device currently open, if running.
    public var activeDeviceID: AudioDeviceID? {
        lock.withLock { runningDeviceID }
    }

    /// Transport kind of the currently open input device.
    public var activeMicrophoneKind: MicrophoneKind {
        lock.withLock { runningKind }
    }

    public func prepareForRecovery() {
        lock.lock()
        preferredInputDeviceID = nil
        lock.unlock()
    }

    public func start(
        onBlock: @escaping @Sendable (MeetingAudioBlock) -> Void,
        onFailure: @escaping @Sendable (MeetingSourceFailure) -> Void
    ) throws {
        lock.lock()
        defer { lock.unlock() }
        guard case .idle = session else { throw MeetingSourceFailure.startFailed("already running") }

        let preferred = preferredInputDeviceID
        let seat = Self.sit(for: preferred)
        defer { if case .idle = session {} else { self.seat = seat } }
        do {
            try startHAL(
                preferred: preferred, isQuiet: seat?.isQuiet ?? false, onBlock: onBlock, onFailure: onFailure
            )
        } catch let failure as MeetingSourceFailure {
            if case .startFailed(let message) = failure, message.contains("exclusive access") {
                throw failure
            }
            // HAL refused for some other reason. The engine still hears some
            // devices the I/O proc does not; a hogged one is not among them,
            // which is why exclusive access does not fall here.
            try startEngine(preferred: preferred, onBlock: onBlock, onFailure: onFailure)
        }
    }

    public func stop() {
        lock.lock()
        defer { lock.unlock() }
        tearDownListeners()
        switch session {
        case .idle:
            break
        case let .hal(device, procID):
            AudioDeviceStop(device, procID)
            AudioDeviceDestroyIOProcID(device, procID)
        case let .engine(engine, observer):
            NotificationCenter.default.removeObserver(observer)
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        session = .idle
        runningDeviceID = nil
        runningKind = .other
        seat?.leave()
        seat = nil
    }

    /// A recording hears one channel, and a change under it would tear a hole into it.
    private static func sit(for preferred: AudioDeviceID?) -> MicrophoneOwner.Seat? {
        guard let device = preferred ?? defaultInputDevice(),
              CaptureInputs.transportType(of: device) == kAudioDeviceTransportTypeBuiltIn else { return nil }
        return MicrophoneOwner.shared.sit(isRecording: true)
    }

    // MARK: - HAL

    /// - Parameter isQuiet: a take is aiming with the three microphones. When it is over their
    ///   number changes, and the recording opens its microphone again.
    private func startHAL(
        preferred: AudioDeviceID?,
        isQuiet: Bool,
        onBlock: @escaping @Sendable (MeetingAudioBlock) -> Void,
        onFailure: @escaping @Sendable (MeetingSourceFailure) -> Void
    ) throws {
        guard let device = preferred ?? Self.defaultInputDevice(), device != 0 else {
            throw MeetingSourceFailure.unavailable("microphone unavailable")
        }
        if case .otherProcess = MicrophoneHogState.interpret(
            hogPID: Self.hogPID(of: device) ?? -1,
            selfPID: getpid()
        ) {
            throw MeetingSourceFailure.startFailed("another app has exclusive access to the microphone")
        }

        let native = Self.nativeFormat(of: device)
        guard let sourceFormat = CaptureInputs.format(of: native.asbd),
              sourceFormat.sampleRate > 0,
              sourceFormat.channelCount > 0,
              let target = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: Self.sampleRate,
                channels: 1,
                interleaved: false
              )
        else {
            throw MeetingSourceFailure.startFailed("couldn't describe the microphone's audio format")
        }
        // The take that aims may have ended since: one channel is loud enough already.
        let isQuiet = isQuiet && sourceFormat.channelCount == ThreeMicSettings.expectedChannelCount
        let converter: AVAudioConverter?
        do {
            converter = try MicrophoneCapture.converter(from: sourceFormat, to: target) {
                AVAudioConverter(from: $0, to: $1)
            }
        } catch {
            throw MeetingSourceFailure.startFailed(String(describing: error))
        }

        // Bind the stable identifier before starting I/O, never on the audio thread.
        let inputUID = Self.deviceString(device, kAudioDevicePropertyDeviceUID)
        let configChanged = OnceFlag()
        let reportConfigChange: @Sendable () -> Void = {
            guard configChanged.claim() else { return }
            onFailure(.configurationChanged)
        }
        let reported = UncheckedBox(false)
        var procID: AudioDeviceIOProcID?
        var status = AudioDeviceCreateIOProcIDWithBlock(&procID, device, ioQueue) { _, inputData, inputTime, _, _ in
            guard let buffer = AVAudioPCMBuffer(
                pcmFormat: sourceFormat,
                bufferListNoCopy: inputData,
                deallocator: nil
            ) else {
                if inputData.pointee.mNumberBuffers > 0 {
                    reportConfigChange()
                }
                return
            }
            guard buffer.frameLength > 0 else { return }
            var samples: [Float]
            do {
                samples = try MicrophoneCapture.extractSamples(from: buffer, using: converter, target: target)
            } catch {
                if !reported.value {
                    reported.value = true
                    onFailure(.conversionFailed(String(describing: error)))
                }
                return
            }
            guard !samples.isEmpty else { return }
            if isQuiet { for index in samples.indices { samples[index] = ThreeMicSettings.raised(samples[index]) } }
            let stamp = inputTime.pointee
            let host: UInt64? = stamp.mFlags.contains(.hostTimeValid)
                ? UInt64(AVAudioTime.seconds(forHostTime: stamp.mHostTime) * 1_000_000_000)
                : nil
            onBlock(MeetingAudioBlock(hostNanoseconds: host, samples: samples, inputUID: inputUID))
        }
        guard status == noErr, let procID else {
            throw MeetingSourceFailure.startFailed("the microphone could not be read (\(status))")
        }
        status = AudioDeviceStart(device, procID)
        guard status == noErr else {
            AudioDeviceDestroyIOProcID(device, procID)
            throw MeetingSourceFailure.startFailed("the microphone could not be started (\(status))")
        }

        session = .hal(device: device, procID: procID)
        name = Self.name(of: device)
        runningDeviceID = device
        runningKind = MicrophoneKind(transport: CaptureInputs.transportType(of: device))
        listenForChanges(device: device, format: sourceFormat, pinned: preferred != nil && !watchesDefaultForLesson, onChanged: reportConfigChange)
    }

    // MARK: - Engine fallback

    private func startEngine(
        preferred: AudioDeviceID?,
        onBlock: @escaping @Sendable (MeetingAudioBlock) -> Void,
        onFailure: @escaping @Sendable (MeetingSourceFailure) -> Void
    ) throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        if let preferred {
            try Self.select(device: preferred, on: input)
        }
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0 else {
            throw MeetingSourceFailure.unavailable("microphone unavailable")
        }
        guard let target = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.sampleRate,
            channels: 1,
            interleaved: false
        ) else {
            throw MeetingSourceFailure.startFailed("couldn't create the recording format")
        }
        let converter: AVAudioConverter?
        do {
            converter = try MicrophoneCapture.converter(from: inputFormat, to: target) {
                AVAudioConverter(from: $0, to: $1)
            }
        } catch {
            throw MeetingSourceFailure.startFailed(String(describing: error))
        }

        let reported = UncheckedBox(false)
        // The default input can switch while the fallback engine opens.
        // Only a device we explicitly selected has a reliable identity.
        let inputUID = preferred.flatMap {
            Self.deviceString($0, kAudioDevicePropertyDeviceUID)
        }
        input.installTap(onBus: 0, bufferSize: 2_048, format: inputFormat) { buffer, when in
            let samples: [Float]
            do {
                samples = try MicrophoneCapture.extractSamples(from: buffer, using: converter, target: target)
            } catch {
                if !reported.value {
                    reported.value = true
                    onFailure(.conversionFailed(String(describing: error)))
                }
                return
            }
            guard !samples.isEmpty else { return }
            let host: UInt64? = when.isHostTimeValid
                ? UInt64(AVAudioTime.seconds(forHostTime: when.hostTime) * 1_000_000_000)
                : nil
            onBlock(MeetingAudioBlock(hostNanoseconds: host, samples: samples, inputUID: inputUID))
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw MeetingSourceFailure.startFailed(error.localizedDescription)
        }

        let engineChanged = OnceFlag()
        let observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { _ in
            if engineChanged.claim() { onFailure(.configurationChanged) }
        }
        session = .engine(engine, observer: observer)
        name = Self.currentDeviceName(of: input)
        let resolvedDevice = preferred ?? Self.defaultInputDevice()
        runningDeviceID = resolvedDevice
        runningKind = resolvedDevice.map { MicrophoneKind(transport: CaptureInputs.transportType(of: $0)) } ?? .other
    }

    // MARK: - Route changes

    /// The default input moving, the device going away, or its stream
    /// changing under the I/O proc: a call that turns voice processing on or
    /// off takes the built-in microphones between one channel and three, and
    /// no cycle after that fits the format the proc was opened with. Each is
    /// a reason to open the microphone again.
    private func listenForChanges(
        device: AudioDeviceID,
        format: AVAudioFormat,
        pinned: Bool,
        onChanged: @escaping @Sendable () -> Void
    ) {
        if !pinned {
            var address = Self.defaultInputAddress
            let block: AudioObjectPropertyListenerBlock = { _, _ in onChanged() }
            AudioObjectAddPropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &address, nil, block
            )
            defaultInputListener = block
        }
        let changed: AudioObjectPropertyListenerBlock = { _, _ in
            guard !CaptureInputs.delivers(format, from: device) else { return }
            onChanged()
        }
        for var address in CaptureInputs.watched {
            AudioObjectAddPropertyListenerBlock(device, &address, nil, changed)
        }
        deviceListener = changed
        listenedDevice = device
    }

    private func tearDownListeners() {
        if let defaultInputListener {
            var address = Self.defaultInputAddress
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &address, nil, defaultInputListener
            )
        }
        if let deviceListener, let listenedDevice {
            for var address in CaptureInputs.watched {
                AudioObjectRemovePropertyListenerBlock(listenedDevice, &address, nil, deviceListener)
            }
        }
        defaultInputListener = nil
        deviceListener = nil
        listenedDevice = nil
    }

    // MARK: - Core Audio queries

    private static var defaultInputAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    static func defaultInputDevice() -> AudioDeviceID? {
        var device = AudioDeviceID(0)
        var address = defaultInputAddress
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device
        )
        guard status == noErr, device != 0 else { return nil }
        return device
    }

    static func hogPID(of device: AudioDeviceID) -> pid_t? {
        var hog: pid_t = -1
        var size = UInt32(MemoryLayout<pid_t>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyHogMode,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &hog)
        guard status == noErr else { return nil }
        return hog
    }

    private struct NativeFormat {
        let asbd: AudioStreamBasicDescription
    }

    private static func nativeFormat(of device: AudioDeviceID) -> NativeFormat {
        var description = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamFormat,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectGetPropertyData(device, &address, 0, nil, &size, &description) == noErr,
           description.mSampleRate > 0,
           description.mChannelsPerFrame > 0 {
            return NativeFormat(asbd: description)
        }
        description = AudioStreamBasicDescription(
            mSampleRate: 48_000,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        return NativeFormat(asbd: description)
    }

    private static func select(device id: AudioDeviceID, on input: AVAudioInputNode) throws {
        guard let unit = input.audioUnit else {
            throw MeetingSourceFailure.unavailable("no input unit to choose a microphone on")
        }
        var deviceID = id
        let status = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &deviceID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        guard status == noErr else {
            throw MeetingSourceFailure.unavailable("the chosen microphone didn't accept the recording (\(status))")
        }
    }

    /// The name of the microphone actually in use.
    ///
    /// For the default input the engine reports its own private aggregate
    /// ("CADefaultDeviceAggregate-…"), which names nothing a person owns;
    /// the system default input device behind it is what they would call
    /// the microphone.
    private static func currentDeviceName(of input: AVAudioInputNode) -> String? {
        guard let unit = input.audioUnit else { return nil }
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioUnitGetProperty(
            unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &deviceID, &size
        )
        guard status == noErr, deviceID != 0 else { return nil }
        if let name = name(of: deviceID), !name.hasPrefix("CADefaultDeviceAggregate") {
            return name
        }
        return defaultInputDevice().flatMap(name(of:))
    }

    static func name(of deviceID: AudioDeviceID) -> String? {
        deviceString(deviceID, kAudioObjectPropertyName)
    }

    private static func deviceString(_ deviceID: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var name: CFString? = nil
        var nameSize = UInt32(MemoryLayout<CFString?>.size)
        let status = withUnsafeMutablePointer(to: &name) {
            AudioObjectGetPropertyData(deviceID, &address, 0, nil, &nameSize, $0)
        }
        guard status == noErr else { return nil }
        return name as String?
    }
}
