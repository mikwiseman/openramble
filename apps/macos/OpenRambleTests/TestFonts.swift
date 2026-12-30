import AppKit
import CoreText

/// The principal class of the test bundle: XCTest makes one when it loads the
/// bundle, before the first test. The bundle carries no fonts, and the app keeps
/// every font it has built, so one drawn before Onest is there would stay the
/// system's for the whole run. The settings of the run change here too, before
/// anything has read them, and what floats over other apps goes under the desktop
/// picture, where nobody sees it and it takes nobody's click.
@objc(TestFonts)
final class TestFonts: NSObject {
    override init() {
        super.init()
        TestSettings.begin()
        MainActor.assumeIsolated {
            FloatingPanel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        }
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        CTFontManagerRegisterFontsForURL(root.appending(path: "design/fonts/Onest.ttf") as CFURL, .process, nil)
    }
}
