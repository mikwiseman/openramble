import CoreAudio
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
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size
        ) == noErr, size > 0 else { return false }

        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids
        ) == noErr else { return false }

        return ids.contains { id in
            hasInput(id) && isRunningSomewhere(id)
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
            var input = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyIsRunningInput,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var running: UInt32 = 0
            var runningSize = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(process, &input, 0, nil, &runningSize, &running) == noErr,
                  running != 0 else { return }
            var pidAddress = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyPID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var pid: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            guard AudioObjectGetPropertyData(process, &pidAddress, 0, nil, &pidSize, &pid) == noErr,
                  pid > 0, pid != ownPID else { return }
            users.append(string(from: process, selector: kAudioProcessPropertyBundleID))
        }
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
        guard status == noErr, id != kAudioObjectUnknown, hasInput(id) else { return nil }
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
