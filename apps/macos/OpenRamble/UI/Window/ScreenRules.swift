import CoreGraphics
import DictationCore
import Foundation

/// Whether the screen can be recorded with these choices, and what is in the
/// way. A question that macOS has not asked yet is not in the way: it is asked
/// at the start.
struct ScreenReadiness: Equatable {
    let issue: ScreenRecordingSetupIssue?
    let canStart: Bool

    init(
        isLoading: Bool,
        hasDisplay: Bool,
        found: ScreenRecordingSetupIssue?,
        options: ScreenRecordingOptions,
        camera: Permissions.CaptureState,
        microphone: Permissions.CaptureState
    ) {
        if isLoading {
            issue = nil
            canStart = false
        } else if !hasDisplay {
            // Without the permission macOS names no display at all.
            issue = found ?? .noDisplay
            canStart = false
        } else if options.cameraEnabled, camera.needsSettings {
            issue = camera == .restricted ? .cameraRestricted : .cameraPermission
            canStart = false
        } else if options.microphoneEnabled, microphone.needsSettings {
            issue = .microphonePermission
            canStart = false
        } else {
            // A start that failed says so until the next try. An answer that
            // was missing then may have been given since, and is not repeated.
            issue = found == .screenPermission || found == .captureFailed ? found : nil
            canStart = true
        }
    }
}

/// The words in the sentence that can be changed.
enum ScreenWords {
    static var record: String { L10n.mac("Record the screen, with your voice and, if you like, your camera") }
    static var invitation: String { L10n.mac("Show what you mean with a screen recording.") }

    /// The display the window is on needs no name. The others have theirs.
    static func display(_ id: UInt32?, of displays: [ScreenDisplayOption], here: UInt32?) -> String {
        guard displays.count > 1, let id, id != here, let display = displays.first(where: { $0.id == id }) else {
            return L10n.mac("this display")
        }
        return display.name
    }

    static func voice(_ isOn: Bool) -> String { isOn ? L10n.mac("my voice") : L10n.mac("no voice") }
    static func sound(_ isOn: Bool) -> String { isOn ? L10n.mac("the Mac’s sound") : L10n.mac("no sound") }
    static func camera(_ isOn: Bool) -> String { isOn ? L10n.mac("my camera") : L10n.mac("no camera") }
}

/// The picture of the display on the page, in the shape of the display.
struct ScreenPicture: Equatable {
    /// How many times wider than tall.
    let shape: CGFloat
    let widest: CGFloat

    /// In a low window, or for a display that stands upright, the picture gives
    /// way, so that Start is always in sight. `sheet` is the height of the page.
    init(display: CGSize?, sheet: CGFloat, hasIssue: Bool, lift: CGFloat = 0) {
        if let display, display.width > 0, display.height > 0 {
            shape = display.width / display.height
        } else {
            shape = 1.6
        }
        let room = sheet - 330 - lift - (hasIssue ? 160 : 0)
        widest = min(620, min(388, max(160, room)) * shape)
    }

    /// Where the camera is after a drag, or a step with an arrow key.
    static func moved(
        _ start: NormalizedPoint, by way: CGSize, scale: Double, in size: CGSize
    ) -> NormalizedPoint {
        ScreenBubbleGeometry.clampedPosition(
            NormalizedPoint(
                x: start.x + way.width / max(1, size.width),
                y: start.y + way.height / max(1, size.height)
            ),
            scale: scale,
            in: size
        )
    }
}
