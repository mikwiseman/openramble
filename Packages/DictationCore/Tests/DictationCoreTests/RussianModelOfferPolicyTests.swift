import Foundation
import XCTest
@testable import DictationCore

/// Pure policy tests for offering the optional Russian speech model on Home
/// after ordinary Russian dictations.
final class RussianModelOfferPolicyTests: XCTestCase {
    private let baseTime = Date(timeIntervalSince1970: 1_798_272_000)
    private let russianModelBytes: Int64 = 866_813_760 // 867 MB

    private func context(
        isRussianTake: Bool = true,
        canRunModel: Bool = true,
        modelStatus: RussianModelOfferPolicy.ModelStatus = .notInstalled,
        availableDiskBytes: Int64? = 10_000_000_000,
        modelBytes: Int64 = 866_813_760,
        isRecording: Bool = false,
        hasActiveOffer: Bool = false
    ) -> RussianModelOfferPolicy.Context {
        RussianModelOfferPolicy.Context(
            isRussianTake: isRussianTake,
            canRunModel: canRunModel,
            modelStatus: modelStatus,
            availableDiskBytes: availableDiskBytes,
            modelBytes: modelBytes,
            isRecording: isRecording,
            hasActiveOffer: hasActiveOffer
        )
    }

    // MARK: - Third Russian dictation threshold

    func testOffersOnTheThirdRussianDictationAndNotBefore() {
        var state = VoiceOfferState()
        let sentence = "Позвони, пожалуйста, завтра в типографию."

        for count in 1..<RussianModelOfferPolicy.requiredDictations {
            RussianModelOfferPolicy.recordRussianDictation(
                text: sentence, canRunModel: true, modelStatus: .notInstalled, state: &state
            )
            XCTAssertEqual(state.russianDictations, count)
            XCTAssertEqual(
                RussianModelOfferPolicy.decide(context: context(), state: state, now: baseTime),
                .suppress(.tooFewRussianDictations)
            )
        }

        RussianModelOfferPolicy.recordRussianDictation(
            text: sentence, canRunModel: true, modelStatus: .notInstalled, state: &state
        )
        XCTAssertEqual(state.russianDictations, RussianModelOfferPolicy.requiredDictations)
        XCTAssertEqual(
            RussianModelOfferPolicy.decide(context: context(), state: state, now: baseTime),
            .offer
        )

        // Further Russian dictations stay capped and do not grow without bound.
        RussianModelOfferPolicy.recordRussianDictation(
            text: sentence, canRunModel: true, modelStatus: .notInstalled, state: &state
        )
        XCTAssertEqual(state.russianDictations, RussianModelOfferPolicy.requiredDictations)
    }

    // MARK: - Language classification

    func testCountsOnlyRealRussianDictations() {
        XCTAssertTrue(RussianModelOfferPolicy.isRussianDictation("Привет"))
        XCTAssertTrue(RussianModelOfferPolicy.isRussianDictation("Мы идём домой."))
        XCTAssertTrue(RussianModelOfferPolicy.isRussianDictation("Открой файл README пожалуйста"))

        XCTAssertFalse(RussianModelOfferPolicy.isRussianDictation(""))
        XCTAssertFalse(RussianModelOfferPolicy.isRussianDictation("Да"))
        XCTAssertFalse(RussianModelOfferPolicy.isRussianDictation("We are going home now."))
        XCTAssertFalse(RussianModelOfferPolicy.isRussianDictation("Please send the файл tomorrow"))
        XCTAssertFalse(RussianModelOfferPolicy.isRussianDictation("Привіт, як справи?"))
        XCTAssertFalse(RussianModelOfferPolicy.isRussianDictation("Ще се видим в сряда."))
        XCTAssertFalse(RussianModelOfferPolicy.isRussianDictation("123 456"))

        // Non-Russian takes never advance the counter, and an English take cannot trigger the offer
        // even once three Russian dictations have already been counted.
        var state = VoiceOfferState(russianDictations: RussianModelOfferPolicy.requiredDictations)
        XCTAssertEqual(
            RussianModelOfferPolicy.decide(context: context(isRussianTake: false), state: state, now: baseTime),
            .suppress(.notRussian)
        )
        state = VoiceOfferState()
        for nonRussian in ["Hello there friend.", "Привіт, як справи?", "Ще се видим в сряда.", "Да"] {
            RussianModelOfferPolicy.recordRussianDictation(
                text: nonRussian, canRunModel: true, modelStatus: .notInstalled, state: &state
            )
        }
        XCTAssertEqual(state.russianDictations, 0)
    }

    // MARK: - Once only, "Not now" forever, never alongside another offer

    func testOfferedOnceAndNotNowRespectedForGood() {
        var state = VoiceOfferState(russianDictations: RussianModelOfferPolicy.requiredDictations)
        XCTAssertEqual(RussianModelOfferPolicy.decide(context: context(), state: state, now: baseTime), .offer)

        // Once seen on Home, ordinary Russian dictations never offer it again.
        state.recordShown(.betterRussian, at: baseTime)
        XCTAssertEqual(
            RussianModelOfferPolicy.decide(context: context(), state: state, now: baseTime + 30 * 86_400),
            .suppress(.alreadyOffered)
        )

        // "Not now" suppresses both ordinary Russian offers and future whisper offers permanently.
        var declined = VoiceOfferState(russianDictations: RussianModelOfferPolicy.requiredDictations)
        declined.recordNotNow(.betterRussian, at: baseTime)
        XCTAssertEqual(
            RussianModelOfferPolicy.decide(context: context(), state: declined, now: baseTime + 365 * 86_400),
            .suppress(.dismissed)
        )
        var whisperContext = VoiceOfferPolicy.Context(
            canTellVoices: false, hasTaughtVoice: false, hasWhisperedSample: false,
            anotherVoiceHeard: false, soundsWhispered: true, isRecording: false, lacksModel: .russian
        )
        XCTAssertEqual(
            VoiceOfferPolicy.decide(context: whisperContext, state: declined, now: baseTime + 365 * 86_400),
            .suppress(.dismissedTwice)
        )
        // Turning down Russian never blocks English on a later day.
        whisperContext.lacksModel = .english
        XCTAssertEqual(
            VoiceOfferPolicy.decide(context: whisperContext, state: declined, now: baseTime + 86_400),
            .offer(.betterEnglish)
        )
    }

    func testNeverAlongsideOrOnTheSameDayAsAnotherOffer() {
        var state = VoiceOfferState(russianDictations: RussianModelOfferPolicy.requiredDictations)

        // Another offer currently sitting on Home suppresses immediately.
        XCTAssertEqual(
            RussianModelOfferPolicy.decide(context: context(hasActiveOffer: true), state: state, now: baseTime),
            .suppress(.anotherOfferActive)
        )

        // Another offer seen earlier today (e.g. English whisper offer) holds off for 24 h.
        state.recordShown(.betterEnglish, at: baseTime)
        XCTAssertEqual(
            RussianModelOfferPolicy.decide(context: context(), state: state, now: baseTime + 86_399),
            .suppress(.rateLimitedToday)
        )
        XCTAssertEqual(
            RussianModelOfferPolicy.decide(context: context(), state: state, now: baseTime + 86_400),
            .offer
        )
    }

    // MARK: - Hardware, model state, recording, and disk space guards

    func testNeverDuringRecordingOrOnUnsupportedMacOrWhenModelIsHereOrOnItsWay() {
        let ready = VoiceOfferState(russianDictations: RussianModelOfferPolicy.requiredDictations)

        XCTAssertEqual(
            RussianModelOfferPolicy.decide(context: context(isRecording: true), state: ready, now: baseTime),
            .suppress(.recording)
        )
        XCTAssertEqual(
            RussianModelOfferPolicy.decide(context: context(canRunModel: false), state: ready, now: baseTime),
            .suppress(.unsupportedMac)
        )
        XCTAssertEqual(
            RussianModelOfferPolicy.decide(context: context(modelStatus: .installed), state: ready, now: baseTime),
            .suppress(.alreadyInstalled)
        )
        XCTAssertEqual(
            RussianModelOfferPolicy.decide(context: context(modelStatus: .onItsWay), state: ready, now: baseTime),
            .suppress(.onItsWay)
        )
        XCTAssertEqual(
            RussianModelOfferPolicy.decide(context: context(modelStatus: .failedOrDamaged), state: ready, now: baseTime),
            .suppress(.failedOrDamaged)
        )

        // Unsupported Macs or Macs that already have the model do not persist Russian counts.
        var fresh = VoiceOfferState()
        RussianModelOfferPolicy.recordRussianDictation(
            text: "Мы идём домой.", canRunModel: false, modelStatus: .notInstalled, state: &fresh
        )
        RussianModelOfferPolicy.recordRussianDictation(
            text: "Мы идём домой.", canRunModel: true, modelStatus: .installed, state: &fresh
        )
        RussianModelOfferPolicy.recordRussianDictation(
            text: "Мы идём домой.", canRunModel: true, modelStatus: .onItsWay, state: &fresh
        )
        XCTAssertEqual(fresh, VoiceOfferState())
    }

    func testModelStatusMapsBundleAndQueueStates() {
        typealias Status = RussianModelOfferPolicy.ModelStatus
        XCTAssertEqual(Status(itemState: .notInstalled), .notInstalled)
        XCTAssertEqual(Status(itemState: .notInstalled, isQueued: true), .onItsWay)
        XCTAssertEqual(Status(itemState: .downloading(receivedBytes: 10, totalBytes: 100)), .onItsWay)
        XCTAssertEqual(Status(itemState: .verifying), .onItsWay)
        XCTAssertEqual(Status(itemState: .deleting), .onItsWay)
        XCTAssertEqual(Status(itemState: .ready(isManagedDownload: true)), .installed)
        XCTAssertEqual(Status(itemState: .ready(isManagedDownload: false)), .installed)
        XCTAssertEqual(Status(itemState: .notInstalled, isReadyInEngine: true), .installed)
        XCTAssertEqual(Status(itemState: .repairRequired("damaged")), .failedOrDamaged)
        XCTAssertEqual(Status(itemState: .failed("offline")), .failedOrDamaged)
        XCTAssertEqual(Status(itemState: .notInstalled, hasProblem: true), .failedOrDamaged)
    }

    func testNeverWhenDiskIsShortOfSpaceOrUnknown() {
        let ready = VoiceOfferState(russianDictations: RussianModelOfferPolicy.requiredDictations)
        let needed = RussianModelOfferPolicy.minimumFreeBytes(forModelBytes: russianModelBytes)
        XCTAssertGreaterThan(needed, VoiceBundleSummary.preflightRequiredBytes(for: russianModelBytes))

        XCTAssertEqual(
            RussianModelOfferPolicy.decide(context: context(availableDiskBytes: nil), state: ready, now: baseTime),
            .suppress(.notEnoughDiskSpace)
        )
        XCTAssertEqual(
            RussianModelOfferPolicy.decide(context: context(availableDiskBytes: needed), state: ready, now: baseTime),
            .suppress(.notEnoughDiskSpace)
        )
        XCTAssertEqual(
            RussianModelOfferPolicy.decide(context: context(availableDiskBytes: needed + 1), state: ready, now: baseTime),
            .offer
        )
        XCTAssertEqual(
            RussianModelOfferPolicy.decide(context: context(modelBytes: 0), state: ready, now: baseTime),
            .suppress(.notEnoughDiskSpace)
        )
        // Preflight check skips disk queries when another rule already suppresses the offer.
        XCTAssertTrue(RussianModelOfferPolicy.isEligibleBeforeDiskCheck(
            context: context(availableDiskBytes: nil), state: ready, now: baseTime
        ))
        XCTAssertFalse(RussianModelOfferPolicy.isEligibleBeforeDiskCheck(
            context: context(availableDiskBytes: nil), state: VoiceOfferState(russianDictations: 2), now: baseTime
        ))
    }

    func testOlderSavedVoiceOfferStateDecodesWithZeroRussianDictations() throws {
        let old = Data(#"{"voice":{"shownCount":1,"notNowCount":0},"betterRussian":{"shownCount":0,"notNowCount":0}}"#.utf8)
        let decoded = try JSONDecoder().decode(VoiceOfferState.self, from: old)
        XCTAssertEqual(decoded.russianDictations, 0)
        XCTAssertEqual(decoded.voice.shownCount, 1)

        var state = VoiceOfferState(russianDictations: 2)
        let roundTrip = try JSONDecoder().decode(VoiceOfferState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(roundTrip.russianDictations, 2)
        state = VoiceOfferState(russianDictations: -5)
        XCTAssertEqual(state.russianDictations, 0)
    }
}
