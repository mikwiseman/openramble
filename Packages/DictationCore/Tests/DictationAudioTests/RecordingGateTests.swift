import DictationCore
@testable import DictationAudio
import XCTest

/// One dictation begins while the last one is just closing its file.
final class RecordingGateTests: XCTestCase {
    func testWhoeverComesAMomentTooEarlyWaitsForTheOneBefore() async {
        let gate = RecordingGate()
        XCTAssertTrue(gate.tryEnter())
        XCTAssertFalse(gate.tryEnter())
        let next = Task { await gate.enter(within: .seconds(20)) }
        try? await Task.sleep(for: .milliseconds(30))
        gate.leave()
        let isIn = await next.value
        XCTAssertTrue(isIn)
        XCTAssertFalse(gate.tryEnter(), "one at a time")
        gate.leave()
    }

    func testNobodyWaitsForADiskThatHangs() async {
        let gate = RecordingGate()
        XCTAssertTrue(gate.tryEnter())
        let began = ContinuousClock.now
        let isIn = await gate.enter(within: .milliseconds(40))
        XCTAssertFalse(isIn)
        XCTAssertGreaterThanOrEqual(ContinuousClock.now - began, .milliseconds(40))
        gate.leave()
        let isInNow = await gate.enter(within: .zero)
        XCTAssertTrue(isInNow, "without a wait where nobody is in")
    }

    func testWhoIsCalledOffStopsWaiting() async {
        let gate = RecordingGate()
        XCTAssertTrue(gate.tryEnter())
        let next = Task { await gate.enter(within: .seconds(60)) }
        next.cancel()
        let isIn = await next.value
        XCTAssertFalse(isIn)
    }

    func testManyComeInOneAfterTheOther() async {
        let gate = RecordingGate(), inside = Inside()
        let came = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<40 {
                group.addTask {
                    guard await gate.enter(within: .seconds(30)) else { return false }
                    inside.come()
                    await Task.yield()
                    inside.go()
                    gate.leave()
                    return true
                }
            }
            return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        XCTAssertEqual(came, 40)
        XCTAssertEqual(inside.most, 1)
    }

    /// The whole way of a take: its sound is written, its file closed and kept, although the disk
    /// was taken when each of these began.
    func testATakeKeepsItsFileWhereTheDiskWasBusyForAMoment() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "recording-gate-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "take.wav"), writer = WAVWriter(url: url)
        try writer.open()
        let disk = RecordingDiskState(writer: writer) { _ in }, sink = FrameSink()
        let isWriting = await RecordingGate.writing.enter(within: .seconds(20))
        let isSettling = await RecordingGate.settling.enter(within: .seconds(20))
        XCTAssertTrue(isWriting && isSettling)
        let enqueue = sink.start { await disk.append($0) }
        enqueue([0.1, 0.2])
        let take = finalizeCapturedRecording(
            url: url, writer: writer, disk: disk, sink: sink,
            frozen: FrozenPCM(samples: [0.1, 0.2], totalSamples: 2, firstFrameAt: .now), sampleRate: 16_000
        )
        try await Task.sleep(for: .milliseconds(50))
        RecordingGate.writing.leave()
        _ = try await take.readableURL()
        RecordingGate.settling.leave()
        let kept = try await take.durableURL()
        XCTAssertEqual(kept, url)
        XCTAssertNil(disk.recordedFailure)
        XCTAssertEqual(try Data(contentsOf: url).count, 44 + 4, "the header and two samples")
    }
}

private final class Inside: @unchecked Sendable {
    private let lock = NSLock()
    private var now = 0, most_ = 0
    var most: Int { lock.withLock { most_ } }
    func come() { lock.withLock { now += 1; most_ = max(most_, now) } }
    func go() { lock.withLock { now -= 1 } }
}
