import DictationCore
import Foundation

/// Ramble's two switches: whose words are written, and whether the camera helps. They stand
/// on Home, in the menu bar and in the listening window, and a person can say them. Every
/// place asks here, so that name, state and what comes first are the same everywhere.
/// Whispering has none, because it is what the key does anyway.
enum MainSwitch: CaseIterable, Identifiable, Sendable {
    case onlyMe, lips

    var id: Self { self }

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

/// One of the two as it stands now.
struct SwitchMark: Equatable, Sendable {
    let one: MainSwitch
    let isOn: Bool
}

extension AppState {
    /// Whether this Mac can have it at all.
    func has(_ one: MainSwitch) -> Bool {
        switch one {
        case .onlyMe: isDiarizationModelAvailable || voiceLockEnabled
        case .lips: showsReadsMyLipsSetting
        }
    }

    func isOn(_ one: MainSwitch) -> Bool {
        switch one {
        case .onlyMe: isVoiceLockActive
        case .lips: readsMyLips && !lipsRest
        }
    }

    /// The lips count only beside a voice that Ramble follows. So while somebody writes everyone
    /// they are off and the camera stays shut, and they come back with "Only me".
    var lipsRest: Bool { knowsVoice && !voiceLockEnabled }

    /// The lips' camera opens for two things only: a dictation in which Ramble follows this one voice, and a
    /// line that is read into the page of the lesson (`lipReadingSource`). The switch alone, without a voice that
    /// was taught, opens nothing.
    var lipsMaySee: Bool { lipsMaySeeForTests ?? isVoiceLockActive }

    /// Turns one of them.
    /// - Returns: Where the person has to go before it can be on, or nil where it is done.
    func turn(_ one: MainSwitch, on: Bool) -> WindowRequest? {
        switch one {
        case .onlyMe:
            guard !on else { return turnOnOnlyMe() }
            _ = writeOnlyMe(false)
            return nil
        case .lips:
            guard on else {
                turnOffLips()
                return nil
            }
            guard lipsQuestion == nil else { return .askAboutLips }
            return turnOnLips()
        }
    }

    /// The same without Home in sight. A camera that macOS keeps shut is said on its card there,
    /// with the button that helps.
    private func turnFromAfar(_ one: MainSwitch, on: Bool) -> WindowRequest? {
        turn(one, on: on) ?? (on && one == .lips && lipsHelp == .camera ? .page(.home) : nil)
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
                if !isOn(one) || !spoken.isOn || !turnsAtOnce(one) { way.first = turnFromAfar(one, on: spoken.isOn) }
                return way.first == nil
            },
            whenOver: { [weak self] in
                guard let self else { return }
                // It ends here for the draft that a crash would bring back, too.
                finishRambleSessionTracking(sessionID: session.rawValue)
                if let first = way.first { return go(onceSilent: first) }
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

    /// Nobody asked for a window with the mouse, and whoever says the next sentence already
    /// speaks into another app. It opens after that one.
    private func go(onceSilent place: WindowRequest) {
        guard dictationState == .idle else { return placeOnceSilent = place }
        requestedPlace = place
    }

    /// The last take is over.
    func goWhereItWasAsked() {
        guard dictationState == .idle, let place = placeOnceSilent else { return }
        placeOnceSilent = nil
        requestedPlace = place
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

    /// The tick is the answer. Only the first time that somebody turns one on there, they hear
    /// how to turn it off without the menu.
    func turnFromTheMenu(_ one: MainSwitch, on: Bool) -> WindowRequest? {
        let wasOnlyMe = isOn(.onlyMe)
        if let first = turnFromAfar(one, on: on) { return first }
        let key = "toldHowToSay.\(one)"
        if let also = alsoOnlyMe(one, wasOn: wasOnlyMe) {
            tell(SwitchMark(one: one, isOn: true), hint: also)
        } else if isOn(one), !defaults.bool(forKey: key) {
            defaults.set(true, forKey: key)
            tell(SwitchMark(one: one, isOn: true), hint: one.howToTurnOff())
        }
        return nil
    }

    // MARK: In the listening window

    /// What stands beside "Listening": what is on, and what one click can turn on at once.
    /// Whoever has set up neither sees the window as it always was.
    var switchMarks: [SwitchMark] { marks(of: readySwitches) }

    private var readySwitches: [MainSwitch] { MainSwitch.allCases.filter { has($0) && turnsAtOnce($0) } }

    private func marks(of switches: [MainSwitch]) -> [SwitchMark] { switches.map { SwitchMark(one: $0, isOn: isOn($0)) } }

    /// A voice was taught or deleted, or the lips were turned.
    func switchesMayDiffer() {
        switchesInTheWindow = nil
        lookAtSwitchesSoon()
    }

    /// Which of them can be turned at once is asked of Core Audio and the disk. That is done between two
    /// dictations, so that the key waits for neither of them.
    private func lookAtSwitchesSoon() {
        lookAtSwitches?.cancel()
        lookAtSwitches = Task(priority: .utility) { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, !Task.isCancelled, dictationState == .idle else { return }
            switchesInTheWindow = readySwitches
        }
    }

    /// Nothing has to be taught, downloaded or allowed before.
    func turnsAtOnce(_ one: MainSwitch) -> Bool {
        switch one {
        case .onlyMe: knowsVoice && diarizationModelState.isReady
        case .lips:
            isOn(.lips) ? lipsHelp.letsThemBeRead
                : lipsQuestion == nil && LipsCamera(screenCameraPermission, isDictating: false) == .ready
        }
    }

    /// A take has begun, or one of them was turned while it runs.
    func showSwitchMarks() {
        guard let marks = overlay as? any SwitchMarksPresenting else { return }
        guard dictationState == .listening, !isPractice(currentDictationSession) else {
            if dictationState == .idle { lookAtSwitchesSoon() }
            return marks.showSwitches([])
        }
        let known = switchesInTheWindow ?? readySwitches
        switchesInTheWindow = known
        let shown = self.marks(of: known)
        marks.showSwitches(shown)
        introduceAMark(of: shown, in: marks)
    }

    /// So many dictations a mark says what it is. Then the person knows it, or points at it.
    static let introductions = 3

    static func introducedKey(_ one: MainSwitch) -> String { "introducedMark.\(one)" }

    /// Beside "Listening" stands a sign without a word, and nobody has seen it before. One in
    /// each dictation, so that there is time to read.
    private func introduceAMark(of shown: [SwitchMark], in marks: any SwitchMarksPresenting) {
        let new = shown.first {
            $0.isOn && defaults.integer(forKey: Self.introducedKey($0.one)) < Self.introductions
        }
        guard let key = new.map({ Self.introducedKey($0.one) }), let one = new?.one else { return }
        marks.introduce(one) { [weak self] in
            guard let self else { return }
            defaults.set(defaults.integer(forKey: key) + 1, forKey: key)
        }
    }

    /// A click on a mark. The take that runs is written the new way already, and the camera
    /// opens for the next one.
    func turnFromTheWindow(_ one: MainSwitch) {
        if let first = turnFromAfar(one, on: !isOn(one)) { requestedPlace = first }
        switchesMayDiffer()
    }
}

private extension SpokenSwitch {
    /// It writes less of others, or shuts the camera, so it does no harm whoever says it. Beside
    /// loud people Ramble often can't tell from two words who said them, and there "only me" is
    /// needed most.
    var onlyProtects: Bool { self == .onlyMe || self == .lipsOff }
}
