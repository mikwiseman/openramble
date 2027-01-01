import Foundation

/// Why the words of a running dictation stay off the screen.
public enum LivePreviewCover: Equatable, Hashable, Sendable {
    /// The text in the window is covered, so nothing of it appears beforehand.
    case coveredText
    /// The words are checked against the voice only when the take is complete.
    case voiceLock
}

/// Decides when the words of a running take are shown, and when display looks
/// may run.
///
/// Pure: settings, pointer transitions, and time go in; what the window shows
/// and whether looks may run come out.
///
/// - With "Show words while I talk" off, the window never grows by itself, and
///   no look runs before the first time the pointer rests on the window in that
///   take.
/// - Once pointed at, looks may run while the pointer stays and for `linger`
///   (3 seconds) after it leaves, so a brief departure keeps the words fresh.
/// - When "Only me" or "Hide the text" covers the words, no look runs and no
///   words are shown; pointing shows a single short line naming what hides them.
/// - When the take ends, everything stops at once.
public struct LiveWordsPeek: Sendable, Equatable {
    /// How long display looks may keep running after the pointer leaves the window.
    public static let linger: Duration = .seconds(3)

    /// What the small window should display in its words slot while listening.
    public enum Display: Sendable, Equatable {
        /// Nothing — the window stays small (no words, no cover note).
        case none
        /// Show the newest dictated words (when any have been heard).
        case words
        /// Show one short line saying why the words stay hidden.
        case covered(LivePreviewCover)
    }

    public private(set) var alwaysShows: Bool
    public private(set) var cover: LivePreviewCover?
    public private(set) var isPointedAt = false
    /// Deadline until which looks may continue after the pointer left, or `nil`
    /// when not lingering.
    public private(set) var lingerUntil: ContinuousClock.Instant?
    public private(set) var isStopped = false

    public init(alwaysShows: Bool, cover: LivePreviewCover? = nil) {
        self.alwaysShows = alwaysShows
        self.cover = cover
    }

    /// What the small window displays right now while listening.
    public var display: Display {
        guard !isStopped else { return .none }
        if let cover {
            return isPointedAt ? .covered(cover) : .none
        }
        return (alwaysShows || isPointedAt) ? .words : .none
    }

    /// Whether display looks may run at `now`.
    public func allowsLooks(at now: ContinuousClock.Instant) -> Bool {
        guard !isStopped, cover == nil else { return false }
        if alwaysShows || isPointedAt { return true }
        if let lingerUntil { return now < lingerUntil }
        return false
    }

    /// Next instant when `allowsLooks` will expire on its own, or `nil` when no
    /// timer is needed.
    public var nextDeadline: ContinuousClock.Instant? {
        guard !isStopped, cover == nil, !alwaysShows, !isPointedAt else { return nil }
        return lingerUntil
    }

    /// Pointer entered or left the small window at `now`.
    /// Returns `true` when looks just transitioned from off to on.
    @discardableResult
    public mutating func setPointed(_ pointed: Bool, at now: ContinuousClock.Instant) -> Bool {
        guard !isStopped else { return false }
        tick(at: now)
        let wasAllowed = allowsLooks(at: now)
        let wasPointed = isPointedAt
        isPointedAt = pointed
        if pointed {
            lingerUntil = nil
        } else if wasPointed, !alwaysShows, cover == nil {
            lingerUntil = now.advanced(by: Self.linger)
        }
        return !wasAllowed && allowsLooks(at: now)
    }

    /// Advance the clock to `now`, expiring any finished linger window.
    public mutating func tick(at now: ContinuousClock.Instant) {
        if let deadline = lingerUntil, now >= deadline {
            lingerUntil = nil
        }
    }

    /// Cover changed mid-take (e.g. "Only me" or "Hide the text" toggled).
    /// Returns `true` when looks just transitioned from off to on.
    @discardableResult
    public mutating func setCover(_ newCover: LivePreviewCover?, at now: ContinuousClock.Instant) -> Bool {
        guard !isStopped else { return false }
        tick(at: now)
        let wasAllowed = allowsLooks(at: now)
        cover = newCover
        if newCover != nil {
            lingerUntil = nil
        }
        return !wasAllowed && allowsLooks(at: now)
    }

    /// Setting "Show words while I talk" changed mid-take.
    /// Returns `true` when looks just transitioned from off to on.
    @discardableResult
    public mutating func setAlwaysShows(_ always: Bool, at now: ContinuousClock.Instant) -> Bool {
        guard !isStopped else { return false }
        tick(at: now)
        let wasAllowed = allowsLooks(at: now)
        alwaysShows = always
        if always {
            lingerUntil = nil
        }
        return !wasAllowed && allowsLooks(at: now)
    }

    /// The take ended (transcribing, cancelled, or finished).
    public mutating func stop() {
        isStopped = true
        isPointedAt = false
        lingerUntil = nil
    }
}

/// Resolved live-words slot for `OverlayContent`.
public struct LiveWordsShown: Sendable, Equatable {
    public var words: String?
    public var cover: LivePreviewCover?

    public init(words: String? = nil, cover: LivePreviewCover? = nil) {
        self.words = words
        self.cover = cover
    }

    /// What the dictation window shows for live words in `state`.
    ///
    /// - When `alwaysShows` is true and nothing covers the words, words appear
    ///   through listening and transcribing.
    /// - When `alwaysShows` is false, words appear only while listening and
    ///   pointed at — never growing the window by itself, and collapsing the
    ///   moment the pointer leaves or the take ends.
    /// - When `cover` hides the words, dictated words never appear; pointing
    ///   while listening shows one short line naming what hides them.
    public static func resolve(
        state: DictationState,
        alwaysShows: Bool,
        isPointedAt: Bool,
        cover: LivePreviewCover?,
        words: String?
    ) -> LiveWordsShown {
        let cleaned = words?.trimmingCharacters(in: .whitespacesAndNewlines)
        let nonEmpty = (cleaned?.isEmpty == false) ? cleaned : nil
        if let cover {
            guard state == .listening, isPointedAt else { return LiveWordsShown() }
            return LiveWordsShown(words: nil, cover: cover)
        }
        switch state {
        case .listening:
            return (alwaysShows || isPointedAt) ? LiveWordsShown(words: nonEmpty) : LiveWordsShown()
        case .transcribing:
            return alwaysShows ? LiveWordsShown(words: nonEmpty) : LiveWordsShown()
        case .idle, .preparing, .inserting:
            return LiveWordsShown()
        }
    }
}
