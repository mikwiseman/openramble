import DictationCore
import XCTest

final class VoiceChoiceRulesTests: XCTestCase {
    private let byteCounts: [VoiceBundleItem: Int64] = [
        .cleaner: 31_000_000,
        .englishHelper: 994_461_408,
        .russianHelper: 854_955_648,
        .lips: 12_000_000,
        .lipReader: 429_905_088,
    ]

    func testMissingPlaceholderShowsQuietRowWithoutDownloadButton() {
        let plan = VoiceBundlePlan(
            onlyMyVoice: true,
            readsMyLips: false
        )
        let summary = VoiceBundleSummary.evaluate(
            plan: plan,
            states: [:],
            byteCounts: byteCounts,
            canDownload: [.cleaner: false]
        )
        let row = VoicePackRowPlan(summary)
        XCTAssertTrue(summary.showsQuietRow)
        XCTAssertNil(row.action)
        XCTAssertEqual(row.hint, "Missing: sound cleaner. Dictation keeps working without it.")
        XCTAssertFalse(row.canRemove)
    }

    func testMissingDownloadableShowsSingleClickButtonWithExactMegabytes() {
        let plan = VoiceBundlePlan(
            onlyMyVoice: true,
            readsMyLips: true
        )
        let summary = VoiceBundleSummary.evaluate(
            plan: plan,
            states: [:],
            byteCounts: byteCounts,
            canDownload: [.cleaner: true, .lipReader: true]
        )
        let row = VoicePackRowPlan(summary)
        XCTAssertEqual(row.action, .download(megabytes: 461))
        XCTAssertEqual(row.action?.title, "Download · 461 MB")
        XCTAssertEqual(row.hint, "Missing: sound cleaner, lip reading. Dictation keeps working without it.")
    }

    func testDownloadingAndVerifyingAndDeletingAndReadyPlans() {
        let plan = VoiceBundlePlan(
            onlyMyVoice: true,
            readsMyLips: false
        )

        let downloading = VoiceBundleSummary.evaluate(
            plan: plan,
            states: [:],
            byteCounts: byteCounts,
            canDownload: [.cleaner: true],
            activeBatchProgress: (receivedBytes: 20_000_000, totalBytes: 31_000_000)
        )
        let dlRow = VoicePackRowPlan(downloading)
        XCTAssertEqual(dlRow.action, .cancel)
        XCTAssertEqual(dlRow.progressLabel, "20 of 31 MB")
        XCTAssertFalse(dlRow.canRemove)

        let verifying = VoiceBundleSummary.evaluate(
            plan: plan,
            states: [:],
            byteCounts: byteCounts,
            canDownload: [.cleaner: true],
            isBatchVerifying: true
        )
        XCTAssertEqual(VoicePackRowPlan(verifying).hint, "Verifying download")
        XCTAssertNil(VoicePackRowPlan(verifying).action)

        let readyManaged = VoiceBundleSummary.evaluate(
            plan: plan,
            states: [.cleaner: .ready(isManagedDownload: true)],
            byteCounts: byteCounts,
            canDownload: [.cleaner: true]
        )
        let readyRow = VoicePackRowPlan(readyManaged)
        XCTAssertTrue(readyRow.isReady)
        XCTAssertTrue(readyRow.canRemove)
        XCTAssertEqual(readyRow.removableMegabytes, 31)
        XCTAssertFalse(readyManaged.showsQuietRow)
        XCTAssertTrue(readyRow.comesBack)

        let leftBehind = VoicePackRowPlan(VoiceBundleSummary.evaluate(
            plan: VoiceBundlePlan(onlyMyVoice: false, readsMyLips: false),
            states: [:],
            byteCounts: byteCounts,
            canDownload: [:],
            leftovers: [.cleaner]
        ))
        XCTAssertTrue(leftBehind.canRemove)
        XCTAssertFalse(leftBehind.isReady, "it only takes up room")
        XCTAssertFalse(leftBehind.comesBack)
    }

    func testReadsMyLipsAndLearnMyLipsCopyHavePlainSentencesAndNoDashes() {
        XCTAssertEqual(ReadsMyLipsCopy.title, "Read my lips")
        XCTAssertEqual(
            ReadsMyLipsCopy.privacyNote,
            "Camera pictures stay in memory on this Mac and are never saved."
        )
        XCTAssertEqual(
            ReadsMyLipsCopy.hint(),
            "An experiment. Whisper softly in English and look at the camera.\nCamera pictures stay in memory on this Mac and are never saved."
        )
        // Whoever only moves the lips gets no words yet, and has to know it before and after.
        XCTAssertTrue(ReadsMyLipsCopy.whatFor().contains("understand your whisper"))
        XCTAssertTrue(ReadsMyLipsCopy.howToTry().hasPrefix("Whisper softly and look at the camera."))
        XCTAssertTrue(ReadsMyLipsCopy.louder().hasPrefix("Lips alone aren’t enough yet."))
        // With the experiment they do now and then. It is said as a try and not as a promise.
        XCTAssertEqual(
            ReadsMyLipsCopy.how(isSoundless: true),
            "An experiment. Whisper softly in English and look at the camera. Without a sound it works only sometimes."
        )
        XCTAssertEqual(
            ReadsMyLipsCopy.howToTry(isSoundless: true),
            "Whisper softly in English and look at the camera. Without a sound it works only sometimes. Meanwhile this Mac plays two people talking, as a test."
        )
        XCTAssertTrue(ReadsMyLipsCopy.louder(isSoundless: true).hasPrefix("Ramble couldn’t read that from your lips."))
        XCTAssertEqual(LearnMyLipsCopy.title, "Learn my lips")
        XCTAssertEqual(
            LearnMyLipsCopy.whatIsKept,
            "Saves measurements of how your lips move, only on this Mac."
        )
        for text in [ReadsMyLipsCopy.title, ReadsMyLipsCopy.privacyNote, LearnMyLipsCopy.title, LearnMyLipsCopy.whatIsKept] {
            XCTAssertFalse(text.contains("—"))
            XCTAssertFalse(text.contains("–"))
            XCTAssertFalse(text.contains("-"))
        }
        let active = LearnLipsSummary(learnedSeconds: 900, isPersonalMapInUse: true, hasAnyStoredSums: true)
        XCTAssertEqual(
            LearnMyLipsCopy.settingsHint(for: active),
            "Saves measurements of how your lips move, only on this Mac.\nLearned from 15 min · in use"
        )
    }
}
