import AppKit
import XCTest

/// The app can be moved, never hidden.
@MainActor
final class AppPresenceTests: XCTestCase {
    private final class FakeWindow: Raisable {
        let isRaisableWindow: Bool
        init(raisable: Bool) { self.isRaisableWindow = raisable }
        func raiseToFront() {}
    }

    /// Every choice shows the app somewhere.
    ///
    /// This is the whole rule, and it is a rule rather than a default because
    /// an app with neither icon cannot be opened to give itself one back. The
    /// setting would be a door that locks behind the person who used it.
    func testEveryChoiceLeavesTheAppReachable() {
        for presence in AppPresence.allCases {
            XCTAssertTrue(
                presence.showsMenuBarIcon || presence.showsDockIcon,
                "\(presence) would make OpenRamble invisible"
            )
        }
    }

    /// The default shows both the menu bar and the Dock: on notched MacBooks
    /// with crowded menu bars, a menu-bar-only icon can hide behind the notch
    /// and leave a new user with no visible way to open the app.
    func testTheDefaultShowsBothMenuBarAndDock() {
        XCTAssertEqual(SettingsDefaults.presence, .both)
        XCTAssertTrue(SettingsDefaults.presence.showsMenuBarIcon)
        XCTAssertTrue(SettingsDefaults.presence.showsDockIcon)
    }

    /// Each choice means what it says.
    func testEachChoiceShowsWhatItNames() {
        XCTAssertFalse(AppPresence.menuBar.showsDockIcon)
        XCTAssertFalse(AppPresence.dock.showsMenuBarIcon)
        XCTAssertTrue(AppPresence.both.showsMenuBarIcon)
        XCTAssertTrue(AppPresence.both.showsDockIcon)
    }

    /// Activation policy respects both open windows and idle Dock presence:
    /// - `.dock` and `.both` stay `.regular` even with zero windows open;
    /// - switching to `.menuBar` while Settings is open keeps `.regular` until
    ///   Settings closes, rather than dropping focus mid-edit.
    func testActivationPolicyFollowsWindowsAndPresence() {
        let panel = FakeWindow(raisable: false)
        let settings = FakeWindow(raisable: true)

        XCTAssertEqual(WindowRaiser.policy(for: [], presence: .dock), .regular)
        XCTAssertEqual(WindowRaiser.policy(for: [panel], presence: .dock), .regular)
        XCTAssertEqual(WindowRaiser.policy(for: [], presence: .both), .regular)
        XCTAssertEqual(WindowRaiser.policy(for: [panel], presence: .both), .regular)

        XCTAssertEqual(WindowRaiser.policy(for: [settings], presence: .menuBar), .regular)
        XCTAssertEqual(WindowRaiser.policy(for: [panel], presence: .menuBar), .accessory)
        XCTAssertEqual(WindowRaiser.policy(for: [], presence: .menuBar), .accessory)
    }
}
