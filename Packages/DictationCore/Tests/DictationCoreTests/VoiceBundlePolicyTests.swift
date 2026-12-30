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
        .seeingLayers: 11_611_136,
    ]

    private let allDownloadable: [VoiceBundleItem: Bool] = [
        .cleaner: true,
        .englishHelper: true,
        .russianHelper: true,
        .otherRussianHelper: true,
        .lips: true,
        .lipReader: true,
        .seeingLayers: true,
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

    // MARK: - What comes behind the lips

    /// They fit one lip reader and one English model, and beside one of them alone they do nothing.
    func testTheSeeingLayersComeBehindTheTwoModelsThatTheyBelongTo() {
        let reads = VoiceBundlePlan(onlyMyVoice: false, readsMyLips: true)
        let both = Set(SeeingLayersRule.models)
        XCTAssertEqual(both, [.lipReader, .englishHelper])
        XCTAssertTrue(SeeingLayersRule.isTheirTurn(in: reads, here: both, canDownload: allDownloadable))
        XCTAssertFalse(
            SeeingLayersRule.isTheirTurn(
                in: VoiceBundlePlan(onlyMyVoice: true, readsMyLips: false), here: both, canDownload: allDownloadable
            ), "nobody's lips are read"
        )
        // Whoever put both models there by hand gets them, too.
        XCTAssertTrue(SeeingLayersRule.isTheirTurn(in: reads, here: both, canDownload: [.seeingLayers: true]))

        for model in SeeingLayersRule.models {
            let other = both.subtracting([model])
            XCTAssertFalse(SeeingLayersRule.isTheirTurn(in: reads, here: other, canDownload: allDownloadable), "\(model) isn't here")
            XCTAssertTrue(SeeingLayersRule.comeAlong(here: other, canDownload: allDownloadable), "it comes first")
            var addresses = allDownloadable
            addresses[model] = false
            XCTAssertFalse(SeeingLayersRule.comeAlong(here: other, canDownload: addresses), "nobody can have \(model)")
        }

        let all = both.union([.seeingLayers])
        XCTAssertFalse(SeeingLayersRule.isTheirTurn(in: reads, here: all, canDownload: allDownloadable), "they are here")
        XCTAssertFalse(SeeingLayersRule.comeAlong(here: all, canDownload: allDownloadable))

        var unpublished = allDownloadable
        unpublished[.seeingLayers] = false
        XCTAssertFalse(SeeingLayersRule.isTheirTurn(in: reads, here: both, canDownload: unpublished))
        XCTAssertFalse(SeeingLayersRule.comeAlong(here: both, canDownload: unpublished))
    }

    /// No row waits for them, so none can say that they are missing.
    func testNoPlanNamesTheSeeingLayers() {
        for onlyMe in [false, true] {
            for lips in [false, true] {
                XCTAssertFalse(VoiceBundlePlan(onlyMyVoice: onlyMe, readsMyLips: lips).wanted.contains(.seeingLayers))
            }
        }
        XCTAssertNil(VoiceBundleItem.seeingLayers.language)
        XCTAssertTrue(VoiceBundleItem.seeingLayers.requiresLanguageHelperHardware, "both models need it")
        XCTAssertTrue(VoiceBundleItem.seeingLayers.requiresAppleSilicon)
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
