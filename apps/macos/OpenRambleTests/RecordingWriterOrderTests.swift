@testable import DictationAudio
import XCTest

final class RecordingWriterOrderTests: XCTestCase {
    func testTheFourthTakeCannotPassTheThirdWhileItWaitsForAFile() async throws {
        let writers = RecordingWriterCloseContainment()
        let first = try XCTUnwrap(writers.reserve())
        let second = try XCTUnwrap(writers.reserve())
        defer { writers.release(second) }

        // Hold the third take between polls. The fourth asks just as a file comes free.
        let (waiting, arrived) = AsyncStream<Void>.makeStream()
        let firstPoll = DispatchSemaphore(value: 1), resume = DispatchSemaphore(value: 0)
        defer { firstPoll.signal() }
        let third = Task.detached {
            await writers.reserveInTurn {
                if firstPoll.wait(timeout: .now()) == .success { return true }
                arrived.yield()
                return resume.wait(timeout: .now() + 10) == .success
            }
        }
        _ = await waiting.first { _ in true }
        writers.release(first)
        let fourth = await writers.reserveInTurn(within: .zero)
        XCTAssertNil(fourth)
        if let fourth { writers.release(fourth) }
        resume.signal()
        let next = await third.value
        writers.release(try XCTUnwrap(next))

        let last = await writers.reserveInTurn(within: .zero)
        writers.release(try XCTUnwrap(last))
    }
}
