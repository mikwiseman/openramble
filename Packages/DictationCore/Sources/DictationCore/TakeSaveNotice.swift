import Foundation

/// History's contribution to the one notice at the end of a take.
public struct TakeSaveNotice {
    public enum Problem { case dictation, audio }

    private let session: DictationSessionID
    public private(set) var problem: Problem?
    public private(set) var entryID: UUID?

    public init(session: DictationSessionID) {
        self.session = session
    }

    public mutating func record(_ problem: Problem, for session: DictationSessionID) {
        guard session == self.session else { return }
        self.problem = problem
    }

    /// A continued take belongs to the row it joined, even if another row says the same words.
    public mutating func filed(in entryID: UUID?, for session: DictationSessionID) {
        guard session == self.session else { return }
        self.entryID = entryID
    }

    /// Returns the saved entry ID only when this notice belongs to `session`.
    public func entryID(for session: DictationSessionID) -> UUID? {
        session == self.session ? entryID : nil
    }

    public mutating func takeProblem() -> Problem? {
        defer { problem = nil }
        return problem
    }

    /// The order of the takes survives a late presentation of the first one's card.
    public func wasFollowed(by insertion: DictationSessionID?) -> Bool {
        guard let insertion else { return false }
        return session < insertion
    }
}
