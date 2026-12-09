import XCTest
@testable import OpenRamble

final class TakeShareTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = URL.temporaryDirectory.appending(path: "share-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testLongTextThresholdSwitchesDefaultToTextFileForMessengers() {
        let atLimit = String(repeating: "a", count: TakeShare.inlineTextLimit)
        let overLimit = String(repeating: "a", count: TakeShare.inlineTextLimit + 1)

        XCTAssertFalse(TakeShare.isLongText(atLimit))
        XCTAssertEqual(TakeShare.recommendedTextFormat(for: atLimit), .text)

        XCTAssertTrue(TakeShare.isLongText(overLimit))
        XCTAssertEqual(TakeShare.recommendedTextFormat(for: overLimit), .textFile)

        // Emoji occupy two UTF-16 code units each, matching Telegram's 4,096 UTF-16 limit.
        let emojiHeavy = String(repeating: "😀", count: (TakeShare.inlineTextLimit / 2) + 1)
        XCTAssertTrue(TakeShare.isLongText(emojiHeavy))
    }

    func testAvailableFormatsPutRecommendedFormatFirst() {
        let short = "Quick note."
        let long = String(repeating: "word ", count: 900)

        XCTAssertEqual(
            TakeShare.availableFormats(hasText: true, hasAudio: true, text: short),
            [.text, .textFile, .audio, .textFileAndAudio]
        )
        XCTAssertEqual(
            TakeShare.availableFormats(hasText: true, hasAudio: true, text: long),
            [.textFile, .text, .audio, .textFileAndAudio]
        )
        XCTAssertEqual(
            TakeShare.availableFormats(hasText: true, hasAudio: false, text: long),
            [.textFile, .text]
        )
        XCTAssertEqual(
            TakeShare.availableFormats(hasText: false, hasAudio: true, text: ""),
            [.audio]
        )
        XCTAssertEqual(
            TakeShare.availableFormats(hasText: false, hasAudio: false, text: ""),
            []
        )
    }

    func testFileBaseNameUsesCleanOpeningWordsAndPreservesUnicode() {
        let date = Date(timeIntervalSince1970: 1_765_190_400) // fixed date
        XCTAssertEqual(
            TakeShare.fileBaseName(text: "Project roadmap for Thursday: finalize design.", recordedAt: date),
            "Project roadmap for Thursday finalize design"
        )
        XCTAssertEqual(
            TakeShare.fileBaseName(text: "Обсудили запуск нового продукта на iPhone.\nВторая строка.", recordedAt: date),
            "Обсудили запуск нового продукта на iPhone"
        )
        XCTAssertEqual(
            TakeShare.fileBaseName(text: ".../weird:path*name?here!", recordedAt: date),
            "weird path name here"
        )

        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let fallback = TakeShare.fileBaseName(text: "   ", recordedAt: date, calendar: utc)
        XCTAssertTrue(fallback.hasPrefix("OpenRamble 2025-12-08"), fallback)
    }

    func testByteSizeFormattingReadsCleanly() {
        let english = Locale(identifier: "en_US")
        XCTAssertEqual(TakeShare.byteSizeText(0, locale: english), "0 bytes")
        XCTAssertEqual(TakeShare.byteSizeText(840, locale: english), "840 bytes")
        XCTAssertEqual(TakeShare.byteSizeText(9_200, locale: english), "9 kB")
        XCTAssertEqual(TakeShare.byteSizeText(1_460_000, locale: english), "1.5 MB")
        XCTAssertEqual(TakeShare.byteSizeText(1_460_000, locale: Locale(identifier: "ru_RU")), "1,5 МБ")
    }

    func testStagingTextFileWritesCleanUTF8Document() throws {
        let text = "Hello from OpenRamble.\n\nSecond paragraph with UTF-8: привет."
        let url = try TakeShare.stageTextFile(text: text, recordedAt: .now, in: root)

        XCTAssertEqual(url.pathExtension, "txt")
        XCTAssertEqual(url.lastPathComponent, "Hello from OpenRamble.txt")
        let data = try XCTUnwrap(FileManager.default.contents(atPath: url.path))
        XCTAssertEqual(String(decoding: data, as: UTF8.self), text)
    }

    func testStagingAudioAndCombinedFilesUsesCleanHumanFileNames() throws {
        let rawAudio = root.appending(path: "A4F91C3B-9E2D-4C12-8B1A-F3D291C04E12.wav")
        try writeTone(to: rawAudio, seconds: 1)

        let stagedAudio = try TakeShare.stageAudioFile(
            from: rawAudio,
            text: "Morning walk thoughts.",
            recordedAt: .now,
            in: root
        )
        XCTAssertEqual(stagedAudio.lastPathComponent, "Morning walk thoughts.wav")
        XCTAssertTrue(FileManager.default.fileExists(atPath: stagedAudio.path))

        let both = try TakeShare.stageTextAndAudioFiles(
            text: "Morning walk thoughts.",
            audioURL: rawAudio,
            recordedAt: .now,
            in: root
        )
        XCTAssertEqual(both.map(\.lastPathComponent), ["Morning walk thoughts.txt", "Morning walk thoughts.wav"])
    }

    func testPruningRemovesOnlyStaleShareFolders() throws {
        let oldFolder = root.appending(path: "old", directoryHint: .isDirectory)
        let recentFolder = root.appending(path: "recent", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: oldFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: recentFolder, withIntermediateDirectories: true)

        let now = Date()
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-7_200)],
            ofItemAtPath: oldFolder.path
        )
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-60)],
            ofItemAtPath: recentFolder.path
        )

        TakeShare.pruneExpiredExports(in: root, maxAge: 3_600, now: now)

        XCTAssertFalse(FileManager.default.fileExists(atPath: oldFolder.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: recentFolder.path))
    }
}
