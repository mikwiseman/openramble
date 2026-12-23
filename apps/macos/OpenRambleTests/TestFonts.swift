import CoreText
import Foundation

/// The principal class of the test bundle: XCTest makes one when it loads the
/// bundle, before the first test. The bundle carries no fonts, and the app keeps
/// every font it has built, so one drawn before Onest is there would stay the
/// system's for the whole run. The settings of the run change here too, before
/// anything has read them.
@objc(TestFonts)
final class TestFonts: NSObject {
    override init() {
        super.init()
        TestSettings.begin()
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        CTFontManagerRegisterFontsForURL(root.appending(path: "design/fonts/Onest.ttf") as CFURL, .process, nil)
    }
}
