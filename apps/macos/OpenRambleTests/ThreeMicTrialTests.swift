import DictationCore
import XCTest

final class ThreeMicTrialTests: XCTestCase {
    @MainActor
    func testMenuAndSearchAgree() {
        for language in [AppLanguage.english, .russian] {
            let titles = Setting.microphone.choices(language: language)
            XCTAssertEqual(titles.first, MicrophoneChoice.systemDefaultTitle(language: language))
            XCTAssertEqual(titles.last, MicrophoneLevelSlider.title(language: language))
            #if arch(arm64) && RAMBLE_THREE_MIC_TRIAL
            let label = MicrophoneChoice.trialTitle(language: language)
            XCTAssertEqual(titles.count, 3)
            XCTAssertTrue(titles.contains(label))
            XCTAssertTrue(Setting.matching(label, hasAudioProcesses: true, language: language).contains(.microphone))
            let hint = MicrophoneChoice.trialHint(language: language)
            XCTAssertTrue(hint.contains(HearsChoice.onlyMe.title(language: language)))
            XCTAssertFalse(hint.contains("%@"))
            #else
            XCTAssertEqual(titles.count, 2)
            #endif
        }
    }

    #if arch(arm64) && RAMBLE_THREE_MIC_TRIAL
    @MainActor
    func testChoiceLastsOnlyThisLaunchAndIsCheckedAtTheTimeOfTheChange() throws {
        let name = "ThreeMicTrial.\(UUID().uuidString)"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: name))
        let session = ThreeMicTrial()
        XCTAssertNil(session.choice)
        XCTAssertFalse(session.enabled(in: preferences))
        session.set(true, idle: false, ready: true)
        session.set(true, idle: true, ready: false)
        XCTAssertNil(session.choice)
        session.set(true, idle: true, ready: true)
        XCTAssertTrue(session.enabled(in: preferences))
        XCTAssertNil(preferences.object(forKey: ThreeMicSettings.enabledKey))
        XCTAssertFalse(ThreeMicTrial().enabled(in: preferences))
        session.set(false, idle: false, ready: true)
        XCTAssertTrue(session.enabled(in: preferences))
        session.set(false, idle: true, ready: false)
        XCTAssertFalse(session.enabled(in: preferences))
        XCTAssertNil(preferences.object(forKey: ThreeMicSettings.enabledKey))
    }
    #endif
}
