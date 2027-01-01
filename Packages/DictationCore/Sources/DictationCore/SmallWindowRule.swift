/// How much a saying matters in the small window. What matters less never covers what matters more.
public enum SmallWindowWeight: Int, CaseIterable, Comparable, Sendable {
    /// Not there: a page of Ramble says it, or only VoiceOver, or nobody has to.
    case nowhere
    /// Good to know, and gone by itself.
    case quiet
    /// The key was let go at once, or next to nothing reached the microphone.
    case unheard
    /// Something went wrong, and the person has to know.
    case failure

    public static func < (one: Self, other: Self) -> Bool { one.rawValue < other.rawValue }
}

extension NoticeTopic {
    /// Which of two messages wins. Words that wait are no message: see `SmallWindowRule.hold`.
    public var weight: SmallWindowWeight {
        switch self {
        case .typingIsOff, .microphoneIsOff, .modelIsMissing, .modelIsBroken, .modelIsLoading,
             .noSound, .tooDark, .notYou, .voiceNotChecked, .nothingRecognized,
             .microphoneStopped, .diskIsFull, .notWrittenDown, .speechIsLost, .cutOut, .stoppedEarly, .notSaved,
             .clipboardIsLost, .undoByHand, .notCopied, .nothingSelected, .nothingToContinue,
             .nothingDictated, .cannotRewrite, .recordingTrouble, .recordingCutShort, .other: .failure
        case .tooShort, .tooQuiet: .unheard
        case .guess, .switched, .switchedWithMore, .louderMicrophone, .answered, .bookmarked, .fromIPhone: .quiet
        case .notPasted, .copied, .editFailed, .mayBeThere, .triedInRamble,
             .pasted, .saved, .cancelled, .returnNotPressed, .terminalNotPaused,
             .standsInRamble, .foundAtStart, .historyWasDamaged, .dictionary, .setting, .answer: .nowhere
        }
    }
}

extension DictationNotice {
    /// Where nobody said what it is about, good news covers nothing.
    public var weight: SmallWindowWeight { topic == .other && kind == .info ? .quiet : topic.weight }
}

/// Decides alone what the small window says, one thing at a time.
///
/// A new take clears it, and what was cleared or covered never comes back. While somebody speaks,
/// it says only what became of this very take. Two things may wait. Words that need a click stay
/// until whoever owns them takes them away, because without the window nobody could answer them.
/// A loss waits until the window is free. A routine message about an earlier take belongs only to the next one.
///
/// It knows nothing of words, looks or clocks.
public struct SmallWindowRule<Saying: Equatable>: Equatable {
    public enum Take: Equatable, Sendable {
        case none
        /// The microphone is opening or open.
        case speaking
        /// It has closed, and the words are on their way.
        case writing
        /// Progress is hidden. A paste failure may still need the window.
        case inserting
    }

    public struct Said: Equatable {
        /// Whoever counts the seconds of a saying ends this very one, never the next.
        public let id: UInt64
        public let saying: Saying
    }

    private struct Owed: Equatable {
        let saying: Saying
        let isPermanent: Bool
        var passedAFinish: Bool
    }

    public private(set) var take = Take.none
    private var brief: Said?
    private var weight = SmallWindowWeight.nowhere
    private var words: Said?
    private var owed: Owed?
    private var lastID: UInt64 = 0

    public init() {}

    /// What the window says, or `nil` where it shows the take or nothing at all.
    public var said: Said? { brief ?? (take == .none ? words : nil) }

    /// The words that need a click, also while something else is said.
    public var held: Saying? { words?.saying }

    public var isShown: Bool { take == .speaking || take == .writing || said != nil }

    /// The microphone opens, or is open.
    public mutating func begin() {
        take = .speaking
        clear()
        if let owed, !owed.isPermanent, owed.passedAFinish {
            self.owed = nil
        }
    }

    /// The key was let go.
    public mutating func write() {
        take = .writing
        clear()
    }

    /// Hide progress without announcing an earlier failure before this paste finishes.
    public mutating func insert() {
        take = .inserting
        // The next microphone may already have failed. Starting the
        // earlier paste must not cut short the warning about that failure.
        if weight < .failure { clear() }
    }

    /// The words are in, or there are none.
    public mutating func finish() {
        take = .none
        sayWhatIsOwed()
        owed?.passedAFinish = true
    }

    /// Whether it is said now. After `false` nobody has to wait for it on the screen.
    @discardableResult
    public mutating func say(_ saying: Saying, _ weight: SmallWindowWeight, ofThisTake: Bool = false) -> Bool {
        guard weight != .nowhere else { return false }
        if take != .none, !ofThisTake {
            if weight == .failure { owed = Owed(saying: saying, isPermanent: true, passedAFinish: false) }
            // Once the microphone has closed, the app may tell what a take did before the window has
            // heard that it is over.
            if weight == .failure || take == .speaking { return false }
        }
        guard weight == .failure || words == nil && weight >= self.weight else { return false }
        put(saying, weight)
        return true
    }

    /// Something is lost, or an earlier take had no words, and it can wait until the window says nothing else.
    public mutating func owe(_ saying: Saying, isPermanent: Bool = true) {
        if let current = owed, current.isPermanent, !isPermanent { return }
        owed = Owed(saying: saying, isPermanent: isPermanent, passedAFinish: take == .none)
        sayWhatIsOwed()
    }

    /// Words need a click, or say something else about it. Only a failure goes first.
    public mutating func hold(_ saying: Saying) {
        words = Said(id: words?.id ?? nextID(), saying: saying)
        if weight < .failure { clear() }
    }

    /// They were answered, or kept for later.
    public mutating func release() {
        words = nil
        sayWhatIsOwed()
    }

    /// Its seconds are over, or the person has pressed its button.
    public mutating func end(_ id: UInt64) {
        guard brief?.id == id else { return }
        clear()
        sayWhatIsOwed()
    }

    private mutating func sayWhatIsOwed() {
        guard take == .none, !isShown, let owed else { return }
        self.owed = nil
        put(owed.saying, .failure)
    }

    private mutating func put(_ saying: Saying, _ weight: SmallWindowWeight) {
        brief = Said(id: nextID(), saying: saying)
        self.weight = weight
    }

    private mutating func clear() {
        brief = nil
        weight = .nowhere
    }

    private mutating func nextID() -> UInt64 {
        lastID += 1
        return lastID
    }
}
