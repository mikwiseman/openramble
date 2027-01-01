import DictationCore
import Foundation
import Observation

/// Ramble's two switches: whose words are written, and whether the camera helps. They stand
/// on Home, in the menu bar and in the listening window, and a person can say them. Every
/// place asks here, so that name, state and what comes first are the same everywhere.
/// Whispering has none, because it is what the key does anyway.
extension MainSwitch {
    init(_ spoken: SpokenSwitch) {
        switch spoken {
        case .onlyMe, .everyone: self = .onlyMe
        case .readLips, .lipsOff: self = .lips
        }
    }

    func title(language: AppLanguage? = nil) -> String {
        switch self {
        case .onlyMe: HearsChoice.onlyMe.title(language: language)
        case .lips: ReadsMyLipsCopy.title(language: language)
        }
    }

    /// What to say to Ramble to turn it on or off.
    func saying(turnsOn: Bool, language: AppLanguage? = nil) -> String {
        switch (self, turnsOn) {
        case (.onlyMe, true): L10n.mac("Ramble, only me", language: language)
        case (.onlyMe, false): L10n.mac("Ramble, everyone", language: language)
        case (.lips, true): L10n.mac("Ramble, read my lips", language: language)
        case (.lips, false): L10n.mac("Ramble, lips off", language: language)
        }
    }

    /// The same as a line of its own, for whoever turned it with the mouse.
    func alsoSay(turnsOn: Bool, language: AppLanguage? = nil) -> String {
        L10n.mac("You can also say “%@”.", saying(turnsOn: turnsOn, language: language), language: language)
    }

    /// The way back, for whoever has just turned it on.
    func howToTurnOff(language: AppLanguage? = nil) -> String {
        L10n.mac("To turn it off, say “%@”.", saying(turnsOn: false, language: language), language: language)
    }

    /// Said, but maybe by somebody else: nothing has turned, and this is the way that always works.
    func wasThatYou(language: AppLanguage? = nil) -> String {
        L10n.mac("Ramble isn’t sure that was you. Click “%@” in Ramble instead.", title(language: language), language: language)
    }

    /// Every sentence that the app proposes in `language`, without Ramble's name.
    static func sayings(language: AppLanguage? = nil) -> [SpokenSwitch: [String]] {
        var all: [SpokenSwitch: [String]] = [:]
        for spoken in SpokenSwitch.allCases {
            let sentence = MainSwitch(spoken).saying(turnsOn: spoken.isOn, language: language)
            let words = sentence.split(separator: " ").dropFirst()
            all[spoken] = [words.joined(separator: " ")]
        }
        return all
    }
}

extension SwitchMark {
    func explanation(language: AppLanguage? = nil) -> String {
        switch line {
        case .purpose:
            return one == .onlyMe
                ? L10n.mac("Leaves out most of what others say.", language: language)
                : L10n.mac("Uses the camera to understand your whisper in English.", language: language)
        case .addVoice: return L10n.mac("First add your voice.", language: language)
        case .again: return L10n.mac("Add your voice again.", language: language)
        case .after: return L10n.mac("Opens when you finish.", language: language)
        case .next: return L10n.mac("Starts with your next dictation.", language: language)
        case .together: return L10n.mac("Turns on together with “%@”.", MainSwitch.onlyMe.title(language: language), language: language)
        case .camera: return L10n.mac("Needs the camera.", language: language)
        case .blocked: return L10n.mac("macOS blocks the camera.", language: language)
        case .noCamera: return L10n.tr("Camera is unavailable", language: language)
        case .missedCamera: return L10n.mac("The camera wasn’t ready. Try again.", language: language)
        case .late: return L10n.mac("Last whisper without lip reading.", language: language)
        case .unavailable: return L10n.tr("Unavailable on this Mac", language: language)
        case .checking: return L10n.tr("Verifying download", language: language)
        case let .download(bytes): return LipsQuestion.size(bytes, language: language)
        case let .downloading(percent):
            let share = (Double(percent) / 100).formatted(.percent.precision(.fractionLength(0)).locale((language ?? L10n.shared.language).locale))
            return L10n.mac("Downloading, %@", share, language: language)
        }
    }
}

enum SwitchVisit {
    case window(WindowRequest, MainSwitch)
    case cameraSettings

    var one: MainSwitch {
        switch self {
        case let .window(_, one): one
        case .cameraSettings: .lips
        }
    }
}

extension AppState {
    /// Whether this Mac can have it at all.
    func has(_ one: MainSwitch) -> Bool {
        if let switchesInTheWindow { return switchesInTheWindow.contains(one) }
        return supports(one)
    }

    private func supports(_ one: MainSwitch) -> Bool {
        switch one {
        case .onlyMe: isDiarizationModelAvailable || voiceLockEnabled
        case .lips: showsReadsMyLipsSetting || lipReadingBuildEnabled && lipsAreReadyForTests == true
        }
    }

    func isOn(_ one: MainSwitch) -> Bool {
        switch one {
        case .onlyMe: isVoiceLockActive
        case .lips: readsMyLips && !lipsRest
        }
    }

    /// Whoever taught their voice and turned "Only me" off wants to write everyone. Meanwhile the lips are off
    /// and the camera stays shut, and they come back with "Only me". A voice that is kept and can't be read was
    /// taught, too, and keeps the lips resting whenever Voice Lock is inactive.
    var lipsRest: Bool { !isVoiceLockActive && (knowsVoice || hasUnreadableVoiceProfile) }

    /// The lips' camera opens for two things only: a dictation of whoever writes for one person, with a voice that
    /// Ramble knows or without one, and a line that is read into the page of the lesson (`lipReadingSource`).
    var lipsMaySee: Bool { lipsMaySeeForTests ?? !lipsRest }

    /// Home and Settings can open a page in place. During a take it must wait, just as
    /// when the same request comes from the menu or the small window.
    func turn(_ one: MainSwitch, on: Bool) -> WindowRequest? {
        deferWhileSpeaking(change(one, on: on), for: one)
    }

    private enum Source { case card, away, spoken }

    private func change(_ one: MainSwitch, on: Bool, from source: Source = .card) -> WindowRequest? {
        var facts = switchFacts
        // Asking aloud for the same thing twice still means yes.
        if source == .spoken { facts.waiting = nil }
        let click = facts.mark(one).click
        if placeOnceSilent?.one == one { placeOnceSilent = nil }
        guard on else {
            if one == .onlyMe { _ = writeOnlyMe(false) } else { turnOffLips() }
            return nil
        }
        switch click {
        case .cancel:
            if one == .lips && lipsCameraWaits { turnOffLips() }
            switchesMayDiffer()
            return nil
        case .teach: return .page(.teachVoice)
        case .download: return .askAboutLips
        case .none: return nil
        case .allow, .help, .off, .on:
            if one == .onlyMe { return turnOnOnlyMe() }
            if let first = turnOnLips() { return first }
            // Home and Settings already have the button that helps.
            return source != .card && lacksLipsCamera ? .page(.home) : nil
        }
    }

    func confirmLipDownload() -> WindowRequest? {
        deferWhileSpeaking(turnOnLips(), for: .lips)
    }

    private func deferWhileSpeaking(_ place: WindowRequest?, for one: MainSwitch) -> WindowRequest? {
        guard let place, dictationState != .idle else { return place }
        go(onceSilent: place, for: one)
        return nil
    }

    /// In the small window, where it has nothing else to say.
    func tell(_ mark: SwitchMark, hint: String? = nil) {
        guard dictationState == .idle, waitingWords == nil else { return }
        waitingPresenter?.showOutcome(.switched(mark, hint: hint))
    }

    // MARK: Said

    /// What to do about a dictation that was meant for Ramble itself, or nil for every other
    /// one. It only looks: nothing has turned before `carryOut`.
    func whatWasAsked(in text: String, of session: DictationSessionID) -> ForRamble? {
        guard let spoken = SpokenSwitch.asked(in: text, sayings: MainSwitch.sayings()), has(MainSwitch(spoken)) else { return nil }
        let one = MainSwitch(spoken), wasOnlyMe = isOn(.onlyMe), way = Way()
        return ForRamble(
            what: spoken,
            isByThePerson: { [weak self] samples in
                guard let self else { return false }
                // With "Only me" the lips that rest come back, and with them the camera.
                if spoken.onlyProtects, !(spoken == .onlyMe && lipsRest && readsMyLips) { return true }
                return await isSurelyThePerson(in: samples)
            },
            carryOut: { [weak self] in
                guard let self else { return false }
                // Lips that only rest are turned off for good when somebody says so. And whoever asks for what
                // is on already misses something: a file, or the camera that macOS keeps shut.
                if !isOn(one) || !spoken.isOn || !turnsAtOnce(one) { way.first = change(one, on: spoken.isOn, from: .spoken) }
                return way.first == nil
            },
            whenOver: { [weak self] in
                guard let self else { return }
                // It ends here for the draft that a crash would bring back, too.
                finishRambleSessionTracking(sessionID: session.rawValue)
                if let first = way.first { return go(onceSilent: first, for: one) }
                tell(SwitchMark(one: one, isOn: spoken.isOn), hint: alsoOnlyMe(one, wasOn: wasOnlyMe))
            },
            whenNotSure: { [weak self] in
                guard let self, self.isOn(one) != spoken.isOn else { return }
                tell(SwitchMark(one: one, isOn: isOn(one)), hint: one.wasThatYou())
            }
        )
    }

    /// Where somebody has to go before the switch turns, opened once the take is over.
    @MainActor private final class Way { var first: WindowRequest? }

    /// A setup page must never take focus from a dictation, even when the
    /// next one has already begun.
    private func go(onceSilent place: WindowRequest, for one: MainSwitch) {
        guard dictationState != .idle else { return requestedPlace = place }
        placeOnceSilent = .window(place, one)
        switchesMayDiffer()
    }

    func openCameraSettingsAfterDictation() {
        if dictationState == .idle { return openCameraSettings() }
        placeOnceSilent = .cameraSettings
        switchesMayDiffer()
    }

    /// A later click may have made the visit unnecessary.
    func goWhereItWasAsked() {
        guard dictationState == .idle, let visit = placeOnceSilent else { return }
        placeOnceSilent = nil
        switch visit {
        case .cameraSettings:
            if lacksLipsCamera && !lipsRest { openCameraSettings() }
        case let .window(place, _):
            if place == .page(.home), !lacksLipsCamera || lipsRest { return }
            if place == .askAboutLips, lipsQuestion == nil { return }
            if place == .page(.teachVoice), !hasUnreadableVoiceProfile && onlyMeNeedsFirst == nil { return }
            requestedPlace = place
        }
    }

    /// Whether it was the person who said it. A colleague's "Ramble, everyone" beside somebody who
    /// holds the key would turn "Only me" off. Whoever taught no voice can't be told from others, and
    /// then nothing turns anyway: the lesson comes first.
    private func isSurelyThePerson(in samples: [Float]) async -> Bool {
        guard knowsVoice else { return true }
        if voiceLockEnabled { return PersonsQuarter.isSurelyThere(in: await voice(in: samples)) }
        let heard = await prepareSpeakerConditioningForCurrentTake(samples: samples, requiringVoiceLockEnabled: false)
        return PersonsQuarter.isSurelyThere(in: heard.map(LeadingEarSource.Voice.init))
    }

    /// The lips brought it along.
    private func alsoOnlyMe(_ one: MainSwitch, wasOn: Bool) -> String? {
        one == .lips && !wasOn && isOn(.onlyMe) ? LipsQuestion.alsoOnlyMe() : nil
    }

    // MARK: In the menu

    /// The tick is the answer. Only a switch that came along needs a word.
    func turnFromTheMenu(_ one: MainSwitch, on: Bool) -> WindowRequest? {
        let wasOnlyMe = isOn(.onlyMe)
        if let first = change(one, on: on, from: .away) { return deferWhileSpeaking(first, for: one) }
        if let also = alsoOnlyMe(one, wasOn: wasOnlyMe) { tell(SwitchMark(one: one, isOn: true), hint: also) }
        return nil
    }

    // MARK: In the listening window

    var switchMarks: [SwitchMark] { switchFacts.marks }

    func switchMark(_ one: MainSwitch) -> SwitchMark { switchFacts.mark(one) }

    private var switchFacts: SwitchMark.Facts {
        let shown = switchesInTheWindow ?? MainSwitch.allCases.filter { supports($0) }
        var facts = SwitchMark.Facts(
            supported: shown, voice: hasUnreadableVoiceProfile ? .unreadable : knowsVoice ? .known : .unknown,
            onlyMe: isVoiceLockActive, lips: readsMyLips, voiceFiles: voiceFilesForSwitch,
            next: lipsStartNext, missedCamera: lastLips?.obstacle == .noCamera, late: lipsWereLate,
            waiting: lipsCameraWaits && !lipsRest ? .lips : placeOnceSilent?.one
        )
        guard shown.contains(.lips) else { return facts }
        facts.lipFiles = lipFilesForSwitch
        facts.camera = switch LipsCamera(screenCameraPermission, isDictating: false) {
        case .ask, .askLater: .ask
        case .refused: .refused
        case .ready: isScreenRecordingUsingCamera || !cameraMayOpen ? .unavailable : .ready
        }
        return facts
    }

    private var voiceFilesForSwitch: SwitchMark.Files {
        switch diarizationModelState {
        case .ready: .ready
        case .downloading: .coming(Int(100 * (diarizationModelState.progress ?? 0)))
        case .verifying: .checking
        default: .missing(Int64(max(1, diarizationModelMegabytes)) * 1_000_000)
        }
    }

    func turnsAtOnce(_ one: MainSwitch) -> Bool {
        switch switchMark(one).line {
        case .purpose, .together, .next, .late, .missedCamera: true
        default: false
        }
    }

    /// Preference changes must reach the next click synchronously, even between two draws.
    func switchesMayDiffer() {
        guard dictationState == .listening, !isPractice(currentDictationSession) else { return }
        (overlay as? any SwitchMarksPresenting)?.showSwitches(switchMarks)
    }

    /// Keep only the list of capabilities stable. Observe progress, permission answers and the
    /// other inputs while the take is on screen, without polling them on the audio path.
    func showSwitchMarks() {
        if dictationState == .preparing || dictationState == .idle {
            switchesInTheWindow = nil
            lipsStartNext = false
        }
        guard let marks = overlay as? any SwitchMarksPresenting else { return }
        guard dictationState == .listening, !isPractice(currentDictationSession) else {
            return marks.showSwitches([])
        }
        if switchesInTheWindow == nil { switchesInTheWindow = MainSwitch.allCases.filter { supports($0) } }
        let session = currentDictationSession
        let rows = withObservationTracking {
            switchMarks
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.currentDictationSession == session, self.dictationState == .listening else { return }
                self.showSwitchMarks()
            }
        }
        marks.showSwitches(rows)
    }

    func turnFromTheWindow(_ one: MainSwitch) {
        guard dictationState == .listening, !isPractice(currentDictationSession), has(one) else { return }
        if let first = change(one, on: !switchMark(one).isOn, from: .away) { go(onceSilent: first, for: one) }
        switchesMayDiffer()
    }
}

private extension SpokenSwitch {
    /// It writes less of others, or shuts the camera, so it does no harm whoever says it. Beside
    /// loud people Ramble often can't tell from two words who said them, and there "only me" is
    /// needed most.
    var onlyProtects: Bool { self == .onlyMe || self == .lipsOff }
}
