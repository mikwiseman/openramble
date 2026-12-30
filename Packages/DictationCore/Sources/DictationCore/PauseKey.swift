import Foundation

/// Tells the Space that pauses a hands-free dictation from the ones that somebody types.
///
/// The microphone stays open while the person writes in another program, and until 0.77 every
/// Space was taken from them there: "prioritizeourbuild", and the dictation stood on pause.
///
/// So only a Space that stands alone pauses. After any other key it is a typed one. A Space can
/// also begin what somebody types, right after a click into a text, or after a longer thought.
/// Nobody knows then before the next letter comes. If that follows at once, the Space goes back
/// into the text in front of it, and the dictation is as it was.
public struct PauseKey: Sendable, Equatable {
    public enum Key: Sendable, Equatable {
        /// Space with nothing held beside it.
        case space(isRepeat: Bool)
        /// Leaves a letter, a digit or a sign in the text.
        case writes
        /// An arrow, Return, Delete, a shortcut. What follows can land somewhere else.
        case other
    }

    public enum Verdict: Sendable, Equatable {
        /// The program in front gets it.
        case passes
        /// It paused the dictation or went on with it, and nobody else gets it.
        case isTaken
        /// The program in front gets so many spaces that were taken from it, and then the key.
        case passesBehind(spaces: Int)
    }

    /// For so long after a key a Space is a typed one. Words that are typed hardly have a longer
    /// break in front of their space: people think behind it.
    static let typing: TimeInterval = 5
    /// How soon the next letter comes when the Space was the beginning of it.
    static let soon: TimeInterval = 1

    private var lastKeyAt: TimeInterval?
    private var lastTypedSpaceAt: TimeInterval?
    private var taken = 0, takenAt: TimeInterval?
    private var isHeldForUs = false

    public init() {}

    /// - Parameters:
    ///   - isInTheSamePlace: whether whoever would get the letter would have got the Space, too.
    ///   - toggle: pauses the dictation, or goes on with it. `false` where there is nothing to pause.
    public mutating func hears(
        _ key: Key, at now: TimeInterval, isInTheSamePlace: () -> Bool = { true }, toggle: () -> Bool
    ) -> Verdict {
        switch key {
        case .space(isRepeat: true):
            // One press is one answer, however long the key stays down.
            if !isHeldForUs { lastKeyAt = now }
            return isHeldForUs ? .isTaken : .passes
        case .space:
            let continuesRow = lastTypedSpaceAt.map { now - $0 < Self.soon } ?? false
            let isTyped = continuesRow || (lastKeyAt.map { now - $0 < Self.typing } ?? false)
            lastTypedSpaceAt = isTyped ? now : nil
            isHeldForUs = !isTyped && toggle()
            guard isHeldForUs else {
                // One in the middle of typing counts as a key. One that somebody presses to go on doesn't, or
                // every try would put it off by five more seconds.
                if continuesRow || (lastKeyAt.map { now - $0 < Self.soon } ?? false) { lastKeyAt = now }
                (taken, takenAt) = (0, nil)
                return .passes
            }
            // Pressed after a click into another text, it takes nothing of the first one there.
            taken = isSoon(now) && isInTheSamePlace() ? taken + 1 : 1
            takenAt = now
            return .isTaken
        case .writes, .other:
            let spaces = key == .writes && isSoon(now) && isInTheSamePlace() ? taken : 0
            (lastKeyAt, taken, takenAt, lastTypedSpaceAt) = (now, 0, nil, nil)
            guard spaces > 0 else { return .passes }
            // Paused and gone on already, it is as it was.
            if !spaces.isMultiple(of: 2) { _ = toggle() }
            return .passesBehind(spaces: spaces)
        }
    }

    private func isSoon(_ now: TimeInterval) -> Bool { takenAt.map { now - $0 < Self.soon } ?? false }
}
