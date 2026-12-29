import CoreAudio
import DictationCore
import Foundation
import Observation

/// The microphones of this Mac, for whoever shows them. The system is asked
/// when they are first shown and when something is plugged in or taken out, never
/// while a page is drawn: it can take longer than a page may wait.
@MainActor
@Observable
final class Microphones {
    private(set) var all: [AudioInputDevice] = []
    /// The one that hears now, also behind "System default".
    private(set) var name: String?
    /// The chosen one is not here, and what happens instead.
    private(set) var missing: String?
    #if arch(arm64) && RAMBLE_THREE_MIC_TRIAL
    private(set) var isBuiltIn = false
    #endif

    /// How far the one that hears now is turned up. `nil` where it has no control.
    private(set) var level: MicrophoneLevel?
    /// Too low for a whisper.
    private(set) var isLow = false

    @ObservationIgnored private var state: AppState?
    @ObservationIgnored private var watched: (device: String, stop: @Sendable () -> Void)?
    /// Where the control goes next, while it is being drawn.
    @ObservationIgnored private var wanted: Double?
    @ObservationIgnored private var isTurning = false
    @ObservationIgnored private var listener: AudioObjectPropertyListenerBlock?

    /// The output is among them because of the Bluetooth headset: Ramble keeps
    /// its sound good by hearing through another microphone.
    private static let watched = [
        kAudioHardwarePropertyDevices,
        kAudioHardwarePropertyDefaultInputDevice,
        kAudioHardwarePropertyDefaultOutputDevice,
    ]

    func start(for state: AppState) {
        self.state = state
        ask()
        guard listener == nil else { return }
        let changed: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            // Core Audio was told to call on the main queue.
            MainActor.assumeIsolated { self?.ask() }
        }
        for selector in Self.watched {
            var address = Self.address(selector)
            AudioObjectAddPropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, changed
            )
        }
        listener = changed
    }

    func stop() {
        state = nil
        watch(nil)
        guard let listener else { return }
        for selector in Self.watched {
            var address = Self.address(selector)
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, listener
            )
        }
        self.listener = nil
    }

    func ask() {
        guard let state else { return }
        let all = state.availableInputDevices
        let name = state.activeMicrophoneDisplayName
        let missing = state.inputDeviceNotice
        #if arch(arm64) && RAMBLE_THREE_MIC_TRIAL
        let builtIn = missing == nil && AudioInputDevices.recordingIsBuiltIn(state.preferredInputDeviceID)
        if builtIn != isBuiltIn { isBuiltIn = builtIn }
        #endif
        // Core Audio tells the same thing several times over.
        if all != self.all { self.all = all }
        if name != self.name { self.name = name }
        if missing != self.missing { self.missing = missing }
        askLevel()
    }

    // MARK: How far it is turned up

    /// A click on "Turn it up".
    func turnUp() {
        guard let state else { return }
        Task {
            await state.turnUpMicrophone()
            askLevel()
        }
    }

    /// The control is drawn to `position`. Core Audio may take its time for each step, so
    /// it only gets the last one.
    func turn(to position: Double) {
        guard let device = level?.device, let driver = state?.microphoneLevelDriver else { return }
        level?.position = position
        wanted = position
        guard !isTurning else { return }
        isTurning = true
        Task {
            while let next = wanted {
                wanted = nil
                await Task.detached(priority: .userInitiated) { driver.set(next, of: device) }.value
            }
            isTurning = false
            askLevel()
        }
    }

    private func askLevel() {
        Task { [weak self] in
            guard let state = self?.state else { return }
            let level = await state.microphoneLevel()
            guard let self, self.state != nil, !isTurning else { return }
            let isLow = level.map(state.isLow) ?? false
            if level != self.level { self.level = level }
            if isLow != self.isLow { self.isLow = isLow }
            watch(level?.device)
        }
    }

    /// The Mac's settings and a call can move the control, too.
    private func watch(_ device: String?) {
        guard device != watched?.device else { return }
        watched?.stop()
        watched = nil
        guard let device, let driver = state?.microphoneLevelDriver else { return }
        watched = (device, driver.watch(device) { [weak self] in
            Task { @MainActor in self?.askLevel() }
        })
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }
}
