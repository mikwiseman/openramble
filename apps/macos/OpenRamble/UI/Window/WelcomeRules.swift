import CoreGraphics
import DictationCore
import Foundation
import LocalASR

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

    /// `nil` until something was asked for: the page begins with three things.
    init?(isAvailable: Bool, isKnown: Bool, voiceModel: ModelState, speechModel: ModelState) {
        let isComing = voiceModel.isOnItsWay
        guard isAvailable, voiceModel.isReady || isComing || speechModel.isOnItsWay || speechModel.isReady else { return nil }
        isDone = isKnown && voiceModel.isReady
        canTeach = !isComing
        hint = if isDone {
            L10n.mac("Ramble knows your voice. In a loud room it now hears only you.")
        } else if isComing {
            L10n.mac("Getting what tells voices apart")
        } else {
            L10n.mac("Optional. In a loud room Ramble then hears only you.")
        }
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

/// The way out of the page.
enum WelcomeExit: Equatable {
    /// All three are done.
    case start
    /// Something is missing. Start waits, and beside it stands a way on:
    /// recordings work without typing into other apps, and Home says what is
    /// still missing.
    case notYet
    /// The page was opened from Settings to be read. Nothing holds the person.
    case done

    init(isAgain: Bool, hearsYou: Bool, typesForYou: Bool, knowsTheWords: Bool) {
        if isAgain {
            self = .done
        } else {
            self = hearsYou && typesForYou && knowsTheWords ? .start : .notYet
        }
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
