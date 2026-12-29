import AVFoundation
import CoreAudio
import Darwin
import DictationCore
import Foundation

/// Reads the three microphones of a MacBook as they are, through a HAL I/O proc and
/// `CaptureRing`, like every other microphone. They show themselves only while somebody
/// asks macOS for voice processing: see `ThreeMicMode`, which does it before the take
/// listens. The voice processing itself never runs and never touches the sound.
///
/// Falls back silently in every unsupported or contested case: switch off, Intel Mac,
/// headset/AirPods/USB/external mic, active call holding the device, hogged device,
/// 1-channel built-in device, shared meeting feed, timeout, or any Core Audio error.
///
/// Marker protocol for raw multi-channel inputs opened for three-microphone
/// spatial joining, allowing `MicrophoneCapture` to seal/drain and extract the
/// device UID uniformly in production and in unit tests without hardware.
protocol ThreeMicTaggedCaptureInput: CaptureInput {
    var threeMicDeviceUID: String? { get }
    var hasRingOverflowed: Bool { get }
    var coldStartPreRoll: ThreeMicColdStartPreRoll? { get }
    func sealForFreeze() -> (drain: AsyncStream<Void>?, overflowed: Bool)?
}

extension ThreeMicTaggedCaptureInput {
    var hasRingOverflowed: Bool { false }
    var coldStartPreRoll: ThreeMicColdStartPreRoll? { nil }
}

/// What closing needs from the engine that opened the three microphones. There
/// is no way here to switch its voice processing off again, and that is the
/// point of it: see `ThreeMicEngineHolder`.
protocol ThreeMicEngine: AnyObject {
    func stop()
}

extension AVAudioEngine: ThreeMicEngine {}

/// Asks for voice processing with an engine that never runs, closes it once and lets go
/// of it in the same moment.
///
/// Letting go is what brings the built-in microphone back to one channel: the
/// engine disposes of its voice unit. `setVoiceProcessingEnabled(false)` must
/// never be called on the way. It built a new ordinary input unit for the
/// default devices on an engine that was about to go away, and macOS moved that
/// unit to another device on two threads at once: the app died in the middle of
/// inserting, half a second after a very short press.
final class ThreeMicEngineHolder: VoiceProcessingRequest, @unchecked Sendable {
    private let lock = NSLock()
    private var engine: (any ThreeMicEngine)?

    init(_ engine: any ThreeMicEngine) { self.engine = engine }

    func close() {
        // The pool lets go of what the engine's own getters returned.
        autoreleasepool {
            let last = lock.withLock { () -> (any ThreeMicEngine)? in
                defer { engine = nil }
                return engine
            }
            last?.stop()
        }
    }

    /// The engine for the next take that asks. Making one is what takes long, and macOS
    /// changes nothing for it.
    static let spare = Spare()

    final class Spare: @unchecked Sendable {
        private let lock = NSLock()
        private var engine: AVAudioEngine?
        private var isKept = false

        func keep(_ keeps: Bool) {
            let makes = lock.withLock { () -> Bool in
                isKept = keeps
                if !keeps { engine = nil }
                return keeps && engine == nil
            }
            guard makes else { return }
            DispatchQueue.global(qos: .utility).async { [self] in
                let made = AVAudioEngine()
                _ = made.inputNode
                lock.withLock { if isKept, engine == nil { engine = made } }
            }
        }

        func take() -> AVAudioEngine? {
            lock.withLock {
                defer { engine = nil }
                return engine
            }
        }
    }
}

final class ThreeMicCaptureInput: ThreeMicTaggedCaptureInput, @unchecked Sendable {
    let format: AVAudioFormat
    let kind: MicrophoneKind = .builtIn
    let deviceUID: String?
    var threeMicDeviceUID: String? { deviceUID }

    private let device: AudioDeviceID
    private let framesPerCycle: Int
    private let mode: ThreeMicMode
    private let ring: CaptureRing
    private let resolvePreferredDevice: (@Sendable () -> AudioDeviceID?)?
    private let slot = HALCaptureInput.HandlerSlot()
    private let lock = NSLock()
    private var procID: AudioDeviceIOProcID
    private var worker: Thread?
    private var stopped = false
    private var destroyed = false
    private let listenerQueue = DispatchQueue(label: "is.waiwai.dictation.three-mic-device")
    private var deviceListener: AudioObjectPropertyListenerBlock?
    private var defaultInputListener: AudioObjectPropertyListenerBlock?
    private let watchDefaultInput: Bool

    /// Opens raw 3-channel capture on the built-in MacBook microphone when the
    /// policy approves and macOS exposes 3 float channels; returns `nil` on
    /// every other device, state, or error so capture falls back silently to
    /// its normal single-channel path.
    static func openIfEligible(
        preferredDevice: AudioDeviceID?,
        isFeatureEnabled: Bool,
        hasSharedFeed: Bool,
        resolvePreferredDevice: (@Sendable () -> AudioDeviceID?)? = nil,
        mode: ThreeMicMode = .shared
    ) -> (any CaptureInput)? {
        guard isFeatureEnabled else { return nil }
        #if !arch(arm64)
        return nil
        #else
        guard let device = preferredDevice ?? MicrophoneAudioSource.defaultInputDevice(),
              device != 0 else {
            return nil
        }

        let transport = CaptureInputs.transportType(of: device)
        let isBuiltIn = transport == kAudioDeviceTransportTypeBuiltIn
        let hogState = MicrophoneHogState.interpret(
            hogPID: MicrophoneAudioSource.hogPID(of: device) ?? -1,
            selfPID: getpid()
        )
        let hoggedByOther: Bool
        if case .otherProcess = hogState { hoggedByOther = true } else { hoggedByOther = false }
        // The three may still be there from the last take, and then they are ours.
        let isOurs = mode.isOn
        let inputStreams = Self.inputStreamCount(of: device)
        let initialFormat = CaptureInputs.inputFormat(of: device)
        let runningSomewhere = Self.isRunningSomewhere(device)

        let eligibility = ThreeMicEligibilityPolicy.evaluate(
            ThreeMicEligibilityInput(
                isFeatureEnabled: isFeatureEnabled,
                isAppleSilicon: true,
                isBuiltInDevice: isBuiltIn,
                inputStreamCount: inputStreams,
                currentChannelCount: isOurs ? 1 : Int(initialFormat?.mChannelsPerFrame ?? 0),
                sampleRate: initialFormat?.mSampleRate ?? 0,
                isHoggedByOtherProcess: hoggedByOther,
                isRunningSomewhere: runningSomewhere,
                hasSharedMicrophoneFeed: hasSharedFeed
            )
        )
        guard isBuiltIn, !hasSharedFeed else { return nil }

        // Asked for before anything listens. Without the three the ordinary microphone has
        // the whole take, and goes on with the first channel where a call brings several.
        if case .useThreeMic = eligibility, let three = openThree(
            on: device, preferredDevice: preferredDevice, resolvePreferredDevice: resolvePreferredDevice, mode: mode
        ) { return three }
        return try? CaptureInputs.open(preferredDevice, followsFirstChannel: true)
        #endif
    }

    private static func openThree(
        on device: AudioDeviceID,
        preferredDevice: AudioDeviceID?,
        resolvePreferredDevice: (@Sendable () -> AudioDeviceID?)?,
        mode: ThreeMicMode
    ) -> ThreeMicCaptureInput? {
        guard mode.begin(.init(
            ask: { askForVoiceProcessing(on: preferredDevice) },
            hasThree: { rawThreeChannelFormat(of: device) != nil },
            isListening: { isListening() },
            isInUse: { isRunningSomewhere(device) },
            watch: { watchUse(of: device, $0) }
        )) else { return nil }
        guard let rawFormat = rawThreeChannelFormat(of: device) else {
            mode.end()
            return nil
        }

        let framesPerCycle = Self.framesPerCycle(of: device)
        guard let ring = CaptureRing(format: rawFormat, framesPerCycle: framesPerCycle) else {
            mode.end()
            return nil
        }

        var made: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&made, device, nil) { _, inputData, inputTime, _, _ in
            ring.write(inputData, at: inputTime)
        }
        guard status == noErr, let procID = made else {
            mode.end()
            return nil
        }

        return ThreeMicCaptureInput(
            device: device,
            deviceUID: Self.deviceUID(of: device),
            format: rawFormat,
            framesPerCycle: framesPerCycle,
            mode: mode,
            ring: ring,
            resolvePreferredDevice: resolvePreferredDevice,
            procID: procID,
            watchDefaultInput: preferredDevice == nil || resolvePreferredDevice != nil
        )
    }

    private init(
        device: AudioDeviceID,
        deviceUID: String?,
        format: AVAudioFormat,
        framesPerCycle: Int,
        mode: ThreeMicMode,
        ring: CaptureRing,
        resolvePreferredDevice: (@Sendable () -> AudioDeviceID?)?,
        procID: AudioDeviceIOProcID,
        watchDefaultInput: Bool
    ) {
        self.device = device
        self.deviceUID = deviceUID
        self.format = format
        self.framesPerCycle = framesPerCycle
        self.mode = mode
        self.ring = ring
        self.resolvePreferredDevice = resolvePreferredDevice
        self.procID = procID
        self.watchDefaultInput = watchDefaultInput
        startListening()
    }

    deinit {
        destroyHardware()
        if lock.withLock({ worker != nil }) {
            ring.finish()
        }
    }

    var handlerMayFollowStart: Bool { true }

    func attachPauseStampTarget(_ register: (@escaping @Sendable (UInt64) -> Void) -> UInt64) {
        let ring = self.ring
        let initial = register { [weak ring] raw in ring?.setPauseStamp(raw) }
        ring.setPauseStamp(initial)
    }

    func install(_ handler: @escaping CaptureHandler, onLost: @escaping @Sendable () -> Void) {
        install(handler, onLost: onLost, onFormatChanged: onLost)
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

    var hasRingOverflowed: Bool { ring.hasOverflowed }

    func sealForFreeze() -> (drain: AsyncStream<Void>?, overflowed: Bool)? {
        let running = lock.withLock { worker != nil }
        guard running, slot.hasHandler else { return nil }
        return ring.sealForFreeze()
    }

    func start() throws {
        let ring = ring
        let slot = slot
        let worker = Thread {
            // A ring overflow drops real audio cycles and cannot be repaired by
            // format renegotiation: report device loss like HALCaptureInput.
            ring.runStamped({ slot.getStamped() }, onOverflow: { slot.reportLost(.deviceRemoved) })
        }
        worker.name = "is.waiwai.dictation.three-mic-io"
        worker.qualityOfService = .userInteractive
        worker.start()
        lock.withLock { self.worker = worker }

        let status = AudioDeviceStart(device, procID)
        guard status == noErr else {
            ring.finish()
            destroyHardware()
            throw AudioCaptureError.engineUnavailable("three-mic HAL start failed (\(status))")
        }
    }

    func stop() {
        let alreadyStopped: Bool = lock.withLock {
            defer { stopped = true }
            return stopped
        }
        guard !alreadyStopped else { return }
        AudioDeviceStop(device, procID)
        if lock.withLock({ worker != nil }) {
            ring.finish()
        }
        destroyHardware()
    }

    private static let watchedProperties: [AudioObjectPropertyAddress] = CaptureInputs.watched + [
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyHogMode,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        ),
    ]

    private func startListening() {
        let device = device
        let expected = format
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, !self.lock.withLock({ self.stopped || self.destroyed }) else { return }
            if let reason = CaptureInputs.lossReason(expected: expected, device: device) {
                if reason == .deviceRemoved, self.watchDefaultInput {
                    let resolved = self.resolvePreferredDevice?() ?? MicrophoneAudioSource.defaultInputDevice()
                    let targetUsable = resolved.map { $0 != 0 && CaptureInputs.isAlive($0) } ?? false
                    switch ThreeMicRouteChangePolicy.evaluate(
                        currentDevice: device,
                        resolvedDevice: resolved,
                        isCurrentInputUsable: false,
                        isResolvedDeviceUsable: targetUsable
                    ) {
                    case .keepCurrentInput:
                        return
                    case .reopenSameDevice, .switchToOneMic:
                        self.slot.reportLost(.formatChanged)
                    case .preserveAsInterrupted:
                        self.slot.reportLost(.deviceRemoved)
                    }
                    return
                }
                // Any format/channel drop on the 3-ch stream falls back smoothly
                // to the 1-ch reopen path instead of aborting the take.
                self.slot.reportLost(reason == .deviceRemoved ? .deviceRemoved : .formatChanged)
                return
            }
            let hogState = MicrophoneHogState.interpret(
                hogPID: MicrophoneAudioSource.hogPID(of: device) ?? -1,
                selfPID: getpid()
            )
            if case .otherProcess = hogState {
                self.slot.reportLost(.formatChanged)
            }
        }
        lock.withLock { deviceListener = block }
        for var address in Self.watchedProperties {
            AudioObjectAddPropertyListenerBlock(device, &address, listenerQueue, block)
        }

        if watchDefaultInput {
            let expectedDevice = device
            let expectedFormat = format
            let resolvePreferred = resolvePreferredDevice
            let defBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                guard let self, !self.lock.withLock({ self.stopped || self.destroyed }) else { return }
                let resolved = resolvePreferred?() ?? MicrophoneAudioSource.defaultInputDevice()
                let usable = CaptureInputs.lossReason(expected: expectedFormat, device: expectedDevice) == nil
                let targetUsable = resolved.map { $0 != 0 && CaptureInputs.isAlive($0) } ?? false
                switch ThreeMicRouteChangePolicy.evaluate(
                    currentDevice: expectedDevice,
                    resolvedDevice: resolved,
                    isCurrentInputUsable: usable,
                    isResolvedDeviceUsable: targetUsable
                ) {
                case .keepCurrentInput:
                    // Routing still resolves to the same usable built-in input
                    // (for example Bluetooth A2DP protection stayed on built-in):
                    // keep recording without reopening.
                    return
                case .reopenSameDevice, .switchToOneMic:
                    // Either the built-in format changed or routing moved to
                    // another usable device (AirPods, headset, USB interface):
                    // drain/flush the joiner once and continue on one microphone.
                    self.slot.reportLost(.formatChanged)
                case .preserveAsInterrupted:
                    // No usable input device is available: preserve what was
                    // recorded and mark the take interrupted for Retry.
                    self.slot.reportLost(.deviceRemoved)
                }
            }
            lock.withLock { defaultInputListener = defBlock }
            var defAddress = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultInputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectAddPropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &defAddress,
                listenerQueue,
                defBlock
            )
        }
    }

    private func destroyHardware() {
        let shouldDestroy: Bool = lock.withLock {
            defer { destroyed = true }
            return !destroyed
        }
        guard shouldDestroy else { return }
        if let block = lock.withLock({ () -> AudioObjectPropertyListenerBlock? in
            defer { deviceListener = nil }
            return deviceListener
        }) {
            for var address in Self.watchedProperties {
                AudioObjectRemovePropertyListenerBlock(device, &address, listenerQueue, block)
            }
        }
        if let defBlock = lock.withLock({ () -> AudioObjectPropertyListenerBlock? in
            defer { defaultInputListener = nil }
            return defaultInputListener
        }) {
            var defAddress = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultInputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject),
                &defAddress,
                listenerQueue,
                defBlock
            )
        }
        AudioDeviceStop(device, procID)
        AudioDeviceDestroyIOProcID(device, procID)
        mode.end()
    }

    // MARK: - Core Audio helpers

    /// The three microphones as raw 32-bit samples, while macOS shows them.
    private static func rawThreeChannelFormat(of device: AudioDeviceID) -> AVAudioFormat? {
        guard let description = CaptureInputs.inputFormat(of: device),
              description.mChannelsPerFrame == UInt32(ThreeMicSettings.expectedChannelCount),
              (description.mFormatFlags & kAudioFormatFlagIsFloat) != 0,
              description.mBitsPerChannel == 32,
              ThreeMicSettings.supportedSampleRates.contains(Int(description.mSampleRate.rounded())) else {
            return nil
        }
        return CaptureInputs.format(of: description)
    }

    /// Without processing and without making other sound quieter: only the wish counts.
    private static func askForVoiceProcessing(on preferredDevice: AudioDeviceID?) -> (any VoiceProcessingRequest)? {
        autoreleasepool {
            let engine = ThreeMicEngineHolder.spare.take() ?? AVAudioEngine()
            let request = ThreeMicEngineHolder(engine)
            do {
                if let preferredDevice { try select(preferredDevice, on: engine.inputNode) }
                try engine.inputNode.setVoiceProcessingEnabled(true)
                engine.inputNode.voiceProcessingOtherAudioDuckingConfiguration = .init(
                    enableAdvancedDucking: false,
                    duckingLevel: .min
                )
                engine.inputNode.isVoiceProcessingBypassed = true
            } catch {
                request.close()
                return nil
            }
            return request
        }
    }

    /// Whether this app reads a microphone. macOS tells it apart from others only since 14.2.
    private static func isListening() -> Bool {
        guard #available(macOS 14.2, *) else { return false }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var pid = getpid(), process = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &process
        ) == noErr, process != kAudioObjectUnknown else { return false }
        address.mSelector = kAudioProcessPropertyIsRunningInput
        var runs: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(process, &address, 0, nil, &size, &runs) == noErr && runs != 0
    }

    private static let useQueue = DispatchQueue(label: "is.waiwai.dictation.three-mic-use")

    /// Tells each time the microphone begins or ends to run for somebody.
    private static func watchUse(
        of device: AudioDeviceID, _ tell: @escaping @Sendable () -> Void
    ) -> @Sendable () -> Void {
        let block: AudioObjectPropertyListenerBlock = { _, _ in tell() }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectAddPropertyListenerBlock(device, &address, useQueue, block)
        // Always the same block: only that one ends the calls.
        nonisolated(unsafe) let mine = block
        return {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(device, &address, useQueue, mine)
        }
    }

    private static func select(_ id: AudioDeviceID, on input: AVAudioInputNode) throws {
        guard let unit = input.audioUnit else {
            throw AudioCaptureError.engineUnavailable("no input unit to select built-in mic")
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
            throw AudioCaptureError.engineUnavailable("could not select built-in mic (\(status))")
        }
    }

    private static func isRunningSomewhere(_ device: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running) == noErr else {
            return false
        }
        return running != 0
    }

    private static func inputStreamCount(of device: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr else { return 0 }
        return Int(size) / MemoryLayout<AudioStreamID>.size
    }

    private static func framesPerCycle(of device: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyBufferFrameSize,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr, value > 0 else {
            return 512
        }
        return Int(value)
    }

    static func deviceUID(of device: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var uid: CFString?
        var size = UInt32(MemoryLayout<CFString?>.size)
        let status = withUnsafeMutablePointer(to: &uid) { pointer in
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, pointer)
        }
        guard status == noErr, let uid else { return nil }
        return uid as String
    }
}
