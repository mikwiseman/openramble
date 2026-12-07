import Foundation

/// Who gets the engine: dictation, always and at once.
///
/// One decode runs at a time, globally, and a meeting produces decodes for
/// an hour. Without a rule the person's own dictation would queue behind a
/// stranger's sentence. The rule is small: while a dictation session is
/// running, meeting decodes do not *start*. The one already running is not
/// cancelled — it is bounded by the segment cap instead, and cancelling
/// would mean editing the dictation-critical adapter for a wait that is
/// already short.
///
/// An engine that is not loaded is nobody's turn either: the queue waits for
/// readiness the same way it waits for dictation to finish.
public actor EngineArbiter {
    private final class AtomicFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Bool
        init(_ initial: Bool) { value = initial }
        var current: Bool { lock.withLock { value } }
        func set(_ newValue: Bool) { lock.withLock { value = newValue } }
    }

    private let dictationActiveFlag = AtomicFlag(false)
    private var engineReady: Bool
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var dictationWaiters: [CheckedContinuation<Void, Never>] = []

    public init(engineReady: Bool = false) {
        self.engineReady = engineReady
    }

    /// Synchronous read safe from any thread (including an in-flight ASR
    /// `shouldYield` callback on the engine queue) so a background meeting
    /// decode yields the instant dictation starts.
    public nonisolated var isDictationActiveNow: Bool {
        dictationActiveFlag.current
    }

    /// Updates the single atomic dictation flag synchronously so both
    /// `isDictationActiveNow` and `awaitMeetingTurn()` observe the new state
    /// immediately with no out-of-order Task race.
    public nonisolated func setDictationActiveImmediately(_ active: Bool) {
        dictationActiveFlag.set(active)
        if !active {
            Task { await self.wakeAfterDictationEnded() }
        }
    }

    public var isFree: Bool { !dictationActiveFlag.current && engineReady }

    public func setDictationActive(_ active: Bool) {
        dictationActiveFlag.set(active)
        wakeAfterDictationEnded()
    }

    private func wakeAfterDictationEnded() {
        resumeWaitersIfFree()
        guard !dictationActiveFlag.current else { return }
        let resumed = dictationWaiters
        dictationWaiters = []
        for waiter in resumed { waiter.resume() }
    }

    public func setEngineReady(_ ready: Bool) {
        engineReady = ready
        resumeWaitersIfFree()
    }

    /// Returns when a meeting decode may start.
    public func awaitMeetingTurn() async {
        if isFree { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    /// Returns when no dictation is running. For work on an engine of its
    /// own, such as an imported file: it does not need the dictation engine
    /// to be ready, only to stay out of a dictation's way on the processor.
    public func awaitDictationEnd() async {
        guard dictationActiveFlag.current else { return }
        await withCheckedContinuation { continuation in
            dictationWaiters.append(continuation)
        }
    }

    private func resumeWaitersIfFree() {
        guard isFree else { return }
        let resumed = waiters
        waiters = []
        for waiter in resumed { waiter.resume() }
    }
}
