import XCTest
@testable import DictationCore

final class MarkdownVaultWriterTests: XCTestCase {
    private let utc = TimeZone(secondsFromGMT: 0)!

    private func makeDate(year: Int, month: Int, day: Int, hour: Int, minute: Int, second: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
    }

    func testOneFilePerTakeNamingFrontmatterAndObsidianAudioLink() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "openramble-vault-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let date = makeDate(year: 2026, month: 12, day: 21, hour: 14, minute: 35, second: 9)
        let entry = MarkdownVaultEntry(
            createdAt: date,
            title: "Architecture Sync / Q1",
            text: "We finalized the local vault format.",
            shapedText: "- Finalized local vault format",
            shapeRecipeID: "bullets",
            durationSeconds: 95,
            language: "en",
            mode: .prose,
            speakerTurns: [
                MarkdownVaultSpeakerTurn(speaker: "You", startSeconds: 0, text: "We finalized the local vault format."),
                MarkdownVaultSpeakerTurn(speaker: "Anna", startSeconds: 45, text: "Obsidian auto-drop works cleanly."),
            ],
            momentFlags: [MomentFlag(offsetSeconds: 45, label: "Obsidian confirmed", createdAt: date)],
            audioLink: "audio/2026-12-21_143509.wav",
            tags: ["ramble", "architecture"]
        )

        let expectedFilename = MarkdownVaultRenderer.filename(for: entry, layout: .oneFilePerTake, timeZone: utc)
        XCTAssertEqual(expectedFilename, "2026-12-21_143509_architecture-sync-q1.md")

        let writer = MarkdownVaultWriter(
            vaultDirectory: tempDir,
            config: MarkdownVaultConfig(
                layout: .oneFilePerTake,
                subfolder: "Rambles",
                includeFrontmatter: true,
                useObsidianWikilinks: true
            ),
            timeZone: utc
        )

        let writtenURL = try XCTUnwrap(try writer.write(entry))
        XCTAssertEqual(writtenURL.lastPathComponent, expectedFilename)

        let content = String(decoding: try LocalFile.read(writtenURL), as: UTF8.self)
        XCTAssertTrue(content.hasPrefix("---\n"))
        XCTAssertTrue(content.contains("duration: 01:35"))
        XCTAssertTrue(content.contains("language: en"))
        XCTAssertTrue(content.contains("mode: prose"))
        XCTAssertTrue(content.contains("![[audio/2026-12-21_143509.wav]]"))
        XCTAssertTrue(content.contains("Obsidian confirmed"))
        XCTAssertTrue(content.contains("**Anna**"))

        // Second write with identical timestamp & title avoids overwriting by adding suffix
        let secondURL = try XCTUnwrap(try writer.write(entry))
        XCTAssertNotEqual(secondURL, writtenURL)
        XCTAssertTrue(secondURL.lastPathComponent.hasSuffix("-2.md"))
    }

    func testDailyVoiceLogAppendsMultipleTakesAndRespectsGhostMode() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "openramble-daily-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let writer = MarkdownVaultWriter(
            vaultDirectory: tempDir,
            config: MarkdownVaultConfig(layout: .dailyVoiceLog),
            timeZone: utc
        )

        let entry1 = MarkdownVaultEntry(
            createdAt: makeDate(year: 2026, month: 12, day: 21, hour: 9, minute: 15, second: 0),
            title: "Morning walk",
            text: "First note of the day.",
            durationSeconds: 30,
            language: "en"
        )
        let entry2 = MarkdownVaultEntry(
            createdAt: makeDate(year: 2026, month: 12, day: 21, hour: 18, minute: 5, second: 12),
            title: "Evening wrap",
            text: "Second note appended cleanly.",
            durationSeconds: 45,
            language: "en"
        )

        // Ghost Mode writes zero bytes and returns nil
        XCTAssertNil(try writer.write(entry1, ghostMode: .active))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempDir.appending(path: "2026-12-21.md").path))

        let url1 = try XCTUnwrap(try writer.write(entry1))
        let url2 = try XCTUnwrap(try writer.write(entry2))
        XCTAssertEqual(url1, url2)
        XCTAssertEqual(url1.lastPathComponent, "2026-12-21.md")

        let dailyContent = String(decoding: try LocalFile.read(url1), as: UTF8.self)
        XCTAssertTrue(dailyContent.contains("Morning walk"))
        XCTAssertTrue(dailyContent.contains("First note of the day."))
        XCTAssertTrue(dailyContent.contains("Evening wrap"))
        XCTAssertTrue(dailyContent.contains("Second note appended cleanly."))
    }
}
