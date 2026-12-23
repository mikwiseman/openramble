import DictationCore
import XCTest

final class TestSettingsTests: XCTestCase {
    /// Core Foundation is asked for the settings of `xctest`, which every other
    /// test program on this Mac reads as its own.
    func testAnotherTestProgramDoesNotSeeWhatThisOneSets() {
        let key = "TestSettingsTests.language"
        UserDefaults.standard.set("he", forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        XCTAssertEqual(UserDefaults.standard.string(forKey: key), "he")
        XCTAssertNil(CFPreferencesCopyAppValue(key as CFString, kCFPreferencesCurrentApplication))
    }
}
