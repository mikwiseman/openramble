import DictationCore
import Foundation
import LocalASR

/// Which beat of first-start onboarding `WelcomePage` is showing.
enum WelcomeStage: Equatable, Sendable {
    /// The walk around Ramble, one thing at a time: `AroundPage`.
    case around
    /// Everything it needs, as a list.
    case setup
    case tryIt
}

/// One thing Ramble needs from the person: where it stands, and what a press
/// can do about it. Nothing is asked before a press.
struct WelcomeStep: Equatable {
    enum Act: Hashable {
        case allowMicrophone
        /// macOS asks once. After a "no" only System Settings can change it.
        case microphoneSettings
        case allowTyping
        case typingSettings
        /// Ramble is missing in the list of System Settings: here is its file,
        /// to be dragged there.
        case showFile
        /// The switch is on and typing still does not work.
        case repair
        /// The same, offered as a question: maybe the switch is not on yet.
        case askRepair
        /// `repair` relaunches Ramble, and a download would begin again.
        case repairLater

        var title: String {
            switch self {
            case .allowMicrophone, .allowTyping: L10n.tr("Allow")
            case .microphoneSettings, .typingSettings: L10n.tr("Open System Settings")
            case .showFile: L10n.tr("Not in the list?")
            case .repair: L10n.tr("Repair")
            case .askRepair, .repairLater: L10n.tr("Already on? Repair")
            }
        }
    }

    let hint: String
    let isDone: Bool
    /// What leads on comes last, at the edge where the other rows have theirs.
    let acts: [Act]
    /// What has to be done next is a switch in System Settings, so its row is shown.
    var showsTheSwitch: Bool { acts.contains(.allowTyping) || acts.contains(.typingSettings) }
    /// Shown whenever "Already on? Repair" is disabled during a model download.
    var repairLaterNote: String? {
        acts.contains(.repairLater) ? L10n.tr("Available once the model has downloaded.") : nil
    }

    static func microphone(isGranted: Bool, isRefused: Bool) -> WelcomeStep {
        if isGranted { return WelcomeStep(hint: L10n.mac("The microphone"), isDone: true, acts: []) }
        if isRefused {
            return WelcomeStep(
                hint: L10n.tr("The microphone is off for Ramble."), isDone: false, acts: [.microphoneSettings]
            )
        }
        return WelcomeStep(hint: L10n.mac("The microphone"), isDone: false, acts: [.allowMicrophone])
    }

    static func typing(
        _ state: AccessibilityPermissionState, returnedWithoutGrant: Bool, modelState: ModelState
    ) -> WelcomeStep {
        // Before a press, what comes next: a name of macOS helps nobody to find the switch.
        let status = PermissionStatus.accessibility(
            state: state,
            detail: state == .granted
                ? L10n.mac("In macOS it’s called Accessibility.")
                : L10n.mac("macOS opens System Settings. Switch Ramble on there."),
            returnedWithoutGrant: returnedWithoutGrant
        )
        let canRepair = AccessibilityRepairLink.isEnabled(modelState: modelState)
        let acts: [Act] = switch state {
        case .granted, .repairing: []
        case .denied: [.allowTyping]
        case .failed: [.showFile, .repair]
        case .waitingForSettings:
            if AccessibilityRepairLink.isShown(state: state, returnedWithoutGrant: returnedWithoutGrant) {
                [.showFile, canRepair ? .askRepair : .repairLater, .typingSettings]
            } else {
                [.showFile, .typingSettings]
            }
        }
        return WelcomeStep(hint: status.detail, isDone: status.granted, acts: acts)
    }
}

/// The speech model, as the third thing.
struct WelcomeModel: Equatable {
    let hint: String
    let isDone: Bool
    let progress: Double?
    let acts: [ModelStatus.Action]

    /// "Getting ready, 240 of 670 MB", while the speech model comes.
    static func gettingReady(_ state: ModelState) -> String? {
        guard case let .downloading(received, total) = state, total > 0 else { return nil }
        let size = L10n.tr(
            "%@ of %@ MB", String(VoiceBundleSummary.megabytes(received)), String(VoiceBundleSummary.megabytes(total))
        )
        return L10n.mac("Getting ready, %@", size)
    }

    init(_ state: ModelState, status: ModelStatus) {
        switch state {
        case .ready:
            // The engine may still be waking up. That is not the person's
            // concern: the first dictation waits for it.
            hint = L10n.mac("The speech model is here.")
            isDone = true
            progress = nil
            acts = []
        case .notInstalled:
            hint = L10n.mac("The speech model. One download, no account.")
            isDone = false
            progress = nil
            acts = status.actions
        case .downloading:
            hint = Self.gettingReady(state) ?? status.title
            isDone = false
            progress = state.progress ?? 0
            acts = status.actions
        case .verifying, .deleting:
            hint = status.title
            isDone = false
            progress = status.progress
            acts = status.actions
        case .failed, .repairRequired:
            hint = status.detail ?? status.title
            isDone = false
            progress = nil
            acts = status.actions
        }
    }
}

/// The voice, which is offered and never needed: the minute in which the speech
/// model comes is enough to teach it, because its own small model comes first.
struct WelcomeVoice: Equatable {
    let hint: String
    let isDone: Bool
    let canTeach: Bool
    let isFiltering: Bool

    /// `nil` until something was asked for: the page begins with three things.
    init?(isAvailable: Bool, isKnown: Bool, isFiltering: Bool, voiceModel: ModelState, speechModel: ModelState) {
        let isComing = voiceModel.isOnItsWay
        guard isAvailable, voiceModel.isReady || isComing || speechModel.isOnItsWay || speechModel.isReady else { return nil }
        isDone = isKnown && voiceModel.isReady
        self.isFiltering = isDone && isFiltering
        canTeach = !isComing
        hint = if self.isFiltering {
            VoiceTeachingStep.spoken.taughtLead
        } else if isDone {
            HearsChoice.everyone.title()
        } else if isComing {
            L10n.mac("Downloading what Ramble needs to tell voices apart")
        } else {
            L10n.mac("Optional. Leaves out most of what others say.")
        }
    }

    enum Action: Equatable {
        case teach, onlyMe, cafe, finished
    }

    func action(canVisitCafe: Bool) -> Action {
        guard isDone else { return .teach }
        guard isFiltering else { return .onlyMe }
        return canVisitCafe ? .cafe : .finished
    }
}

private extension ModelState {
    var isOnItsWay: Bool {
        switch self {
        case .downloading, .verifying: true
        case .notInstalled, .ready, .deleting, .failed, .repairRequired: false
        }
    }
}

/// What the primary exit on the setup beat does.
enum WelcomeExit: Equatable {
    /// Mic, Accessibility, and speech model are ready: advance into the live
    /// Try dictation beat inside setup.
    case tryDictation
    /// Mic and speech model are ready, Accessibility was skipped: advance into
    /// the in-setup voice-note try-it beat.
    case tryWithoutTyping
    /// Waiting on microphone or speech model. Start waits, while Not now stays open.
    case notYet
    /// The page was opened from Settings to be read. Nothing holds the person.
    case done

    init(isAgain: Bool, hearsYou: Bool, typesForYou: Bool, knowsTheWords: Bool) {
        if isAgain {
            self = .done
        } else if hearsYou && typesForYou && knowsTheWords {
            self = .tryDictation
        } else if hearsYou && knowsTheWords {
            self = .tryWithoutTyping
        } else {
            self = .notYet
        }
    }

    var canEnterTryIt: Bool {
        self == .tryDictation || self == .tryWithoutTyping
    }
}

/// What the pad asks for.
enum WelcomeDare: Equatable, Sendable {
    /// The first sentence.
    case speak, languages
    /// The same, only quietly.
    case whisper
    /// A whisper with the camera on.
    case lips
    /// This one, aloud. What was heard isn't shown: the next line stands there at once.
    case line(String, lead: String, isWhispered: Bool = false)

    /// What stands in the pad to be read.
    var line: String? { if case let .line(line, _, _) = self { line } else { nil } }
    /// A microphone that stands low loses it.
    var isForAWhisper: Bool {
        switch self {
        case .speak, .languages: false
        case .whisper, .lips: true
        case let .line(_, _, isWhispered): isWhispered
        }
    }
}

/// Why a try brought no words where Ramble may not type yet.
enum WelcomeMiss: Equatable, Sendable {
    /// Nothing came out of the microphone.
    case deaf
    /// It heard something, and no words in it.
    case silent
    /// The words couldn't be written down.
    case broken

    /// About -70 dBFS. The quietest room is louder, and a microphone that is switched off
    /// is not.
    private static let leastSound: Float = 0.0003

    static func isDeaf(_ samples: [Float]) -> Bool { !samples.contains { abs($0) > leastSound } }

    /// `nil`: there are words.
    init?(words: String?) {
        guard let words else {
            self = .broken
            return
        }
        guard words.isEmpty else { return nil }
        self = .silent
    }

    var text: String {
        switch self {
        case .deaf: L10n.tr("Ramble cannot hear you. Check the microphone.")
        case .silent: WelcomeTrialRules.noWords
        case .broken: L10n.mac("Ramble couldn’t write that down. Say it once more.")
        }
    }
}

/// Pure rules for the live first-sentence Try-It beat inside onboarding.
enum WelcomeTrialRules {
    enum Mode: Equatable, Sendable {
        /// Full hotkey dictation (`KeyWord` / `[right ⌘]`) into the scratchpad.
        case dictation
        /// Accessibility was skipped: local in-setup mic test into the scratchpad.
        case voiceNote

        /// Only a first full dictation already has the panel to speak for it.
        func announcesFailure(isAgain: Bool) -> Bool { isAgain || self == .voiceNote }
    }

    static func mode(accessibilityGranted: Bool) -> Mode {
        accessibilityGranted ? .dictation : .voiceNote
    }

    static func hasFirstSentence(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Whether the scratchpad editor should claim keyboard focus when entering
    /// dictation mode or returning from another app such as System Settings.
    static func shouldFocusPad(
        mode: Mode,
        isCovered: Bool,
        hasSentence: Bool = false,
        isEditorFocused: Bool = false
    ) -> Bool {
        mode == .dictation && !isCovered && !hasSentence && !isEditorFocused
    }

    static func lead(
        mode: Mode,
        hasSentence: Bool,
        missed: String? = nil,
        dictationState: DictationState,
        isHandsFree: Bool,
        hotkeyInSentence: String,
        hotkeyShort: String,
        isRightOfSpace: Bool = false,
        macUsesHotkeyToo: Bool = false
    ) -> String {
        if let live = HomeWords.whileTaking(dictationState, isHandsFree: isHandsFree, key: hotkeyInSentence) {
            return live
        }
        if hasSentence {
            switch mode {
            case .dictation:
                return L10n.mac(
                    "That is how it works. Now click into any app and hold %@.",
                    HomeWords.key(hotkeyShort, isFirst: false)
                )
            case .voiceNote:
                return L10n.mac("That is how it works. Turn on Accessibility in Settings to type in any app.")
            }
        }
        if let missed { return missed }
        switch mode {
        case .dictation:
            if macUsesHotkeyToo { return L10n.mac("Your Mac uses this key too.") }
            return isRightOfSpace
                ? L10n.mac("The key is to the right of the space bar. Let go when you are done.")
                : L10n.mac("Let go when you are done. Your words appear below.")
        case .voiceNote:
            return L10n.mac("Accessibility is off, so try a quick test here. You can turn on typing in other apps anytime.")
        }
    }

    /// The same on the walk, where the next scene waits: it says what there is
    /// to know, and no more.
    static func leadOnTheWalk(
        _ dare: WelcomeDare,
        mode: Mode,
        hasSentence: Bool,
        lips: LipsTold? = nil,
        missed: String? = nil,
        dictationState: DictationState,
        isHandsFree: Bool,
        hotkeyInSentence: String,
        hotkeyShort: String,
        isRightOfSpace: Bool = false,
        macUsesHotkeyToo: Bool = false
    ) -> String {
        if let live = HomeWords.whileTaking(dictationState, isHandsFree: isHandsFree, key: hotkeyInSentence) {
            return live
        }
        // What went wrong comes before what to do: the title still says that.
        if !hasSentence, let missed { return missed }
        if !hasSentence, mode == .dictation, macUsesHotkeyToo, dare.line == nil {
            return L10n.mac("Your Mac uses this key too.")
        }
        switch dare {
        case .whisper:
            return hasSentence
                ? L10n.mac("Whispering works in any app, too.")
                : L10n.mac("Ramble notices that you whisper.")
        case .lips:
            switch hasSentence ? lips : nil {
            case .brought: return L10n.mac("Lip reading added the underlined words.")
            case .tookAway: return L10n.mac("Lip reading took out words that someone else said.")
            case .nothing: return L10n.mac("Lip reading changed nothing this time.")
            case let .without(obstacle): return withoutLips(obstacle)
            case nil: return ReadsMyLipsCopy.whatToDo()
            }
        case let .line(_, lead, _): return lead
        case .speak, .languages:
            if hasSentence, mode == .dictation {
                return L10n.mac("Ramble types where your cursor is, in any app.")
            }
            return lead(
                mode: mode, hasSentence: hasSentence, dictationState: dictationState, isHandsFree: isHandsFree,
                hotkeyInSentence: hotkeyInSentence, hotkeyShort: hotkeyShort, isRightOfSpace: isRightOfSpace
            )
        }
    }

    /// What to do another way, so that the lips help the next time.
    static func withoutLips(_ obstacle: LipsReport.Obstacle?) -> String {
        switch obstacle {
        case nil: L10n.mac("This was written without lip reading. Try again.")
        case .aloud: L10n.mac("That was your normal voice, not a whisper. Try again, softer.")
        case .noSound, .unclear: ReadsMyLipsCopy.clearer()
        case .tooFewPictures: ReadsMyLipsCopy.tooFewPictures()
        case .noCamera: L10n.mac("The camera wasn’t ready. Try again.")
        case .noFace: L10n.mac("Ramble couldn’t see your face. Look at the camera and try again.")
        case .severalFaces: L10n.mac("Someone else is just as close to the camera. Move closer and try again.")
        case .moved: L10n.mac("Ramble lost sight of your face. Hold still and try again.")
        case .tooLong: L10n.mac("That was too long for lip reading. Try a shorter sentence.")
        case .notEnglish: L10n.mac("Lip reading works only in English. Try again in English.")
        case .notAimed: tooQuiet
        case .tooBusy: ReadsMyLipsCopy.tooBusy()
        case .noReader: ReadsMyLipsCopy.missing(VoicePackRowPlan.itemName(.lipReader))
        case .noEnglishModel: ReadsMyLipsCopy.missing(VoicePackRowPlan.itemName(.englishHelper))
        }
    }

    /// Why nothing stands in the pad. Where the recording of an ordinary take went is
    /// no matter here: what is only tried out isn't kept.
    static func missed(_ notice: DictationNotice) -> String {
        notice.kind == .info && notice.topic != .tooShort && !notice.isOtherVoice && !notice.offersLouderMicrophone
            ? noWords
            : notice.message
    }

    /// Why nothing stands in the pad after a try, and what to do another way. `nil` as
    /// long as nothing was tried. `why` is nil where the key was hardly held.
    static func whyNothingCame(
        _ dare: WelcomeDare?, notice: DictationNotice? = nil, hasTried: Bool, why: AppState.EmptyTake.Why? = nil,
        obstacle: LipsReport.Obstacle? = nil
    ) -> String? {
        // Something to press or to repair comes first: without it nothing else helps.
        if let notice, notice.kind != .info || notice.topic == .tooShort || notice.offersLouderMicrophone || notice.isOtherVoice {
            return missed(notice)
        }
        guard notice != nil || hasTried else { return nil }
        if notice == nil, why == nil { return L10n.mac("Nothing to write yet. Hold the key while you speak.") }
        if dare == .lips {
            switch obstacle {
            case nil, .noSound, .aloud, .notEnglish:
                return why == .refused ? onlyMeLeftItOut(dare) : ReadsMyLipsCopy.clearer()
            default: return withoutLips(obstacle)
            }
        }
        switch why {
        case .tooQuiet: return tooQuiet
        case .refused: return onlyMeLeftItOut(dare)
        case .nothing, nil: return notice.map(missed) ?? noWords
        }
    }

    /// Somebody was heard, and it wasn't the voice that Ramble knows. The lips read only for that
    /// one, so there coming closer is all that helps.
    private static func onlyMeLeftItOut(_ dare: WelcomeDare?) -> String {
        let onlyMe = HearsChoice.onlyMe.title()
        return dare == .lips
            ? L10n.mac("“%@” didn’t recognize your voice. Come closer and try again.", onlyMe)
            : L10n.mac("“%@” didn’t recognize your voice. Come closer, or turn it off.", onlyMe)
    }

    static var turnOffOnlyMe: String { L10n.mac("Turn off “%@”", HearsChoice.onlyMe.title()) }

    static var noWords: String { L10n.mac("Ramble didn’t catch any words. Try again, a little louder.") }
    private static var tooQuiet: String { L10n.mac("That was too quiet. Try again, closer to the Mac.") }

    /// The sentence did what the scene is about, and gets its check mark.
    static func isDone(_ dare: WelcomeDare?, lips: LipsTold?) -> Bool {
        switch dare {
        case .lips: lips?.isDone == true
        case .speak, .languages, .whisper, nil: true
        case .line: false
        }
    }

    /// What stands over the sentence.
    static func askFor(_ dare: WelcomeDare) -> String {
        switch dare {
        case .speak, .languages: L10n.mac("Try saying")
        case .whisper, .lips: L10n.mac("Whisper this")
        case let .line(_, _, isWhispered): isWhispered ? L10n.mac("Whisper this") : L10n.mac("Read this aloud")
        }
    }

    /// Lips are read in English alone, so that one is English in every language.
    static let sampleForTheLips = "“Meet me by the river after seven.”"

    /// Whether the sentence over the pad is an English one. Then a whisper is read as English,
    /// also after a dictation in another language.
    static func isInEnglish(_ dare: WelcomeDare?, language: AppLanguage = L10n.shared.language) -> Bool {
        switch dare {
        case .lips: true
        case .whisper: language == .english
        case .speak, .languages, .line, nil: false
        }
    }

    static func samplePrompt(for dare: WelcomeDare, language: AppLanguage = L10n.shared.language) -> String {
        switch dare {
        case .speak: samplePrompt
        case .languages: L10n.mac("Start in one language and finish in another.", language: language)
        case .whisper: L10n.mac("“Nobody else has to hear this.”", language: language)
        case .lips: sampleForTheLips
        case let .line(line, _, _): line
        }
    }

    static var samplePrompt: String {
        L10n.mac("“Hello Ramble, this is my first sentence.”")
    }
}

/// Tracks whether a dictation session began inside the focused Try-It scratchpad
/// so words dictated into another app never show up here.
struct WelcomeTrialTake: Equatable, Sendable {
    private(set) var session: DictationSessionID?
    private var lastSeenSession: DictationSessionID?

    mutating func observe(
        state: DictationState,
        session currentSession: DictationSessionID?,
        mode: WelcomeTrialRules.Mode,
        padFocused: Bool,
        targetPID: Int32?,
        ownPID: Int32 = ProcessInfo.processInfo.processIdentifier
    ) {
        guard state != .idle, let currentSession else { return }
        if currentSession != lastSeenSession {
            lastSeenSession = currentSession
            if mode == .dictation, padFocused, targetPID == ownPID {
                session = currentSession
            } else {
                session = nil
            }
        } else if !padFocused || (targetPID != nil && targetPID != ownPID) {
            session = nil
        }
    }

    func isActive(dictationState: DictationState, currentSession: DictationSessionID?) -> Bool {
        dictationState != .idle && session != nil && session == currentSession
    }

    func acceptsCompletion(
        session completedSession: DictationSessionID?,
        targetPID: Int32?,
        ownPID: Int32 = ProcessInfo.processInfo.processIdentifier
    ) -> Bool {
        guard let session, let completedSession, session == completedSession else { return false }
        return targetPID == ownPID
    }

    mutating func reset() {
        session = nil
        lastSeenSession = nil
    }
}

extension DictationHotkey {
    /// Whoever has never looked for the key finds it by this.
    var isRightOfSpace: Bool {
        switch self {
        case .rightCommand, .rightOption, .rightControl: true
        case .fn, .leftControl, .leftCommand, .leftOption: false
        }
    }
}
