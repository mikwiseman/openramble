import AppKit
import DictationCore
import XCTest

/// The dictation panel must be screenshottable.
///
/// Failure messages are shown in this panel and nowhere else. A person who
/// hits an error and wants to report it needs a picture of it — and macOS
/// answers a capture attempt on an excluded window with the unexplained
/// "Unable to capture window image". This test exists because the panel
/// really did carry `.none` once, and nothing noticed for months.
@MainActor
final class DictationOverlayCaptureTests: XCTestCase {
    private final class SilentAnnouncer: AccessibilityAnnouncing, @unchecked Sendable {
        func announce(_ message: String, urgent: Bool) {}
        func playCue() {}
    }

    func testPanelIsNotExcludedFromScreenCapture() async throws {
        let overlay = DictationOverlay(announcer: SilentAnnouncer())
        await overlay.present(.listening, elapsed: 0)

        let panel = try XCTUnwrap(
            overlay.activePanel,
            "the dictation panel should exist once presented"
        )
        XCTAssertEqual(
            panel.sharingType, .readOnly,
            "the panel shows failure messages — a person must be able to screenshot them"
        )

        // The moment live dictated words enter the panel, exclude it from
        // screen capture while keeping mouse clicks passing through.
        overlay.setLivePreview("Hello world")
        let hiddenPanel = try XCTUnwrap(overlay.activePanel)
        XCTAssertEqual(hiddenPanel.sharingType, .none)
        XCTAssertTrue(hiddenPanel.ignoresMouseEvents)

        // Clearing live words restores captureability.
        overlay.setLivePreview(nil)
        let restoredPanel = try XCTUnwrap(overlay.activePanel)
        XCTAssertEqual(restoredPanel.sharingType, .readOnly)

        await overlay.dismiss()
    }
}
