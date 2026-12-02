import LocalASR

/// First launch steps and rules for transition between them.
///
/// A separate type, and not a field inside the view: here it is decided whether a new one will arrive
/// the user reaches a working product or hits a disabled button.
/// You need to check this with a table, and not with your eyes on a live screen - the screen in
/// there may be no verification at all.
enum OnboardingStep: Int, CaseIterable, Sendable {
    case welcome
    case setup
    case tryIt
    case guide

    /// Where the window opens. A relaunch mid-setup (a repair, a crash, a quit)
    /// resumes at setup instead of replaying the welcome step. A grant is the
    /// evidence, because it survives the relaunch and only setup produces one.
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

    var progressText: String { L10n.tr("%@ of %@", String(describing: rawValue + 1), String(describing: Self.allCases.count)) }

    /// The same thing in words.
    ///
    /// "1 of 4" without the word "step" VoiceOver reads like a couple of numbers out of nowhere.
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

/// Everything onboarding is allowed to wait for, in one value.
///
/// The list is the whole safety property, so it is written down as a type
/// rather than as a parameter list that each caller fills in for itself. A
/// screen may only be held by a fact that is the person's to change (two
/// permissions, a download they start) or by work genuinely in motion that
/// ends on its own. A loaded engine is neither: residency gives its memory back
/// whenever the Mac asks, and that engine's own comeback is the next key press,
/// which nobody makes while this very screen is holding them here. It was on
/// this list until 0.8.2, and the result was a setup screen that said "Model
/// ready" and "Getting the model ready…" at the same instant and never let go
/// until the app was quit.
///
/// Anything added here has to meet that test first — and it is read off the
/// running app in exactly one place, `init(state:trialSucceeded:)`, so the
/// tests that hold this bar cannot be looking at a different screen from the one
/// the app draws.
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
    ///
    /// The one exception to the paragraph above, and it earns it by never
    /// disabling anything: it only ever replaces the try-out step's own
    /// sentence with a truer one. That step is already held by a trial that has
    /// not happened, and while the one-time compile runs it cannot happen —
    /// asking for it then is asking for something the app is refusing. There is
    /// no second opinion to drift, because this is the sentence the refused
    /// press itself shows (`DictationReadiness`).
    var dictationRefusal: String? = nil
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
        // While a take is running, Back, Next and Skip are all disabled. This
        // sentence outranks the step's own reason because it is the one thing
        // the person can act on right now.
        if conditions.isDictationBusy {
            return L10n.tr("Finish or cancel the current dictation first.")
        }

        switch step {
        case .welcome, .guide:
            return nil

        case .tryIt:
            if conditions.trialSucceeded { return nil }
            // This step asks for a key press, so it is held by whatever holds
            // that press. After a fresh install that is the one-time compile,
            // and for its twenty to forty seconds "try dictation first" asks
            // for something the app itself is refusing. The compile ends by
            // itself and "Skip the try-out" is on the same screen, so nothing
            // here is a deadlock.
            if let refusal = conditions.dictationRefusal { return refusal }
            return L10n.tr("Try dictation first, or press “Skip the try-out”.")

        case .setup:
            // Permissions and the local model are one setup job.
            switch (conditions.microphoneGranted, conditions.accessibilityGranted) {
            case (true, true): break
            case (false, false): return L10n.tr("Two permissions left to grant — Microphone and Accessibility.")
            case (false, true): return L10n.tr("Microphone is still needed.")
            case (true, false): return L10n.tr("Accessibility is still needed.")
            }

            switch conditions.modelState {
            case .ready: return nil
            case .notInstalled: return L10n.tr("Download the model first — without it there is nothing to recognize with.")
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
}
