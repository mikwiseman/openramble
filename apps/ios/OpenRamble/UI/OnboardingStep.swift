import DictationCore
import Foundation

/// The first run on the iPhone: the Mac's five steps, with the keyboard after
/// the first take, because the keyboard is how the iPhone dictates into other
/// apps the way the Mac's key does.
///
/// Each screen asks one thing. Everything that decides what a screen shows or
/// whether its button works lives here, as plain values, so it can be tested
/// without a screen.
enum IOSOnboardingStep: Int, CaseIterable, Sendable {
    case welcome
    case setup
    case tryIt
    case keyboard
    case tour
    case ready

    var next: IOSOnboardingStep? { IOSOnboardingStep(rawValue: rawValue + 1) }
    var previous: IOSOnboardingStep? { IOSOnboardingStep(rawValue: rawValue - 1) }
    var hasPrevious: Bool { previous != nil }
    var isLast: Bool { next == nil }

    /// "1 of 6" without the word "step" VoiceOver reads like two numbers out of nowhere.
    var progressAccessibilityLabel: String {
        let number = (rawValue + 1).formatted(), count = Self.allCases.count.formatted()
        return String(localized: "Step \(number) of \(count)")
    }

    /// The primary button everywhere but setup and the keyboard, whose buttons
    /// are their task's. A label on a block, so lowercase and short.
    func primaryTitle(model: IOSModelProgress, downloadSize: String) -> String {
        switch self {
        case .welcome:
            return downloadsOnContinue(model: model)
                ? String(localized: "Download · \(downloadSize)")
                : String(localized: "Get started")
        case .setup, .tryIt, .keyboard, .tour:
            return String(localized: "Continue")
        case .ready:
            return String(localized: "Done")
        }
    }

    /// The first button starts the download, so it runs underneath the
    /// microphone question instead of after it.
    func downloadsOnContinue(model: IOSModelProgress) -> Bool {
        self == .welcome && (model == .absent || model == .failed)
    }

    /// What pressing the button costs, said under it before it is pressed.
    func costNote(model: IOSModelProgress) -> String? {
        guard downloadsOnContinue(model: model) else { return nil }
        return String(localized: "Download once, then dictate offline.")
    }
}

/// Whether OpenRamble may use the microphone, as iOS answers it.
enum IOSMicrophoneAccess: Sendable {
    case undetermined
    case denied
    case granted
}

/// The voice model as the first run sees it: there, on its way, or stopped.
enum IOSModelProgress: Equatable, Sendable {
    case absent
    case downloading
    /// Checked after the download, read at launch, or being removed: nothing
    /// to do but wait a moment.
    case verifying
    case failed
    case ready
}

/// What the first run knows about the iPhone right now.
struct IOSOnboardingConditions: Equatable, Sendable {
    var microphone: IOSMicrophoneAccess = .undetermined
    var model: IOSModelProgress = .absent
    var isRecording = false
    /// A take with words landed on the try-it screen, or the person skipped it.
    var trialDone = false
    /// The OpenRamble keyboard has opened with Full Access at least once.
    var keyboardReady = false
    /// Opened again from Settings: a tour, not a test. Nothing waits and
    /// nothing moves on by itself.
    var isReplay = false
}

/// The two things setup needs, asked for one at a time, in order of need.
enum IOSOnboardingSetupTask: Int, CaseIterable, Identifiable, Sendable {
    case microphone
    case voice

    var id: Self { self }

    /// The first thing still open, or `nil` when setup is complete.
    static func current(_ conditions: IOSOnboardingConditions) -> IOSOnboardingSetupTask? {
        allCases.first { !$0.isDone(conditions) }
    }

    func isDone(_ conditions: IOSOnboardingConditions) -> Bool {
        switch self {
        case .microphone: return conditions.microphone == .granted
        case .voice: return conditions.model == .ready
        }
    }

    /// Its name in the row of what setup needs.
    var title: String {
        switch self {
        case .microphone: return String(localized: "Microphone")
        case .voice: return String(localized: "Voice model")
        }
    }
}

/// What the setup screen's one button does now.
enum IOSOnboardingSetupAction: Equatable, Sendable {
    /// Lets iOS ask its question about the microphone.
    case askMicrophone
    /// iOS will not ask again: the switch is in Settings.
    case openSettings
    case download
    case retryDownload
    /// The download is running; the button waits with it.
    case wait
    case next

    static func current(_ conditions: IOSOnboardingConditions) -> IOSOnboardingSetupAction {
        switch IOSOnboardingSetupTask.current(conditions) {
        case .microphone:
            return conditions.microphone == .denied ? .openSettings : .askMicrophone
        case .voice:
            switch conditions.model {
            case .absent: return .download
            case .failed: return .retryDownload
            case .downloading, .verifying, .ready: return conditions.isReplay ? .next : .wait
            }
        case nil:
            return .next
        }
    }

    /// Never "allow": the person answers iOS's own question, which follows,
    /// not a button of ours that looks like it.
    func title(downloadSize: String) -> String {
        switch self {
        case .askMicrophone, .wait, .next: return String(localized: "Continue")
        case .openSettings: return String(localized: "Open Settings")
        case .download: return String(localized: "Download · \(downloadSize)")
        case .retryDownload: return String(localized: "Try again")
        }
    }
}

/// Why the primary button is dead, in words shown under it; `nil` when it works.
enum IOSOnboardingGate {
    static func blockReason(step: IOSOnboardingStep, conditions: IOSOnboardingConditions) -> String? {
        if conditions.isRecording {
            return String(localized: "Stop recording to continue.")
        }
        guard !conditions.isReplay else { return nil }
        switch step {
        case .setup:
            guard IOSOnboardingSetupAction.current(conditions) == .wait else { return nil }
            return conditions.model == .verifying
                ? String(localized: "The download is being checked.")
                : String(localized: "The voice model is still downloading.")
        case .tryIt:
            return conditions.trialDone ? nil : String(localized: "Say a few words first, or tap “Skip”.")
        case .welcome, .keyboard, .tour, .ready:
            return nil
        }
    }
}

/// When the walkthrough appears, moves by itself, and offers a way past.
enum IOSOnboardingPolicy {
    /// Only new installs with no takes yet see the walkthrough by themselves.
    /// Existing users updating the app go straight to their takes. One who
    /// left the keyboard step for Settings comes back to it, because iOS ends
    /// the app when Full Access changes.
    static func shouldShowWalkthrough(completed: Bool, existingTakeCount: Int, waitsOnKeyboard: Bool = false) -> Bool {
        waitsOnKeyboard || (!completed && existingTakeCount == 0)
    }

    /// Setup moves on by itself a moment after its last item lands, so nobody
    /// presses "Continue" on a screen that only says "Done". Never on a replay.
    static func advancesBySelf(step: IOSOnboardingStep, conditions: IOSOnboardingConditions) -> Bool {
        step == .setup && !conditions.isReplay && IOSOnboardingSetupTask.current(conditions) == nil
    }

    /// Skip is there where the primary button does not simply move on.
    static func offersSkip(step: IOSOnboardingStep, conditions: IOSOnboardingConditions) -> Bool {
        switch step {
        case .tryIt: return !conditions.trialDone
        case .keyboard: return !conditions.keyboardReady
        case .setup:
            return (conditions.isReplay && IOSOnboardingSetupTask.current(conditions) != nil)
                || conditions.microphone == .denied
        case .welcome, .tour, .ready: return false
        }
    }
}

/// What the first run shows being said and being typed.
///
/// Nothing here may promise more than the iPhone does. Hesitations and spoken
/// corrections are removed for English and Russian speech only, so those two
/// show a messy sentence landing clean; every other language shows what holds
/// for all of them, punctuation and capitals. The interface language stands in
/// for the spoken one, except Hebrew: the iPhone does not hear Hebrew, so a
/// Hebrew sentence being typed would promise what it cannot do. Its demo is
/// English speech, untranslated, and the words around it are Hebrew.
enum IOSOnboardingDemo {
    static func cleansUp(_ language: AppLanguage) -> Bool {
        language == .english || language == .russian
    }

    /// The sentence as it leaves the mouth.
    static func spoken(language: AppLanguage = L10n.shared.language) -> String {
        if language == .hebrew { return "can we meet on wednesday at three" }
        return cleansUp(language)
            ? String(localized: "Um, let’s meet Tuesday. Scratch that. Let’s meet Wednesday.")
            : String(localized: "can we meet on wednesday at three")
    }

    /// The same sentence as it lands on the page.
    static func typed(language: AppLanguage = L10n.shared.language) -> String {
        if language == .hebrew { return "Can we meet on Wednesday at three?" }
        return cleansUp(language)
            ? String(localized: "Let’s meet Wednesday.")
            : String(localized: "Can we meet on Wednesday at three?")
    }

    /// What the try-out suggests saying, in quotation marks.
    static func suggestion(language: AppLanguage = L10n.shared.language) -> String {
        if language == .hebrew { return "“Can we meet on Wednesday at three?”" }
        return cleansUp(language)
            ? String(localized: "“Let’s meet Tuesday. Scratch that. Let’s meet Wednesday.”")
            : String(localized: "“Can we meet on Wednesday at three?”")
    }

    /// The line under the demo and the try-out: what happened to the words.
    static func note(language: AppLanguage = L10n.shared.language) -> String {
        cleansUp(language)
            ? String(localized: "“Um” and “scratch that” disappear by themselves. Your wording stays.")
            : String(localized: "Punctuation and capital letters arrive by themselves.")
    }

    /// Whether the demo's words are English whatever the interface speaks.
    static func isEnglish(language: AppLanguage = L10n.shared.language) -> Bool {
        language == .english || language == .hebrew
    }
}

/// Everything else the iPhone does, once each, for the tour after the keyboard.
enum IOSOnboardingTourTopic: String, CaseIterable, Identifiable, Sendable {
    case cleanUp
    case locked
    case anywhere
    case voiceMessages
    case playback
    case search
    case words
    case rewrite
    case mac
    case languages

    var id: Self { self }

    var title: String {
        switch self {
        case .cleanUp:
            return IOSOnboardingDemo.cleansUp(L10n.shared.language)
                ? String(localized: "Say it messy")
                : String(localized: "Punctuation by itself")
        case .locked: return String(localized: "Keeps listening when locked")
        case .anywhere: return String(localized: "Start from anywhere")
        case .voiceMessages: return String(localized: "Voice messages into text")
        case .playback: return String(localized: "Tap a word to hear it")
        case .search: return String(localized: "Find what you said")
        case .words: return String(localized: "Teach it your words")
        case .rewrite: return String(localized: "Rewrite a take")
        case .mac: return String(localized: "With your Mac")
        case .languages: return String(localized: "25 languages")
        }
    }

    var detail: String {
        switch self {
        case .cleanUp:
            return IOSOnboardingDemo.cleansUp(L10n.shared.language)
                ? String(localized: "“Um”, repeated words and “scratch that” disappear by themselves. Nothing else is reworded.")
                : String(localized: "Just talk. Punctuation and capital letters arrive by themselves, and your wording stays yours.")
        case .locked:
            return String(localized: "Lock the screen or switch apps while you talk. The take carries on, and your words never show on the Lock Screen.")
        case .anywhere:
            return String(localized: "Start a take with the Action button, from Control Center or the Lock Screen, or ask Siri.")
        case .voiceMessages:
            return String(localized: "Share a voice message or a video from Telegram, WhatsApp or Files to OpenRamble to transcribe it offline. You can identify speakers from any take.")
        case .playback:
            return String(localized: "Every take keeps its sound. Tap any word to hear that moment.")
        case .search:
            return String(localized: "Search every take for a word you said. Your takes can show up in Spotlight too.")
        case .words:
            return String(localized: "Add names and terms so they are spelled right, and short phrases that turn into longer text. They are in Settings, under Your Words.")
        case .rewrite:
            return String(localized: "Turn a take into a summary, a list, an email or another language with Apple Intelligence. Your original words are one tap away.")
        case .mac:
            return String(localized: "Open a take on your Mac with Handoff, and bring the words you taught your Mac over with a QR code.")
        case .languages:
            return String(localized: "Speak any of them. OpenRamble hears which one it is by itself.")
        }
    }
}
