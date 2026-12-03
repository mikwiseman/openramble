import AppKit
import DictationCore
import SwiftUI

/// The menu bar presence: the mark at rest, the family's sign while something
/// happens. See `MenuBarPicture`.
///
/// The label owns no clock and no animation: state arrives from outside and
/// each state maps to one static template image, so the menu bar costs nothing
/// at rest and macOS tints it for every appearance.
struct MenuBarLabel: View {
    let state: DictationState
    let isDictationReady: Bool
    let wordsAreWaiting: Bool
    let setupNeedsAttention: Bool
    var isRecordingMeeting = false
    var recordingIsDegraded = false
    var microphoneMissing = false

    var body: some View {
        let picture = MenuBarStatus.picture(
            state: state,
            isRecordingMeeting: isRecordingMeeting,
            needsAttention: wordsAreWaiting || setupNeedsAttention,
            recordingIsDegraded: recordingIsDegraded || microphoneMissing
        )

        Image(nsImage: MenuBarArt.image(picture))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                MenuBarStatus.accessibilityLabel(
                    state: state,
                    isDictationReady: isDictationReady,
                    wordsAreWaiting: wordsAreWaiting,
                    isRecordingMeeting: isRecordingMeeting,
                    recordingIsDegraded: recordingIsDegraded,
                    microphoneMissing: microphoneMissing
                )
            )
    }
}

/// The four pictures, loaded once each.
///
/// Read from the bundle that holds this code rather than by name from the main
/// bundle, so the same lookup works in the app and in tests built without one.
@MainActor
enum MenuBarArt {
    private final class Anchor {}
    private static var images: [MenuBarPicture: NSImage] = [:]

    static func image(_ picture: MenuBarPicture) -> NSImage {
        if let image = images[picture] { return image }
        let image = Bundle(for: Anchor.self).image(forResource: picture.assetName) ?? NSImage()
        image.isTemplate = true
        image.accessibilityDescription = nil
        images[picture] = image
        return image
    }
}
