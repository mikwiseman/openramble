import DictationCore
import Foundation
import XCTest

final class FirstMinuteModelPolicyTests: XCTestCase {
    func testEligibleLanguagesDownloadStarterFirstAndOthersGoStraightToMain() {
        for language in AppLanguage.allCases {
            let policy = FirstMinuteModelPolicy(
                language: language,
                starterAvailable: true,
                starter: .absent,
                main: .absent
            )
            let eligible = FirstMinuteModelPolicy.starterLanguages.contains(language)
            XCTAssertEqual(policy.usesStarter, eligible, "\(language)")
            XCTAssertEqual(policy.nextDownload, eligible ? .starter : .main, "\(language)")
            XCTAssertEqual(policy.answering, .none, "\(language)")
            XCTAssertEqual(policy.switchAction, .keep, "\(language)")
            XCTAssertFalse(policy.removesStarter, "\(language)")
            XCTAssertNil(policy.notice, "\(language)")
        }

        let unavailable = FirstMinuteModelPolicy(
            language: .english,
            starterAvailable: false,
            starter: .absent,
            main: .absent
        )
        XCTAssertFalse(unavailable.usesStarter)
        XCTAssertEqual(unavailable.nextDownload, .main)
        XCTAssertEqual(unavailable.answering, .none)
        XCTAssertNil(unavailable.notice)
    }

    func testStarterAnswersWhileMainDownloadsAndVerifies() {
        // Wait for the small starter to finish before saturating the line with the full model.
        let starterDownloading = FirstMinuteModelPolicy(
            language: .russian,
            starterAvailable: true,
            starter: .downloading(receivedBytes: 12_000_000, totalBytes: 33_000_000),
            main: .absent
        )
        XCTAssertEqual(starterDownloading.answering, .none)
        XCTAssertEqual(starterDownloading.nextDownload, .none)
        XCTAssertNil(starterDownloading.notice)

        // Starter landed: start the full download in the background while starter answers.
        let starterReady = FirstMinuteModelPolicy(
            language: .russian,
            starterAvailable: true,
            starter: .ready(isWarmedUp: true),
            main: .absent,
            currentlyServing: .starter
        )
        XCTAssertEqual(starterReady.answering, .starter)
        XCTAssertEqual(starterReady.nextDownload, .main)
        XCTAssertEqual(starterReady.switchAction, .keep)
        XCTAssertFalse(starterReady.removesStarter)
        XCTAssertEqual(starterReady.notice, .usingStarterWhileMainStarts)

        // Full model downloading: starter keeps answering and shows progress.
        let mainDownloading = FirstMinuteModelPolicy(
            language: .ukrainian,
            starterAvailable: true,
            starter: .ready(isWarmedUp: true),
            main: .downloading(receivedBytes: 240_000_000, totalBytes: 894_238_180),
            currentlyServing: .starter
        )
        XCTAssertEqual(mainDownloading.answering, .starter)
        XCTAssertEqual(mainDownloading.nextDownload, .none)
        XCTAssertEqual(
            mainDownloading.notice,
            .usingStarterWhileMainDownloads(receivedMegabytes: 240, totalMegabytes: 894)
        )

        // Full model verifying: starter still answers with an honest checking notice.
        let mainVerifying = FirstMinuteModelPolicy(
            language: .english,
            starterAvailable: true,
            starter: .ready(isWarmedUp: true),
            main: .verifying,
            currentlyServing: .starter
        )
        XCTAssertEqual(mainVerifying.answering, .starter)
        XCTAssertEqual(mainVerifying.nextDownload, .none)
        XCTAssertEqual(mainVerifying.notice, .usingStarterWhileMainVerifies)
    }

    func testSwitchWaitsForActiveTakeAndKeepsStarterUntilMainWarmsUp() {
        // Full model verified while the person is mid-sentence: never interrupt.
        let midTake = FirstMinuteModelPolicy(
            language: .english,
            starterAvailable: true,
            starter: .ready(isWarmedUp: true),
            main: .ready(isWarmedUp: false),
            currentlyServing: .starter,
            isRecognitionInProgress: true
        )
        XCTAssertEqual(midTake.answering, .starter)
        XCTAssertEqual(midTake.switchAction, .waitForIdle)
        XCTAssertFalse(midTake.removesStarter)
        XCTAssertEqual(midTake.notice, .switchPendingAfterTake)

        // Idle, full model verified on disk but not yet warmed up: swap now, keep starter as fallback.
        let swapWhenIdle = FirstMinuteModelPolicy(
            language: .english,
            starterAvailable: true,
            starter: .ready(isWarmedUp: true),
            main: .ready(isWarmedUp: false),
            currentlyServing: .starter,
            isRecognitionInProgress: false
        )
        XCTAssertEqual(swapWhenIdle.answering, .main)
        XCTAssertEqual(swapWhenIdle.switchAction, .switchToMain)
        XCTAssertFalse(swapWhenIdle.removesStarter, "starter stays until full model warms up")
        XCTAssertNil(swapWhenIdle.notice)

        // Full model warmed up, but engine still holds starter open: switch before deleting files.
        let warmedWhileStarterStillOpen = FirstMinuteModelPolicy(
            language: .english,
            starterAvailable: true,
            starter: .ready(isWarmedUp: true),
            main: .ready(isWarmedUp: true),
            currentlyServing: .starter,
            isRecognitionInProgress: false
        )
        XCTAssertEqual(warmedWhileStarterStillOpen.answering, .main)
        XCTAssertEqual(warmedWhileStarterStillOpen.switchAction, .switchToMain)
        XCTAssertFalse(warmedWhileStarterStillOpen.removesStarter, "never unlink weights still held by engine")

        // Full model warmed up and serving, but a dictation is running: defer cleanup.
        let busyOnMain = FirstMinuteModelPolicy(
            language: .english,
            starterAvailable: true,
            starter: .ready(isWarmedUp: true),
            main: .ready(isWarmedUp: true),
            currentlyServing: .main,
            isRecognitionInProgress: true
        )
        XCTAssertEqual(busyOnMain.answering, .main)
        XCTAssertEqual(busyOnMain.switchAction, .keep)
        XCTAssertFalse(busyOnMain.removesStarter)

        // Full model warmed up, serving, and idle: safe to delete the temporary starter.
        let settledOnMain = FirstMinuteModelPolicy(
            language: .english,
            starterAvailable: true,
            starter: .ready(isWarmedUp: true),
            main: .ready(isWarmedUp: true),
            currentlyServing: .main,
            isRecognitionInProgress: false
        )
        XCTAssertFalse(settledOnMain.usesStarter)
        XCTAssertEqual(settledOnMain.answering, .main)
        XCTAssertEqual(settledOnMain.nextDownload, .none)
        XCTAssertEqual(settledOnMain.switchAction, .keep)
        XCTAssertTrue(settledOnMain.removesStarter)
        XCTAssertNil(settledOnMain.notice)
    }

    func testFailuresNeverStrandDictationOrFirstRun() {
        // Starter fails to download: fall straight through to the full model and clean up.
        let starterFailed = FirstMinuteModelPolicy(
            language: .english,
            starterAvailable: true,
            starter: .failed,
            main: .absent
        )
        XCTAssertEqual(starterFailed.answering, .none)
        XCTAssertEqual(starterFailed.nextDownload, .main)
        XCTAssertTrue(starterFailed.removesStarter)
        XCTAssertNil(starterFailed.notice)

        // Full model download or warm-up fails while starter is ready: keep dictating on starter.
        let mainFailed = FirstMinuteModelPolicy(
            language: .english,
            starterAvailable: true,
            starter: .ready(isWarmedUp: true),
            main: .failed,
            currentlyServing: .starter
        )
        XCTAssertEqual(mainFailed.answering, .starter)
        XCTAssertEqual(mainFailed.nextDownload, .main)
        XCTAssertEqual(mainFailed.switchAction, .keep)
        XCTAssertFalse(mainFailed.removesStarter)
        XCTAssertEqual(mainFailed.notice, .usingStarterAfterMainFailed)

        // Returning user who already has the full model never fetches a starter.
        let returningUser = FirstMinuteModelPolicy(
            language: .english,
            starterAvailable: true,
            starter: .absent,
            main: .ready(isWarmedUp: true),
            currentlyServing: .main
        )
        XCTAssertFalse(returningUser.usesStarter)
        XCTAssertEqual(returningUser.answering, .main)
        XCTAssertEqual(returningUser.nextDownload, .none)
        XCTAssertFalse(returningUser.removesStarter)
        XCTAssertNil(returningUser.notice)
    }

    func testEveryNoticeIsTranslatedInEveryLanguage() {
        let notices: [FirstMinuteModelPolicy.Notice] = [
            .usingStarterWhileMainStarts,
            .usingStarterWhileMainDownloads(receivedMegabytes: 120, totalMegabytes: 894),
            .usingStarterWhileMainVerifies,
            .switchPendingAfterTake,
            .usingStarterAfterMainFailed,
        ]
        for notice in notices {
            let english = notice.message(language: .english)
            XCTAssertFalse(english.isEmpty)
            if case .usingStarterWhileMainDownloads = notice {
                XCTAssertTrue(english.contains("120") && english.contains("894"), english)
            }
            for language in AppLanguage.allCases where language != .english {
                let translated = notice.message(language: language)
                XCTAssertFalse(translated.isEmpty, "\(language): \(notice)")
                XCTAssertNotEqual(translated, english, "\(language): \(notice) left in English")
                if case .usingStarterWhileMainDownloads = notice {
                    XCTAssertTrue(translated.contains("120") && translated.contains("894"), "\(language): \(translated)")
                }
            }
        }
    }
}
