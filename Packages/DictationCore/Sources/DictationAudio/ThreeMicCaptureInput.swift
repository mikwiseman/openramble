import AVFoundation
import CoreAudio
import Darwin
import DictationCore
import Foundation

/// Opens the MacBook Pro's raw three-channel built-in microphone stream by
/// requesting Apple's Voice Processing I/O with processing bypassed and ducking
/// disabled, then reading the raw 3-channel hardware input through a HAL I/O
/// proc and `CaptureRing` (matching `in/ThreeMicrophones.swift`).
///
/// Falls back silently (`return nil`) in every unsupported or contested case:
/// switch off, Intel Mac, headset/AirPods/USB/external mic, active call holding
/// the device, hogged device, 1-channel built-in device, shared meeting feed,
/// timeout, or any Core Audio / AVAudioEngine error.
///
/// Never kept in `KeptMicrophone`: tearing down the Voice Processing engine on
/// `stop()` immediately restores the built-in device to 1-channel idle with the
/// macOS microphone indicator off.
/// Marker protocol for raw multi-channel inputs opened for three-microphone
/// spatial joining, allowing `MicrophoneCapture` to seal/drain and extract the
/// device UID uniformly in production and in unit tests without hardware.
protocol ThreeMicTaggedCaptureInput: CaptureInput {
    var threeMicDeviceUID: String? { get }
    var hasRingOverflowed: Bool { get }
    var coldStartPreRoll: ThreeMicColdStartPreRoll? { get }
    func sealForFreeze() -> (drain: AsyncStream<Void>?, overflowed: Bool)?
    /// Takes nothing more, also without a handler yet. What it has stays for `sealForFreeze`.
    func closeWrites()
}

extension ThreeMicTaggedCaptureInput {
    func closeWrites() {}
    var hasRingOverflowed: Bool { false }
    var coldStartPreRoll: ThreeMicColdStartPreRoll? { nil }
}

/// What closing needs from the engine that opened the three microphones. There
/// is no way here to switch its voice processing off again, and that is the
/// point of it: see `ThreeMicEngineHolder`.
protocol ThreeMicEngine: AnyObject {
    var isRunning: Bool { get }
    func removeInputTap()
    func stop()
}

extension AVAudioEngine: ThreeMicEngine {
    func removeInputTap() { inputNode.removeTap(onBus: 0) }
}

/// Owns that engine, closes it once and lets go of it in the same moment.
///
/// Letting go is what brings the built-in microphone back to one channel: the
/// engine disposes of its voice unit. `setVoiceProcessingEnabled(false)` must
/// never be called on the way. It built a new ordinary input unit for the
/// default devices on an engine that was about to go away, and macOS moved that
/// unit to another device on two threads at once: the app died in the middle of
/// inserting, half a second after a very short press.
final class ThreeMicEngineHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var engine: (any ThreeMicEngine)?

    init(_ engine: any ThreeMicEngine) { self.engine = engine }

    var isRunning: Bool { lock.withLock { engine }?.isRunning ?? false }

    func close() {
        // The pool lets go of what the engine's own getters returned.
        autoreleasepool {
            let last = lock.withLock { () -> (any ThreeMicEngine)? in
                defer { engine = nil }
                return engine
            }
            last?.removeInputTap()
            last?.stop()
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
    private let voiceEngine: ThreeMicEngineHolder
    private let ring: CaptureRing
    private let preRoll: ThreeMicColdStartPreRoll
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
    private var configObserver: (any NSObjectProtocol)?
    private let watchDefaultInput: Bool

    /// How long to wait for Core Audio to switch the built-in device from 1 ch
    /// to raw 3 ch after enabling bypassed Voice Processing.
    private static let channelSwitchTimeoutSeconds: Double = 0.60
    private static let channelSwitchPollMilliseconds: Int = 5

    /// Opens raw 3-channel capture on the built-in MacBook microphone when the
    /// policy approves and macOS exposes 3 float channels; returns `nil` on
    /// every other device, state, or error so capture falls back silently to
    /// its normal single-channel path.
    static func openIfEligible(
        preferredDevice: AudioDeviceID?,
        isFeatureEnabled: Bool,
        hasSharedFeed: Bool,
        resolvePreferredDevice: (@Sendable () -> AudioDeviceID?)? = nil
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
        let inputStreams = Self.inputStreamCount(of: device)
        let initialFormat = CaptureInputs.inputFormat(of: device)
        let runningSomewhere = Self.isRunningSomewhere(device)

        let eligibility = ThreeMicEligibilityPolicy.evaluate(
            ThreeMicEligibilityInput(
                isFeatureEnabled: isFeatureEnabled,
                isAppleSilicon: true,
                isBuiltInDevice: isBuiltIn,
                inputStreamCount: inputStreams,
                currentChannelCount: Int(initialFormat?.mChannelsPerFrame ?? 0),
                sampleRate: initialFormat?.mSampleRate ?? 0,
                isHoggedByOtherProcess: hoggedByOther,
                isRunningSomewhere: runningSomewhere,
                hasSharedMicrophoneFeed: hasSharedFeed
            )
        )
        guard isBuiltIn, !hasSharedFeed else { return nil }

        // A call holds several channels, or the last aimed take is still giving
        // them back: this take begins with several and goes on with one.
        guard case .useThreeMic = eligibility else {
            return try? CaptureInputs.open(preferredDevice, followsFirstChannel: true)
        }
        guard let opened = try? CaptureInputs.open(preferredDevice, followsFirstChannel: true) else { return nil }
        guard let ordinary = opened as? any PressMicrophone else { return opened }
        return PressInput(ordinary: ordinary) {
            openThree(on: device, preferredDevice: preferredDevice, resolvePreferredDevice: resolvePreferredDevice)
        }
        #endif
    }

    /// The three themselves, while the ordinary microphone listens.
    private static func openThree(
        on device: AudioDeviceID,
        preferredDevice: AudioDeviceID?,
        resolvePreferredDevice: (@Sendable () -> AudioDeviceID?)?
    ) -> ThreeMicCaptureInput? {
        // Activate bypassed Voice Processing on an isolated AVAudioEngine so
        // Core Audio switches the built-in device's raw input stream to 3 ch.
        // Keep the mono reference from the very first activation-tap callback
        // so cold-start speech spoken during VP negotiation is never discarded.
        let engine = AVAudioEngine()
        let voiceEngine = ThreeMicEngineHolder(engine)
        let inputNode = engine.inputNode
        let preRoll = ThreeMicColdStartPreRoll()
        do {
            if let preferredDevice {
                try Self.select(preferredDevice, on: inputNode)
            }
            try inputNode.setVoiceProcessingEnabled(true)
            inputNode.voiceProcessingOtherAudioDuckingConfiguration = .init(
                enableAdvancedDucking: false,
                duckingLevel: .min
            )
            inputNode.installTap(onBus: 0, bufferSize: 1_024, format: nil) { buffer, when in
                guard !preRoll.isSealed else { return }
                let frames = Int(buffer.frameLength)
                guard frames > 0, buffer.format.commonFormat == .pcmFormatFloat32 else { return }
                let rate = buffer.format.sampleRate
                guard rate > 0 else { return }
                let hostSeconds: Double? = (when.isHostTimeValid && when.hostTime > 0)
                    ? LipMonotonicClock.hostTimeSeconds(for: when.hostTime)
                    : nil
                var mono: [Float]
                if !buffer.format.isInterleaved, let ptr = buffer.floatChannelData?[0] {
                    mono = Array(UnsafeBufferPointer(start: ptr, count: frames))
                } else {
                    let abl = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
                    guard let first = abl.first, let raw = first.mData else { return }
                    let ch = max(1, Int(buffer.format.channelCount))
                    let total = Int(first.mDataByteSize) / MemoryLayout<Float>.size
                    guard total >= frames * ch else { return }
                    let ptr = raw.assumingMemoryBound(to: Float.self)
                    mono = [Float](repeating: 0, count: frames)
                    for i in 0..<frames { mono[i] = ptr[i * ch] }
                }
                if Int(buffer.format.channelCount) >= ThreeMicSettings.expectedChannelCount {
                    for i in mono.indices { mono[i] = ThreeMicSettings.raised(mono[i]) }
                }
                preRoll.appendRawMono(mono, sampleRate: rate, startHostSeconds: hostSeconds)
            }
            engine.prepare()
            inputNode.isVoiceProcessingBypassed = true
            try engine.start()
        } catch {
            preRoll.discard()
            voiceEngine.close()
            return nil
        }

        // Wait bounded time for the built-in device to expose raw 3-channel Float32.
        guard let rawDescription = Self.waitForRawThreeChannelFormat(on: device),
              let rawFormat = CaptureInputs.format(of: rawDescription),
              rawFormat.channelCount == UInt32(ThreeMicSettings.expectedChannelCount),
              ThreeMicSettings.supportedSampleRates.contains(Int(rawFormat.sampleRate.rounded())) else {
            preRoll.discard()
            voiceEngine.close()
            return nil
        }

        let framesPerCycle = Self.framesPerCycle(of: device)
        guard let ring = CaptureRing(format: rawFormat, framesPerCycle: framesPerCycle) else {
            preRoll.discard()
            voiceEngine.close()
            return nil
        }

        var made: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&made, device, nil) { _, inputData, inputTime, _, _ in
            ring.write(inputData, at: inputTime)
        }
        guard status == noErr, let procID = made else {
            preRoll.discard()
            voiceEngine.close()
            return nil
        }

        return ThreeMicCaptureInput(
            device: device,
            deviceUID: Self.deviceUID(of: device),
            format: rawFormat,
            framesPerCycle: framesPerCycle,
            voiceEngine: voiceEngine,
            engine: engine,
            ring: ring,
            preRoll: preRoll,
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
        voiceEngine: ThreeMicEngineHolder,
        engine: AVAudioEngine,
        ring: CaptureRing,
        preRoll: ThreeMicColdStartPreRoll,
        resolvePreferredDevice: (@Sendable () -> AudioDeviceID?)?,
        procID: AudioDeviceIOProcID,
        watchDefaultInput: Bool
    ) {
        self.device = device
        self.deviceUID = deviceUID
        self.format = format
        self.framesPerCycle = framesPerCycle
        self.voiceEngine = voiceEngine
        self.ring = ring
        self.preRoll = preRoll
        self.resolvePreferredDevice = resolvePreferredDevice
        self.procID = procID
        self.watchDefaultInput = watchDefaultInput
        startListening(to: engine)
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

    func closeWrites() { ring.closeWrites() }

    var coldStartPreRoll: ThreeMicColdStartPreRoll? { preRoll }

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

    private func startListening(to engine: AVAudioEngine) {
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

        let observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            guard let self, !self.lock.withLock({ self.stopped || self.destroyed }) else { return }
            if CaptureInputs.lossReason(expected: self.format, device: device) != nil || !self.voiceEngine.isRunning {
                self.slot.reportLost(.formatChanged)
            }
        }
        lock.withLock { configObserver = observer }

        if watchDefaultInput {
            let expectedDevice = device
            let expectedFormat = format
            let resolvePreferred = resolvePreferredDevice
            let defBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                guard let self, !self.lock.withLock({ self.stopped || self.destroyed }) else { return }
                let resolved = resolvePreferred?() ?? MicrophoneAudioSource.defaultInputDevice()
                let usable = CaptureInputs.lossReason(expected: expectedFormat, device: expectedDevice) == nil
                    && self.voiceEngine.isRunning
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
        if let observer = lock.withLock({ () -> (any NSObjectProtocol)? in
            defer { configObserver = nil }
            return configObserver
        }) {
            NotificationCenter.default.removeObserver(observer)
        }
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
        voiceEngine.close()
    }

    // MARK: - Core Audio helpers

    private static func waitForRawThreeChannelFormat(
        on device: AudioDeviceID
    ) -> AudioStreamBasicDescription? {
        func readyDescription() -> AudioStreamBasicDescription? {
            guard let desc = CaptureInputs.inputFormat(of: device),
                  desc.mChannelsPerFrame == UInt32(ThreeMicSettings.expectedChannelCount),
                  (desc.mFormatFlags & kAudioFormatFlagIsFloat) != 0,
                  desc.mBitsPerChannel == 32 else {
                return nil
            }
            return desc
        }
        if let ready = readyDescription() { return ready }

        let wakeup = DispatchSemaphore(value: 0)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamFormat,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        let listener: AudioObjectPropertyListenerBlock = { _, _ in
            wakeup.signal()
        }
        let listenerQueue = DispatchQueue(label: "is.waiwai.dictation.three-mic-format-wait")
        let installed = AudioObjectAddPropertyListenerBlock(device, &address, listenerQueue, listener) == noErr
        defer {
            if installed {
                AudioObjectRemovePropertyListenerBlock(device, &address, listenerQueue, listener)
            }
        }

        let deadline = ContinuousClock.now + .seconds(channelSwitchTimeoutSeconds)
        while true {
            if let ready = readyDescription() { return ready }
            if ContinuousClock.now >= deadline { return nil }
            _ = wakeup.wait(timeout: .now() + .milliseconds(channelSwitchPollMilliseconds))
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
