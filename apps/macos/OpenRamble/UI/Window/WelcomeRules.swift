import CoreGraphics
import DictationCore
import Foundation
import LocalASR

/// Which beat of first-start onboarding `WelcomePage` is showing.
enum WelcomeStage: Equatable, Sendable {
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
        let status = PermissionStatus.accessibility(state: state, detail: L10n.mac("macOS calls it Accessibility"))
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

    init(_ state: ModelState, status: ModelStatus, locale: Locale = L10n.shared.language.locale) {
        switch state {
        case .ready:
            // The engine may still be waking up. That is not the person's
            // concern: the first dictation waits for it.
            hint = L10n.mac("The speech model is here")
            isDone = true
            progress = nil
            acts = []
        case .notInstalled:
            hint = L10n.mac("The speech model. One download, no account.")
            isDone = false
            progress = nil
            acts = status.actions
        case .downloading:
            let share = state.progress ?? 0
            let percent = share.formatted(.percent.precision(.fractionLength(0)).locale(locale))
            hint = L10n.mac("The speech model, %@", percent)
            isDone = false
            progress = share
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

    /// How much of the field has grown. Bare ground would look broken, so it
    /// begins at a quarter. It grows in steps: every new height plants the
    /// field again.
    static func growth(_ state: ModelState) -> CGFloat {
        let share: Double = switch state {
        case .ready, .verifying: 1
        case .downloading: state.progress ?? 0
        case .notInstalled, .repairRequired, .failed, .deleting: 0
        }
        return 0.25 + 0.75 * CGFloat((share * 50).rounded(.down) / 50)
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
            L10n.mac("Getting what tells voices apart")
        } else {
            L10n.mac("Optional. In a loud room, Ramble helps filter out other speakers.")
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

/// Pure rules for the live first-sentence Try-It beat inside onboarding.
enum WelcomeTrialRules {
    enum Mode: Equatable, Sendable {
        /// Full hotkey dictation (`KeyWord` / `[right ⌘]`) into the scratchpad.
        case dictation
        /// Accessibility was skipped: local in-setup mic test into the scratchpad.
        case voiceNote
    }

    static func mode(accessibilityGranted: Bool) -> Mode {
        accessibilityGranted ? .dictation : .voiceNote
    }

    static func hasFirstSentence(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func lead(
        mode: Mode,
        hasSentence: Bool,
        dictationState: DictationState,
        isHandsFree: Bool,
        hotkeyInSentence: String,
        hotkeyShort: String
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
        switch mode {
        case .dictation:
            return L10n.mac("Hold the key, say a sentence, and let go. Your words appear below.")
        case .voiceNote:
            return L10n.mac("Accessibility is off, so try a quick test here. You can turn on typing in other apps anytime.")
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

/// Where the parts of the page stand in a sheet of this height.
struct WelcomePlace: Equatable {
    let top: CGFloat
    let foot: CGFloat
    /// The full height of the reeds. Their tips reach up behind the way out,
    /// which stays in front of them.
    let field: CGFloat

    /// `offersVoice`: a fourth row stands over the way out, and the reeds make
    /// room for it.
    init(sheet: CGFloat, offersVoice: Bool = false) {
        // Clear of the language in the corner.
        top = min(104, max(84, sheet - (offersVoice ? 714 : 640)))
        foot = min(220, max(48, sheet - (offersVoice ? 598 : 524)))
        field = foot * 300 / 220
    }
}
