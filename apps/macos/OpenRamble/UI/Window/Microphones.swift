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

    @ObservationIgnored private var state: AppState?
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
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }
}
