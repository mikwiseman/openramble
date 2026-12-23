import XCTest
@testable import DictationCore

final class FreeSpaceTests: XCTestCase {
    private let gigabyte: Int64 = 1_000_000_000

    func testAZeroThatOnlyMeansUnknownIsNotBelieved() {
        XCTAssertEqual(FreeSpace.larger(important: 0, now: 50 * gigabyte), 50 * gigabyte)
    }

    func testWhatTheSystemCouldClearAwayCounts() {
        XCTAssertEqual(FreeSpace.larger(important: 80 * gigabyte, now: 50 * gigabyte), 80 * gigabyte)
    }

    func testOneAnswerIsEnough() {
        XCTAssertEqual(FreeSpace.larger(important: nil, now: 50 * gigabyte), 50 * gigabyte)
        XCTAssertEqual(FreeSpace.larger(important: 80 * gigabyte, now: nil), 80 * gigabyte)
    }

    func testNoAnswerStaysNoAnswer() {
        XCTAssertNil(FreeSpace.larger(important: nil, now: nil))
    }

    func testATrulyFullDiskStillRefusesAndStillStops() throws {
        let free = try XCTUnwrap(FreeSpace.larger(important: 0, now: 0))
        XCTAssertEqual(free, 0)
        XCTAssertEqual(MeetingDiskPolicy.verdictToStart(freeBytes: free), .tooLowToStart)
        XCTAssertTrue(MeetingDiskPolicy.mustStop(freeBytes: free))
    }

    /// A URL remembers the first answer for as long as it lives, and a
    /// recording keeps its URL: it would never see the disk fill up.
    func testTheSameAddressIsAskedAnewEachTime() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("free-space-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let before = try XCTUnwrap(FreeSpace.ask(folder).now)
        let file = folder.appendingPathComponent("filling")
        XCTAssertTrue(FileManager.default.createFile(atPath: file.path, contents: nil))
        let handle = try FileHandle(forWritingTo: file)
        try handle.write(contentsOf: Data(repeating: 0xA5, count: 32_000_000))
        try handle.synchronize()
        try handle.close()

        XCTAssertNotEqual(FreeSpace.ask(folder).now, before, "an old answer was given again")
    }
}
