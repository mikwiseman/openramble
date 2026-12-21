import XCTest
@testable import DictationCore

final class RambleStatsAndBauspielTests: XCTestCase {
    private var utcCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    private func makeDay(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12) -> Date {
        utcCalendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    func testStatsStoreTracksStrictlyNumericCountersWPMReclaimedTimeAndStreaks() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "openramble-stats-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = RambleStatsStore(fileURL: tempDir.appending(path: "stats.json"))
        XCTAssertEqual(RambleTakeMetrics.countWords(in: "Hello, world! Привет мир."), 4)

        // Day 1: 159 words in 60s (159 WPM = 3x typing baseline of 53 WPM -> 2.0 min reclaimed)
        try store.record(
            RambleTakeMetrics(wordCount: 159, audioSeconds: 60, wasNoisyVoiceLockRescue: true, recordedAt: makeDay(2026, 12, 19)),
            calendar: utcCalendar
        )
        // Day 2: 265 words in 120s
        try store.record(
            RambleTakeMetrics(wordCount: 265, audioSeconds: 120, wasNoisyVoiceLockRescue: false, recordedAt: makeDay(2026, 12, 20)),
            calendar: utcCalendar
        )
        // Day 3: 106 words in 60s
        let snapshot = try store.record(
            RambleTakeMetrics(wordCount: 106, audioSeconds: 60, wasNoisyVoiceLockRescue: true, recordedAt: makeDay(2026, 12, 21)),
            calendar: utcCalendar
        )

        XCTAssertEqual(snapshot.totalTakes, 3)
        XCTAssertEqual(snapshot.totalWords, 530)
        XCTAssertEqual(snapshot.totalAudioSeconds, 240, accuracy: 0.001)
        XCTAssertEqual(snapshot.averageWPM, 132.5, accuracy: 0.01)
        XCTAssertEqual(snapshot.speedMultiplierVsTyping, 2.5, accuracy: 0.01)
        // 530 / 53 = 10 min typing vs 4 min speaking -> 6 min reclaimed
        XCTAssertEqual(snapshot.minutesReclaimed, 6.0, accuracy: 0.01)
        XCTAssertEqual(snapshot.longestRambleSeconds, 120, accuracy: 0.001)
        XCTAssertEqual(snapshot.longestRambleWords, 265)
        XCTAssertEqual(snapshot.noisyVoiceLockRescues, 2)
        XCTAssertEqual(snapshot.currentDailyStreak(asOf: makeDay(2026, 12, 21), calendar: utcCalendar), 3)
        XCTAssertEqual(snapshot.longestDailyStreak(calendar: utcCalendar), 3)

        // Ghost Mode refuses to write to disk!
        let ghostResult = try store.record(
            RambleTakeMetrics(wordCount: 500, audioSeconds: 60, recordedAt: makeDay(2026, 12, 21)),
            ghostMode: .active,
            calendar: utcCalendar
        )
        XCTAssertEqual(ghostResult.totalTakes, 3)
        XCTAssertEqual(store.load().totalWords, 530)
    }

    func testBauspielSculptureLayoutIsDeterministicBoundedAndNonOverlapping() {
        let stats = RambleStatsSnapshot(
            totalTakes: 42,
            totalWords: 12_400,
            totalAudioSeconds: 5_200,
            longestRambleSeconds: 480,
            longestRambleWords: 1_100,
            noisyVoiceLockRescues: 9,
            dailyCounts: [
                DailyRambleCounts(dayKey: "2026-12-19", takeCount: 5, wordCount: 1500, audioSeconds: 600, noisyRescues: 1),
                DailyRambleCounts(dayKey: "2026-12-20", takeCount: 6, wordCount: 1800, audioSeconds: 700, noisyRescues: 2),
                DailyRambleCounts(dayKey: "2026-12-21", takeCount: 4, wordCount: 1200, audioSeconds: 500, noisyRescues: 1),
            ]
        )

        let blocks1 = BauspielSculptureLayout.generate(from: stats, maxBlocks: 16)
        let blocks2 = BauspielSculptureLayout.generate(from: stats, maxBlocks: 16)

        XCTAssertEqual(blocks1, blocks2)
        XCTAssertGreaterThanOrEqual(blocks1.count, 5)
        XCTAssertLessThanOrEqual(blocks1.count, 16)

        for block in blocks1 {
            XCTAssertGreaterThanOrEqual(block.x, 0)
            XCTAssertGreaterThanOrEqual(block.y, 0)
            XCTAssertGreaterThan(block.width, 0)
            XCTAssertGreaterThan(block.height, 0)
            XCTAssertLessThanOrEqual(block.x + block.width, 1.0001)
            XCTAssertLessThanOrEqual(block.y + block.height, 1.0001)
        }

        // Verify no two blocks overlap in area
        for i in blocks1.indices {
            for j in (i + 1)..<blocks1.count {
                let a = blocks1[i]
                let b = blocks1[j]
                let xOverlap = min(a.x + a.width, b.x + b.width) - max(a.x, b.x)
                let yOverlap = min(a.y + a.height, b.y + b.height) - max(a.y, b.y)
                XCTAssertFalse(xOverlap > 0.001 && yOverlap > 0.001, "Blocks \(a.id) and \(b.id) overlap")
            }
        }
    }
}
