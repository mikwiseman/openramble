@testable import DictationAudio
import DictationCore
import XCTest

final class RecordingWriterCancellationTests: XCTestCase {
    func testCancellingBeforeOpenAdmitsTheNextTakeImmediately() async throws {
        let writers = RecordingWriterCloseContainment.shared
        let first = await writers.reserveInTurn()
        let held = try XCTUnwrap(first)
        defer { writers.release(held) }
        let second = await writers.reserveInTurn()
        let other = try XCTUnwrap(second)
        defer { writers.release(other) }

        // Neither request can have entered open. Ask again from the cancellation
        // callback itself, before the old worker gets another poll.
        let coordinator = RecordingWriterOpenCoordinator(open: { _ in XCTFail("cancelled before open") }, dispose: { _ in })
        let old = DictationSessionID(), next = DictationSessionID()
        let a = WAVWriter(url: URL.temporaryDirectory.appending(path: UUID().uuidString))
        let b = WAVWriter(url: URL.temporaryDirectory.appending(path: UUID().uuidString))
        let (answers, reply) = AsyncStream<Bool>.makeStream()
        let started = coordinator.begin(writer: a, session: old) { result in
            guard case .cancelled = result else { return reply.finish() }
            let accepted = coordinator.begin(writer: b, session: next) { _ in }
            coordinator.cancel(session: next)
            reply.yield(accepted)
        }
        XCTAssertTrue(started)
        coordinator.cancel(session: old)
        reply.finish()
        let accepted = await answers.first { _ in true }
        XCTAssertEqual(accepted, true)
    }
}
