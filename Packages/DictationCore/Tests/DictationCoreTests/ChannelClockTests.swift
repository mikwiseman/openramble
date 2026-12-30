import XCTest
@testable import DictationCore

/// Where a block goes: the sample count within a threshold, host time past it.
///
/// The property that matters is the last test — real drift over a real
/// meeting stays bounded. Everything before it is the mechanism that makes
/// that true.
final class ChannelClockTests: XCTestCase {
    func testTheFirstBlockWithoutAClockStartsAtZeroAndTheRestFollowContiguously() {
        var clock = ChannelClock()
        XCTAssertEqual(clock.place(hostFrame: nil, sampleCount: 1024), .contiguous(startFrame: 0))
        XCTAssertEqual(clock.place(hostFrame: nil, sampleCount: 1024), .contiguous(startFrame: 1024))
        XCTAssertEqual(clock.place(hostFrame: nil, sampleCount: 100), .contiguous(startFrame: 2048))
    }

    func testDriftPastTheThresholdResynchronizesAndReportsTheSkew() {
        var clock = ChannelClock(resyncThresholdFrames: 800)
        _ = clock.place(hostFrame: 0, sampleCount: 1024)
        XCTAssertEqual(
            clock.place(hostFrame: 2000, sampleCount: 1024),
            .resynchronized(startFrame: 2000, skewFrames: 976)
        )
        // And the run continues from the new anchor.
        XCTAssertEqual(clock.place(hostFrame: 3024, sampleCount: 1024), .contiguous(startFrame: 3024))
    }
}
