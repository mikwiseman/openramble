import Combine
import DictationCore
import SwiftUI
import XCTest

/// Whatever used to open a window of its own leads to its place in the one
/// window.
@MainActor
final class WindowRequestsTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        MainActor.assumeIsolated { _ = NSApplication.shared }
    }

    /// A permission is the person's to give, so it comes before the download.
    func testSetupOpensAtWhatIsMissing() {
        XCTAssertEqual(WindowRequest.setup(microphoneGranted: false, accessibilityGranted: true), .setting(.permissions))
        XCTAssertEqual(WindowRequest.setup(microphoneGranted: true, accessibilityGranted: false), .setting(.permissions))
        XCTAssertEqual(WindowRequest.setup(microphoneGranted: true, accessibilityGranted: true), .setting(.speechModel))
    }

    func testARequestTurnsToItsPage() {
        let window = WindowModel()
        window.carryOut(.page(.dictionary))
        XCTAssertEqual(window.page, .dictionary)

        window.carryOut(.setting(.permissions))
        XCTAssertEqual(window.page, .settings)
        XCTAssertEqual(window.settingsGroup, .privacy)
        XCTAssertEqual(window.pointedSetting, .permissions)

        window.carryOut(.settings(.shortcuts))
        XCTAssertEqual(window.settingsGroup, .shortcuts)
        XCTAssertNil(window.pointedSetting, "a part of Settings points at no row")
    }

    /// Bringing the window forward does not turn the page somebody was reading.
    func testTheWindowComesForwardAsItIs() {
        let window = WindowModel()
        let page = WindowPage.said([UUID()])
        window.go(to: page)
        window.carryOut(.asItIs)
        XCTAssertEqual(window.page, page)
    }

    /// Reopening a closed window via "Open Ramble" during first run returns to
    /// Welcome instead of stranding the person on empty Home.
    func testReopeningClosedWindowDuringFirstRunReturnsToWelcome() {
        XCTAssertEqual(WindowRequest.asItIs.resolved(isPastFirstRun: false, wasClosed: true), .page(.welcome))
        XCTAssertEqual(WindowRequest.asItIs.resolved(isPastFirstRun: true, wasClosed: true), .asItIs)
        XCTAssertEqual(WindowRequest.asItIs.resolved(isPastFirstRun: false, wasClosed: false), .asItIs)
        XCTAssertEqual(WindowRequest.setting(.permissions).resolved(isPastFirstRun: false, wasClosed: true), .setting(.permissions))
    }

    /// The row in the View menu does what the button at the top does.
    func testTheListIsTurnedFromTheMenu() {
        let window = WindowModel()
        window.carryOut(.turnTheList)
        XCTAssertEqual(window.isListHidden, true)
        window.carryOut(.turnTheList)
        XCTAssertEqual(window.isListHidden, false)
        window.isListHidden = nil
        window.isNarrow = true
        window.carryOut(.turnTheList)
        XCTAssertEqual(window.isListHidden, false, "a narrow window hides it by itself")
        window.carryOut(.turnTheList, from: WindowVisit(wasClosed: true, from: nil))
        XCTAssertEqual(window.isListHidden, false, "a window that was closed only opens")
        window.isListHidden = nil
        window.go(to: .welcome)
        window.carryOut(.turnTheList)
        XCTAssertNil(window.isListHidden, "the first run has no list")
    }

    /// Keys pressed in another app open the window only to ask what to record.
    /// Then it goes back to how it was, unless the person went on in it.
    func testTheWindowRemembersThatItCameOnlyToAsk() {
        let window = WindowModel()
        let visit = WindowVisit(wasClosed: true, from: nil)
        window.carryOut(.page(.recordScreen), from: visit)
        window.carryOut(.page(.recordScreen), from: nil)
        XCTAssertEqual(window.visit, visit, "the second press does not make it stay")

        window.go(to: .dictionary)
        XCTAssertNil(window.visit)
        window.carryOut(.page(.home), from: visit)
        XCTAssertNil(window.visit, "a page that was asked for stays open")

        window.carryOut(.page(.recordScreen), from: visit)
        window.leave()
        XCTAssertNil(window.visit)
    }

    /// The question stands beside the Record button. Welcome, the page that
    /// learns the voice and the one that records the screen have none, so the
    /// window leaves them.
    func testTheQuestionIsAskedWhereTheRecordButtonIs() {
        let window = WindowModel()
        window.go(to: .dictionary)
        window.carryOut(.recordButton)
        XCTAssertEqual(window.page, .dictionary)

        for page in [WindowPage.welcome, .teachVoice, .recordScreen] {
            window.go(to: page)
            window.carryOut(.recordButton)
            XCTAssertEqual(window.page, .dictionary)
        }

        // The game has no button either, but asks in a sheet of its own.
        window.go(to: .game)
        window.carryOut(.recordButton)
        XCTAssertEqual(window.page, .game)
    }

    /// A shortcut pressed in another app reaches the window while it is closed,
    /// and the second press as well.
    func testTheAppAsksForThePageItNeeds() throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        let state = harness.makeState()
        var asked: [WindowRequest] = []
        let watching = state.windowRequests().sink { asked.append($0) }
        defer { watching.cancel() }
        XCTAssertEqual(asked, [], "at rest nothing opens a window")

        state.prepareScreenRecording()
        state.prepareScreenRecording()
        XCTAssertEqual(asked, [.page(.recordScreen), .page(.recordScreen)])

        state.dismissScreenRecordingSetup()
        XCTAssertEqual(asked.count, 2, "what is put away asks for nothing")

        state.startOnboardingReplay()
        XCTAssertEqual(asked.last, .page(.welcome))
        state.consumeOnboardingLaunchRequest()

        state.requestedPlace = .setting(.aiApps)
        state.requestedPlace = nil
        XCTAssertEqual(asked.last, .setting(.aiApps))
        XCTAssertEqual(asked.count, 4)
    }

    /// Home shows one need at a time, and it may be another one.
    func testTheUpdateInTheMenuLeadsToTheModelInSettings() async throws {
        guard #available(macOS 14.4, *) else { throw XCTSkip("needs a menu built from SwiftUI") }
        let harness = try AppHarness()
        defer { harness.tearDown() }
        try harness.installPreviousModelMarker()
        harness.defaults.set(true, forKey: AppState.onboardingCompletedKey)
        let state = harness.makeState()
        await state.refreshModelState()
        guard case .available(let title)? = state.voiceUpgradeMenuCue else { return XCTFail("no update is offered") }

        var asked: [WindowRequest] = []
        let menu = NSHostingMenu(rootView: MenuContent(state: state) { asked.append($0) })
        menu.update()
        let row = try XCTUnwrap(menu.items.firstIndex { $0.title == title })
        menu.performActionForItem(at: row)
        XCTAssertEqual(asked, [.setting(.speechModel)])
    }

    /// The first recording that would hear the Mac asks beside the button.
    func testTheQuestionAboutTheSoundOfTheMacBringsTheRecordButton() throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        harness.permissions.microphoneGranted = true
        let state = harness.makeState()
        guard state.systemAudioMode == .enabled else { throw XCTSkip("this Mac cannot record what it plays") }
        var asked: [WindowRequest] = []
        let watching = state.windowRequests().sink { asked.append($0) }
        defer { watching.cancel() }

        state.startRecording()
        XCTAssertEqual(asked, [.recordButton])
    }
}
