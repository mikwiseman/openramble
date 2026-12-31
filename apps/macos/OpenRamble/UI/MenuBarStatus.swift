import DictationCore
import LocalASR
import SwiftUI

/// What the icon is signalling right now.
enum MenuBarActivity: Equatable {
    case hidden
    case recording
}

/// Six static status marks, each readable without colour.
/// Listening and recording use live red; the other four follow the menu bar tint.
enum MenuBarPicture: Equatable, CaseIterable {
    case ready
    case turningOn
    case listening
    case recording
    case writing
    case needsYou

    var assetName: String {
        switch self {
        case .ready: return "menubar-ready"
        case .turningOn: return "menubar-turning-on"
        case .listening: return "menubar-listening"
        case .recording: return "menubar-recording"
        case .writing: return "menubar-writing"
        case .needsYou: return "menubar-needs"
        }
    }

    var usesOriginalColors: Bool {
        self == .listening || self == .recording
    }
}

/// The menu bar identity and what it says about the current app state.
///
/// The icon is the only permanent presence of the application on the screen.
/// A picture without a description does not exist at all for a blind person,
/// so each picture is paired with a state-specific accessibility label below.
enum MenuBarStatus {
    /// `isRecordingMeeting`: a meeting or voice note is being recorded. That
    /// is the microphone capturing, so it wears the same red as dictation.
    static func activity(state: DictationState, isRecordingMeeting: Bool = false) -> MenuBarActivity {
        switch state {
        // No dot until audio is actually being captured: the red dot must
        // never lie about the microphone, and the overlay already answers the
        // key press instantly.
        case .listening: return .recording
        case .idle, .preparing, .transcribing, .inserting:
            return isRecordingMeeting ? .recording : .hidden
        }
    }

    /// The menu's line about a running recording. Computed when the menu is
    /// built — no clock lives in the menu bar.
    static func recordingLine(
        isPaused: Bool,
        duration: TimeInterval,
        isDegraded: Bool = false,
        microphoneMissing: Bool = false
    ) -> String {
        let line = "\(isPaused ? L10n.tr("Paused") : L10n.tr("Recording")) · \(RecordingTime.clock(duration))"
        guard !isPaused else { return line }
        if microphoneMissing, isDegraded { return line + " · " + L10n.mac("no sound coming in") }
        if microphoneMissing { return line + " · " + L10n.mac("not your microphone") }
        if isDegraded { return line + " · " + L10n.mac("only your microphone") }
        return line
    }

    /// Which picture the menu bar shows.
    ///
    /// Listening means audio is captured, never before: the capsule already
    /// answers the key press. `recordingIsDegraded`, a meeting whose other
    /// side is not arriving, needs you: the audio is safe, half of it is
    /// missing, and one change can still fix the rest of the meeting.
    /// Listening there would say everything is fine.
    ///
    /// `isPaused`: a hands-free dictation that waits. It wears the open ring, the sign for "doesn't
    /// hear you", as while the microphone turns on.
    static func picture(
        state: DictationState,
        isPaused: Bool = false,
        isRecordingMeeting: Bool = false,
        needsAttention: Bool = false,
        recordingIsDegraded: Bool = false
    ) -> MenuBarPicture {
        if recordingIsDegraded { return .needsYou }
        if state == .listening, !isPaused { return .listening }
        if isRecordingMeeting { return .recording }
        switch state {
        case .preparing, .listening: return .turningOn
        case .transcribing, .inserting: return .writing
        case .idle: return needsAttention ? .needsYou : .ready
        }
    }

    /// Does setup wait on the person right now?
    ///
    /// True only for states a click can advance: a permission to grant, a
    /// download to start, a repair to confirm. Work in progress — downloading,
    /// verifying, deleting, repairing, engine warm-up — is the app's job, and
    /// showing "attention" for it would train people to ignore the dot.
    static func setupNeedsUserAction(
        accessibilityState: AccessibilityPermissionState,
        microphoneGranted: Bool,
        modelState: ModelState
    ) -> Bool {
        if !microphoneGranted { return true }
        switch accessibilityState {
        case .denied, .waitingForSettings, .failed:
            return true
        case .repairing, .granted:
            break
        }
        switch modelState {
        case .notInstalled, .repairRequired, .failed:
            return true
        case .downloading, .verifying, .deleting, .ready:
            return false
        }
    }

    /// Icon description. Starts with the application name: there are many
    /// icons in the menu bar, and "recording in progress" says nothing
    /// without the owner.
    static func accessibilityLabel(
        state: DictationState,
        isPaused: Bool = false,
        isDictationReady: Bool,
        wordsAreWaiting: Bool = false,
        isRecordingMeeting: Bool = false,
        recordingIsDegraded: Bool = false,
        microphoneMissing: Bool = false
    ) -> String {
        if isRecordingMeeting, microphoneMissing {
            return L10n.tr("Ramble: recording, but not your microphone")
        }
        if isRecordingMeeting, recordingIsDegraded {
            return L10n.tr("Ramble: recording, but not the others in the call")
        }
        switch state {
        // Also before the microphone hears. Where a recording goes on, only the dictation rests, and
        // "paused" would say that of both.
        case .preparing where isPaused, .listening where isPaused:
            return isRecordingMeeting ? L10n.tr("Ramble: recording") : L10n.tr("Ramble: paused")
        case .listening: return L10n.tr("Ramble: listening")
        case .transcribing: return L10n.tr("Ramble: writing")
        case .inserting: return L10n.tr("Ramble: inserting text")
        case .preparing: return L10n.tr("Ramble: turning on the microphone")
        case .idle:
            if isRecordingMeeting {
                return L10n.tr("Ramble: recording")
            }
            // The dot on the icon must also sound for VoiceOver: a picture
            // without words does not exist for the blind.
            if wordsAreWaiting {
                return L10n.tr("Ramble: words waiting")
            }
            return isDictationReady
                ? L10n.tr("Ramble: ready to dictate")
                : L10n.tr("Ramble: setup needed")
        }
    }

    /// The first line of the menu is also an explanation of what to do.
    ///
    /// It talks about words that wait before it talks about the key. The take
    /// block holds them where the person works; the menu is the backstop, and
    /// the last take sits right below this line.
    static func statusLine(
        state: DictationState,
        isDictationReady: Bool,
        isHandsFreeActive: Bool,
        isPaused: Bool = false,
        hotkeyTitle: String,
        waitingLine: String? = nil,
        voiceLockActive: Bool = false,
        isTypingProtected: Bool = false
    ) -> String {
        switch state {
        case .idle:
            // The block where the person works says this already. The menu
            // repeats it for whoever came here first.
            if let waitingLine { return waitingLine }
            // The idle line teaches the one gesture the app has. "Ready"
            // alone told a new person nothing about what to do next.
            guard isDictationReady else { return L10n.tr("Setup needed") }
            if isTypingProtected {
                return L10n.tr("macOS blocks typing right now, as in password fields.")
            }
            if voiceLockActive {
                return L10n.mac("Ready · Only me · Hold %@", String(describing: hotkeyTitle))
            }
            return L10n.mac("Ready. Hold %@ and speak.", String(describing: hotkeyTitle))
        case .preparing: return L10n.tr("Turning on the microphone")
        case .listening:
            if isPaused { return L10n.mac("Paused. Press %@ to finish.", String(describing: hotkeyTitle)) }
            // In hands-free mode the key is released and recording continues.
            // Not saying so leaves the person with a live microphone and the
            // belief that it is already off.
            return isHandsFreeActive
                ? L10n.mac("Listening. Press %@ to finish.", String(describing: hotkeyTitle))
                : L10n.tr("Listening")
        case .transcribing, .inserting: return L10n.mac("Writing")
        }
    }
}
