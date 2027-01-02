import Foundation
import XCTest
@testable import DictationCore

final class DiscoveryTests: XCTestCase {
    func testOnlyNewTriesForReturningUsersAndNeverResurrectDismissedOnes() {
        XCTAssertEqual(ReleaseTry.queue(from: nil, returning: false), [])
        XCTAssertEqual(ReleaseTry.queue(from: "0.60", returning: true), [.screen, .lips, .whisper, .onlyMe])
        XCTAssertEqual(ReleaseTry.queue(from: "0.80.0", returning: true), [.screen, .lips])
        XCTAssertEqual(ReleaseTry.queue(from: "0.81", returning: true), [.screen])
        XCTAssertEqual(ReleaseTry.queue(from: "0.100", returning: true), [])
        XCTAssertEqual(ReleaseTry.queue(from: ReleaseTry.latest, returning: true, pending: [.whisper]), [.whisper])
        XCTAssertEqual(ReleaseTry.queue(from: "0.81", returning: true, pending: [.whisper]), [.screen, .whisper])
    }

    func testNoCardForWhatIsUnavailableOrUsed() {
        let queue = ReleaseTry.allCases
        XCTAssertNil(queue.first { $0.applies(canTeach: false, hasWhispered: true, canOfferLips: false, hasUsedScreen: true) })
        XCTAssertEqual(queue.filter { $0.applies(canTeach: true, hasWhispered: false, canOfferLips: false, hasUsedScreen: true) },
                       [.whisper, .onlyMe])
        XCTAssertEqual(queue.filter { $0.applies(canTeach: false, hasWhispered: true, canOfferLips: true, hasUsedScreen: false) },
                       [.screen, .lips])
        XCTAssertFalse(Discovery.showsGuide(after: 9))
        XCTAssertTrue(Discovery.showsGuide(after: 10))
    }

    func testThirdTryWaitsForSpeechAndNeverAsksSomeoneToTeachTwice() {
        func next(_ ready: Bool = true, voice: Bool = false, sound: Bool = false, supported: Bool = true) -> Discovery.Third? {
            Discovery.third(ready: ready, canTeach: supported, knowsVoice: voice, canVisitCafe: sound)
        }
        XCTAssertNil(next(false))
        XCTAssertNil(next(supported: false))
        XCTAssertEqual(next(), .offer)
        XCTAssertNil(next(voice: true))
        XCTAssertEqual(next(voice: true, sound: true), .cafe)
    }

    func testOnlyANoisyEnglishWhisperCanLeadToTheCamera() throws {
        for mask in 0..<64 {
            let english = mask & 1 != 0, whisper = mask & 2 != 0, noise = mask & 4 != 0
            let another = mask & 8 != 0, capable = mask & 16 != 0, used = mask & 32 != 0
            let eligible = VoiceOfferPolicy.mayOfferLips(
                english: english, whispered: whisper, noisy: noise, anotherVoice: another,
                canReadLips: capable, used: used
            )
            XCTAssertEqual(eligible, english && whisper && (noise || another) && capable && !used)
        }
        var state = try JSONDecoder().decode(VoiceOfferState.self, from: Data("{}".utf8))
        let now = Date(timeIntervalSince1970: 1_000_000)
        state.otherHintAt = now
        XCTAssertFalse(state.canSuggest(at: now + 86_399))
        XCTAssertTrue(state.canSuggest(at: now + 86_400))
        XCTAssertEqual(VoiceOfferPolicy.canOffer(.lips, state: state, now: now), .rateLimitedToday)
        state.recordShown(.lips, at: now + 86_400)
        XCTAssertFalse(state.canSuggest(at: now + 90_000))
        state.recordNotNow(.lips, at: now + 86_400)
        XCTAssertNil(VoiceOfferPolicy.canOffer(.lips, state: state, now: now + 172_800))
        state.recordNotNow(.lips, at: now + 172_800)
        let saved = try JSONDecoder().decode(VoiceOfferState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(saved, state)
        XCTAssertEqual(VoiceOfferPolicy.canOffer(.lips, state: saved, now: now + 400_000), .dismissedTwice)
    }
}
