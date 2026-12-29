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

    /// Up to where a whisper is heard, and says in a word what it did. One that can't be moved
    /// from here is moved in the Mac's settings.
    func turnUpMicrophone() async {
        louderMicrophone = nil
        guard let level = await microphoneLevel(), level.canBeSet else { return openSoundInputSettings() }
        let (driver, id, lesson) = (microphoneLevelDriver, preferredInputDeviceID, lessonLevel(on: level.device))
        let now = await Task.detached(priority: .userInitiated) { () -> MicrophoneLevel? in
            let known = lesson.flatMap { driver.position(at: $0, of: level.device) }
            let wanted = level.turnedUp(lesson: known)
            // Somebody was faster.
            guard wanted > level.position else { return level }
            driver.set(wanted, of: level.device)
            return driver.level(of: id).flatMap { $0.position > level.position ? $0 : nil }
        }.value
        guard let now else { return openSoundInputSettings() }
        noticeActionPresenter?.endLouderOffer()
        louderMicrophone = L10n.mac("Your microphone is now at %@. Try again.", now.share)
    }

    func noteTakeLevel() {
        takeLevel = nil
        louderMicrophone = nil
        Task { [weak self] in
            let level = await self?.microphoneLevel()
            self?.takeLevel = level
        }
    }

    /// Whether the microphone is why nobody was heard: its control stood low, and nothing in the
    /// take was loud. Anything else has its own reason, which a low control may not hide.
    private func isToBlame(_ level: MicrophoneLevel, for unheard: Unheard) -> Bool {
        switch unheard {
        case .deadSilent: level.position <= 0
        case .tooQuiet: isLow(level) || level.hasRoom
        case .onlyLips, .tooFewPictures: isLow(level)
        case .refused, .other: false
        }
    }

    /// What the person can change where nobody was heard: a microphone that stood low, or only
    /// the lips moved.
    func explainSilence(_ usual: DictationNotice?, _ unheard: Unheard) -> DictationNotice? {
        // Without History the first message also says how long the sound stays.
        let saysMore = historyRetention == .never ? usual?.message : nil
        guard let takeLevel, isToBlame(takeLevel, for: unheard) else {
            guard unheard == .onlyLips || unheard == .tooFewPictures else { return nil }
            let why = unheard == .onlyLips ? ReadsMyLipsCopy.clearer() : ReadsMyLipsCopy.tooFewPictures()
            return DictationNotice(
                kind: usual?.kind ?? .info,
                message: [saysMore, why].compactMap(\.self).joined(separator: " "),
                wordsDidNotLand: true
            )
        }
        return DictationNotice(
            kind: usual?.kind ?? .info,
            message: saysMore.map { $0 + " " + takeLevel.advice }
                ?? L10n.mac("Too quiet to hear. Your microphone is at %@. Turn it up and try again.", takeLevel.share),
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
