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

    public var query = "" { didSet { if query != oldValue { look() } } }
    /// `nil` while nothing is searched for, or nothing has come back yet.
    public private(set) var results: RecallResults?
    /// Looks through the library. `nil` means it was stopped.
    @ObservationIgnored public var find: Find?

    @ObservationIgnored private let pause: Duration
    @ObservationIgnored private var looking: Task<Void, Never>?

    /// `pause` is how long the words must stand still before they are looked
    /// for.
    public init(pause: Duration = .zero, find: Find? = nil) {
        self.pause = pause
        self.find = find
    }

    public var isBlank: Bool { query.allSatisfy(\.isWhitespace) }

    /// The same words again, in a library that has changed.
    public func lookAgain() { look() }

    private func look() {
        looking?.cancel()
        guard !isBlank else {
            looking = nil
            results = nil
            return
        }
        looking = Task { [query, pause] in
            if pause > .zero { try? await Task.sleep(for: pause) }
            guard !Task.isCancelled, let found = await find?(query), !Task.isCancelled else { return }
            results = found
        }
    }
}
