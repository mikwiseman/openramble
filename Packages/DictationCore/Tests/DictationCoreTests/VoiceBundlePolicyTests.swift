import DictationCore
import Foundation
import XCTest

final class VoiceBundlePolicyTests: XCTestCase {
    private let sizes: [VoiceBundleItem: Int64] = [
        .cleaner: 31_000_000,
        .englishHelper: 994_461_408, // 971 MB + 23 MB Voice Lock
        .russianHelper: 854_955_648, // 855 MB
        .lips: 12_000_000,
    ]

    private let allDownloadable: [VoiceBundleItem: Bool] = [
        .cleaner: true,
        .englishHelper: true,
        .russianHelper: true,
        .lips: true,
    ]

    // MARK: - Plan selection by choices and spoken languages

    func testOffMeansNoItemsWanted() {
        let plan = VoiceBundlePlan(
            onlyMyVoice: false,
            readsMyLips: false,
            languages: [.english, .russian],
            canRunLanguageHelpers: true
        )
        XCTAssertTrue(plan.isEmpty)
        XCTAssertEqual(plan.wanted, [])
    }

    func testOnlyMyVoiceSelectsOnlyTheLanguagesThisPersonSpeaks() {
        let englishOnly = VoiceBundlePlan(
            onlyMyVoice: true,
            readsMyLips: false,
            languages: [.english],
            canRunLanguageHelpers: true
        )
        XCTAssertEqual(englishOnly.wanted, [.cleaner, .englishHelper])

        let russianOnly = VoiceBundlePlan(
            onlyMyVoice: true,
            readsMyLips: false,
            languages: [.russian],
            canRunLanguageHelpers: true
        )
        XCTAssertEqual(russianOnly.wanted, [.cleaner, .russianHelper])

        let bilingual = VoiceBundlePlan(
            onlyMyVoice: true,
            readsMyLips: false,
            languages: [.english, .russian],
            canRunLanguageHelpers: true
        )
        XCTAssertEqual(bilingual.wanted, [.cleaner, .englishHelper, .russianHelper])

        let germanOnly = VoiceBundlePlan(
            onlyMyVoice: true,
            readsMyLips: false,
            languages: [],
            canRunLanguageHelpers: true
        )
        XCTAssertEqual(germanOnly.wanted, [.cleaner])
    }

    func testCameraRowAddsLipsOnlyWhenTurnedOn() {
        let withCamera = VoiceBundlePlan(
            onlyMyVoice: true,
            readsMyLips: true,
            languages: [.english],
            canRunLanguageHelpers: true
        )
        XCTAssertEqual(withCamera.wanted, [.cleaner, .englishHelper, .lips])

        let cameraAlone = VoiceBundlePlan(
            onlyMyVoice: false,
            readsMyLips: true,
            languages: [.english],
            canRunLanguageHelpers: true
        )
        XCTAssertEqual(cameraAlone.wanted, [.lips])
    }

    func testSmallerOrIntelMacOmitsLargeLanguageHelpers() {
        let plan = VoiceBundlePlan(
            onlyMyVoice: true,
            readsMyLips: true,
            languages: [.english, .russian],
            canRunLanguageHelpers: false
        )
        XCTAssertEqual(plan.wanted, [.cleaner, .lips])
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
            knowsVoice: true,
            languages: [.english, .russian],
            canRunLanguageHelpers: true
        )
        XCTAssertEqual(planFromOptOut.wanted, [.lips])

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
            readsMyLips: true,
            languages: [.english, .russian],
            canRunLanguageHelpers: true
        )
        let summary = VoiceBundleSummary.evaluate(
            plan: plan,
            states: [:],
            byteCounts: sizes,
            canDownload: allDownloadable
        )
        // 31 + 994.46 + 854.96 + 12 = 1892.42 MB -> 1892 MB
        XCTAssertEqual(summary.missingItems, [.cleaner, .englishHelper, .russianHelper, .lips])
        XCTAssertEqual(summary.missingMegabytes, 1_892)
        XCTAssertEqual(summary.phase, .missing(megabytes: 1_892, canDownload: true))
        XCTAssertTrue(summary.showsQuietRow)
        XCTAssertTrue(summary.canDownloadMissing)
    }

    func testSummarySubtractsAlreadyInstalledFilesFromDownloadSize() {
        let plan = VoiceBundlePlan(
            onlyMyVoice: true,
            readsMyLips: true,
            languages: [.english],
            canRunLanguageHelpers: true
        )
        let states: [VoiceBundleItem: VoiceBundleItemState] = [
            .cleaner: .ready(isManagedDownload: true),
            .englishHelper: .ready(isManagedDownload: true),
            .lips: .notInstalled,
        ]
        let summary = VoiceBundleSummary.evaluate(
            plan: plan,
            states: states,
            byteCounts: sizes,
            canDownload: allDownloadable
        )
        XCTAssertEqual(summary.missingItems, [.lips])
        XCTAssertEqual(summary.missingMegabytes, 12)
        XCTAssertEqual(summary.phase, .missing(megabytes: 12, canDownload: true))
        XCTAssertEqual(summary.removableItems, [.cleaner, .englishHelper])
        XCTAssertEqual(summary.removableMegabytes, 1_025)
    }

    func testPlaceholderManifestsStillShowQuietMissingRowWithoutBrokenDownload() {
        let plan = VoiceBundlePlan(
            onlyMyVoice: true,
            readsMyLips: false,
            languages: [.english],
            canRunLanguageHelpers: true
        )
        let summary = VoiceBundleSummary.evaluate(
            plan: plan,
            states: [:],
            byteCounts: sizes,
            canDownload: [:]
        )
        XCTAssertEqual(summary.phase, .missing(megabytes: 1_025, canDownload: false))
        XCTAssertTrue(summary.showsQuietRow)
        XCTAssertFalse(summary.canDownloadMissing)
    }

    func testFilesNobodyCanGetAreNotAskedFor() {
        let plan = VoiceBundlePlan(
            onlyMyVoice: true, readsMyLips: false, languages: [.english, .russian], canRunLanguageHelpers: true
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

        // A file put there by hand counts, and the others are not missed.
        let placed = summary([.russianHelper: .ready(isManagedDownload: false), .cleaner: .notInstalled], [:])
        XCTAssertEqual(placed.wanted, [.russianHelper])
        XCTAssertEqual(placed.phase, .ready)

        // As soon as one has an address, it alone is offered, with a button that works.
        let published = summary([:], [.cleaner: true, .englishHelper: false])
        XCTAssertEqual(published.wanted, [.cleaner])
        XCTAssertEqual(published.phase, .missing(megabytes: 31, canDownload: true))

        // A damaged file is still told about.
        let damaged = summary([.englishHelper: .repairRequired("checksum")], [:])
        XCTAssertEqual(damaged.wanted, [.englishHelper])
        XCTAssertTrue(damaged.showsQuietRow)
    }

    func testTheCamerasMissingFileIsStillNamedOnceTheCameraIsOn() {
        let on = VoiceBundlePlan(
            onlyMyVoice: true, readsMyLips: true, languages: [.english], canRunLanguageHelpers: true
        )
        XCTAssertEqual(on.obtainable(states: [:], canDownload: [:]).wanted, [.lips])
        XCTAssertFalse(VoiceBundleItem.lips.isObtainable(states: [:], canDownload: [:]))
        XCTAssertTrue(VoiceBundleItem.lips.isObtainable(states: [.lips: .ready(isManagedDownload: false)], canDownload: [:]))
        XCTAssertTrue(VoiceBundleItem.lips.isObtainable(states: [:], canDownload: [.lips: true]))
    }

    func testReadyHidesQuietRowAndExposesRemovableFiles() {
        let plan = VoiceBundlePlan(
            onlyMyVoice: true,
            readsMyLips: false,
            languages: [.russian],
            canRunLanguageHelpers: true
        )
        let states: [VoiceBundleItem: VoiceBundleItemState] = [
            .cleaner: .ready(isManagedDownload: true),
            .russianHelper: .ready(isManagedDownload: true),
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
        XCTAssertEqual(summary.removableItems, [.cleaner, .russianHelper])
        XCTAssertEqual(summary.removableMegabytes, 886)
    }

    func testManuallyPlacedFilesStayReadyWithoutOfferingRemoval() {
        let plan = VoiceBundlePlan(
            onlyMyVoice: true,
            readsMyLips: false,
            languages: [.russian],
            canRunLanguageHelpers: true
        )
        let states: [VoiceBundleItem: VoiceBundleItemState] = [
            .cleaner: .ready(isManagedDownload: false),
            .russianHelper: .ready(isManagedDownload: false),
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

    func testDownloadingAndFailureStatesSurfaceCleanly() {
        let plan = VoiceBundlePlan(
            onlyMyVoice: true,
            readsMyLips: false,
            languages: [.english],
            canRunLanguageHelpers: true
        )
        let downloading = VoiceBundleSummary.evaluate(
            plan: plan,
            states: [:],
            byteCounts: sizes,
            canDownload: allDownloadable,
            activeBatchProgress: (receivedBytes: 512_000_000, totalBytes: 1_025_461_408)
        )
        XCTAssertEqual(
            downloading.phase,
            .downloading(receivedBytes: 512_000_000, totalBytes: 1_025_461_408)
        )
        XCTAssertEqual(downloading.progress ?? 0, 512_000_000.0 / 1_025_461_408.0, accuracy: 0.001)

        let failed = VoiceBundleSummary.evaluate(
            plan: plan,
            states: [.cleaner: .ready(isManagedDownload: true), .englishHelper: .failed("offline")],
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
