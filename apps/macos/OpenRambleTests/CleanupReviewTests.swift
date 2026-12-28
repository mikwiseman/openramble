#if RAMBLE_CLEANUP_TRIAL
import AppKit
import SwiftUI
import XCTest

@MainActor
final class CleanupReviewTests: XCTestCase {
    private let source = "Move the call to Sunday, sorry, Monday."
    private let draft = "Move the call to Monday."

    private func take(_ id: UUID = UUID(), _ text: String? = nil,
                      unfinished: Bool = false, other: Bool = false) -> HistoryEntry {
        HistoryEntry(id: id, date: .distantPast, text: text ?? source, audioFileName: nil,
                     appCategory: .messaging, isUnfinished: unfinished, isOtherVoice: other)
    }

    func testOpeningAReviewNeverCopiesAndCopyUsesExactlyTheDisplayedDraft() throws {
        let entry = take()
        let review = try XCTUnwrap(CleanupReview(entry, covered: false, shaped: false))
        var copies: [String] = []
        XCTAssertEqual(review.original.utf8.map { $0 }, entry.text.utf8.map { $0 })
        XCTAssertEqual(review.draft, draft)
        XCTAssertEqual(review.operation, .weekday)
        XCTAssertTrue(copies.isEmpty)
        XCTAssertTrue(review.copy(ifCurrent: entry, covered: false, shaped: false) { value in
            copies.append(value)
            return true
        })
        XCTAssertEqual(copies, [draft])
        XCTAssertEqual(entry.text, source)
        XCTAssertFalse(review.copy(ifCurrent: entry, covered: false, shaped: false) { _ in false })
    }

    func testHiddenMissingShapedChangedOrReplacedRowsCannotBeCopied() throws {
        let entry = take()
        let review = try XCTUnwrap(CleanupReview(entry, covered: false, shaped: false))
        for current: HistoryEntry? in [nil, take(), take(entry.id, "The amount changed."),
                                     take(entry.id, unfinished: true), take(entry.id, other: true)] {
            XCTAssertFalse(review.copy(ifCurrent: current, covered: false, shaped: false) { _ in
                XCTFail("Stale review was copied")
                return true
            })
        }
        for (covered, shaped) in [(true, false), (false, true)] {
            XCTAssertNil(CleanupReview(entry, covered: covered, shaped: shaped))
            XCTAssertFalse(review.copy(ifCurrent: entry, covered: covered, shaped: shaped) { _ in
                XCTFail("Hidden or reformatted text was copied")
                return true
            })
        }
    }

    func testWordlessUnfinishedOrOtherVoicesHaveNoReview() {
        for entry in [take(UUID(), ""), take(UUID(), "   "), take(unfinished: true), take(other: true),
                      take(UUID(), String(repeating: "а", count: 1025))] {
            XCTAssertNil(CleanupReview(entry, covered: false, shaped: false))
        }
    }

    func testReviewNeverOffersTheOriginalAsAnEdit() throws {
        for text in [
            "Do not send the file unless both reviewers agree.",
            "Keep The The and Duran Duran on the poster.",
            "The exact wording was we meet on friday, sorry, saturday.",
            "Можешь поднять лимит на 8 евро и на 80 евро, только если Семён согласится.",
            "Оставь слова мы встречаемся в пятницу, точнее, в субботу.",
            "We reviewed this, we reviewed this yesterday.",
            "When did, uh, who built the bridge?",
            "Как можно, точнее, где нас будут ждать?",
            "Напиши «Я хотела, я хочу изменить письмо».",
        ] {
            let entry = take(UUID(), text)
            let review = try XCTUnwrap(CleanupReview(entry, covered: false, shaped: false))
            XCTAssertEqual(review.original, text)
            XCTAssertNil(review.draft)
            XCTAssertFalse(review.copy(ifCurrent: entry, covered: false, shaped: false) { _ in
                XCTFail("Nothing was suggested")
                return true
            })
        }
    }

    func testOnlyWeekdayChangesReachTheApp() {
        for text in [
            "You may increase the cap by another €47, euros, another €47, euros, sorry, not pounds, euros, only if really needed.",
            "Можешь увеличить лимит на 32 евро, извини, не долларов, евро, только если очень нужно.",
            "I was going to, I need to confirm the appointment.",
            "Нам нужно посмотреть на, нам нужно посмотреть на этот чертёж.",
            "When did, uh, who built the bridge?",
            "We carry on, we carry on every day.",
            "Move the call to Friday, sorry, Monday or Tuesday.",
            "Не переноси встречу на пятницу, точнее, на понедельник.",
        ] {
            for saved in [true, false] {
                let edit = SpokenRepair.preview(text, enabled: true, reviewingSavedText: saved)
                XCTAssertEqual(edit.original, text)
                XCTAssertEqual(edit.operation, .unchanged, text)
                XCTAssertNil(edit.proposal, text)
            }
        }
    }

    func testWeekdayCorrectionsCanBeReviewedInBothLanguages() throws {
        for (utterance, expected) in [
            ("Could you move the delivery to Monday, sorry, Thursday?", "Could you move the delivery to Thursday?"),
            ("Перенеси встречу на пятницу, точнее, на понедельник.", "Перенеси встречу на понедельник."),
        ] {
            let review = try XCTUnwrap(CleanupReview(take(UUID(), utterance), covered: false, shaped: false))
            XCTAssertEqual(review.operation, .weekday)
            XCTAssertEqual(review.draft, expected)
        }
    }

    func testEnglishAndRussianHaveSeparateCopyAndReviewActions() {
        XCTAssertEqual(CleanupWords(language: .english).copy, "Copy draft")
        XCTAssertEqual(CleanupWords(language: .russian).copy, "Скопировать вариант")
        XCTAssertEqual(CleanupWords(language: .english).menu, "Review weekday change…")
        XCTAssertEqual(CleanupWords(language: .russian).menu, "Проверить день недели…")
    }
}
#endif
