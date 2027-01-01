import Foundation
import Observation

/// What stands in a search field, and what was found for it.
///
/// The words start their own search. A page that starts it with `task(id:)`
/// now and then loses the last letter: SwiftUI skips a change that lands in
/// the same frame as the result for the letter before, and the page keeps
/// saying "Nothing found".
@MainActor @Observable
public final class RecallSearch {
    public typealias Find = @MainActor (String) async -> RecallResults?

    public var query = "" {
        didSet {
            guard query != oldValue else { return }
            waiting = nil
            look()
        }
    }
    /// `nil` while nothing is searched for, or nothing has come back yet.
    public private(set) var results: RecallResults?
    /// Looks through the library. `nil` means it was stopped.
    @ObservationIgnored public var find: Find?

    @ObservationIgnored private let pause: Duration
    @ObservationIgnored private var looking: Task<Void, Never>?
    /// The words that `results` are about. While somebody types they are a
    /// letter or two behind.
    private var answered: String?
    @ObservationIgnored private var waiting: (@MainActor () -> Void)?

    /// `pause` is how long the words must stand still before they are looked
    /// for.
    public init(pause: Duration = .zero, find: Find? = nil) {
        self.pause = pause
        self.find = find
    }

    public var isBlank: Bool { query.allSatisfy(\.isWhitespace) }

    /// The rows may still be the answer to earlier words. A note quoting the
    /// query must wait, even when the two answers are both empty.
    public var hasAnswer: Bool { answered == query }

    /// The same words again, in a library that has changed.
    public func lookAgain() { look() }

    /// Does something with the answer to these words: now, or as soon as it
    /// comes. Other words forget it.
    public func whenAnswered(_ act: @escaping @MainActor () -> Void) {
        guard !isBlank else { return }
        if hasAnswer { act() } else { waiting = act }
    }

    private func look() {
        looking?.cancel()
        // The same query can have a different answer after a library change.
        answered = nil
        guard !isBlank else {
            looking = nil
            results = nil
            return
        }
        looking = Task { [query, pause] in
            if pause > .zero { try? await Task.sleep(for: pause) }
            guard !Task.isCancelled, let found = await find?(query), !Task.isCancelled else { return }
            // Keep the same matches, but answer even when two searches agree.
            if results != found { results = found }
            answered = query
            let act = waiting
            waiting = nil
            act?()
        }
    }
}
