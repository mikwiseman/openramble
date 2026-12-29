import Foundation

/// Pure state machine for the unified voice-and-whisper lesson flow on `VoicePage`,
/// plus the one quiet rule for whether Settings → "My voice" notes a missing whisper.
///
/// One flow:
/// - Opening for the spoken lesson starts on `.spoken`.
/// - When the spoken lesson finishes aloud, the page ALWAYS stays on `.spoken`
///   taught first so the real `CafeVisit` audio proof is shown and playable —
///   never silently auto-jumping past it to whisper.
/// - From the spoken taught screen, choosing "Add my whisper" calls
///   `continueToWhisper()`, moving to `.whisper(afterSpoken: true)`.
/// - "Later" (from ready, listening, or a failed whisper attempt) and a whisper that is
///   taught both lead back to the spoken taught screen.
/// - Any whisper failure (denied microphone, missing microphone, save failure,
///   acoustic rejection, or cancellation) leaves the spoken voice untouched.
/// - Opening directly for a whisper (from Settings → "My voice" or from the
///   post-take whisper card) starts on `.whisper(afterSpoken: false)`.
///   If that person taps "Read aloud first", completing spoken returns to whisper.
public struct VoiceLessonFlow: Sendable, Equatable {
    public enum Step: Sendable, Equatable {
        case spoken
        /// Whisper step. `afterSpoken` is `true` when entered right after
        /// finishing the spoken voice lesson in the same session.
        case whisper(afterSpoken: Bool)
        case otherLanguage
    }

    public enum Exit: Sendable, Equatable {
        /// Close the lesson page keeping the spoken voice enabled.
        case leaveKeepingVoice
        /// Return to the spoken taught screen without closing the page.
        case returnToSpoken
    }

    public enum SpokenCompletionAction: Sendable, Equatable {
        /// Return directly to the whisper step (only when the user opened
        /// directly for whisper and chose "Read aloud first").
        case advanceToWhisper
        /// Stay on the spoken taught screen so `CafeVisit` audio proof shows first.
        case stayOnSpokenTaught
    }

    public private(set) var step: Step
    /// True once the spoken lesson actually started listening on this page
    /// (distinguishes finishing the spoken lesson from opening directly
    /// to an already-completed screen or café preview).
    public private(set) var didListenSpoken: Bool
    /// True once a spoken lesson finished aloud in this session.
    public private(set) var didCompleteSpoken = false
    /// True when the page was opened specifically for an extra mark.
    public let openedDirectlyForExtra: Bool
    /// The last page of the voice lesson says that the whisper is known now, too.
    public private(set) var hasLearnedWhisper = false

    public init(requestedExtra: VoiceLockExtraMark? = nil, knowsVoice: Bool = false) {
        if let requestedExtra, knowsVoice {
            self.openedDirectlyForExtra = true
            self.didListenSpoken = false
            switch requestedExtra {
            case .whispered:
                self.step = .whisper(afterSpoken: false)
            case .otherLanguage:
                self.step = .otherLanguage
            }
        } else {
            self.openedDirectlyForExtra = false
            self.didListenSpoken = false
            self.step = .spoken
        }
    }

    /// True when the current step is the whisper continuation after
    /// completing the spoken voice lesson in this session.
    public var isWhisperContinuation: Bool {
        step == .whisper(afterSpoken: true)
    }

    /// True when the current step is any whisper step (continuation or direct).
    public var isWhisperStep: Bool {
        if case .whisper = step { return true }
        return false
    }

    /// Records that the spoken lesson began listening (or `Start` / `Read it again`
    /// was pressed on the spoken step).
    public mutating func markSpokenListening() {
        guard step == .spoken else { return }
        didListenSpoken = true
    }

    /// Resets spoken listening tracking when the user explicitly starts a fresh
    /// spoken lesson via "Read it again" or "Read aloud first".
    public mutating func restartSpoken() {
        hasLearnedWhisper = false
        didCompleteSpoken = false
        step = .spoken
        didListenSpoken = true
    }

    /// Explicit user action after seeing the spoken taught / café proof screen:
    /// advance to whisper as a continuation of this session's spoken read.
    public mutating func continueToWhisper() {
        hasLearnedWhisper = false
        didListenSpoken = false
        step = .whisper(afterSpoken: true)
    }

    /// Moves to an explicit extra mark step (for example clicking "Add my whisper"
    /// on an already-known profile or "Other language").
    public mutating func openExtra(_ mode: VoiceLockExtraMark) {
        hasLearnedWhisper = false
        didListenSpoken = false
        switch mode {
        case .whispered:
            step = .whisper(afterSpoken: didCompleteSpoken)
        case .otherLanguage:
            step = .otherLanguage
        }
    }

    /// Decides what happens when the spoken teaching state reaches `.completed`.
    ///
    /// Normal spoken teaching ALWAYS stays on `.spoken` taught first so
    /// `CafeVisit` audio proof is rendered and playable (never auto-jumping past it).
    /// Only when the page was opened directly for whisper and the user tapped
    /// "Read aloud first" does completing spoken advance straight back to whisper.
    public mutating func spokenCompleted(
        knowsVoice: Bool,
        hasWhisperedMark: Bool,
        isVoiceFromDictations: Bool,
        isOver: Bool = false
    ) -> SpokenCompletionAction {
        guard step == .spoken,
              didListenSpoken,
              knowsVoice,
              !isVoiceFromDictations,
              !isOver else {
            return .stayOnSpokenTaught
        }
        didListenSpoken = false
        didCompleteSpoken = true
        guard openedDirectlyForExtra, !hasWhisperedMark else {
            return .stayOnSpokenTaught
        }
        step = .whisper(afterSpoken: true)
        return .advanceToWhisper
    }

    /// The whisper is taught. After the spoken lesson the page goes on to that one's
    /// last page; where the whisper was asked for, it has its own, which can read the
    /// recording that brought the person here.
    /// - Returns: whether it goes on.
    public mutating func whisperCompleted() -> Bool {
        guard isWhisperContinuation, !openedDirectlyForExtra else { return false }
        step = .spoken
        hasLearnedWhisper = true
        return true
    }

    /// Decides what happens when the user clicks "Later" (on a whisper step) or
    /// "Skip" (on another extra mark). The spoken voice stays as it is.
    public mutating func dismissExtraStep() -> Exit {
        switch step {
        case .spoken:
            return .leaveKeepingVoice
        case .whisper(afterSpoken: true):
            step = .spoken
            return .returnToSpoken
        case .whisper(afterSpoken: false):
            if openedDirectlyForExtra {
                return .leaveKeepingVoice
            }
            step = .spoken
            return .returnToSpoken
        case .otherLanguage:
            if openedDirectlyForExtra {
                return .leaveKeepingVoice
            }
            step = .spoken
            return .returnToSpoken
        }
    }

    /// Pure rule for Settings → "My voice": true when the person already taught
    /// their spoken voice and the whisper mark is still missing.
    public static func showsMissingWhisperHint(
        isDiarizationModelAvailable: Bool,
        isVoiceModelMissing: Bool,
        knowsVoice: Bool,
        hasWhisperedMark: Bool
    ) -> Bool {
        isDiarizationModelAvailable && !isVoiceModelMissing && knowsVoice && !hasWhisperedMark
    }
}
