import CoreAudio
import DictationCore
import Foundation

/// How far a microphone is turned up. It belongs to the whole Mac: every app hears
/// through it, and a call can move it.
public struct MicrophoneLevel: Sendable, Equatable {
    /// The microphone's own name for itself, which stays the same after a restart.
    public var device: String
    /// Where its control stands, from 0 to 1. A muted one stands at 0.
    public var position: Double
    /// `nil` for a microphone that doesn't tell.
    public var decibels: Double?
    public var isBuiltIn: Bool
    /// Some microphones have a control that only they themselves can move.
    public var canBeSet: Bool

    public init(device: String, position: Double, decibels: Double?, isBuiltIn: Bool, canBeSet: Bool) {
        self.device = device
        self.position = position
        self.decibels = decibels
        self.isBuiltIn = isBuiltIn
        self.canBeSet = canBeSet
    }
}

extension MicrophoneLevel {
    /// So much under the lesson Ramble no longer knows how loud the person usually is.
    static let underLesson: Double = 3
    /// Half is where a MacBook's own microphone neither adds nor takes away.
    static let fair = 0.4
    /// Where a click goes: loud enough for a whisper, and ordinary speech still has room.
    static let good = 0.8

    /// - Parameter lesson: how far this microphone was turned up when the person's voice
    ///   was learned on it, in dB.
    func isLow(lesson: Double?) -> Bool {
        if position <= 0 { return true }
        if let lesson, let decibels { return decibels < lesson - Self.underLesson }
        // The scale of another maker's microphone says nothing about a whisper.
        return isBuiltIn && position < Self.fair
    }

    /// "Turn it up" still brings something here.
    var hasRoom: Bool { position < Self.good - 0.1 }

    /// Where "Turn it up" goes, never down.
    /// - Parameter lesson: where the control stood in the lesson.
    func turnedUp(lesson: Double?) -> Double {
        max(position, Self.good, min(lesson ?? 0, 1))
    }
}

/// Platform boundary for how far a microphone is turned up. A microphone that just left
/// can keep the system from answering for seconds: never asked on the main thread.
public protocol MicrophoneLevelDriving: Sendable {
    /// `nil` for a microphone without a control. No `id` is the Mac's own choice.
    func level(of id: AudioDeviceID?) -> MicrophoneLevel?
    /// Where the control of `device` stands at so many decibels.
    func position(at decibels: Double, of device: String) -> Double?
    func set(_ position: Double, of device: String)
    /// Calls `changed` whenever somebody moves the control, until the answer is called.
    func watch(_ device: String, changed: @escaping @Sendable () -> Void) -> @Sendable () -> Void
}

/// Used in unit tests, so that no test run moves the Mac's real microphone.
public struct NoOpMicrophoneLevelDriver: MicrophoneLevelDriving {
    public init() {}
    public func level(of id: AudioDeviceID?) -> MicrophoneLevel? { nil }
    public func position(at decibels: Double, of device: String) -> Double? { nil }
    public func set(_ position: Double, of device: String) {}
    public func watch(_ device: String, changed: @escaping @Sendable () -> Void) -> @Sendable () -> Void { {} }
}

/// The control in the Mac's sound settings, through Core Audio. No sound is touched and
/// nothing needs a permission.
public struct SystemMicrophoneLevelDriver: MicrophoneLevelDriving {
    public init() {}

    public func level(of id: AudioDeviceID?) -> MicrophoneLevel? {
        guard let id = AudioInputDevices.recordingDevice(id), let uid = AudioInputDevices.recordingUID(of: id),
              let place = controls(of: id).first, let position = read(place, of: id), position.isFinite
        else { return nil }
        let isMuted = read(UInt32(0), property(kAudioDevicePropertyMute, kAudioObjectPropertyElementMain), of: id) == 1
        return MicrophoneLevel(
            device: uid, position: isMuted ? 0 : Double(position), decibels: AudioInputDevices.recordingLevel(of: id),
            isBuiltIn: AudioInputDevices.isBuiltInInput(id), canBeSet: isSettable(place, of: id)
        )
    }

    public func position(at decibels: Double, of device: String) -> Double? {
        guard let id = AudioInputDevices.deviceID(forUID: device), let place = controls(of: id).first else { return nil }
        // Core Audio takes the number in the place where it puts the answer.
        return read(Float32(decibels), property(kAudioDevicePropertyVolumeDecibelsToScalar, place.mElement), of: id)
            .map(Double.init)
    }

    public func set(_ position: Double, of device: String) {
        guard let id = AudioInputDevices.deviceID(forUID: device) else { return }
        for place in controls(of: id) where isSettable(place, of: id) {
            write(Float32(min(max(position, 0), 1)), place, of: id)
        }
        let mute = property(kAudioDevicePropertyMute, kAudioObjectPropertyElementMain)
        if position > 0, read(UInt32(0), mute, of: id) == 1 { write(UInt32(0), mute, of: id) }
    }

    public func watch(_ device: String, changed: @escaping @Sendable () -> Void) -> @Sendable () -> Void {
        guard let id = AudioInputDevices.deviceID(forUID: device) else { return {} }
        let watched = controls(of: id) + [property(kAudioDevicePropertyMute, kAudioObjectPropertyElementMain)]
        let queue = DispatchQueue(label: "is.waiwai.dictation.microphone-level")
        // The system knows a listener by the very block it was given.
        let listener = Listener { _, _ in changed() }
        for var place in watched where AudioObjectHasProperty(id, &place) {
            AudioObjectAddPropertyListenerBlock(id, &place, queue, listener.block)
        }
        return {
            for var place in watched where AudioObjectHasProperty(id, &place) {
                AudioObjectRemovePropertyListenerBlock(id, &place, queue, listener.block)
            }
        }
    }

    private struct Listener: @unchecked Sendable {
        let block: AudioObjectPropertyListenerBlock
        init(_ block: @escaping AudioObjectPropertyListenerBlock) { self.block = block }
    }

    /// Some microphones have one control for all channels, others one for each.
    private func controls(of id: AudioDeviceID) -> [AudioObjectPropertyAddress] {
        let all = [kAudioObjectPropertyElementMain, 1, 2].map { property(kAudioDevicePropertyVolumeScalar, $0) }
            .filter { place in
                var place = place
                return AudioObjectHasProperty(id, &place)
            }
        return all.first?.mElement == kAudioObjectPropertyElementMain ? [all[0]] : all
    }

    private func property(
        _ selector: AudioObjectPropertySelector, _ element: AudioObjectPropertyElement
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeInput, mElement: element)
    }

    private func isSettable(_ place: AudioObjectPropertyAddress, of id: AudioDeviceID) -> Bool {
        var (place, settable) = (place, DarwinBoolean(false))
        return AudioObjectIsPropertySettable(id, &place, &settable) == noErr && settable.boolValue
    }

    private func read(_ place: AudioObjectPropertyAddress, of id: AudioDeviceID) -> Float32? {
        read(Float32(0), place, of: id)
    }

    /// `nil` where the microphone does not have the property.
    private func read<Value>(_ start: Value, _ place: AudioObjectPropertyAddress, of id: AudioDeviceID) -> Value? {
        var (value, place, size) = (start, place, UInt32(MemoryLayout<Value>.size))
        guard AudioObjectHasProperty(id, &place) else { return nil }
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(id, &place, 0, nil, &size, $0)
        }
        return status == noErr ? value : nil
    }

    private func write<Value>(_ value: Value, _ place: AudioObjectPropertyAddress, of id: AudioDeviceID) {
        var (value, place) = (value, place)
        withUnsafePointer(to: &value) {
            _ = AudioObjectSetPropertyData(id, &place, 0, nil, UInt32(MemoryLayout<Value>.size), $0)
        }
    }
}
