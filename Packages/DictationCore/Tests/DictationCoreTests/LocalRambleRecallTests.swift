import XCTest
@testable import DictationCore

final class LocalRambleRecallTests: XCTestCase {
    func testHybridSearchRanksExactAndMorphologicalMatchesAcrossEnglishRussianAndEuropeanScripts() {
        let t0 = Date(timeIntervalSince1970: 1_750_000_000)

        let docEnglish = RecallDocument(
            kind: .meeting,
            title: "Audio Routing Sync",
            createdAt: t0,
            durationSeconds: 180,
            text: "We fixed AirPods A2DP quality by preferring the MacBook microphone over Bluetooth HFP during dictation.",
            wordSpans: [
                WordTimeSpan(word: "We", startSeconds: 60.0, endSeconds: 60.3),
                WordTimeSpan(word: "fixed", startSeconds: 60.4, endSeconds: 60.8),
                WordTimeSpan(word: "AirPods", startSeconds: 61.0, endSeconds: 61.6),
                WordTimeSpan(word: "A2DP", startSeconds: 61.7, endSeconds: 62.3),
                WordTimeSpan(word: "quality", startSeconds: 62.4, endSeconds: 62.9),
                WordTimeSpan(word: "by", startSeconds: 63.0, endSeconds: 63.2),
                WordTimeSpan(word: "preferring", startSeconds: 63.3, endSeconds: 63.9),
                WordTimeSpan(word: "the", startSeconds: 64.0, endSeconds: 64.1),
                WordTimeSpan(word: "MacBook", startSeconds: 64.2, endSeconds: 64.8),
                WordTimeSpan(word: "microphone", startSeconds: 64.9, endSeconds: 65.5),
            ],
            audioReference: "recordings/audio-sync.wav"
        )

        let docRussian = RecallDocument(
            kind: .dictation,
            title: "Договор с клиентом",
            createdAt: t0.addingTimeInterval(3_600),
            durationSeconds: 120,
            text: "Нужно согласовать договор по деплою новой версии и отправить счёт на оплату до пятницы.",
            wordSpans: [
                WordTimeSpan(word: "Нужно", startSeconds: 12.0, endSeconds: 12.5),
                WordTimeSpan(word: "согласовать", startSeconds: 12.6, endSeconds: 13.4),
                WordTimeSpan(word: "договор", startSeconds: 13.5, endSeconds: 14.2),
                WordTimeSpan(word: "по", startSeconds: 14.3, endSeconds: 14.5),
                WordTimeSpan(word: "деплою", startSeconds: 14.6, endSeconds: 15.3),
                WordTimeSpan(word: "новой", startSeconds: 15.4, endSeconds: 15.9),
                WordTimeSpan(word: "версии", startSeconds: 16.0, endSeconds: 16.6),
            ],
            audioReference: "recordings/contract-ru.wav"
        )

        let docGerman = RecallDocument(
            kind: .voiceNote,
            title: "Zürich Überweisung",
            createdAt: t0.addingTimeInterval(7_200),
            durationSeconds: 45,
            text: "Die Überweisung nach Zürich für die Konferenz wurde heute Morgen bestätigt.",
            audioReference: "recordings/zurich-de.wav"
        )

        var index = LocalRambleRecallIndex(documents: [docEnglish, docRussian])
        index.upsert(docGerman)
        XCTAssertEqual(index.documentCount, 3)

        // 1. English search returns docEnglish #1 with exact [01:01] audio citation chip!
        let enHits = index.search(query: "AirPods A2DP microphone")
        XCTAssertEqual(enHits.first?.documentID, docEnglish.id)
        XCTAssertGreaterThan(enHits[0].bm25Score, 0)
        XCTAssertGreaterThan(enHits[0].ngramCosineScore, 0)
        let enCitation = try! XCTUnwrap(enHits[0].citations.first)
        XCTAssertEqual(enCitation.formattedTimestamp, "[01:01]")
        XCTAssertEqual(enCitation.startSeconds, 61.0, accuracy: 1.5)
        XCTAssertEqual(enCitation.audioReference, "recordings/audio-sync.wav")

        // 2. Russian morphological inflection ("договора деплоить" matches "договор по деплою" via n-grams!)
        let ruHits = index.search(query: "договора деплоить")
        XCTAssertEqual(ruHits.first?.documentID, docRussian.id)
        let ruCitation = try! XCTUnwrap(ruHits[0].citations.first)
        XCTAssertEqual(ruCitation.formattedTimestamp, "[00:13]")

        // 3. European script diacritic folding ("uberweisung zurich" matches "Überweisung Zürich"!)
        let deHits = index.search(query: "uberweisung zurich")
        XCTAssertEqual(deHits.first?.documentID, docGerman.id)
        XCTAssertFalse(deHits[0].citations.isEmpty)

        // 4. Answer summary includes clickable [mm:ss] timestamp chip
        let summary = index.answerSummary(for: "AirPods A2DP")
        XCTAssertTrue(summary.contains("[01:01]"))

        // 5. Removing a document drops it cleanly from future recall
        index.remove(id: docGerman.id)
        XCTAssertEqual(index.documentCount, 2)
        XCTAssertTrue(index.search(query: "uberweisung zurich").isEmpty)
    }
}
