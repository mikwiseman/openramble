import Foundation
import LocalASR

/// First launch and replay steps, plus the pure rules governing transitions
/// between them.
///
/// Kept as small pure types outside the view so every gate, replay path, and
/// step jump is verified by tests rather than discovered on a live screen.
///
/// Five screens, one idea each: what the app does, the two permissions it
/// cannot work without, the first real dictation, everything else it can do,
/// and where it lives afterwards.
enum OnboardingStep: Int, CaseIterable, Identifiable, Sendable {
    case welcome
    case setup
    case tryIt
    case tour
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
            return L10n.tr("Permissions", language: language)
        case .tryIt:
            return L10n.tr("Try dictating", language: language)
        case .tour:
            return L10n.tr("What else it does", language: language)
        case .ready:
            return L10n.tr("Ready", language: language)
        }
    }

    /// Signature of the transition button.
    var nextButtonTitle: String {
        switch self {
        case .welcome: return L10n.tr("Get Started")
        case .setup, .tryIt, .tour: return L10n.tr("Continue")
        case .ready: return L10n.tr("Done")
        }
    }

    /// Welcome's button starts the model download when there is none: it then
    /// runs during the two permission steps instead of waiting for the person
    /// to find a button on the next screen.
    func downloadsOnContinue(modelState: ModelState) -> Bool {
        guard self == .welcome, case .notInstalled = modelState else { return false }
        return true
    }

    /// The button says what it costs before it is pressed.
    func continueTitle(modelState: ModelState, downloadMegabytes: Int) -> String {
        guard downloadsOnContinue(modelState: modelState) else { return nextButtonTitle }
        return L10n.tr("Get Started · %@ MB", String(describing: downloadMegabytes))
    }

    /// What those megabytes are, in the line under the button: a size alone
    /// tells nobody what they are agreeing to.
    func continueNote(modelState: ModelState) -> String? {
        guard downloadsOnContinue(modelState: modelState) else { return nil }
        return L10n.tr("Downloads the speech model once, so OpenRamble understands you without the internet.")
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

    /// The sentence as it leaves the mouth.
    static func spoken(language: AppLanguage? = nil) -> String {
        cleansUp(language)
            ? L10n.tr("Um, let’s meet Tuesday. Scratch that. Let’s meet Wednesday.", language: language)
            : L10n.tr("can we meet on wednesday at three", language: language)
    }

    /// The same sentence as it lands in the document.
    static func typed(language: AppLanguage? = nil) -> String {
        cleansUp(language)
            ? L10n.tr("Let’s meet Wednesday.", language: language)
            : L10n.tr("Can we meet on Wednesday at three?", language: language)
    }

    /// What the try-out suggests saying, in quotation marks.
    static func suggestion(language: AppLanguage? = nil) -> String {
        cleansUp(language)
            ? L10n.tr("“Let’s meet Tuesday. Scratch that. Let’s meet Wednesday.”", language: language)
            : L10n.tr("“Can we meet on Wednesday at three?”", language: language)
    }

    /// The line under the try-out pad: what just happened to the words.
    static func note(language: AppLanguage? = nil) -> String {
        cleansUp(language)
            ? L10n.tr("“Um” and “scratch that” disappear by themselves. Your wording stays.", language: language)
            : L10n.tr("Punctuation and capital letters arrive by themselves.", language: language)
    }
}

/// The three things setup needs, asked for one at a time.
///
/// A checklist of four equal rows asks a person to plan; one question at a
/// time asks them only to answer. The order is the order of dependence: the
/// microphone gets a plain system question, typing needs a trip to System
/// Settings, and the download runs by itself underneath both.
enum OnboardingSetupTask: Int, CaseIterable, Identifiable, Sendable {
    case microphone
    case typing
    case voice

    var id: Self { self }

    /// The first thing still open, or `nil` when setup is complete.
    static func current(_ conditions: OnboardingConditions) -> OnboardingSetupTask? {
        allCases.first { !$0.isDone(conditions) }
    }

    func isDone(_ conditions: OnboardingConditions) -> Bool {
        switch self {
        case .microphone: return conditions.microphoneGranted
        case .typing: return conditions.accessibilityGranted
        case .voice: return conditions.modelState.isReady
        }
    }

    /// The word on the tracker.
    func title(language: AppLanguage? = nil) -> String {
        switch self {
        case .microphone: return L10n.tr("Microphone", language: language)
        case .typing: return L10n.tr("Typing", language: language)
        case .voice: return L10n.tr("Speech model", language: language)
        }
    }
}

/// How this Mac hands out the permission that lets an app notice a key and type.
///
/// The steps never name the pane. System Settings speaks the Mac's language,
/// which need not be the app's, and Apple renamed the pane in macOS 27 and split
/// it in 27.3, so a name printed here would be wrong for someone. The button
/// opens the right pane; the steps say what to do once there.
enum TypingPermissionFlow: Equatable, Sendable {
    /// One switch in a list: through macOS 27.2.
    case oneSwitch
    /// A switch, then a question about how far it reaches: macOS 27.3 and later.
    case switchThenScope

    static func on(_ version: OperatingSystemVersion) -> TypingPermissionFlow {
        if version.majorVersion > 27 { return .switchThenScope }
        if version.majorVersion == 27, version.minorVersion >= 3 { return .switchThenScope }
        return .oneSwitch
    }

    static var current: TypingPermissionFlow {
        on(ProcessInfo.processInfo.operatingSystemVersion)
    }

    /// What to do, in order. The last step is always the same promise: nobody
    /// has to find their own way back.
    func steps(language: AppLanguage? = nil) -> [String] {
        var steps = [
            L10n.tr("Press the button below. System Settings opens.", language: language),
            L10n.tr("Turn on OpenRamble in the list. Your Mac may ask for your password.", language: language),
        ]
        if self == .switchThenScope {
            steps.append(L10n.tr("If your Mac asks how far this goes, allow it for all apps, so you can dictate anywhere.", language: language))
        }
        steps.append(L10n.tr("This window comes back by itself.", language: language))
        return steps
    }
}

/// What the one button on the setup screen does right now.
///
/// The screen asks one thing at a time, so its button is that thing. It is
/// only ever dead while a download is in motion, and the gate's sentence says so.
enum OnboardingSetupAction: Equatable, Sendable {
    /// Ask macOS for the microphone. The system then shows its own question,
    /// so the button says "Continue" and never "Allow".
    case askMicrophone
    /// The question was already answered with no: only System Settings can change it.
    case openMicrophoneSettings
    case openTypingSettings
    /// The repair of a stale permission entry failed; try it again.
    case repairTyping
    case download(megabytes: Int)
    case retryDownload
    /// Work in motion that ends by itself.
    case wait
    case next

    static func current(
        _ conditions: OnboardingConditions,
        microphoneAsked: Bool,
        typingRepairFailed: Bool,
        downloadMegabytes: Int
    ) -> OnboardingSetupAction {
        switch OnboardingSetupTask.current(conditions) {
        case .microphone:
            return microphoneAsked ? .openMicrophoneSettings : .askMicrophone
        case .typing:
            return typingRepairFailed ? .repairTyping : .openTypingSettings
        case .voice:
            switch conditions.modelState {
            case .notInstalled, .repairRequired: return .download(megabytes: downloadMegabytes)
            case .failed: return .retryDownload
            case .downloading, .verifying, .deleting: return .wait
            case .ready: return .next
            }
        case nil:
            return .next
        }
    }

    var title: String {
        switch self {
        case .askMicrophone, .next, .wait: return L10n.tr("Continue")
        case .openMicrophoneSettings, .openTypingSettings: return L10n.tr("Open System Settings")
        case .repairTyping: return L10n.tr("Repair")
        case let .download(megabytes): return L10n.mac("Download · %@ MB", String(describing: megabytes))
        case .retryDownload: return L10n.tr("Try Again")
        }
    }
}

/// Everything else the app does, one picture and one sentence each.
///
/// Onboarding teaches one gesture; this is the page that says what that
/// gesture is the door to. Ordered from what every person will use to what a
/// few will.
enum OnboardingTourTopic: String, CaseIterable, Identifiable, Sendable {
    case cleanUp
    case handsFree
    case words
    case languages
    case editByVoice
    case calls
    case screen
    case files
    case history
    case developers

    var id: Self { self }

    enum Group: Int, CaseIterable, Identifiable, Sendable {
        case dictation
        case recording
        case more

        var id: Self { self }

        func title(language: AppLanguage? = nil) -> String {
            switch self {
            case .dictation: return L10n.tr("Dictation", language: language)
            // Not "Recording": that key is the state ("Recording · 0:12"),
            // and many languages write a state and a thing differently.
            case .recording: return L10n.tr("Recordings", language: language)
            case .more: return L10n.tr("More", language: language)
            }
        }

        var topics: [OnboardingTourTopic] {
            OnboardingTourTopic.allCases.filter { $0.group == self }
        }
    }

    var group: Group {
        switch self {
        case .cleanUp, .handsFree, .words, .languages, .editByVoice: return .dictation
        case .calls, .screen, .files, .history: return .recording
        case .developers: return .more
        }
    }

    var symbol: String {
        switch self {
        case .cleanUp: return "text.badge.checkmark"
        case .handsFree: return "mic"
        case .words: return "character.book.closed"
        case .languages: return "globe"
        case .editByVoice: return "wand.and.stars"
        case .calls: return "person.2"
        case .screen: return "display"
        case .files: return "square.and.arrow.down"
        case .history: return "books.vertical"
        case .developers: return "sparkles"
        }
    }

    func title(language: AppLanguage? = nil) -> String {
        switch self {
        case .cleanUp:
            return OnboardingDemo.cleansUp(language)
                ? L10n.tr("Say it messy", language: language)
                : L10n.tr("Punctuation by itself", language: language)
        case .handsFree: return L10n.tr("Talk hands-free", language: language)
        case .words: return L10n.tr("Teach it your words", language: language)
        case .languages: return L10n.tr("25 languages", language: language)
        case .editByVoice: return L10n.tr("Edit by voice", language: language)
        case .calls: return L10n.tr("Record a call", language: language)
        case .screen: return L10n.tr("Record your screen", language: language)
        case .files: return L10n.tr("Turn files into text", language: language)
        case .history: return L10n.tr("Find what you said", language: language)
        case .developers: return L10n.tr("Terminals and AI apps", language: language)
        }
    }

    /// One sentence, in the words of someone who has never seen the app.
    func detail(_ keys: OnboardingTourKeys, language: AppLanguage? = nil) -> String {
        switch self {
        case .cleanUp:
            return OnboardingDemo.cleansUp(language)
                ? L10n.tr("“Um”, repeated words and “scratch that” disappear by themselves. Nothing else is reworded.", language: language)
                : L10n.tr("Just talk. Punctuation and capital letters arrive by themselves, and your wording stays yours.", language: language)
        case .handsFree:
            return L10n.tr("Press %@ twice and let go. Talk as long as you like, then press it once to finish.", keys.dictation, language: language)
        case .words:
            return L10n.tr("Add names and terms so they are spelled right, and short phrases that turn into full text. They live in Settings, under Dictionary.", language: language)
        case .languages:
            return L10n.tr("Speak any of them. OpenRamble hears which one it is by itself. Hebrew is an extra download in Settings.", language: language)
        case .editByVoice:
            guard let shortcut = keys.editSelection else { return OnboardingTourKeys.setupHint(language: language) }
            return L10n.tr("Select text in any app, press %@ and say what to change. It uses Apple Intelligence on this Mac.", shortcut, language: language)
        case .calls:
            guard let shortcut = keys.recording else { return OnboardingTourKeys.setupHint(language: language) }
            return L10n.tr("Press %@ during any call. You get both sides in writing, with who said what. Nobody joins the call.", shortcut, language: language)
        case .screen:
            guard let shortcut = keys.screenRecording else { return OnboardingTourKeys.setupHint(language: language) }
            return L10n.tr("Press %@ to film your screen, with your camera in a corner if you like. Every word is written down too.", shortcut, language: language)
        case .files:
            return L10n.tr("Drop any audio or video file into History. Click a word to hear that moment.", language: language)
        case .history:
            guard let shortcut = keys.lastTake else { return OnboardingTourKeys.setupHint(language: language) }
            return L10n.tr("Dictations and recordings are kept on this Mac. Search them all with %@, or paste your last words again with %@.", "⌘K", shortcut, language: language)
        case .developers:
            // "Send it" is a spoken command, and those exist in English and Russian.
            let connect = L10n.tr("One click lets Claude, Codex or Antigravity learn your names and publish finished recordings.", language: language)
            guard OnboardingDemo.cleansUp(language) else { return connect }
            return L10n.tr("In a terminal, end with “send it” to press Return.", language: language) + " " + connect
        }
    }
}

/// The person's own shortcuts, as they would read them off the keyboard.
struct OnboardingTourKeys: Equatable, Sendable {
    /// The dictation key as it reads inside a sentence.
    var dictation: String
    /// The same key as it is drawn on a key cap.
    var dictationKeyCap: String
    var editSelection: String?
    var recording: String?
    var screenRecording: String?
    var lastTake: String?

    /// A cleared shortcut is intentionally disabled. Never teach its old
    /// default in the tour or the feature guide.
    static func setupHint(language: AppLanguage? = nil) -> String {
        let selected = language ?? L10n.shared.language
        let path = [
            L10n.tr("Settings", language: selected),
            L10n.tr("General", language: selected),
            L10n.tr("Shortcuts", language: selected),
        ].joined(separator: selected.isRightToLeft ? " ← " : " → ")
        return L10n.mac("Set a shortcut in %@.", path, language: selected)
    }
}

/// Where to find the app once the window is closed, for the place the person
/// chose. It never says which corner: the menu bar's end follows the language.
enum OnboardingHome {
    static func sentence(for presence: AppPresence, language: AppLanguage? = nil) -> String {
        switch presence {
        case .both:
            return L10n.tr("OpenRamble stays in your menu bar, at the top of the screen, and in the Dock.", language: language)
        case .menuBar:
            return L10n.tr("OpenRamble stays in your menu bar, at the top of the screen.", language: language)
        case .dock:
            return L10n.tr("OpenRamble stays in your Dock.", language: language)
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
        case .welcome, .tour, .ready:
            return nil

        case .tryIt:
            if conditions.isReplay || conditions.trialSucceeded { return nil }
            if let refusal = conditions.dictationRefusal { return refusal }
            return L10n.tr("Say a few words first, or press “Skip”.")

        case .setup:
            // Permissions and the local model are one setup job.
            switch (conditions.microphoneGranted, conditions.accessibilityGranted) {
            case (true, true): break
            case (false, false): return L10n.tr("Two permissions to go: the microphone, then typing.")
            case (false, true): return L10n.tr("The microphone is still off for OpenRamble.")
            case (true, false): return L10n.tr("One permission to go: typing.")
            }

            switch conditions.modelState {
            case .ready: return nil
            case .notInstalled: return L10n.tr("Download the speech model first. Without it OpenRamble cannot understand speech.")
            case .downloading: return L10n.tr("The speech model is still downloading.")
            case .verifying: return L10n.tr("The download is being checked.")
            case .repairRequired: return L10n.tr("The speech model is damaged. Download it again.")
            case .failed: return L10n.tr("The download stopped. Try again.")
            case .deleting: return L10n.tr("The speech model is being removed.")
            }
        }
    }

    /// Why the screen's one button is dead, or `nil` when pressing it does
    /// something.
    ///
    /// On setup the button is the task in hand (ask, open System Settings,
    /// download), so it is alive whenever there is something the person can
    /// do, and dead only while work is in motion. Everywhere else the button
    /// moves on, and the gate decides.
    static func buttonBlockReason(
        step: OnboardingStep,
        conditions: OnboardingConditions,
        setupAction: OnboardingSetupAction,
        isRepairingTyping: Bool
    ) -> String? {
        guard step == .setup, !conditions.isDictationBusy else {
            return blockReason(step: step, conditions: conditions)
        }
        if isRepairingTyping, OnboardingSetupTask.current(conditions) == .typing {
            return L10n.tr("Removing the old entry and relaunching OpenRamble.")
        }
        guard setupAction == .wait else { return nil }
        return blockReason(step: step, conditions: conditions)
    }

    /// Setup moves on by itself the moment its last item lands, so a person
    /// coming back from System Settings is not left looking for a button.
    /// Only when it completes under their eyes: never on a replay, never when
    /// they walked back to a finished screen, and never while this screen
    /// still offers something (the optional Hebrew model).
    static func leavesSetupByItself(
        step: OnboardingStep,
        wasComplete: Bool,
        isComplete: Bool,
        isReplay: Bool,
        hasOffer: Bool
    ) -> Bool {
        step == .setup && !wasComplete && isComplete && !isReplay && !hasOffer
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
