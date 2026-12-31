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
    /// The last dictation, on the clipboard. It went with the short menu of
    /// 0.65, and it was missed: words are often needed a second time.
    case copyLast
    case microphonePicker
    /// "Only me" and "Read my lips". One click, beside the microphone, because
    /// all three answer what this Mac goes by.
    case turn(MainSwitch)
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
///   can be retried in place. Audio that was kept has a row while there is
///   any: every notice about it says that it is here, and on Home it can be put
///   away. It goes within seven days, and the row with it. After a
///   recovery-storage fault, when safe cleanup cannot be persisted, the row
///   stays until that is resolved: hiding voice data would break the privacy
///   promise.
/// - At rest the menu is six rows, and one more where there are lips to read:
///   the last dictation to copy, a recording to start, what is being listened to,
///   and the way into the window or out of the app. Settings, a recording of the
///   screen and everything else that was said are in the window, one click further.
/// - A row above those is something that needs the person: words that
///   could not land, an unfinished dictation, kept audio, setup, a new voice.
///   It goes when it is dealt with. Settings has a row only then too, while
///   setup is not done, and it opens at what is missing.
/// - While a recording runs, the rows are what can be done to it: pause, mark
///   the moment, stop.
enum MenuSections {
    /// Number of recent takes kept in memory for paste/copy actions and history sync.
    static let retainedTakeLimit = 3

    static func sections(
        state: DictationState,
        isDictationReady: Bool,
        wordsAreWaiting: Bool,
        recoveryStorageFaulted: Bool,
        recoveredRecordings: Int = 0,
        takes: Int,
        take: Int? = nil,
        recordingState: AppState.MeetingState = .idle,
        hasVoiceUpgrade: Bool = false,
        switches: [MainSwitch] = [],
        pendingRecoveryDrafts: Int = 0,
        isTypingProtected: Bool = false
    ) -> [[MenuRow]] {
        var sections: [[MenuRow]] = []
        if state == .idle, hasVoiceUpgrade {
            sections.append([.voiceUpgrade])
        }
        if state == .idle, pendingRecoveryDrafts > 0 {
            sections.append([.recoverDrafts])
        }
        // Ready is the usual state and says nothing. A line is worth its row
        // when a session runs, when words wait, when setup is not done, or when
        // macOS Secure Input is blocking the dictation key.
        if state != .idle || wordsAreWaiting || (recordingState == .idle && (!isDictationReady || isTypingProtected)) {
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
            // Words that landed are in the window, and the last ones can be
            // copied below. Only words that did not land have this row.
            if let take = take ?? (wordsAreWaiting && takes > 0 ? 0 : nil) {
                sections.append([.take(take)])
            }
            if recoveryStorageFaulted || recoveredRecordings > 0 {
                sections.append([.revealRecoveredRecordings])
            }
            if recordingState == .idle {
                sections.append([.copyLast, .startRecording])
                sections.append([.microphonePicker] + switches.map(MenuRow.turn))
            }
        }

        sections.append([.openRamble, .quit])
        return sections
    }
}
