import DictationCore
import Foundation

/// How far the microphone is turned up. A whisper is lost in one that stands low, and
/// nobody looks for that. Ramble says it, and moves it only by a click: it belongs to
/// the whole Mac.
extension AppState {
    /// Reads it, never on the main thread. `nil` where the microphone has no control.
    func microphoneLevel() async -> MicrophoneLevel? {
        let (driver, id) = (microphoneLevelDriver, preferredInputDeviceID)
        return await Task.detached(priority: .userInitiated) { driver.level(of: id) }.value
    }

    func isLow(_ level: MicrophoneLevel) -> Bool {
        level.isLow(lesson: lessonLevel(on: level.device))
    }

    /// How far this very microphone was turned up when the voice was learned, in dB.
    private func lessonLevel(on device: String) -> Double? {
        let key = VoiceLockProfileStore.deviceKey(for: device)
        guard let sample = voiceLockProfiles[key], sample.enrolledDeviceUID == key else { return nil }
        return sample.mark(in: .anchorClean)?.inputDecibels
    }

    /// Up to where it stood in the voice lesson, so that Ramble knows again how loud the
    /// person usually is. One that can't be moved from here is moved in the Mac's settings.
    func turnUpMicrophone() async {
        guard let level = await microphoneLevel(), level.canBeSet else { return openSoundInputSettings() }
        let (driver, id, lesson) = (microphoneLevelDriver, preferredInputDeviceID, lessonLevel(on: level.device))
        let isRefused = await Task.detached(priority: .userInitiated) {
            let known = lesson.flatMap { driver.position(at: $0, of: level.device) }
            let wanted = level.turnedUp(lesson: known)
            // Somebody was faster.
            guard wanted > level.position else { return false }
            driver.set(wanted, of: level.device)
            return (driver.level(of: id)?.position ?? 0) <= level.position
        }.value
        if isRefused { openSoundInputSettings() }
    }

    func noteTakeLevel() {
        takeLevel = nil
        Task { [weak self] in
            let level = await self?.microphoneLevel()
            self?.takeLevel = level
        }
    }

    /// Nobody was heard, and the microphone stood low, or only the lips moved: that is what
    /// the person can change.
    func explainSilence(_ usual: DictationNotice?, _ unheard: Unheard) -> DictationNotice? {
        // Without History the first message also says how long the sound stays.
        let saysMore = historyRetention == .never ? usual?.message : nil
        guard let takeLevel, isLow(takeLevel), unheard != .deadSilent || takeLevel.position <= 0 else {
            guard unheard == .onlyLips else { return nil }
            return DictationNotice(
                kind: usual?.kind ?? .info,
                message: [saysMore, ReadsMyLipsCopy.louder(isSoundless: isTrying(.onlyLips))].compactMap(\.self).joined(separator: " "),
                wordsDidNotLand: true
            )
        }
        return DictationNotice(
            kind: usual?.kind ?? .info,
            message: saysMore.map { $0 + " " + takeLevel.advice }
                ?? L10n.mac("Too quiet to hear. Your microphone is at %@.", takeLevel.share),
            wordsDidNotLand: true,
            reason: usual?.reason,
            offersLouderMicrophone: true
        )
    }
}

extension MicrophoneLevel {
    /// "25%" in the language of the app.
    var share: String { Self.share(position) }

    static func share(_ position: Double) -> String {
        position.formatted(.percent.precision(.fractionLength(0)).locale(L10n.shared.language.locale))
    }

    var advice: String { L10n.mac("Your microphone is at %@. Turn it up, or come closer.", share) }

    static var turnUpTitle: String { L10n.mac("Turn it up") }
}

extension DictationNotice {
    var hasButton: Bool { readAgainSession != nil || offersLouderMicrophone }

    var buttonTitle: String? {
        if readAgainSession != nil { return L10n.mac("Transcribe again") }
        return offersLouderMicrophone ? MicrophoneLevel.turnUpTitle : nil
    }
}
