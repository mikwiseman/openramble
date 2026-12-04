import Foundation
import LocalASR

/// First launch and replay steps, plus the pure rules governing transitions
/// between them.
///
/// Kept as small pure types outside the view so every gate, replay path, and
/// step jump is verified by tests rather than discovered on a live screen.
enum OnboardingStep: Int, CaseIterable, Identifiable, Sendable {
    case welcome
    case setup
    case tryIt
    case meetings
    case ready

    var id: Self { self }

    /// Where the window opens on launch. A relaunch mid-setup (a repair, a
    /// crash, a quit) resumes at setup instead of replaying the welcome step.
    /// A grant is the evidence, because it survives the relaunch and only
    /// setup produces one.
    static func first(microphoneGranted: Bool, accessibilityGranted: Bool) -> OnboardingStep {
        microphoneGranted || accessibilityGranted ? .setup : .welcome
    }

    var next: OnboardingStep? { OnboardingStep(rawValue: rawValue + 1) }
    var previous: OnboardingStep? { OnboardingStep(rawValue: rawValue - 1) }

    /// Is there somewhere to return?
    ///
    /// At the first step there is no Back button: it would lead nowhere, and a
    /// disabled button looks broken.
    var hasPrevious: Bool { previous != nil }

    var isLast: Bool { next == nil }

    /// Short title used in progress tooltips and VoiceOver.
    func title(language: AppLanguage? = nil) -> String {
        switch self {
        case .welcome:
            return L10n.tr("Welcome", language: language)
        case .setup:
            return L10n.tr("Setup", language: language)
        case .tryIt:
            return L10n.tr("Try dictating", language: language)
        case .meetings:
            return L10n.tr("Meetings and screen", language: language)
        case .ready:
            return L10n.tr("Menu bar and tools", language: language)
        }
    }

    /// Signature of the transition button.
    var nextButtonTitle: String { isLast ? L10n.tr("Done") : L10n.tr("Continue") }

    /// Welcome's button starts the model download when there is none: it then
    /// runs during the two System Settings round-trips instead of waiting for
    /// the person to find a button on the next screen.
    func downloadsOnContinue(modelState: ModelState) -> Bool {
        guard self == .welcome, case .notInstalled = modelState else { return false }
        return true
    }

    /// The button says what it costs before it is pressed.
    func continueTitle(modelState: ModelState, downloadMegabytes: Int) -> String {
        guard downloadsOnContinue(modelState: modelState) else { return nextButtonTitle }
        return L10n.tr("Continue and download %@ MB", String(describing: downloadMegabytes))
    }

    /// One sentence to say in the try-out, chosen to land visibly cleaner than
    /// it was said. "Scratch that" is English only; Russian heard "Зачеркни"
    /// as "Зачерпни", so it gets a hesitation instead.
    static func tryOutSuggestion(language: AppLanguage? = nil) -> String {
        OnboardingTryOutPrompt.cleanUp.phrase(language: language)
    }

    var progressText: String {
        L10n.tr("%@ of %@", String(describing: rawValue + 1), String(describing: Self.allCases.count))
    }

    /// The same thing in words.
    ///
    /// "1 of 5" without the word "step" VoiceOver reads like a couple of numbers out of nowhere.
    var progressAccessibilityLabel: String {
        L10n.tr("Step %@ of %@", String(describing: rawValue + 1), String(describing: Self.allCases.count))
    }
}

/// Interactive practice prompts on the try-out step so a new user can test
/// Clean Verbatim, hands-free lists, and terminal commands right away.
enum OnboardingTryOutPrompt: String, CaseIterable, Identifiable, Sendable {
    case cleanUp
    case handsFree
    case terminal

    var id: Self { self }

    func title(language: AppLanguage? = nil) -> String {
        switch self {
        case .cleanUp:
            return L10n.tr("Clean up fillers", language: language)
        case .handsFree:
            return L10n.tr("Hands-free list", language: language)
        case .terminal:
            return L10n.tr("Terminal command", language: language)
        }
    }

    func phrase(language: AppLanguage? = nil) -> String {
        switch self {
        case .cleanUp:
            return L10n.tr("“Let’s meet Tuesday. Scratch that. Let’s meet Wednesday.”", language: language)
        case .handsFree:
            return L10n.tr("\"Shopping list. Bullet point coffee beans. Bullet point oat milk. Bullet point sourdough.\"", language: language)
        case .terminal:
            return L10n.tr("\"Run the test suite and show the git diff. Send it.\"", language: language)
        }
    }

    func note(hotkeyTitle: String, language: AppLanguage? = nil) -> String {
        switch self {
        case .cleanUp:
            return L10n.tr("Clean Verbatim drops filler words and removes anything you cancel out loud without rewriting your phrasing.", language: language)
        case .handsFree:
            return L10n.tr("Double-press %@ to talk without holding it, then press it once more to finish.", hotkeyTitle, language: language)
        case .terminal:
            return L10n.tr("In Terminal, iTerm2, Warp, or Ghostty, ending with \"Send it\" presses Return for you. Code paths and backticks stay untouched.", language: language)
        }
    }
}

/// Three recording modes demonstrated visually on Step 4.
enum OnboardingRecordingTab: String, CaseIterable, Identifiable, Sendable {
    case meetings
    case screen
    case files

    var id: Self { self }

    func title(language: AppLanguage? = nil) -> String {
        switch self {
        case .meetings:
            return L10n.tr("Meetings", language: language)
        case .screen:
            return L10n.tr("Screen", language: language)
        case .files:
            return L10n.tr("Audio and video", language: language)
        }
    }

    func headline(language: AppLanguage? = nil) -> String {
        switch self {
        case .meetings:
            return L10n.tr("Record both sides of any call, with no bots", language: language)
        case .screen:
            return L10n.tr("Record your display with a movable camera bubble", language: language)
        case .files:
            return L10n.tr("Drop any recording to transcribe it offline", language: language)
        }
    }
}

/// One-shot navigation request sent to the onboarding window (for example when
/// replaying onboarding from Settings or resuming setup from the menu bar).
public struct OnboardingLaunchRequest: Equatable, Sendable {
    public let id: UUID
    let step: OnboardingStep
    let isReplay: Bool

    init(id: UUID = UUID(), step: OnboardingStep, isReplay: Bool) {
        self.id = id
        self.step = step
        self.isReplay = isReplay
    }

    static func replay() -> OnboardingLaunchRequest {
        OnboardingLaunchRequest(step: .welcome, isReplay: true)
    }

    static func setup(microphoneGranted: Bool, accessibilityGranted: Bool) -> OnboardingLaunchRequest {
        OnboardingLaunchRequest(
            step: OnboardingStep.first(
                microphoneGranted: microphoneGranted,
                accessibilityGranted: accessibilityGranted
            ),
            isReplay: false
        )
    }
}

/// Everything onboarding is allowed to wait for, in one value.
///
/// The list is the whole safety property, so it is written down as a type
/// rather than as a parameter list that each caller fills in for itself. A
/// screen may only be held by a fact that is the person's to change (two
/// permissions, a download they start) or by work genuinely in motion that
/// ends on its own. A loaded engine is neither: residency gives its memory back
/// whenever the Mac asks, and that engine's own comeback is the next key press,
/// which nobody makes while this very screen is holding them here.
///
/// Anything added here has to meet that test first — and it is read off the
/// running app in exactly one place, `init(state:trialSucceeded:isReplay:)`, so
/// the tests that hold this bar cannot be looking at a different screen from
/// the one the app draws.
struct OnboardingConditions {
    var microphoneGranted: Bool
    var accessibilityGranted: Bool
    var modelState: ModelState
    /// A dictation started from the try-out step. It ends by itself or by the
    /// "Cancel Dictation" button that is on the same screen.
    var isDictationBusy: Bool = false
    var trialSucceeded: Bool = true
    /// Why a key press right now would be refused, in the words the press
    /// itself uses — `nil` when dictation can start.
    var dictationRefusal: String? = nil
    /// Opened intentionally from Settings or Help after initial setup: the
    /// person can still dictate on Try It, or step freely through every screen.
    var isReplay: Bool = false
}

/// Does it allow a step further and, if not, why.
///
/// Reason is not decoration. A disabled button leaves a person guessing what is
/// expected, and for VoiceOver users it ends setup without an explanation.
enum OnboardingGate {
    /// `nil` means the person can move on.
    static func blockReason(
        step: OnboardingStep,
        conditions: OnboardingConditions
    ) -> String? {
        // While a take is running, Back, Next, Skip, and step jumping are all
        // disabled. This sentence outranks the step's own reason because it is
        // the one thing the person can act on right now.
        if conditions.isDictationBusy {
            return L10n.tr("Finish or cancel the current dictation first.")
        }

        switch step {
        case .welcome, .meetings, .ready:
            return nil

        case .tryIt:
            if conditions.isReplay || conditions.trialSucceeded { return nil }
            if let refusal = conditions.dictationRefusal { return refusal }
            return L10n.tr("Try dictation first, or press “Skip the try-out”.")

        case .setup:
            // Permissions and the local model are one setup job.
            switch (conditions.microphoneGranted, conditions.accessibilityGranted) {
            case (true, true): break
            case (false, false): return L10n.tr("Two permissions left to grant: Microphone and Accessibility.")
            case (false, true): return L10n.tr("Microphone is still needed.")
            case (true, false): return L10n.tr("Accessibility is still needed.")
            }

            switch conditions.modelState {
            case .ready: return nil
            case .notInstalled: return L10n.tr("Download the model first. Without it there is nothing to recognize with.")
            case .downloading: return L10n.tr("Wait for the download to finish.")
            case .verifying: return L10n.tr("The download is being verified.")
            case .repairRequired: return L10n.tr("The model is damaged. Redownload it explicitly.")
            case .failed: return L10n.tr("The download failed. Try again.")
            case .deleting: return L10n.tr("The model is being deleted.")
            }
        }
    }

    static func canAdvance(
        step: OnboardingStep,
        conditions: OnboardingConditions
    ) -> Bool {
        blockReason(step: step, conditions: conditions) == nil
    }

    /// Whether the person can click a progress block to jump directly to `target`.
    ///
    /// Moving back is always allowed when idle; moving forward is allowed only
    /// when every step along the way is currently unblocked.
    static func canJump(
        from current: OnboardingStep,
        to target: OnboardingStep,
        conditions: OnboardingConditions
    ) -> Bool {
        guard !conditions.isDictationBusy, target != current else { return false }
        if target.rawValue < current.rawValue { return true }
        for raw in current.rawValue..<target.rawValue {
            guard let intermediate = OnboardingStep(rawValue: raw),
                  canAdvance(step: intermediate, conditions: conditions) else {
                return false
            }
        }
        return true
    }
}
