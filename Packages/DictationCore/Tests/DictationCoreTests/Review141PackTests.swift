import DictationCore
import XCTest

final class Review141PackTests: XCTestCase {
    func testOldDiskFailureDoesNotMaskANowCompletePlan() {
        let plan = VoiceBundlePlan(
            onlyMyVoice: true, readsMyLips: false, languages: [], canRunLanguageHelpers: false
        )
        let summary = VoiceBundleSummary.evaluate(
            plan: plan, states: [.cleaner: .ready(isManagedDownload: true)],
            byteCounts: [.cleaner: 31_000_000], canDownload: [.cleaner: true],
            batchFailure: "not enough disk space"
        )
        XCTAssertEqual(summary.missingItems, [])
        XCTAssertEqual(summary.phase, .ready)
        XCTAssertFalse(summary.showsQuietRow)
    }
}
