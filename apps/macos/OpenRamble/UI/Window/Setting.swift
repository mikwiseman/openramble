import DictationAudio
import DictationCore
import Foundation

/// Every setting there is, by the name it has on the page, in the order of the page. The
/// pages draw them from this list and the search looks through it, so what can be found is there.
enum Setting: String, CaseIterable, Identifiable, Sendable {
    case key, microphone, whoIsHeard, readsMyLips, voice, language, login
    case callOffer, knownVoices, videoQuality
    case recordKeys, screenKeys, momentKeys, pasteKeys, editKeys, clicker
    case keep, cover, spotlight, everything, permissions, devices
    case handsFreeEnd, sendIt, whisperNote, spaceAfter, quieterSound, pauseMusic, soundWhenNotLanded, learnMyLips
    case appearance, presence, liveWords, wordsPlace, windowSize
    case speechModel, hebrew
    case aiApps, commandLine
    case version, updates, tryEarly, howItWorks, report, problemLog, credits

    var id: Self { self }

    /// The block that its row stands in.
    var part: SettingsPart {
        switch self {
        case .key, .microphone, .whoIsHeard, .readsMyLips, .voice, .language, .login: .first
        case .callOffer, .knownVoices, .videoQuality: .recordings
        case .recordKeys, .screenKeys, .momentKeys, .pasteKeys, .editKeys: .keys
        case .clicker: .clicker
        case .keep, .cover, .spotlight, .everything: .saved
        case .permissions, .devices: .access
        case .handsFreeEnd, .sendIt, .whisperNote, .spaceAfter, .quieterSound, .pauseMusic, .soundWhenNotLanded,
             .learnMyLips: .talking
        case .appearance, .presence, .liveWords, .wordsPlace, .windowSize: .looks
        case .speechModel, .hebrew: .languages
        case .aiApps, .commandLine: .apps
        case .howItWorks, .updates, .tryEarly, .version, .report, .problemLog, .credits: .about
        }
    }

    /// The page that has it. `.dictation` is the first page.
    var group: SettingsGroup { part.group }

    /// Stable key into `DictationCore`'s per-language search tables.
    var searchKey: SettingsSearchKey {
        switch self {
        case .key: .key
        case .microphone: .microphone
        case .whoIsHeard: .whoIsHeard
        case .voice: .voice
        case .readsMyLips: .readsMyLips
        case .learnMyLips: .learnMyLips
        case .liveWords: .liveWords
        case .wordsPlace: .wordsPlace
        case .windowSize: .windowSize
        case .handsFreeEnd: .handsFreeEnd
        case .quieterSound: .quieterSound
        case .pauseMusic: .pauseMusic
        case .spaceAfter: .spaceAfter
        case .soundWhenNotLanded: .soundWhenNotLanded
        case .sendIt: .sendIt
        case .whisperNote: .whisperNote
        case .callOffer: .callOffer
        case .knownVoices: .knownVoices
        case .videoQuality: .videoQuality
        case .recordKeys: .recordKeys
        case .screenKeys: .screenKeys
        case .momentKeys: .momentKeys
        case .pasteKeys: .pasteKeys
        case .editKeys: .editKeys
        case .clicker: .clicker
        case .keep: .keep
        case .cover: .cover
        case .spotlight: .spotlight
        case .everything: .everything
        case .permissions: .permissions
        case .devices: .devices
        case .appearance: .appearance
        case .language: .language
        case .presence: .presence
        case .login: .login
        case .aiApps: .aiApps
        case .commandLine: .commandLine
        case .speechModel: .speechModel
        case .hebrew: .hebrew
        case .updates: .updates
        case .tryEarly: .tryEarly
        case .version: .version
        case .problemLog: .problemLog
        case .report: .report
        case .howItWorks: .howItWorks
        case .credits: .credits
        }
    }

    var title: String { title(language: nil) }

    func title(language: AppLanguage?) -> String {
        switch self {
        case .key: L10n.mac("Dictation key", language: language)
        case .microphone: L10n.tr("Microphone", language: language)
        // The same name as on Home.
        case .whoIsHeard: HearsChoice.onlyMe.title(language: language)
        case .voice: L10n.mac("My voice", language: language)
        case .readsMyLips: ReadsMyLipsCopy.title(language: language)
        case .learnMyLips: LearnMyLipsCopy.title(language: language)
        case .liveWords: L10n.mac("Show words while I talk", language: language)
        case .wordsPlace: L10n.mac("Where the dictation window appears", language: language)
        case .windowSize: L10n.mac("Size of the dictation window", language: language)
        case .handsFreeEnd: L10n.mac("Finish when I stop talking", language: language)
        case .quieterSound: L10n.mac("Turn sound down while I talk", language: language)
        case .pauseMusic: L10n.mac("Pause music while I talk", language: language)
        case .spaceAfter: L10n.mac("Add a space after each dictation", language: language)
        case .soundWhenNotLanded: L10n.mac("Play a sound if the text wasn’t pasted", language: language)
        case .sendIt: L10n.mac("Say “send it” to press Return", language: language)
        case .whisperNote: L10n.mac("Mark whispers in AI apps", language: language)
        case .callOffer: L10n.mac("Ask to record when a call starts", language: language)
        case .knownVoices: L10n.mac("People I named in recordings", language: language)
        case .videoQuality: L10n.mac("Video quality", language: language)
        // Before macOS 14.2 a Mac cannot record what it plays.
        case .recordKeys:
            SystemAudioAvailability.isSupported
                ? L10n.mac("Record me and this Mac’s sound", language: language)
                : L10n.tr("Record", language: language)
        case .screenKeys: L10n.mac("Record the screen", language: language)
        case .momentKeys: L10n.mac("Bookmark this moment", language: language)
        case .pasteKeys: L10n.mac("Paste the last dictation", language: language)
        case .editKeys: L10n.mac("Edit selected text by voice", language: language)
        case .clicker: L10n.mac("Dictate with the mouse or a remote", language: language)
        case .keep: L10n.mac("Keep my dictations", language: language)
        case .cover: L10n.mac("Hide the text", language: language)
        case .spotlight: L10n.mac("Find my words in Spotlight", language: language)
        case .everything: L10n.mac("My dictations on this Mac", language: language)
        case .permissions: L10n.mac("Permissions", language: language)
        case .devices: L10n.mac("My devices", language: language)
        case .appearance: L10n.mac("Appearance", language: language)
        case .language: L10n.mac("Language", language: language)
        case .presence: L10n.mac("Show Ramble in", language: language)
        case .login: L10n.mac("Start at login", language: language)
        case .aiApps: L10n.mac("Let AI apps use my dictations", language: language)
        case .commandLine: L10n.mac("Terminal command", language: language)
        case .speechModel: L10n.tr("Speech model", language: language)
        case .hebrew: L10n.tr("Hebrew", language: language)
        case .updates: L10n.mac("Look for updates", language: language)
        case .tryEarly: L10n.mac("Try new things early", language: language)
        case .version: L10n.mac("Version", language: language)
        case .problemLog: L10n.mac("Keep notes about problems", language: language)
        case .report: L10n.mac("Report a problem", language: language)
        case .howItWorks: L10n.tr("How Ramble works", language: language)
        case .credits: L10n.mac("Made with", language: language)
        }
    }

    /// Before macOS 14.2 nothing tells a call from music, so the sound is
    /// never turned down there, and its switch is not on the page.
    func isShown(
        showsReadsMyLips: Bool = true,
        showsLearnMyLips: Bool = true,
        showsForgetLips: Bool = false,
        hasAudioProcesses: Bool = SystemAudioAvailability.isSupported,
        ownFolder: String? = AppPaths.ownFolder
    ) -> Bool {
        switch self {
        // The command, the plugin and the publishing belong to the installed Ramble.
        // A private copy beside it would take them over (`scripts/private-copy.py`).
        case .aiApps, .commandLine: ownFolder == nil
        case .learnMyLips: (showsReadsMyLips && showsLearnMyLips) || showsForgetLips
        case .quieterSound: hasAudioProcesses
        default: true
        }
    }

    /// Every choice in this setting's menu, read from the same types that build
    /// the menu so a new choice becomes searchable on its own.
    func choices(language: AppLanguage? = nil) -> [String] {
        switch self {
        case .key:
            DictationHotkey.allCases.flatMap { [$0.title(language: language), $0.shortTitle(language: language)] }
        case .microphone:
            MicrophoneChoice.menuTitles(language: language) + [MicrophoneLevelSlider.title(language: language)]
        case .voice:
            VoiceMenuChoice.allCases.map { $0.title(language: language) }
        case .wordsPlace:
            DictationOverlayPlacement.allCases.map { $0.title(language: language) }
        case .windowSize:
            DictationOverlaySize.allCases.map { $0.title(language: language) }
        case .videoQuality:
            ScreenVideoQuality.allCases.map { $0.title(language: language) }
        case .sendIt:
            SendItWords.menuTitles(language: language)
        case .whisperNote:
            WhisperNotePolicy.apps.map(\.displayName)
        case .clicker:
            ClickerChoice.allCases.map { $0.title(language: language) }
        case .keep:
            HistoryRetention.allCases.map { $0.title(language: language) }
        case .everything:
            EverythingChoice.allCases.map { $0.title(language: language) }
        case .devices:
            DevicesChoice.allCases.map { $0.title(language: language) }
        case .appearance:
            RambleAppearance.allCases.map { $0.macTitle(language: language) }
        case .language:
            AppLanguage.allCases.map(\.title)
        case .presence:
            AppPresence.allCases.map { $0.title(language: language) }
        case .aiApps:
            AIAppsChoice.allCases.map { $0.title(language: language) }
        case .commandLine:
            CommandLineChoice.allCases.map { $0.title(language: language) }
        case .credits:
            CreditsChoice.allCases.map { $0.title(language: language) }
        default:
            []
        }
    }

    /// What it was called before the one window, what macOS calls it, or the
    /// name of a sub-row.
    private func oldNames(language: AppLanguage?) -> [String] {
        switch self {
        case .key, .handsFreeEnd: [L10n.mac("Hands-free", language: language)]
        case .whoIsHeard:
            [
                L10n.tr("Voice Lock", language: language),
                L10n.mac("Who Ramble listens to", language: language),
                HearsChoice.everyone.title(language: language),
                HearsChoice.teachTitle(language: language),
            ]
        case .voice:
            [
                L10n.tr("Voice Lock", language: language),
                L10n.mac("Ramble knows it", language: language),
                L10n.mac("Read the lines again…", language: language),
            ]
        case .keep: [L10n.tr("History", language: language)]
        case .everything: [L10n.tr("History", language: language), L10n.mac("Export or delete", language: language)]
        case .permissions: [L10n.tr("Accessibility", language: language)]
        case .recordKeys: [L10n.tr("Record", language: language)]
        case .aiApps, .commandLine: [L10n.tr("Integrations", language: language)]
        case .credits: [L10n.mac("Credits", language: language)]
        case .speechModel:
            [
                L10n.mac("Extra downloads", language: language),
                L10n.mac("Learn from my dictations", language: language),
                L10n.mac("More accurate Russian", language: language),
                L10n.mac("More accurate English", language: language),
            ]
        default: []
        }
    }

    /// The short line shown under the setting on the Settings page.
    private func searchHints(language: AppLanguage?, atRest: Set<String>) -> [String] {
        switch self {
        case .whoIsHeard:
            [L10n.mac("In a café", language: language)]
        case .voice:
            [L10n.mac("Whisper", language: language)]
        case .readsMyLips:
            [ReadsMyLipsCopy.privacyNote(language: language)]
        case .learnMyLips:
            [L10n.mac("Personalize on this Mac", language: language), LearnMyLipsCopy.whatIsKept(language: language)]
        case .liveWords:
            [L10n.mac("Point at the dictation window to see them.", language: language)]
        case .windowSize:
            [L10n.mac("It gets bigger when you point at it, or when you need to do something.", language: language)]
        case .handsFreeEnd:
            [L10n.mac("Only when you don’t hold the key", language: language)]
        case .quieterSound:
            [L10n.mac("Only on the Mac’s own speakers, and not during calls", language: language)]
        case .pauseMusic:
            [L10n.mac("Music in a browser keeps playing.", language: language)]
        case .whisperNote:
            [L10n.mac("Adds a line under the text with the words you whispered.", language: language)]
        case .callOffer:
            [L10n.mac("Nothing is recorded until you press Record.", language: language)]
        case .videoQuality:
            [L10n.mac("Estimated sizes for new screen recordings at 1080p.", language: language)]
        case .knownVoices:
            [
                L10n.mac("Name a person in a recording, and Ramble can remember their voice.", language: language),
                L10n.mac("Kept only on this Mac", language: language),
            ]
        case .clicker:
            [
                L10n.tr("Hold Back or Forward to dictate. While this is on, they no longer go back and forward.", language: language),
                L10n.mac("Press Page Up on the remote to start dictating. Press it again to finish.", language: language),
                L10n.mac("Hands-free", language: language),
            ]
        case .cover:
            [L10n.mac("For when others can see your screen", language: language)]
        case .spotlight:
            [L10n.mac("Only on this Mac", language: language)]
        case .permissions:
            [L10n.mac("You can dictate. macOS asks once more when you first record.", language: language)]
        case .devices:
            [L10n.mac("Share your dictionary and word count between your devices, without the internet.", language: language)]
        case .aiApps:
            ["Claude, Codex, Antigravity"]
        case .speechModel:
            [L10n.mac("25 languages", language: language), L10n.mac("Personalize on this Mac", language: language)]
        case .updates:
            [L10n.mac("You choose when to install.", language: language)]
        case .tryEarly:
            // What has no row there is no answer: a whisper is explained at "Only me".
            [EarlyAccess().hint(rows: [], language: language)]
                + EarlyAccess(atRest: atRest).rows().map { $0.title(language) }
        case .problemLog:
            [L10n.mac("Only on this Mac, and never your words", language: language)]
        case .report:
            [L10n.mac("The report has none of your words. Nobody gets it until you send it.", language: language)]
        default:
            []
        }
    }

    /// Mac-only existing glossary phrases that enrich search for the 24 languages
    /// whose extra words come strictly from existing translations.
    private func localizedMacExtraWords(language: AppLanguage) -> [String] {
        guard language != .english, language != .russian else { return [] }
        switch self {
        case .whoIsHeard, .voice:
            return [
                HearsChoice.onlyMe.title(language: language),
                L10n.mac("only you", language: language),
                L10n.mac("everyone", language: language),
                L10n.mac("Optional. Leaves out most of what others say.", language: language),
                L10n.mac("Test it in café noise", language: language),
                L10n.mac("Ramble knows your voice. In a café, with a stranger talking beside you, it writes this:", language: language),
                L10n.mac("Finding out who said what", language: language),
                L10n.mac("Delete my voice", language: language),
            ]
        case .cover:
            return [
                L10n.mac("Hide the text", language: language),
                L10n.mac("Your text is hidden.", language: language),
            ]
        case .sendIt:
            return [L10n.mac("Presses Return, in the apps you choose", language: language)]
        case .report:
            return [L10n.mac("Save a report", language: language)]
        case .howItWorks:
            return [L10n.mac("Show me around", language: language)]
        default:
            return []
        }
    }

    /// Builds the searchable record for this setting in the requested (or active) language.
    func searchEntry(
        language: AppLanguage? = nil, atRest: Set<String> = Experiment.atRest
    ) -> SettingsFinder.Entry<Setting> {
        let selected = language ?? L10n.shared.language
        let extra = SettingsSearchWords.extraWords(for: searchKey, language: selected)
            + localizedMacExtraWords(language: selected)
        return SettingsFinder.Entry(
            id: self,
            title: title(language: selected),
            choices: choices(language: selected),
            oldNames: oldNames(language: selected),
            hints: searchHints(language: selected, atRest: atRest),
            keywords: extra
        )
    }

    /// The settings that a search finds, best fit first (ties keep page order).
    static func matching(
        _ query: String,
        showsReadsMyLips: Bool = true,
        showsLearnMyLips: Bool = true,
        showsForgetLips: Bool = false,
        hasAudioProcesses: Bool = SystemAudioAvailability.isSupported,
        atRest: Set<String> = Experiment.atRest,
        language: AppLanguage? = nil
    ) -> [Setting] {
        let entries = allCases.compactMap { setting -> SettingsFinder.Entry<Setting>? in
            guard setting.isShown(
                showsReadsMyLips: showsReadsMyLips,
                showsLearnMyLips: showsLearnMyLips,
                showsForgetLips: showsForgetLips,
                hasAudioProcesses: hasAudioProcesses
            ) else { return nil }
            return setting.searchEntry(language: language, atRest: atRest)
        }
        return SettingsFinder.matching(query, in: entries)
    }
}
