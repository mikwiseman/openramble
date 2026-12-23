import DictationCore
import UIKit
import XCTest
@testable import OpenRamble

/// The small rules behind Bauspiel's screens: how a take's facts read, which
/// size its words take, how the voice builds its columns, and what the
/// download says while it runs.
final class TakeFactsTests: XCTestCase {
    func testALengthReadsInSecondsThenMinutesThenHours() {
        let english = Locale(identifier: "en_US")
        XCTAssertEqual(Take.length(0, locale: english), "")
        XCTAssertEqual(Take.length(0.4, locale: english), "", "under half a second is not a length worth saying")
        XCTAssertEqual(Take.length(3, locale: english), "3 sec")
        XCTAssertEqual(Take.length(6.4, locale: english), "6 sec")
        XCTAssertEqual(Take.length(59.6, locale: english), "1 min")
        XCTAssertEqual(Take.length(72, locale: english), "1 min 12 sec")
        XCTAssertEqual(Take.length(600, locale: english), "10 min")
        XCTAssertEqual(Take.length(3_723, locale: english), "1 hr 2 min")
        XCTAssertEqual(Take.length(7_200, locale: english), "2 hr")
    }

    /// The system writes the units, so every language has its own.
    func testALengthIsWrittenInTheLanguageOfTheScreen() {
        XCTAssertEqual(Take.length(72, locale: Locale(identifier: "ru_RU")), "1 мин 12 с")
        XCTAssertEqual(Take.length(7_200, locale: Locale(identifier: "de_DE")), "2 Std.")
    }

    func testAPausedTimeReadsLikeTheRunningOne() {
        XCTAssertEqual(TimeInterval(7.9).counted, "0:07")
        XCTAssertEqual(TimeInterval(3_599).counted, "59:59")
        XCTAssertEqual(TimeInterval(4_503).counted, "1:15:03", "not 75:03")
    }

    /// A weekday alone says nothing about a dictation from three weeks ago.
    func testAnOlderDictationSaysItsDate() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 10)))
        func moment(daysAgo: Int) -> String {
            let day = calendar.date(byAdding: .day, value: -daysAgo, to: now) ?? now
            return Take(recordedAt: day, duration: 6).moment(calendar: calendar, now: now, locale: Locale(identifier: "en_US"))
        }
        XCTAssert(moment(daysAgo: 0).hasPrefix("Tuesday"), moment(daysAgo: 0))
        XCTAssert(moment(daysAgo: 6).hasPrefix("Wednesday"), moment(daysAgo: 6))
        XCTAssert(moment(daysAgo: 7).hasPrefix("Dec 15"), moment(daysAgo: 7))
        XCTAssertFalse(moment(daysAgo: 7).contains("2026"), moment(daysAgo: 7))
        XCTAssert(moment(daysAgo: 365).contains("2025"), moment(daysAgo: 365))
    }

    /// The list said "1:05" and the page "01:05" in most languages.
    func testTheListAndThePageSayTheSameTime() throws {
        let day = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 1, minute: 5)))
        for language in Bundle.main.localizations where language != "Base" {
            let locale = Locale(identifier: language)
            let time = day.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(locale))
            for later in [0.0, 30, 400] {
                let page = Take(recordedAt: day, duration: 6).moment(now: day.addingTimeInterval(later * 86_400), locale: locale)
                XCTAssert(page.contains(time) && !page.contains("0" + time), "\(language): \(page), not \(time)")
            }
        }
    }

    /// Our sentence and the system's said the same thing one after the other.
    @MainActor func testAFileThatDoesNotOpenIsExplainedOnce() {
        let system = CocoaError(.fileReadNoPermission)
        XCTAssertEqual(Dictation.couldNotOpen(system), system.localizedDescription)
        let silent = Dictation.couldNotOpen(ASREngineError.unsupportedAudioFormat("emptyFile"))
        XCTAssert(silent.hasSuffix("This file has no sound in it.") && silent != "This file has no sound in it.", silent)
    }

    func testTheTimeComesFirstThenTheLength() {
        let take = Take(duration: 6)
        let time = take.recordedAt.formatted(date: .omitted, time: .shortened)
        XCTAssertEqual(take.meta, [time, Take.length(6)].dotted)
        XCTAssertEqual(Take(duration: 0).meta, Take(duration: 0).recordedAt.formatted(date: .omitted, time: .shortened),
                       "a take still being recorded has only its time")
    }

    /// A person's own words are aligned by their language, not by the
    /// interface's: English stays at the left in Hebrew, Hebrew at the right
    /// in English. The first letter that has a direction decides, as in
    /// Unicode's own rule.
    func testWordsRunInTheDirectionOfTheirOwnLanguage() {
        XCTAssertFalse("Plan for tomorrow.".runsRightToLeft)
        XCTAssertFalse("План на завтра.".runsRightToLeft)
        XCTAssertTrue("תוכנית למחר.".runsRightToLeft)
        XCTAssertTrue("مرحبا بالعالم".runsRightToLeft)
        XCTAssertTrue("“12, שלום”".runsRightToLeft, "quotes, digits and commas have no direction")
        XCTAssertFalse("OpenRamble היא".runsRightToLeft, "the first letter decides")
        XCTAssertFalse("".runsRightToLeft)
        XCTAssertFalse("12:30".runsRightToLeft)
    }

    /// "14 שנ׳ · 462 kB" read from the right showed "kB 462": each fact on a
    /// dotted line is isolated, so it stays whole in either direction.
    func testDottedFactsStayWholeInEitherDirection() {
        XCTAssertEqual(["14 שנ׳", "462 kB"].dotted, "\u{2068}14 שנ׳\u{2069} · \u{2068}462 kB\u{2069}")
        XCTAssertEqual(["22 words"].dotted, "\u{2068}22 words\u{2069}")
        XCTAssertEqual([String]().dotted, "")
    }

    func testWordsTakeTheSizeTheirLengthAllows() {
        XCTAssertEqual(WordsSize.for(String(repeating: "a", count: 140)), .large)
        XCTAssertEqual(WordsSize.for(String(repeating: "a", count: 141)), .medium)
        XCTAssertEqual(WordsSize.for(String(repeating: "a", count: 600)), .medium)
        XCTAssertEqual(WordsSize.for(String(repeating: "a", count: 601)), .small)
    }
}

final class DownloadPaceTests: XCTestCase {
    func testSizesReadInWholeMegabytes() {
        let english = Locale(identifier: "en_US")
        XCTAssertEqual(DownloadPace.sizes(received: 213_400_000, total: 486_280_032, locale: english), "213 of 486 MB")
        XCTAssertEqual(DownloadPace.size(486_280_032, locale: english), "486 MB")
        XCTAssertEqual(DownloadPace.size(486_280_032, locale: Locale(identifier: "ru_RU")), "486 МБ")
    }

    func testNoBytesForTenSecondsIsWaitingForTheNetwork() {
        var pace = DownloadPace()
        pace.note(received: 1_000_000, at: 0)
        XCTAssertFalse(pace.isStalled(at: 9))
        XCTAssertTrue(pace.isStalled(at: 10))
        pace.note(received: 2_000_000, at: 11)
        XCTAssertFalse(pace.isStalled(at: 11))
    }

    func testTheTimeLeftComesFromThePaceSoFar() {
        var pace = DownloadPace()
        XCTAssertNil(pace.left(total: 400_000_000, at: 0))
        pace.note(received: 100_000_000, at: 0)
        pace.note(received: 110_000_000, at: 10)
        // 1 MB a second with 290 MB to go.
        XCTAssertEqual(pace.left(total: 400_000_000, at: 10, locale: Locale(identifier: "en_US")), "about 5 min left")
        pace.note(received: 395_000_000, at: 20)
        XCTAssertEqual(pace.left(total: 400_000_000, at: 20), "less than a minute left")
    }
}

final class ToolTests: XCTestCase {
    func testReedControlSupportsSystemSymbolRendering() throws {
        let image = try XCTUnwrap(UIImage(named: "reed-control"))
        XCTAssertTrue(image.isSymbolImage)
    }

    /// One family on every platform: the iPhone draws search, copy, share
    /// and delete itself, as the Mac, Windows and Linux do.
    func testEveryToolTheAppNamesIsDrawnInTheFamily() {
        let solid = [
            "ic-search", "ic-copy", "ic-share", "ic-delete", "ic-more", "ic-close", "ic-play", "ic-pause",
            "ic-edit", "ic-settings", "ic-info", "ic-file", "ic-folder", "ic-export", "ic-words", "ic-key",
            "ic-microphone", "ic-history", "ic-download", "ic-sound", "ic-meeting", "ic-forward",
            "ic-check", "ic-spark", "ic-globe", "ic-undo", "ic-return", "ic-backspace", "ic-lock",
            "ic-phone", "ic-qr", "ic-device", "ic-mail", "ic-list", "ic-text", "ic-switch", "ic-action",
            "ic-voice", "ic-voice-lock", "ic-voice-lock-open", "ic-eye", "ic-eye-off",
        ]
        for name in solid {
            XCTAssertNotNil(UIImage(named: name), name)
        }
        let compact16 = [
            "ic-arrow-left-16", "ic-arrow-right-16", "ic-check-16", "ic-close-16", "ic-forward-16",
            "ic-history-16", "ic-lock-16", "ic-microphone-16", "ic-voice-lock-16", "ic-voice-lock-open-16",
        ]
        for name in compact16 {
            XCTAssertNotNil(UIImage(named: name), name)
        }
        let line = [
            "il-copy", "il-share", "il-delete", "il-more", "il-play", "il-pause", "il-edit",
            "il-settings", "il-info", "il-file", "il-folder", "il-words", "il-key", "il-globe",
            "il-history", "il-voice", "il-voice-lock", "il-voice-lock-open", "il-eye", "il-eye-off",
            "il-search", "il-download", "il-meeting",
        ]
        for name in line {
            XCTAssertNotNil(UIImage(named: name), name)
        }
    }
}
