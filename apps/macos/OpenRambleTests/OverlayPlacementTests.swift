import DictationCore
import XCTest

@MainActor
final class OverlayPlacementTests: XCTestCase {
    func testTopCentersPanelBelowVisibleFrameEdge() {
        let origin = OverlayPlacementPolicy.origin(
            placement: .top,
            visibleFrame: CGRect(x: 100, y: 40, width: 1200, height: 760),
            panelSize: CGSize(width: 244, height: 52)
        )

        XCTAssertEqual(origin.x, 578)
        XCTAssertEqual(origin.y, 724)
    }

    func testBottomCentersPanelAboveVisibleFrameEdge() {
        let origin = OverlayPlacementPolicy.origin(
            placement: .bottom,
            visibleFrame: CGRect(x: 100, y: 40, width: 1200, height: 760),
            panelSize: CGSize(width: 244, height: 52)
        )

        XCTAssertEqual(origin.x, 578)
        XCTAssertEqual(origin.y, 64)
    }

    func testNotchHugsTopVisibleFrameEdge() {
        let origin = OverlayPlacementPolicy.origin(
            placement: .notch,
            visibleFrame: CGRect(x: 100, y: 40, width: 1200, height: 760),
            panelSize: CGSize(width: 244, height: 52)
        )

        XCTAssertEqual(origin.x, 578)
        XCTAssertEqual(origin.y, 742)
    }

    func testPlacementDefaultsToTopAndPersists() throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        let state = harness.makeState()
        XCTAssertEqual(state.overlayPlacement, .top)

        state.overlayPlacement = .notch
        XCTAssertEqual(harness.defaults.string(forKey: "overlayPlacement"), "notch")

        state.overlayPlacement = .bottom
        XCTAssertEqual(harness.defaults.string(forKey: "overlayPlacement"), "bottom")
    }

    func testAppModeOverridesPersistAndApply() throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        let state = harness.makeState()
        let terminal = TargetApplication(bundleIdentifier: "com.apple.Terminal", processIdentifier: 1, localizedName: "Terminal")
        XCTAssertEqual(state.promptModePolicy.mode(for: terminal), .verbatim)

        state.setAppMode(.prose, for: "com.apple.Terminal")
        XCTAssertEqual(state.promptModePolicy.mode(for: terminal), .prose)

        let relaunched = harness.makeState()
        XCTAssertEqual(relaunched.promptModePolicy.mode(for: terminal), .prose)

        relaunched.setAppMode(nil, for: "com.apple.Terminal")
        XCTAssertEqual(relaunched.promptModePolicy.mode(for: terminal), .verbatim)
    }
}
