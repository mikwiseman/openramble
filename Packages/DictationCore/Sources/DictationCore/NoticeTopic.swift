/// What a message is about, and whether the small window says it.
///
/// This is the whole list, and `place` is the only answer. The window speaks while it listens and
/// writes, when words did not arrive, when a guess can be taken back, and when the person has to do
/// something. It praises nothing and offers nothing. One dictation has one message at most, and the
/// next dictation takes it away. A new message gets its own case here before it gets words.
///
/// What Ramble's own window shows has a `page`.
public enum NoticeTopic: String, Sendable, CaseIterable {
    // The key was pressed, and nothing can begin.
    case typingIsOff, microphoneIsOff, modelIsMissing, modelIsBroken, modelIsLoading

    // The words did not arrive.
    case tooShort, noSound, tooQuiet, tooDark, notYou, nothingRecognized
    /// "Only me" is on and can't compare anybody, so it leaves everything out until that is repaired.
    case voiceNotChecked
    case microphoneStopped, diskIsFull, notWrittenDown
    /// Nobody wrote it down, and its sound is gone, too.
    case speechIsLost

    // The words wait for a click.
    case notPasted, copied, editFailed
    /// Pasted, and nothing said that they arrived: a second paste may write them twice.
    case mayBeThere
    /// Somebody tried the key in Ramble's own window, where the words stand already.
    case triedInRamble
    case nothingSelected, notCopied

    // The words arrived.
    case pasted, returnNotPressed
    /// Ramble guessed, so for a moment they can be taken back.
    case guess
    case undoByHand
    /// The sound has a hole, or ended before the person did.
    case cutOut, stoppedEarly
    /// The words are in the app, or wait, and Ramble could not keep them.
    case notSaved
    /// What had been copied before is gone.
    case clipboardIsLost

    // The person did something, and this is the answer.
    case cancelled, saved
    case switched, switchedWithMore, louderMicrophone
    /// An AI app asked something, and has the answer now.
    case answered
    case nothingToContinue

    // Keys that work in every app, and this is the answer.
    case nothingDictated, cannotRewrite, bookmarked
    /// The iPhone sent words, and they are on the clipboard.
    case fromIPhone
    /// The recording that somebody asked for doesn't run, or misses a voice.
    case recordingTrouble
    /// A recording ended by itself, or could not be saved. Whoever left the desk finds it on Home, too.
    case recordingCutShort

    // Only the journal hears of it.
    case terminalNotPaused

    // Ramble's own window says it. The small one never does.
    /// It stands there for as long as it is so: on Home's card, or on the page about the screen.
    case standsInRamble
    /// What Ramble found when it was opened, or did with what was there.
    case foundAtStart
    /// The list of dictations could not be read. It is mended by then, so nothing else tells of it.
    case historyWasDamaged
    /// The page about it has a line of its own for this.
    case dictionary, setting
    /// The answer to a click, and whatever else Ramble says there.
    case answer

    /// Nobody said what it is about. `AppState.notify` takes it for an `answer`, so the app shows none.
    case other

    public enum Place: Equatable, Sendable {
        /// Not in the small window. A page of Ramble shows it, or the journal keeps it.
        case nowhere
        /// Only VoiceOver says it: whoever sees the screen knows already, or reads it in Ramble.
        case aloud
        /// One sentence, for so long.
        case line(Duration)
        /// The same with something to press, or for `guess` nothing but that.
        case button(Button, Duration)
        /// The words themselves wait there, with buttons of their own (`WaitingWords`).
        case card
    }

    public enum Button: Sendable {
        case openRamble, turnItUp, undo
    }

    public var place: Place {
        switch self {
        case .typingIsOff, .microphoneIsOff, .modelIsMissing, .modelIsBroken, .voiceNotChecked: .button(.openRamble, .seconds(10))
        case .tooQuiet: .button(.turnItUp, .seconds(10))
        // To read a sentence and to see that it's wrong.
        case .guess: .button(.undo, .seconds(8))

        case .modelIsLoading, .tooShort, .noSound, .tooDark, .notYou, .nothingRecognized,
             .microphoneStopped, .diskIsFull, .notWrittenDown, .speechIsLost,
             .nothingSelected, .notCopied, .undoByHand, .cutOut, .stoppedEarly, .notSaved, .clipboardIsLost,
             .nothingToContinue, .nothingDictated, .cannotRewrite, .bookmarked, .fromIPhone,
             .recordingTrouble, .recordingCutShort, .other: .line(.seconds(4))
        case .switched: .line(.seconds(2))
        case .louderMicrophone: .line(.seconds(3))
        case .switchedWithMore, .answered: .line(.seconds(5))

        case .notPasted, .copied, .editFailed, .mayBeThere: .card

        case .pasted, .saved, .cancelled, .triedInRamble,
             .standsInRamble, .foundAtStart, .historyWasDamaged, .dictionary, .setting, .answer: .aloud
        case .returnNotPressed, .terminalNotPaused: .nowhere
        }
    }

    /// Where Ramble's own window shows it.
    public enum Page: Sendable {
        /// For a moment, on the page that the person has before them.
        case overRecord
        /// Until somebody has read it.
        case home
    }

    public var page: Page? {
        switch self {
        case .dictionary, .setting, .answer: .overRecord
        case .foundAtStart, .historyWasDamaged, .recordingCutShort: .home
        default: nil
        }
    }

    public var button: Button? {
        if case let .button(button, _) = place { button } else { nil }
    }

    /// How long it stands there by itself. A card has no time of its own.
    public var duration: Duration? {
        switch place {
        case let .line(duration), let .button(_, duration): duration
        case .nowhere, .aloud, .card: nil
        }
    }

    /// What became of one dictation never covers the next one. Where words did not arrive, or something
    /// is lost, it is said once the next one is over. The rest stands in Ramble.
    public var outlastsTheNextTake: Bool {
        switch self {
        case .noSound, .tooQuiet, .tooDark, .notYou, .voiceNotChecked, .nothingRecognized, .microphoneStopped,
             .diskIsFull, .notWrittenDown, .speechIsLost, .cutOut, .stoppedEarly, .notSaved, .clipboardIsLost: true
        default: false
        }
    }

    /// Permanent data or clipboard loss, which must not be overwritten or dropped by routine earlier-take notices.
    public var isPermanentLoss: Bool {
        self == .speechIsLost || self == .clipboardIsLost
    }
}
