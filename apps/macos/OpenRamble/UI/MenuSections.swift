import DictationCore

/// A row the menu can offer. `setupHints` expands to several controls in the
/// view; as policy it is one unit that appears and disappears whole.
enum MenuRow: Hashable {
    case statusLine
    case voiceUpgrade
    case stopAndInsert
    case cancelDictation
    case setupHints
    case finishSetup
    /// One of the newest takes, by its first words: a click pastes it where
    /// the person is, and Option-click copies it. The first is the last take.
    /// Paste, Copy and Recent Dictations were three answers to one question;
    /// a short list of the words themselves is the one answer.
    case take(Int)
    case revealRecoveredRecordings
    case recordingLine
    case startRecording
    case startScreenRecording
    case microphonePicker
    /// Whether only the owner's words are written. One click, beside the
    /// microphone, because both answer what this Mac is listening to.
    case onlyMyVoice
    case recoverDrafts
    case pauseRecording
    case resumeRecording
    case markMoment
    case stopRecording
    case openRamble
    /// Only while setup is not done. Settings is a page of the window, and ⌘,
    /// opens it there.
    case settings
    case quit
}

/// Which rows the menu offers in each state — as data, so the whole matrix is
/// testable without rendering a menu.
///
/// The shape of the answer is sections: the view joins them with dividers.
/// Design rules the matrix encodes:
/// - While a session runs, the menu is about the session. Nothing else can be
///   acted on anyway, and a short menu is read faster mid-dictation.
/// - Transcribing is seconds and cannot be meaningfully cancelled from a menu
///   that takes longer to open; Escape still works.
/// - Recognized text recovery and retained audio are different promises. Text
///   can be retried in place; audio is announced by the failure notice the
///   moment it is kept and lives behind a row in Settings afterwards. The menu
///   itself stays about dictation — a permanent "Recovered Recordings (2)…"
///   row read as unexplained debris, not as care. The single exception is a
///   recovery-storage fault: when safe cleanup cannot be persisted, hiding
///   retained voice data would break the privacy promise, so that state keeps
///   its menu row until it is resolved.
/// - At rest the menu is six rows: what can be started, what is being listened
///   to, and the way into the window or out of the app. Settings and everything
///   that was said are in the window, one click further.
/// - A row above those six is something that needs the person: words that
///   could not land, an unfinished dictation, setup, a new voice. It goes
///   when it is dealt with. Settings has a row only then too, while setup is
///   not done, and it opens at what is missing.
/// - While a recording runs, the rows are what can be done to it: pause, mark
///   the moment, stop.
enum MenuSections {
    /// One visible row: "Paste last dictation" with no quoted text.
    static let takeLimit = 1
    /// Number of recent takes kept in memory for paste/copy actions and history sync.
    static let retainedTakeLimit = 3

    static func sections(
        state: DictationState,
        isDictationReady: Bool,
        wordsAreWaiting: Bool,
        recoveryStorageFaulted: Bool,
        takes: Int,
        recordingState: AppState.MeetingState = .idle,
        hasVoiceUpgrade: Bool = false,
        canTellVoicesApart: Bool = false,
        pendingRecoveryDrafts: Int = 0
    ) -> [[MenuRow]] {
        var sections: [[MenuRow]] = []
        if state == .idle, hasVoiceUpgrade {
            sections.append([.voiceUpgrade])
        }
        if state == .idle, pendingRecoveryDrafts > 0 {
            sections.append([.recoverDrafts])
        }
        // Ready is the usual state and says nothing. A line is worth its row
        // when a session runs, when words wait, or when setup is not done.
        if state != .idle || wordsAreWaiting || (recordingState == .idle && !isDictationReady) {
            sections.append([.statusLine])
        }

        // A recording is orthogonal to a dictation — both can be true — so
        // its section comes first and stays whatever the session does. The
        // stop row is here because the window may be closed and the HUD
        // hidden; the menu is the one place that is always reachable.
        switch recordingState {
        case .idle: break
        case .starting, .stopping:
            sections.append([.recordingLine])
        case .recording:
            sections.append([.recordingLine, .pauseRecording, .markMoment, .stopRecording])
        case .paused:
            sections.append([.recordingLine, .resumeRecording, .markMoment, .stopRecording])
        }

        switch state {
        case .preparing, .listening:
            sections.append([.stopAndInsert, .cancelDictation])
        case .transcribing, .inserting:
            break
        case .idle:
            if !isDictationReady {
                sections.append([.setupHints, .finishSetup, .settings])
            }
            // Words that landed are in the window. Only words that did not are here.
            if wordsAreWaiting, takes > 0 {
                sections.append((0..<min(takes, takeLimit)).map(MenuRow.take))
            }
            if recoveryStorageFaulted {
                sections.append([.revealRecoveredRecordings])
            }
            if recordingState == .idle {
                sections.append([.startRecording, .startScreenRecording])
                sections.append([.microphonePicker] + (canTellVoicesApart ? [.onlyMyVoice] : []))
            }
        }

        sections.append([.openRamble, .quit])
        return sections
    }
}
