import AudioToolbox
import CoreAudio
import DictationCore
import Foundation

/// The output that plays now, as a dictation starts.
public struct SoundOutput: Sendable, Equatable {
    public var device: String
    /// Where its volume control stands, from 0 to 1.
    public var volume: Double
    public var sound: PlayingSound

    public init(device: String, volume: Double, sound: PlayingSound) {
        self.device = device
        self.volume = volume
        self.sound = sound
    }
}

/// Platform boundary for the volume of the Mac's own sound.
public protocol SoundVolumeDriving: Sendable {
    /// `nil` where nothing can be said about the sound or its volume cannot be set.
    func output(isMusicPaused: Bool) -> SoundOutput?
    /// A call can begin after the volume has already gone down.
    var isInCall: Bool { get }
    /// The default output and its volume can change while saving the note.
    func stillCurrent(_ output: SoundOutput) -> Bool
    /// A device can switch between speakers and a jack without changing its ID.
    func isSpeakerOutput(_ device: String) -> Bool
    func volume(of device: String) -> Double?
    /// The original level and the device floor in decibels, even on a
    /// device that is no longer the default.
    func levels(at position: Double, of device: String) -> (volume: Double, softest: Double)?
    /// Where the control of `device` stands at so many decibels.
    func volume(at decibels: Double, of device: String) -> Double?
    func setVolume(_ volume: Double, of device: String)
}

/// Used in unit tests, so that no test run turns the Mac's real sound down.
public struct NoOpSoundVolumeDriver: SoundVolumeDriving {
    public init() {}
    public func output(isMusicPaused: Bool) -> SoundOutput? { nil }
    public var isInCall: Bool { false }
    public func stillCurrent(_ output: SoundOutput) -> Bool { false }
    public func isSpeakerOutput(_ device: String) -> Bool { false }
    public func volume(of device: String) -> Double? { nil }
    public func levels(at position: Double, of device: String) -> (volume: Double, softest: Double)? { nil }
    public func volume(at decibels: Double, of device: String) -> Double? { nil }
    public func setVolume(_ volume: Double, of device: String) {}
}

/// Turns the Mac's own sound down while the person dictates, and gives it back.
///
/// What the loudspeakers play reaches the microphone. The play key pauses a
/// player, but no browser and no game. They all play through one volume.
///
/// Everything happens on a queue of its own. The dictation never waits for it.
public final class QuieterSoundController: @unchecked Sendable {
    private let driver: any SoundVolumeDriving
    /// Where the volume that was found is kept until the sound is back.
    private let note: URL?
    /// Two dictations close together keep the sound down in between.
    private let delay: DispatchTimeInterval
    private let queue = DispatchQueue(label: "is.waiwai.dictation.quieter-sound", qos: .userInitiated)

    // From here on everything belongs to `queue`.
    private var held: TurnedDownVolume?
    private var activeSpeaker: String?
    private var comingBack: DispatchWorkItem?
    private var callWatch: DispatchSourceTimer?
    private var samples: [DispatchWorkItem] = []

    public init(driver: any SoundVolumeDriving, note: URL?, delay: DispatchTimeInterval = .milliseconds(350)) {
        self.driver = driver
        self.note = note
        self.delay = delay
    }

    /// A run that ended in the middle of a dictation may have left the Mac quiet.
    public func appLaunched() {
        queue.async { [self] in
            guard held == nil, let note else { return }
            LocalFile.hardenPrivateFile(at: note)
            guard let data = try? LocalFile.read(note) else { return }
            guard let saved = try? JSONDecoder().decode(TurnedDownVolume.self, from: data),
                  !saved.device.isEmpty, saved.before > 0, saved.before <= 1 else { return }
            held = saved
            giveBack()
        }
    }

    public func dictationStarted(isMusicPaused: Bool) {
        queue.async { [self] in
            turnDown(isMusicPaused: isMusicPaused)
            guard held?.isHandSeen == false, comingBack == nil, callWatch == nil else { return }
            // Check only while we have lowered the speakers. Once a call starts,
            // leave the volume alone for the rest of the take.
            let watch = DispatchSource.makeTimerSource(queue: queue)
            watch.schedule(deadline: .now() + 1, repeating: 1)
            watch.setEventHandler { [weak self] in
                guard let self, self.comingBack == nil, self.driver.isInCall else { return }
                self.giveBack()
            }
            callWatch = watch
            watch.activate()
        }
    }

    /// Can be called more than once for a dictation. A pause is not its end:
    /// a volume moved by hand before it stays there when the person goes on.
    public func dictationEnded(isPause: Bool = false) {
        queue.async { [self] in
            if !isPause { activeSpeaker = nil }
            guard held != nil, comingBack == nil else { return }
            giveBackLater(after: delay)
        }
    }

    /// A retry may still have most of its delay left after sleep.
    func macWoke() {
        queue.async { [self] in
            if comingBack != nil { giveBack() }
        }
    }

    /// The process is about to end, so this one waits, but not for long.
    public func appQuits() {
        let done = DispatchSemaphore(value: 0)
        queue.async { [self] in
            activeSpeaker = nil
            giveBack(retry: false)
            done.signal()
        }
        _ = done.wait(timeout: .now() + .seconds(1))
    }

    /// Waits until everything asked so far has been done.
    func settleForTests() { queue.sync {} }

    private func turnDown(isMusicPaused: Bool) {
        comingBack?.cancel()
        comingBack = nil
        let output = driver.output(isMusicPaused: isMusicPaused)
        activeSpeaker = output?.sound.route == .speakers ? output?.device : nil
        // The last way back has arrived after all, so this is a new start.
        if let held, held.isReturning, output?.volume == held.before { giveBack() }
        // Never lower a hand adjustment again on the next key-down.
        if let held, let output, activeSpeaker == held.device {
            // The speakers may have been behind the jack at launch. This
            // press can be the first chance to recognize the lowered level.
            if var known = withTarget(held) {
                known.checkForHand(at: output.volume)
                self.held = known
            }
            // A call still needs a restore retry if the curve isn't ready.
            if self.held?.isHandSeen == true || output.sound.isInCall || !output.sound.isPlaying {
                giveBack()
            }
            return
        }
        giveBack()
        guard held == nil, let output,
              let quieter = target(for: output.sound, from: output.volume, on: output.device) else { return }
        let turned = TurnedDownVolume(device: output.device, before: output.volume, during: quieter)
        // Without a note there would be no way back after a crash.
        guard write(turned) else { return }
        guard driver.stillCurrent(output) else {
            if let note { try? FileManager.default.removeItem(at: note) }
            return
        }
        held = turned
        driver.setVolume(quieter, of: output.device)
        if let now = speakerVolume(of: output.device), now != turned.before {
            held?.deviceTook(now)
            // Neither the old level nor the request: this is the device's own step.
            if Float(now) != Float(quieter) { return }
        }
        for ms in [50, 150, 320] {
            let sample = DispatchWorkItem { [weak self] in
                guard let self, self.held?.isHandSeen == false,
                      let now = self.speakerVolume(of: turned.device) else { return }
                self.held?.deviceSettled(at: now)
                // Keep the hand in memory for a quick second take. A relaunch
                // must not restore the old level even if the drag ends at ours.
                if self.held?.isHandSeen == true {
                    self.stopWatchingForCalls()
                    if let note = self.note { try? FileManager.default.removeItem(at: note) }
                }
            }
            samples.append(sample)
            queue.asyncAfter(deadline: .now() + .milliseconds(ms), execute: sample)
        }
    }

    private func speakerVolume(of device: String) -> Double? {
        driver.isSpeakerOutput(device) ? driver.volume(of: device) : nil
    }

    /// Keep keyboard positions on keyboard steps, including on recovery.
    private func target(for sound: PlayingSound, from before: Double, on device: String) -> Double? {
        guard let decibels = QuieterSoundPolicy.volume(during: sound),
              let requested = driver.volume(at: decibels, of: device) else { return nil }
        let steps = before * 16
        let quieter = steps == steps.rounded() ? (requested * 16).rounded() / 16 : requested
        return quieter > 0 && quieter < before ? quieter : nil
    }

    private func giveBackLater(after wait: DispatchTimeInterval, attempt: Int = 0) {
        let work = DispatchWorkItem { [weak self] in self?.giveBack(attempt: attempt) }
        comingBack = work
        queue.asyncAfter(deadline: .now() + wait, execute: work)
    }

    private func stopWatchingForCalls() {
        callWatch?.cancel()
        callWatch = nil
    }

    /// The note stays until the volume is seen to be back. A device can refuse,
    /// or be gone just now, and then it is asked again.
    private func giveBack(attempt: Int = 0, retry: Bool = true) {
        stopWatchingForCalls()
        comingBack?.cancel()
        comingBack = nil
        guard let held else { return }
        guard putBack(held, attempt: attempt) else {
            if retry {
                let waits = [250, 1_000, 2_000, 5_000, 15_000, 30_000]
                let wait = waits[min(attempt, waits.count - 1)]
                giveBackLater(after: .milliseconds(wait), attempt: attempt + 1)
            }
            return
        }
        for sample in samples { sample.cancel() }
        samples.removeAll()
        // A call can return the volume in the middle of a take. Remember
        // a hand until the usual gap between takes, even after the call.
        if activeSpeaker != held.device || self.held?.isHandSeen != true { self.held = nil }
        if let note { try? LocalFile.removeWithLeftovers(at: note) }
    }

    private func withTarget(_ held: TurnedDownVolume) -> TurnedDownVolume? {
        if held.during != nil { return held }
        // The note means the speakers were playing and no call was detected.
        // Today's default output and processes say nothing about that take.
        guard driver.isSpeakerOutput(held.device),
              let levels = driver.levels(at: held.before, of: held.device) else { return nil }
        let sound = PlayingSound(route: .speakers, isPlaying: true, isInCall: false,
                                 volume: levels.volume, softest: levels.softest)
        guard let quieter = target(for: sound, from: held.before, on: held.device) else { return nil }
        return TurnedDownVolume(device: held.device, before: held.before, during: quieter)
    }

    /// Returns whether the volume is where it was found, or where the person
    /// has moved it since.
    private func putBack(_ held: TurnedDownVolume, attempt: Int) -> Bool {
        if held.isHandSeen { return true }
        guard var held = withTarget(held) else { return false }
        self.held = held
        // Read after any curve lookups so a hand adjustment during recovery wins.
        guard let now = speakerVolume(of: held.device) else { return false }
        held.checkForHand(at: now)
        self.held = held
        if held.isHandSeen { return true }
        // A short take can end before the write arrives. Check again off
        // the recording path before discarding an apparently unused note.
        if now == held.before { return held.isReturning || attempt >= 2 }
        self.held?.isReturning = true
        driver.setVolume(held.before, of: held.device)
        guard let after = speakerVolume(of: held.device) else { return false }
        return after != now && abs(after - held.before) < 0.005
    }

    private func write(_ turned: TurnedDownVolume) -> Bool {
        guard let note, let data = try? JSONEncoder().encode(turned) else { return false }
        do {
            try FileManager.default.createDirectory(
                at: note.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try LocalFile.writeOutOfBackup(data, to: note)
            return true
        } catch {
            return false
        }
    }
}

/// The volume of the default output, through Core Audio. It asks which
/// processes play and listen. No audio is touched and nothing needs a permission.
public struct SystemSoundVolumeDriver: SoundVolumeDriving {
    public init() {}

    public var isInCall: Bool {
        guard #available(macOS 14.2, *) else { return false }
        return PausableMedia.hasCallBegun(AudioInputDevices.audioProcesses())
    }

    /// Before macOS 14.2 nothing tells a call from music, so nothing is turned down.
    public func output(isMusicPaused: Bool) -> SoundOutput? {
        guard #available(macOS 14.2, *),
              let device = AudioInputDevices.defaultOutputDescriptor()?.id,
              let id = AudioInputDevices.outputID(forUID: device),
              let position = volume(of: device),
              let levels = levels(at: position, of: id)
        else { return nil }
        let processes = AudioInputDevices.audioProcesses()
        return SoundOutput(device: device, volume: position, sound: PlayingSound(
            route: route(of: id, device),
            isPlaying: !isMuted(id) && PausableMedia.isHeard(processes, isMusicPaused: isMusicPaused),
            isInCall: PausableMedia.isInCall(processes),
            volume: levels.volume,
            softest: levels.softest
        ))
    }

    public func stillCurrent(_ output: SoundOutput) -> Bool {
        AudioInputDevices.defaultOutputDescriptor()?.id == output.device
            && isSpeakerOutput(output.device) && volume(of: output.device) == output.volume
    }

    public func isSpeakerOutput(_ device: String) -> Bool {
        guard let id = AudioInputDevices.outputID(forUID: device) else { return false }
        return route(of: id, device) == .speakers
    }

    public func volume(of device: String) -> Double? {
        guard let id = AudioInputDevices.outputID(forUID: device) else { return nil }
        var address = Self.mainVolume
        var settable: DarwinBoolean = false
        guard AudioObjectHasProperty(id, &address),
              AudioObjectIsPropertySettable(id, &address, &settable) == noErr, settable.boolValue
        else { return nil }
        return read(Float32(0), address, of: id).map(Double.init)
    }

    public func levels(at position: Double, of device: String) -> (volume: Double, softest: Double)? {
        AudioInputDevices.outputID(forUID: device).flatMap { levels(at: position, of: $0) }
    }

    private func levels(at position: Double, of id: AudioDeviceID) -> (volume: Double, softest: Double)? {
        guard let range = decibelRange(of: id),
              let decibels = Self.decibels(at: position, softest: range.mMinimum, loudest: range.mMaximum, position: {
                  convert($0, kAudioDevicePropertyVolumeDecibelsToScalar, on: id)
              })
        else { return nil }
        return (decibels, range.mMinimum)
    }

    /// Core Audio can also turn a position into decibels, but the speakers of a
    /// Mac answer that with a straight line that their own level does not
    /// follow. The other way round they are right, so that way is searched.
    static func decibels(
        at place: Double, softest: Double, loudest: Double, position: (Double) -> Double?
    ) -> Double? {
        var (low, high) = (softest, loudest)
        for _ in 0..<14 {
            let middle = (low + high) / 2
            guard let reached = position(middle) else { return nil }
            if reached < place { low = middle } else { high = middle }
        }
        return (low + high) / 2
    }

    public func volume(at decibels: Double, of device: String) -> Double? {
        AudioInputDevices.outputID(forUID: device).flatMap {
            convert(decibels, kAudioDevicePropertyVolumeDecibelsToScalar, on: $0)
        }
    }

    public func setVolume(_ volume: Double, of device: String) {
        guard let id = AudioInputDevices.outputID(forUID: device), route(of: id, device) == .speakers else { return }
        var address = Self.mainVolume
        var value = Float32(min(max(volume, 0), 1))
        AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
    }

    /// The volume of the keyboard and the menu bar. It keeps the balance.
    private static var mainVolume: AudioObjectPropertyAddress {
        property(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
    }

    private static func property(
        _ selector: AudioObjectPropertySelector, _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: element)
    }

    /// Headphones in the Mac's own socket are built in too. The source tells
    /// them apart, or their name where a Mac has a device for each.
    private func route(of id: AudioDeviceID, _ device: String) -> MediaOutputRoute {
        let route = AudioInputDevices.outputMediaRoute(of: id)
        guard route == .speakers else { return route }
        let headphones: UInt32 = 0x6864_706E // 'hdpn', kIOAudioOutputPortSubTypeHeadphones
        let source = read(UInt32(0), Self.property(kAudioDevicePropertyDataSource), of: id)
        return source == headphones || device.localizedCaseInsensitiveContains("headphone") ? .wired : .speakers
    }

    private func isMuted(_ id: AudioDeviceID) -> Bool {
        read(UInt32(0), Self.property(kAudioDevicePropertyMute), of: id) == 1
    }

    private func decibelRange(of id: AudioDeviceID) -> AudioValueRange? {
        read(AudioValueRange(), Self.property(kAudioDevicePropertyVolumeRangeDecibels, channel(of: id)), of: id)
    }

    /// Core Audio takes the number in the place where it puts the answer.
    private func convert(_ number: Double, _ selector: AudioObjectPropertySelector, on id: AudioDeviceID) -> Double? {
        read(Float32(number), Self.property(selector, channel(of: id)), of: id).map(Double.init)
    }

    /// Some devices have one volume for all channels, others one for each.
    private func channel(of id: AudioDeviceID) -> AudioObjectPropertyElement {
        var address = Self.property(kAudioDevicePropertyVolumeScalar)
        return AudioObjectHasProperty(id, &address) ? kAudioObjectPropertyElementMain : 1
    }

    /// `nil` where the device does not have the property.
    private func read<Value>(
        _ start: Value, _ property: AudioObjectPropertyAddress, of id: AudioDeviceID
    ) -> Value? {
        var (value, property) = (start, property)
        var size = UInt32(MemoryLayout<Value>.size)
        guard AudioObjectHasProperty(id, &property) else { return nil }
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(id, &property, 0, nil, &size, $0)
        }
        return status == noErr ? value : nil
    }
}
