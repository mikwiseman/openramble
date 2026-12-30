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

    func testTheSizeDefaultsToTheReedsAloneAndPersists() throws {
        let harness = try AppHarness()
        defer { harness.tearDown() }
        let state = harness.makeState()
        XCTAssertEqual(state.overlaySize, .small)

        state.overlaySize = .tiny
        XCTAssertEqual(harness.defaults.string(forKey: "overlaySize"), "tiny")
        XCTAssertEqual(harness.makeState().overlaySize, .tiny)
        harness.defaults.set("normal", forKey: "overlaySize")
        XCTAssertEqual(harness.makeState().overlaySize, .normal, "who chose the details keeps them")

        // Written by a version this one does not know.
        harness.defaults.set("enormous", forKey: "overlaySize")
        XCTAssertEqual(harness.makeState().overlaySize, .small)
    }
}
