import DictationCore
import Foundation

/// Which takes were over before their microphone began. A press ends in a moment, and macOS
/// can take a second to have a microphone ready: what the room says after the key belongs
/// into no take. Waits for nobody.
final class CalledOffStarts: @unchecked Sendable {
    private enum Fate { case begun, over }

    /// Only a few takes can be on their way at a time.
    private static let kept = 32

    private let lock = NSLock()
    private var fates: [(session: DictationSessionID, fate: Fate)] = []

    /// The last question before a microphone starts. `false`: never start it.
    func mayBegin(_ session: DictationSessionID) -> Bool { settle(session, as: .begun) == .begun }

    /// `true`: its microphone hasn't begun, and now never will.
    func callOff(_ session: DictationSessionID) -> Bool { settle(session, as: .over) == .over }

    func isOver(_ session: DictationSessionID) -> Bool {
        lock.withLock { fates.contains { $0.session == session && $0.fate == .over } }
    }

    /// Whoever comes first decides.
    private func settle(_ session: DictationSessionID, as fate: Fate) -> Fate {
        lock.withLock {
            if let settled = fates.first(where: { $0.session == session }) { return settled.fate }
            fates.append((session, fate))
            if fates.count > Self.kept { fates.removeFirst() }
            return fate
        }
    }
}
