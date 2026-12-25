import DictationAudio
import DictationCore
import Foundation

/// Every setting there is, by the name it has on the page. The page draws them
/// from this list and the search looks through it, so what can be found is there.
enum Setting: String, CaseIterable, Identifiable {
    case key, microphone, whoIsHeard, voice
    #if DEBUG || LIPS_TRIAL
    case lips
    #endif
    case liveWords, wordsPlace, windowSize, handsFreeEnd
    case quieterSound, checksWordsTwice, pauseMusic, startingApp, spaceAfter, soundWhenNotLanded, sendIt
    case callOffer, knownVoices
    case recordKeys, screenKeys, momentKeys, pasteKeys, editKeys, clicker
    case keep, cover, spotlight, everything, permissions, devices
    case appearance, language, presence, login, aiApps, commandLine, speechModel, hebrew
    case updates, version, problemLog, report, howItWorks, credits

    var id: Self { self }

    var group: SettingsGroup {
        switch self {
        #if DEBUG || LIPS_TRIAL
        case .lips: .dictation
        #endif
        case .key, .microphone, .whoIsHeard, .voice, .liveWords, .wordsPlace, .windowSize, .handsFreeEnd,
             .quieterSound, .checksWordsTwice, .pauseMusic, .startingApp, .spaceAfter, .soundWhenNotLanded, .sendIt: .dictation
        case .callOffer, .knownVoices: .recordings
        case .recordKeys, .screenKeys, .momentKeys, .pasteKeys, .editKeys, .clicker: .shortcuts
        case .keep, .cover, .spotlight, .everything, .permissions, .devices: .privacy
        case .appearance, .language, .presence, .login, .aiApps, .commandLine, .speechModel, .hebrew,
             .updates, .version, .problemLog, .report, .howItWorks, .credits: .ramble
        }
    }

    var title: String {
        switch self {
        case .key: L10n.mac("Key to hold")
        case .microphone: L10n.tr("Microphone")
        case .whoIsHeard: L10n.mac("Ramble hears")
        case .voice: L10n.mac("My voice")
        #if DEBUG || LIPS_TRIAL
        case .lips: L10n.mac("My lips")
        #endif
        case .liveWords: L10n.mac("Show words while I talk")
        case .wordsPlace: L10n.mac("Where the words show")
        case .windowSize: L10n.mac("Size of the listening window")
        case .handsFreeEnd: L10n.mac("Finish when I stop talking")
        case .quieterSound: L10n.mac("Turn sound down while I talk")
        case .checksWordsTwice: L10n.mac("Better text in noise")
        case .pauseMusic: L10n.mac("Pause music while I talk")
        case .startingApp: L10n.mac("Write in the app I started in")
        case .spaceAfter: L10n.mac("Space after each dictation")
        case .soundWhenNotLanded: L10n.mac("Sound when words did not land")
        case .sendIt: L10n.mac("“Send it” presses Return")
        case .callOffer: L10n.mac("Offer to record when a call starts")
        case .knownVoices: L10n.mac("Voices Ramble knows")
        // Before macOS 14.2 a Mac cannot record what it plays.
        case .recordKeys:
            SystemAudioAvailability.isSupported ? L10n.mac("Record with this Mac’s sound") : L10n.tr("Record")
        case .screenKeys: L10n.mac("Record the screen")
        case .momentKeys: L10n.mac("Mark this moment")
        case .pasteKeys: L10n.mac("Paste the last dictation")
        case .editKeys: L10n.mac("Edit selected text by voice")
        case .clicker: L10n.mac("Mouse and clicker")
        case .keep: L10n.mac("Keep my dictations")
        case .cover: L10n.mac("Cover the text in this window")
        case .spotlight: L10n.mac("Find my words in Spotlight")
        case .everything: L10n.mac("Everything I have said")
        case .permissions: L10n.mac("Microphone, typing and Mac sound")
        case .devices: L10n.mac("My devices")
        case .appearance: L10n.mac("Appearance")
        case .language: L10n.mac("Language")
        case .presence: L10n.mac("Show Ramble in")
        case .login: L10n.mac("Start at login")
        case .aiApps: L10n.mac("Work with AI apps")
        case .commandLine: L10n.mac("Command line")
        case .speechModel: L10n.tr("Speech model")
        case .hebrew: L10n.tr("Hebrew")
        case .updates: L10n.mac("Look for updates")
        case .version: L10n.mac("Version")
        case .problemLog: L10n.mac("Keep a problem log on this Mac")
        case .report: L10n.mac("Something is wrong")
        case .howItWorks: L10n.tr("How Ramble works")
        case .credits: L10n.mac("Made with")
        }
    }

    /// Before macOS 14.2 nothing tells a call from music, so the sound is
    /// never turned down there, and its switch is not on the page.
    func isShown(showsSecondEars: Bool, hasAudioProcesses: Bool = SystemAudioAvailability.isSupported) -> Bool {
        switch self {
        case .checksWordsTwice: showsSecondEars
        case .quieterSound: hasAudioProcesses
        default: true
        }
    }

    /// Other names, including the words on a download button.
    private func otherNames(for shownEars: [SecondEar.Language]) -> [String] {
        switch self {
        case .whoIsHeard, .voice: [L10n.tr("Voice Lock")]
        case .checksWordsTwice:
            ["accurate"] + shownEars.map { SecondEarWords.title(for: [$0]) }
                + (shownEars.count > 1 ? [SecondEarWords.title(for: shownEars)] : [])
        case .keep, .everything: [L10n.tr("History")]
        case .permissions: [L10n.tr("Accessibility")]
        case .recordKeys: [L10n.tr("Record")]
        case .aiApps, .commandLine: [L10n.tr("Integrations")]
        default: []
        }
    }

    /// The settings that a search finds, in the order of the page.
    static func matching(
        _ query: String, shownEars: [SecondEar.Language] = SecondEar.Language.allCases,
        hasAudioProcesses: Bool = SystemAudioAvailability.isSupported
    ) -> [Setting] {
        let wanted = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { return [] }
        return allCases.filter { setting in
            guard setting.isShown(showsSecondEars: !shownEars.isEmpty, hasAudioProcesses: hasAudioProcesses) else { return false }
            return ([setting.title] + setting.otherNames(for: shownEars)).contains {
                $0.range(of: wanted, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
        }
    }
}
