import DictationCore
import XCTest

final class VoiceChoiceRulesTests: XCTestCase {
    private let byteCounts: [VoiceBundleItem: Int64] = [
        .cleaner: 31_000_000,
        .englishHelper: 994_461_408,
        .russianHelper: 854_955_648,
        .lips: 12_000_000,
    ]

    func testMissingPlaceholderShowsQuietRowWithoutDownloadButton() {
        let plan = VoiceBundlePlan(
            onlyMyVoice: true,
            readsMyLips: false,
            languages: [.english],
            canRunLanguageHelpers: true
        )
        let summary = VoiceBundleSummary.evaluate(
            plan: plan,
            states: [:],
            byteCounts: byteCounts,
            canDownload: [.cleaner: false, .englishHelper: false]
        )
        let row = VoicePackRowPlan(summary)
        XCTAssertTrue(summary.showsQuietRow)
        XCTAssertNil(row.action)
        XCTAssertEqual(row.hint, "Missing: sound cleaner, English. Dictation keeps working without it.")
        XCTAssertFalse(row.canRemove)
    }

    func testMissingDownloadableShowsSingleClickButtonWithExactMegabytes() {
        let plan = VoiceBundlePlan(
            onlyMyVoice: true,
            readsMyLips: true,
            languages: [.english],
            canRunLanguageHelpers: true
        )
        let summary = VoiceBundleSummary.evaluate(
            plan: plan,
            states: [:],
            byteCounts: byteCounts,
            canDownload: [.cleaner: true, .englishHelper: true, .lips: true]
        )
        let row = VoicePackRowPlan(summary)
        XCTAssertEqual(row.action, .download(megabytes: 1037))
        XCTAssertEqual(row.action?.title, "Download · 1037 MB")
        XCTAssertEqual(row.hint, "Missing: sound cleaner, English, lip reading. Dictation keeps working without it.")
    }

    func testDownloadingAndVerifyingAndDeletingAndReadyPlans() {
        let plan = VoiceBundlePlan(
            onlyMyVoice: true,
            readsMyLips: false,
            languages: [.russian],
            canRunLanguageHelpers: true
        )

        let downloading = VoiceBundleSummary.evaluate(
            plan: plan,
            states: [:],
            byteCounts: byteCounts,
            canDownload: [.cleaner: true, .russianHelper: true],
            activeBatchProgress: (receivedBytes: 200_000_000, totalBytes: 886_000_000)
        )
        let dlRow = VoicePackRowPlan(downloading)
        XCTAssertEqual(dlRow.action, .cancel)
        XCTAssertEqual(dlRow.progressLabel, "200 of 886 MB")
        XCTAssertFalse(dlRow.canRemove)

        let verifying = VoiceBundleSummary.evaluate(
            plan: plan,
            states: [:],
            byteCounts: byteCounts,
            canDownload: [.cleaner: true, .russianHelper: true],
            isBatchVerifying: true
        )
        XCTAssertEqual(VoicePackRowPlan(verifying).hint, "Verifying download")
        XCTAssertNil(VoicePackRowPlan(verifying).action)

        let readyManaged = VoiceBundleSummary.evaluate(
            plan: plan,
            states: [.cleaner: .ready(isManagedDownload: true), .russianHelper: .ready(isManagedDownload: true)],
            byteCounts: byteCounts,
            canDownload: [.cleaner: true, .russianHelper: true]
        )
        let readyRow = VoicePackRowPlan(readyManaged)
        XCTAssertTrue(readyRow.isReady)
        XCTAssertTrue(readyRow.canRemove)
        XCTAssertEqual(readyRow.removableMegabytes, 886)
        XCTAssertFalse(readyManaged.showsQuietRow)
    }

    func testReadsMyLipsAndLearnMyLipsCopyHavePlainSentencesAndNoDashes() {
        XCTAssertEqual(ReadsMyLipsCopy.title, "Also read my lips")
        XCTAssertEqual(
            ReadsMyLipsCopy.privacyNote,
            "Camera pictures stay in memory on this Mac and are never saved."
        )
        XCTAssertEqual(
            ReadsMyLipsCopy.hint,
            "Camera pictures stay in memory on this Mac and are never saved.\nRamble watches the mouth in front of the Mac, whoever it belongs to."
        )
        XCTAssertEqual(LearnMyLipsCopy.title, "Learn my lips")
        XCTAssertEqual(
            LearnMyLipsCopy.whatIsKept,
            "Keeps numbers about how your lips move on this Mac."
        )
        for text in [ReadsMyLipsCopy.title, ReadsMyLipsCopy.privacyNote, LearnMyLipsCopy.title, LearnMyLipsCopy.whatIsKept] {
            XCTAssertFalse(text.contains("—"))
            XCTAssertFalse(text.contains("–"))
            XCTAssertFalse(text.contains("-"))
        }
        let active = LearnLipsSummary(learnedSeconds: 900, isPersonalMapInUse: true, hasAnyStoredSums: true)
        XCTAssertEqual(
            LearnMyLipsCopy.settingsHint(for: active),
            "Keeps numbers about how your lips move on this Mac.\nLearned 15 min · your version is in use"
        )
    }
}
