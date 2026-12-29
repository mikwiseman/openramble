import DictationCore
import Foundation
import XCTest

final class VoiceBundlePolicyTests: XCTestCase {
    private let sizes: [VoiceBundleItem: Int64] = [
        .cleaner: 31_000_000,
        .englishHelper: 994_461_408, // 971 MB + 23 MB Voice Lock
        .russianHelper: 854_955_648, // 855 MB
        .otherRussianHelper: 886_385_216,
        .lips: 12_000_000,
        .lipReader: 429_905_088,
    ]

    private let allDownloadable: [VoiceBundleItem: Bool] = [
        .cleaner: true,
        .englishHelper: true,
        .russianHelper: true,
        .otherRussianHelper: true,
        .lips: true,
        .lipReader: true,
    ]

    // MARK: - Plan selection by choices and spoken languages

    func testOffMeansNoItemsWanted() {
        let plan = VoiceBundlePlan(
            onlyMyVoice: false,
            readsMyLips: false
        )
        XCTAssertTrue(plan.isEmpty)
        XCTAssertEqual(plan.wanted, [])
    }

    /// Nobody has to have the model of a language, so nobody is told it is missing.
    func testOnlyMeWantsTheCleanerAndNoModelOfALanguage() {
        XCTAssertEqual(VoiceBundlePlan(onlyMyVoice: true, readsMyLips: false).wanted, [.cleaner])
        XCTAssertEqual(
            VoiceBundlePlan(onlyMyVoice: true, readsMyLips: false, cleansOtherVoicesAllowed: false).wanted, []
        )
        XCTAssertEqual(SecondEar.Language.allCases.map { VoiceBundleItem($0).language }, SecondEar.Language.allCases)
        XCTAssertEqual(VoiceBundleItem(.russian), .russianHelper, "the other one is asked for by name")
        XCTAssertEqual(VoiceBundleItem.otherRussianHelper.language, .russian)
    }

    func testCameraRowAddsTheLipReaderOnlyWhenTurnedOn() {
        let withCamera = VoiceBundlePlan(
            onlyMyVoice: true,
            readsMyLips: true
        )
        XCTAssertEqual(withCamera.wanted, [.cleaner, .lipReader])

        let cameraAlone = VoiceBundlePlan(
            onlyMyVoice: false,
            readsMyLips: true
        )
        XCTAssertEqual(cameraAlone.wanted, [.lipReader])
        XCTAssertNil(VoiceBundleItem.lipReader.language)
        XCTAssertTrue(
            VoiceBundleItem.lipReader.requiresLanguageHelperHardware, "it only takes part beside the English model"
        )
    }

    // MARK: - Old settings keep their meaning

    func testOldSettingsKeepTheirMeaning() {
        let fresh = VoiceLegacySettings()
        XCTAssertFalse(fresh.voiceLockEnabled)
        XCTAssertTrue(fresh.cleansOtherVoices)
        XCTAssertTrue(fresh.checksWordsTwice)
        XCTAssertTrue(fresh.secondEarWritesEnglish)
        XCTAssertFalse(fresh.readsMyLips)
        XCTAssertFalse(fresh.learnsYourLips)
        XCTAssertFalse(fresh.threeMicrophones)

        let optedOut = VoiceLegacySettings(
            storedVoiceLock: true,
            storedCleansOtherVoices: false,
            storedChecksWordsTwice: false,
            storedSecondEarWritesEnglish: false,
            storedLipReadingEnabled: true,
            storedLearnsYourLips: false,
            storedThreeMicrophones: false
        )
        XCTAssertTrue(optedOut.voiceLockEnabled)
        XCTAssertFalse(optedOut.cleansOtherVoices)
        XCTAssertFalse(optedOut.checksWordsTwice)
        XCTAssertFalse(optedOut.secondEarWritesEnglish)
        XCTAssertTrue(optedOut.readsMyLips)
        XCTAssertFalse(optedOut.learnsYourLips)
        XCTAssertFalse(optedOut.threeMicrophones)

        let planFromOptOut = VoiceBundlePlan(
            settings: optedOut,
            knowsVoice: true
        )
        XCTAssertEqual(planFromOptOut.wanted, [.lipReader])

        let cameraOnDefaultLearn = VoiceLegacySettings(storedLipReadingEnabled: true)
        XCTAssertTrue(cameraOnDefaultLearn.readsMyLips)
        XCTAssertFalse(cameraOnDefaultLearn.learnsYourLips)

        let cameraOnStoredLearn = VoiceLegacySettings(
            storedLipReadingEnabled: true,
            storedLearnsYourLips: true
        )
        XCTAssertTrue(cameraOnStoredLearn.readsMyLips)
        XCTAssertTrue(cameraOnStoredLearn.learnsYourLips)
    }

    // MARK: - Unified sizes, states, and quiet row

    func testSummaryReportsExactCombinedMegabytesBeforeDownload() {
        let plan = VoiceBundlePlan(
            onlyMyVoice: true,
            readsMyLips: true
        )
        let summary = VoiceBundleSummary.evaluate(
            plan: plan,
            states: [:],
            byteCounts: sizes,
            canDownload: allDownloadable
        )
        XCTAssertEqual(summary.missingItems, [.cleaner, .lipReader])
        XCTAssertEqual(summary.missingMegabytes, 461)
        XCTAssertEqual(summary.phase, .missing(megabytes: 461, canDownload: true))
        XCTAssertTrue(summary.showsQuietRow)
        XCTAssertTrue(summary.canDownloadMissing)
    }

    func testSummarySubtractsAlreadyInstalledFilesFromDownloadSize() {
        let plan = VoiceBundlePlan(
            onlyMyVoice: true,
            readsMyLips: true
        )
        let states: [VoiceBundleItem: VoiceBundleItemState] = [
            .cleaner: .ready(isManagedDownload: true),
            .lipReader: .notInstalled,
        ]
        let summary = VoiceBundleSummary.evaluate(
            plan: plan,
            states: states,
            byteCounts: sizes,
            canDownload: allDownloadable
        )
        XCTAssertEqual(summary.missingItems, [.lipReader])
        XCTAssertEqual(summary.missingMegabytes, 430)
        XCTAssertEqual(summary.phase, .missing(megabytes: 430, canDownload: true))
        XCTAssertEqual(summary.removableItems, [.cleaner])
        XCTAssertEqual(summary.removableMegabytes, 31)
    }

    func testPlaceholderManifestsStillShowQuietMissingRowWithoutBrokenDownload() {
        let plan = VoiceBundlePlan(
            onlyMyVoice: true,
            readsMyLips: false
        )
        let summary = VoiceBundleSummary.evaluate(
            plan: plan,
            states: [:],
            byteCounts: sizes,
            canDownload: [:]
        )
        XCTAssertEqual(summary.phase, .missing(megabytes: 31, canDownload: false))
        XCTAssertTrue(summary.showsQuietRow)
        XCTAssertFalse(summary.canDownloadMissing)
    }

    func testFilesNobodyCanGetAreNotAskedFor() {
        let plan = VoiceBundlePlan(
            onlyMyVoice: true, readsMyLips: false
        )
        func summary(
            _ states: [VoiceBundleItem: VoiceBundleItemState], _ canDownload: [VoiceBundleItem: Bool]
        ) -> VoiceBundleSummary {
            .evaluate(
                plan: plan.obtainable(states: states, canDownload: canDownload),
                states: states, byteCounts: sizes, canDownload: canDownload
            )
        }

        // Nothing here and no address: no row at all.
        let nothing = summary([:], [:])
        XCTAssertEqual(nothing.phase, .idle)
        XCTAssertFalse(nothing.showsQuietRow)
        XCTAssertFalse(nothing.showsInModelsList)

        // A file put there by hand counts.
        let placed = summary([.cleaner: .ready(isManagedDownload: false)], [:])
        XCTAssertEqual(placed.wanted, [.cleaner])
        XCTAssertEqual(placed.phase, .ready)

        // As soon as it has an address, it is offered, with a button that works.
        let published = summary([:], [.cleaner: true])
        XCTAssertEqual(published.wanted, [.cleaner])
        XCTAssertEqual(published.phase, .missing(megabytes: 31, canDownload: true))

        // A damaged file is still told about.
        let damaged = summary([.cleaner: .repairRequired("checksum")], [:])
        XCTAssertEqual(damaged.wanted, [.cleaner])
        XCTAssertTrue(damaged.showsQuietRow)
    }

    /// One button fetches all that is missing, so a lip reader that nobody can get
    /// would take the button away from the sound cleaner, too.
    func testALipReaderThatNobodyCanGetLeavesTheCleanerItsButton() {
        let on = VoiceBundlePlan(
            onlyMyVoice: true, readsMyLips: true
        )
        let onlyTheCleaner: [VoiceBundleItem: Bool] = [.cleaner: true, .lipReader: false]
        XCTAssertEqual(on.obtainable(states: [:], canDownload: [:]).wanted, [])
        let summary = VoiceBundleSummary.evaluate(
            plan: on.obtainable(states: [:], canDownload: onlyTheCleaner),
            states: [:], byteCounts: sizes, canDownload: onlyTheCleaner
        )
        XCTAssertEqual(summary.phase, .missing(megabytes: 31, canDownload: true))
        XCTAssertEqual(summary.missingItems, [.cleaner])

        // One put there by hand, or a damaged one, still counts.
        for state in [VoiceBundleItemState.ready(isManagedDownload: false), .repairRequired("checksum")] {
            XCTAssertEqual(
                on.obtainable(states: [.lipReader: state], canDownload: onlyTheCleaner).wanted, [.cleaner, .lipReader]
            )
        }
        XCTAssertEqual(on.obtainable(states: [:], canDownload: [.lipReader: true]).wanted, [.lipReader])
    }

    func testReadyHidesQuietRowAndExposesRemovableFiles() {
        let plan = VoiceBundlePlan(
            onlyMyVoice: true,
            readsMyLips: false
        )
        let states: [VoiceBundleItem: VoiceBundleItemState] = [
            .cleaner: .ready(isManagedDownload: true),
        ]
        let summary = VoiceBundleSummary.evaluate(
            plan: plan,
            states: states,
            byteCounts: sizes,
            canDownload: allDownloadable
        )
        XCTAssertEqual(summary.phase, .ready)
        XCTAssertFalse(summary.showsQuietRow)
        XCTAssertTrue(summary.showsInModelsList)
        XCTAssertEqual(summary.removableItems, [.cleaner])
        XCTAssertEqual(summary.removableMegabytes, 31)
    }

    func testManuallyPlacedFilesStayReadyWithoutOfferingRemoval() {
        let plan = VoiceBundlePlan(
            onlyMyVoice: true,
            readsMyLips: false
        )
        let states: [VoiceBundleItem: VoiceBundleItemState] = [
            .cleaner: .ready(isManagedDownload: false),
        ]
        let summary = VoiceBundleSummary.evaluate(
            plan: plan,
            states: states,
            byteCounts: sizes,
            canDownload: [:]
        )
        XCTAssertEqual(summary.phase, .ready)
        XCTAssertEqual(summary.removableItems, [])
        XCTAssertEqual(summary.removableMegabytes, 0)
    }

    /// A later Ramble may have no address for a file, or another version of it. What the
    /// earlier one loaded still takes its room, and there must be a way to get rid of it.
    func testWhatAnotherVersionLeftBehindCanBeRemoved() {
        for wanted in [false, true] {
            let summary = VoiceBundleSummary.evaluate(
                plan: VoiceBundlePlan(onlyMyVoice: false, readsMyLips: wanted),
                states: [.lipReader: .notInstalled],
                byteCounts: sizes,
                canDownload: [:],
                leftovers: [.lipReader]
            )
            XCTAssertEqual(summary.removableItems, [.lipReader])
            XCTAssertTrue(summary.showsInModelsList)
            XCTAssertFalse(summary.someRemovableWorks)
            XCTAssertFalse(summary.removableComesBack)
            XCTAssertEqual(summary.phase == .idle, !wanted)
        }
        let damaged = VoiceBundleSummary.evaluate(
            plan: VoiceBundlePlan(onlyMyVoice: false, readsMyLips: false),
            states: [.cleaner: .ready(isManagedDownload: true), .lipReader: .repairRequired("bad")],
            byteCounts: sizes,
            canDownload: [.cleaner: true, .lipReader: true],
            leftovers: [.lipReader]
        )
        XCTAssertEqual(damaged.removableItems, [.cleaner, .lipReader])
        XCTAssertTrue(damaged.someRemovableWorks)
        XCTAssertTrue(damaged.removableComesBack)
    }

    func testDownloadingAndFailureStatesSurfaceCleanly() {
        let plan = VoiceBundlePlan(
            onlyMyVoice: true,
            readsMyLips: false
        )
        let downloading = VoiceBundleSummary.evaluate(
            plan: plan,
            states: [:],
            byteCounts: sizes,
            canDownload: allDownloadable,
            activeBatchProgress: (receivedBytes: 12_000_000, totalBytes: 31_000_000)
        )
        XCTAssertEqual(
            downloading.phase,
            .downloading(receivedBytes: 12_000_000, totalBytes: 31_000_000)
        )
        XCTAssertEqual(downloading.progress ?? 0, 12_000_000.0 / 31_000_000.0, accuracy: 0.001)

        let failed = VoiceBundleSummary.evaluate(
            plan: plan,
            states: [.cleaner: .failed("offline")],
            byteCounts: sizes,
            canDownload: allDownloadable
        )
        XCTAssertEqual(failed.phase, .failed(reason: "offline", canRetry: true))
        XCTAssertTrue(failed.showsQuietRow)

        let diskFull = VoiceBundleSummary.evaluate(
            plan: plan,
            states: [:],
            byteCounts: sizes,
            canDownload: allDownloadable,
            batchFailure: "not enough disk space"
        )
        XCTAssertEqual(diskFull.phase, .failed(reason: "not enough disk space", canRetry: true))
    }

    func testPreflightHeadroomMatchesModelStoreFactor() {
        XCTAssertEqual(VoiceBundleSummary.preflightRequiredBytes(for: 0), 0)
        XCTAssertEqual(VoiceBundleSummary.preflightRequiredBytes(for: 1_000_000), 1_200_000)
    }
}
