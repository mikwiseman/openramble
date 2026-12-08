import XCTest

final class RecordingTimeTests: XCTestCase {
    func testRussianDurationsUseRussianPluralForms() {
        XCTAssertEqual(RecordingTime.spoken(1, language: .russian), "1 секунда")
        XCTAssertEqual(RecordingTime.spoken(2, language: .russian), "2 секунды")
        XCTAssertEqual(RecordingTime.spoken(11, language: .russian), "11 секунд")
        XCTAssertEqual(RecordingTime.spoken(21, language: .russian), "21 секунда")
        assertSays(RecordingTime.spoken(65, language: .russian), "1 минута", "5 секунд")
        assertSays(RecordingTime.spoken(5_025, language: .russian), "1 час", "23 минуты", "45 секунд")
    }

    /// Nobody wrote these forms by hand: the system knows them, which is the
    /// only way twenty-six languages stay right.
    func testEveryLanguageGetsItsOwnPluralForms() {
        XCTAssertEqual(RecordingTime.spoken(22, language: .polish), "22 sekundy")
        XCTAssertEqual(RecordingTime.spoken(25, language: .polish), "25 sekund")
        XCTAssertEqual(RecordingTime.spoken(21, language: .lithuanian), "21 sekundė")
        XCTAssertEqual(RecordingTime.spoken(5, language: .german), "5 Sekunden")
        XCTAssertEqual(RecordingTime.spokenSeconds(75, language: .german), "75 Sekunden")
    }

    /// The parts in order. What joins them, a space or a comma, is the
    /// system's choice and differs between its versions.
    private func assertSays(_ spoken: String, _ parts: String..., file: StaticString = #filePath, line: UInt = #line) {
        var rest = Substring(spoken)
        for part in parts {
            guard let found = rest.range(of: part) else {
                return XCTFail("“\(spoken)” does not say “\(part)” in its place", file: file, line: line)
            }
            rest = rest[found.upperBound...]
        }
        XCTAssertFalse(spoken.contains(":"), file: file, line: line)
    }

    func testClockUnderAnHourIsMinutesAndSeconds() {
        XCTAssertEqual(RecordingTime.clock(0), "0:00")
        XCTAssertEqual(RecordingTime.clock(7.9), "0:07")
        XCTAssertEqual(RecordingTime.clock(65), "1:05")
        XCTAssertEqual(RecordingTime.clock(2_892), "48:12")
    }

    func testClockPastAnHourAddsTheHour() {
        XCTAssertEqual(RecordingTime.clock(3_600), "1:00:00")
        XCTAssertEqual(RecordingTime.clock(5_025), "1:23:45")
    }

    func testNegativeReadsAsZero() {
        XCTAssertEqual(RecordingTime.clock(-3), "0:00")
        XCTAssertEqual(RecordingTime.spoken(-3), "0 seconds")
    }

    func testSpokenFormAgreesWithTheClockAndUsesWords() {
        XCTAssertEqual(RecordingTime.spoken(0), "0 seconds")
        XCTAssertEqual(RecordingTime.spoken(1), "1 second")
        assertSays(RecordingTime.spoken(65), "1 minute", "5 seconds")
        assertSays(RecordingTime.spoken(2_892), "48 minutes", "12 seconds")
        XCTAssertEqual(RecordingTime.spoken(3_600), "1 hour")
        assertSays(RecordingTime.spoken(5_025), "1 hour", "23 minutes", "45 seconds")
    }

    func testBriefFormFloorsLikeTheClockSoTheTwoAgree() {
        XCTAssertEqual(RecordingTime.brief(6.5), "6 s")
        XCTAssertEqual(RecordingTime.clock(6.5), "0:06")
        XCTAssertEqual(RecordingTime.brief(42), "42 s")
        XCTAssertEqual(RecordingTime.brief(60), "1 min")
        XCTAssertEqual(RecordingTime.brief(2_892), "48 min")
        XCTAssertEqual(RecordingTime.brief(3_600), "1 h")
        XCTAssertEqual(RecordingTime.brief(5_025), "1 h 23 min")
    }
}
