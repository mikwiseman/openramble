import CoreAudio
import DictationCore
import Foundation

/// One microphone the machine can hear through.
public struct AudioInputDevice: Sendable, Equatable, Identifiable {
    /// The stable name for a device across reboots and replugs.
    ///
    /// Not the numeric `AudioDeviceID`: those are handed out per boot and get
    /// reused, so a stored one can point at a different device tomorrow — or
    /// at the wrong one after unplugging a dock. Storing the UID means a
    /// chosen microphone is still the same microphone next week.
    public let uid: String
    public let name: String

    public var id: String { uid }
}

/// Asks CoreAudio what can record.
public enum AudioInputDevices {
    /// Every device with at least one input channel.
    ///
    /// Output-only devices are excluded by asking for their input stream
    /// configuration rather than by name: a display with speakers and a
    /// webcam-less HDMI link both call themselves plausible things.
    public static func available() -> [AudioInputDevice] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size
        ) == noErr, size > 0 else { return [] }

        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids
        ) == noErr else { return [] }

        return ids.compactMap { id in
            guard hasInput(id), let uid = uid(of: id), let name = name(of: id) else { return nil }
            return AudioInputDevice(uid: uid, name: name)
        }
    }

    /// True if any input-capable audio device on this Mac is currently running
    /// in any process (checked via CoreAudio `kAudioDevicePropertyDeviceIsRunningSomewhere`).
    /// Reads hardware status only; never opens a microphone or captures audio.
    public static func isAnyMicrophoneActive() -> Bool {
        // Whether it runs is one read and almost always no, so it comes first.
        allDeviceIDs().contains { id in
            isRunningSomewhere(id) && hasInput(id)
        }
    }

    /// Whether a process other than this one is taking microphone input
    /// right now: a calling app in a call, a browser tab in a meeting.
    ///
    /// The device-wide "running somewhere" flag cannot tell, because this
    /// app's own recording keeps it set. Core Audio's process objects can.
    /// Reads process status only. No audio is touched.
    public static func isAnotherProcessUsingMicrophone() -> Bool {
        guard #available(macOS 14.2, *) else { return false }
        return !microphoneUsers().isEmpty
    }

    /// The bundle IDs of processes with a running *input* stream, excluding
    /// Ramble. Keep nameless clients in the count for the quiet-stop check.
    @available(macOS 14.2, *)
    static func microphoneUsers() -> [String?] {
        // The call detector asks this every three seconds. With no microphone
        // running there is no one to find, and a handful of devices answer
        // that; the processes are dozens, two reads each.
        guard isAnyMicrophoneActive() else { return [] }
        return audioProcesses().filter(\.isUsingMicrophone).map(\.bundleID)
    }

    /// Every process playing or listening right now, excluding Ramble.
    /// Reads process status only. No audio is touched.
    @available(macOS 14.2, *)
    static func audioProcesses() -> [AudioProcess] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size
        ) == noErr, size > 0 else { return [] }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &processes
        ) == noErr else { return [] }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return processes.prefix(Int(size) / MemoryLayout<AudioObjectID>.size).reduce(into: []) { users, process in
            let listens = isRunning(process, kAudioProcessPropertyIsRunningInput)
            let plays = isRunning(process, kAudioProcessPropertyIsRunningOutput)
            guard listens || plays else { return }
            var pidAddress = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyPID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var pid: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            guard AudioObjectGetPropertyData(process, &pidAddress, 0, nil, &pidSize, &pid) == noErr,
                  pid > 0, pid != ownPID else { return }
            users.append(AudioProcess(
                bundleID: string(from: process, selector: kAudioProcessPropertyBundleID),
                isPlaying: plays,
                isUsingMicrophone: listens
            ))
        }
    }

    @available(macOS 14.2, *)
    private static func isRunning(_ process: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(process, &address, 0, nil, &size, &running) == noErr && running != 0
    }

    private static func isRunningSomewhere(_ id: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(id, &address, 0, nil, &size, &running)
        return status == noErr && running != 0
    }

    /// Turn a stored UID back into something CoreAudio will accept, or `nil`
    /// when that microphone is not on this machine right now.
    ///
    /// Every key-down with a chosen microphone asks this before the
    /// microphone opens, so it is one translation and one stream read rather
    /// than a walk of every device: on a Mac with six devices the walk took
    /// 0.5 ms and up to 3 ms, this takes 0.02 ms.
    public static func deviceID(forUID uid: String) -> AudioDeviceID? {
        connectedID(forUID: uid).flatMap { hasInput($0) ? $0 : nil }
    }

    /// The same for something that plays.
    static func outputID(forUID uid: String) -> AudioDeviceID? {
        connectedID(forUID: uid).flatMap { hasOutput($0) ? $0 : nil }
    }

    private static func connectedID(forUID uid: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var qualifier = uid as CFString
        var id = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafeMutablePointer(to: &qualifier) { pointer in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject), &address,
                UInt32(MemoryLayout<CFString>.size), pointer, &size, &id
            )
        }
        guard status == noErr, id != kAudioObjectUnknown else { return nil }
        return id
    }

    /// The name of the microphone a capture built with `id` records from:
    /// that device, or the system's default input when `id` is `nil`.
    ///
    /// With `nil` the default is read as the take ends, so a default that
    /// switched mid-take (a headset connecting) names the new device. That is
    /// rare, and the capture does not yet report the device it actually bound.
    ///
    /// Read by id - one or two property reads - rather than through
    /// `available()`, which walks every device's stream configuration. The
    /// caller is the end of a take that heard only silence, which is exactly
    /// when the audio system is most likely to be slow.
    public static func recordingName(of id: AudioDeviceID?) -> String? {
        guard let device = id ?? defaultInputID() else { return nil }
        return name(of: device)
    }

    /// The stable CoreAudio UID of the microphone a capture built with `id`
    /// records from: that device, or the system's default input when `id` is
    /// `nil`. Used by Voice Lock to detect microphone switches safely.
    public static func recordingUID(of id: AudioDeviceID?) -> String? {
        guard let device = id ?? defaultInputID() else { return nil }
        return uid(of: device)
    }

    /// The microphone a capture built with `id` records from.
    static func recordingDevice(_ id: AudioDeviceID?) -> AudioDeviceID? { id ?? defaultInputID() }

    static func isBuiltInInput(_ id: AudioDeviceID) -> Bool { transportType(of: id, isInput: true) == .builtIn }

    #if arch(arm64) && RAMBLE_THREE_MIC_TRIAL
    static func recordingIsBuiltIn(_ id: AudioDeviceID?) -> Bool {
        guard let device = id ?? defaultInputID() else { return false }
        return transportType(of: device, isInput: true) == .builtIn
    }
    #endif

    /// How far the input of the microphone a capture built with `id` records from is
    /// turned up, in dB; `nil` for one that doesn't tell.
    static func recordingLevel(of id: AudioDeviceID?) -> Double? {
        guard let device = id ?? defaultInputID() else { return nil }
        // Some devices have one level for all channels, others one for each.
        for channel in [kAudioObjectPropertyElementMain, 1] {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeDecibels, mScope: kAudioDevicePropertyScopeInput, mElement: channel
            )
            var decibels = Float32(0), size = UInt32(MemoryLayout<Float32>.size)
            guard AudioObjectHasProperty(device, &address) else { continue }
            guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &decibels) == noErr,
                  decibels.isFinite else { return nil }
            return Double(decibels)
        }
        return nil
    }

    /// Resolves the input device ID under `AudioRoutingPolicy`, preferring built-in
    /// or USB microphones when Bluetooth headphones are active so stereo A2DP playback
    /// is never degraded to narrowband HFP SCO.
    ///
    /// Returns `nil` when system default should be used directly (no Bluetooth shield override needed).
    public static func resolveProtectedInputDeviceID(
        policy: AudioRoutingPolicy,
        availableInputs: [AudioDeviceDescriptor],
        activeOutput: AudioDeviceDescriptor?,
        deviceIDForUID: (String) -> AudioDeviceID?
    ) -> AudioDeviceID? {
        let decision = policy.selectInput(availableInputs: availableInputs, activeOutput: activeOutput)
        switch decision.reason {
        case .userPinnedDevice,
             .bluetoothA2DPShieldPreferExternalUSB,
             .bluetoothA2DPShieldPreferWired,
             .bluetoothA2DPShieldPreferBuiltIn,
             .bluetoothA2DPShieldPreferOtherNonBluetooth:
            guard let uid = decision.selectedInputID else { return nil }
            return deviceIDForUID(uid)
        case .systemDefaultNonBluetooth, .bluetoothOnlyAvailable, .noInputAvailable:
            return nil
        }
    }

    /// Queries CoreAudio hardware descriptors and applies `AudioRoutingPolicy`.
    public static func protectedInputDeviceID(policy: AudioRoutingPolicy) -> AudioDeviceID? {
        guard policy.protectBluetoothA2DP || policy.pinnedInputDeviceID != nil else { return nil }
        // Every key-down asks this. With a default microphone that is not
        // Bluetooth there is nothing to protect, so two property reads answer
        // it and the walk over every device is left out.
        if policy.pinnedInputDeviceID == nil, let input = defaultInputID() {
            let transport = transportType(of: input, isInput: true)
            if transport != .bluetoothHFP, transport != .bluetoothA2DP { return nil }
        }
        return resolveProtectedInputDeviceID(
            policy: policy,
            availableInputs: availableInputDescriptors(),
            activeOutput: defaultOutputDescriptor(),
            deviceIDForUID: deviceID(forUID:)
        )
    }

    /// CoreAudio input device descriptors with transport classification.
    public static func availableInputDescriptors() -> [AudioDeviceDescriptor] {
        let defaultIn = defaultInputID()
        return allDeviceIDs().compactMap { id in
            guard hasInput(id), let uid = uid(of: id) else { return nil }
            let transport = transportType(of: id, isInput: true)
            return AudioDeviceDescriptor(
                id: uid,
                transport: transport,
                isDefault: id == defaultIn,
                isBuiltIn: transport == .builtIn,
                sampleRate: nominalSampleRate(of: id),
                hasInput: true,
                hasOutput: hasOutput(id)
            )
        }
    }

    /// CoreAudio descriptor for the current system default output device.
    public static func defaultOutputDescriptor() -> AudioDeviceDescriptor? {
        guard let id = defaultOutputID(), let uid = uid(of: id) else { return nil }
        let transport = transportType(of: id, isInput: false)
        return AudioDeviceDescriptor(
            id: uid,
            transport: transport,
            isDefault: true,
            isBuiltIn: transport == .builtIn,
            sampleRate: nominalSampleRate(of: id),
            hasInput: hasInput(id),
            hasOutput: true
        )
    }

    /// Output route category used by `MediaAutoPausePolicy`.
    public static func defaultOutputMediaRoute() -> MediaOutputRoute {
        guard let id = defaultOutputID(), uid(of: id) != nil else { return .other }
        return outputMediaRoute(of: id)
    }

    static func outputMediaRoute(of id: AudioDeviceID) -> MediaOutputRoute {
        switch transportType(of: id, isInput: false) {
        case .builtIn: return .speakers
        case .bluetoothA2DP, .bluetoothHFP: return .bluetooth
        case .wiredJack: return .wired
        default: return .other
        }
    }

    private static func allDeviceIDs() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size
        ) == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids
        ) == noErr else { return [] }
        return ids
    }

    private static func defaultOutputID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var id = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id
        ) == noErr, id != kAudioObjectUnknown else { return nil }
        return id
    }

    private static func hasOutput(_ id: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0
        else { return false }
        let buffer = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { buffer.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, buffer) == noErr
        else { return false }
        let list = UnsafeMutableAudioBufferListPointer(
            buffer.assumingMemoryBound(to: AudioBufferList.self)
        )
        return list.contains { $0.mNumberChannels > 0 }
    }

    private static func nominalSampleRate(of id: AudioDeviceID) -> Double? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &rate) == noErr, rate > 0 else {
            return nil
        }
        return rate
    }

    private static func transportType(of id: AudioDeviceID, isInput: Bool) -> AudioDeviceTransport {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var raw: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &raw) == noErr else {
            return .other
        }
        switch raw {
        case kAudioDeviceTransportTypeBuiltIn:
            return .builtIn
        case kAudioDeviceTransportTypeUSB:
            return .usb
        case kAudioDeviceTransportTypeThunderbolt:
            return .thunderbolt
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE:
            return isInput ? .bluetoothHFP : .bluetoothA2DP
        case kAudioDeviceTransportTypeAirPlay:
            return .airPlay
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate:
            return .virtual
        default:
            return .other
        }
    }

    private static func defaultInputID() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var id = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id
        ) == noErr, id != kAudioObjectUnknown else { return nil }
        return id
    }

    private static func hasInput(_ id: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0
        else { return false }

        let buffer = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { buffer.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, buffer) == noErr
        else { return false }

        let list = UnsafeMutableAudioBufferListPointer(
            buffer.assumingMemoryBound(to: AudioBufferList.self)
        )
        return list.contains { $0.mNumberChannels > 0 }
    }

    private static func uid(of id: AudioDeviceID) -> String? {
        string(from: id, selector: kAudioDevicePropertyDeviceUID)
    }

    private static func name(of id: AudioDeviceID) -> String? {
        string(from: id, selector: kAudioObjectPropertyName)
    }

    private static func string(from id: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        // Unmanaged, because CoreAudio hands back a +1 CFString through a raw
        // buffer. Taking the address of a `CFString` variable instead lets the
        // compiler move an object reference under the API's feet.
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, pointer)
        }
        guard status == noErr, let value else { return nil }
        let text = value.takeRetainedValue() as String
        return text.isEmpty ? nil : text
    }
}
