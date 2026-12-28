import XCTest
@testable import DictationCore

/// Waits until something has happened, however slow the machine is. After a minute it
/// never will, and the test says so instead of standing still.
func untilTrue(
    _ what: String, file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool
) async {
    let end = ContinuousClock.now + .seconds(60)
    while !condition() {
        guard ContinuousClock.now < end else { return XCTFail("It never happened: \(what)", file: file, line: line) }
        try? await Task.sleep(for: .milliseconds(1))
    }
}

/// A clock that moves only when the test moves it. GitHub's Macs stand still for
/// seconds at a time: on this one a limit is never over because the machine was slow.
final class HandClock: LipDeadlineClock, @unchecked Sendable {
    typealias Instant = ContinuousClock.Instant
    let minimumResolution: Duration = .nanoseconds(1)
    /// Where it stood in the beginning.
    let start = ContinuousClock.now
    private let lock = NSLock()
    private lazy var time = start
    private var sleepers: [UUID: (deadline: Instant, wake: AsyncStream<Void>.Continuation)] = [:]

    var now: Instant { lock.withLock { time } }

    func advance(by duration: Duration) { advance(to: now + duration) }

    func advance(to instant: Instant) {
        let due = lock.withLock {
            time = max(time, instant)
            return sleepers.values.filter { $0.deadline <= time }.map(\.wake)
        }
        due.forEach { $0.finish() }
    }

    func sleep(until deadline: Instant, tolerance _: Duration?) async throws {
        let id = UUID(), (stream, wake) = AsyncStream.makeStream(of: Void.self)
        let isDue = lock.withLock {
            guard time < deadline else { return true }
            sleepers[id] = (deadline, wake)
            return false
        }
        if !isDue {
            // It also ends when the task is cancelled.
            for await _ in stream {}
            lock.withLock { sleepers[id] = nil }
        }
        try Task.checkCancellation()
    }

    /// Returns once somebody sleeps until exactly then.
    func hasSleeper(until deadline: Instant, file: StaticString = #filePath, line: UInt = #line) async {
        await untilTrue("somebody sleeps until \(start.duration(to: deadline))", file: file, line: line) {
            lock.withLock { sleepers.values.contains { $0.deadline == deadline } }
        }
    }
}
