import Foundation
import LocalASR

/// First launch and replay steps, plus the pure rules governing transitions
/// between them.
///
/// Kept as small pure types outside the view so every gate, replay path, and
/// step jump is verified by tests rather than discovered on a live screen.
///
/// Three screens, one idea each:
/// 1. Welcome: what Ramble is, and "Get started" starts both downloads.
/// 2. Your voice: teaches Voice Lock (skippable) while the speech model downloads.
/// 3. Try it: Accessibility, key picker, real first dictation, and "Done".
enum OnboardingStep: Int, CaseIterable, Identifiable, Sendable {
    case welcome
    case yourVoice
    case tryIt

    var id: Self { self }

    /// Where the window opens on launch. Resumes on the exact saved screen
    /// across a relaunch (including macOS Accessibility relaunches).
    static func first(
        savedRawValue: Int? = nil,
        microphoneGranted: Bool = false,
        accessibilityGranted: Bool = false
    ) -> OnboardingStep {
        if let savedRawValue, let restored = OnboardingStep(rawValue: savedRawValue) {
            return restored
        }
        if accessibilityGranted { return .tryIt }
        if microphoneGranted { return .yourVoice }
        return .welcome
    }

    var next: OnboardingStep? { OnboardingStep(rawValue: rawValue + 1) }
    var previous: OnboardingStep? { OnboardingStep(rawValue: rawValue - 1) }

    /// Is there somewhere to return?
    var hasPrevious: Bool { previous != nil }

    var isLast: Bool { next == nil }

    /// Short title used in progress tooltips and VoiceOver.
    func title(language: AppLanguage? = nil) -> String {
        switch self {
        case .welcome:
            return L10n.tr("Welcome", language: language)
        case .yourVoice:
            return L10n.tr("Your voice", language: language)
        case .tryIt:
            return L10n.tr("Try it.", language: language)
        }
    }

    /// Signature of the primary action for each screen.
    var nextButtonTitle: String {
        switch self {
        case .welcome: return L10n.tr("Get started")
        case .yourVoice: return L10n.tr("Not now")
        case .tryIt: return L10n.tr("Done")
        }
    }

    /// Welcome's button starts both downloads (speaker model first, then speech
    /// model) when the speech model is not yet installed.
    func downloadsOnContinue(modelState: ModelState) -> Bool {
        guard self == .welcome, case .notInstalled = modelState else { return false }
        return true
    }

    /// The button says what it does; the size sits in the line under it.
    func continueTitle(modelState: ModelState, downloadMegabytes: Int) -> String {
        nextButtonTitle
    }

    /// The line under Welcome's "Get started" button naming the combined download size.
    func continueNote(modelState: ModelState, downloadMegabytes: Int = 500) -> String? {
        guard downloadsOnContinue(modelState: modelState) else { return nil }
        return L10n.tr("One %@ MB download. No account.", String(describing: max(1, downloadMegabytes)))
    }
}

/// What onboarding shows being said and being typed.
///
/// Nothing here may promise more than the shipping text pipeline does.
/// Hesitations, repeated words and spoken corrections are removed for English
/// and Russian speech only (`CleanVerbatim`), so those two languages show a
/// messy sentence landing clean. Every other language shows what holds for
/// all of them: punctuation and capitals arrive by themselves. The
/// interface language stands in for the language the person will speak.
enum OnboardingDemo {
    static func cleansUp(_ language: AppLanguage? = nil) -> Bool {
        let language = language ?? L10n.shared.language
        return language == .english || language == .russian
    }

    /// What the try-out suggests saying, in quotation marks.
    static func suggestion(language: AppLanguage? = nil) -> String {
        cleansUp(language)
            ? L10n.tr("“Let’s meet Tuesday. Scratch that. Let’s meet Wednesday.”", language: language)
            : L10n.tr("“Can we meet on Wednesday at three?”", language: language)
    }
}

/// What a guide says about a shortcut nobody has set.
enum OnboardingTourKeys {
    /// A cleared shortcut is intentionally disabled. Never teach its old
    /// default in the tour or the feature guide.
    static func setupHint(language: AppLanguage? = nil) -> String {
        let selected = language ?? L10n.shared.language
        let path = [
            L10n.tr("Settings", language: selected),
            L10n.tr("Shortcuts", language: selected),
        ].joined(separator: selected.isRightToLeft ? " ← " : " → ")
        return L10n.mac("Set a shortcut in %@.", path, language: selected)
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

    static func setup(
        savedRawValue: Int? = nil,
        microphoneGranted: Bool,
        accessibilityGranted: Bool
    ) -> OnboardingLaunchRequest {
        OnboardingLaunchRequest(
            step: OnboardingStep.first(
                savedRawValue: savedRawValue,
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
    ///
    /// Only a live dictation blocks navigation: Voice Lock is skippable on
    /// screen 2, and screen 3 never traps the person behind a deadlocked button.
    static func blockReason(
        step: OnboardingStep,
        conditions: OnboardingConditions
    ) -> String? {
        if conditions.isDictationBusy {
            return L10n.tr("Finish or cancel the current dictation first.")
        }
        return nil
    }

    static func canAdvance(
        step: OnboardingStep,
        conditions: OnboardingConditions
    ) -> Bool {
        blockReason(step: step, conditions: conditions) == nil
    }

    /// Whether the person can click a progress dot to jump directly to `target`.
    /// Free in both directions when idle; blocked while dictating.
    static func canJump(
        from current: OnboardingStep,
        to target: OnboardingStep,
        conditions: OnboardingConditions
    ) -> Bool {
        guard !conditions.isDictationBusy, target != current else { return false }
        return true
    }
}
