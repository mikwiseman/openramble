import AppKit
import DictationCore
import SwiftUI

/// Each state has a static image. Only the recording dot adds color.
struct MenuBarLabel: View {
    let state: DictationState
    var isPaused = false
    let isDictationReady: Bool
    let wordsAreWaiting: Bool
    let setupNeedsAttention: Bool
    var isRecordingMeeting = false
    var recordingIsDegraded = false
    var microphoneMissing = false

    var body: some View {
        let picture = MenuBarStatus.picture(
            state: state,
            isPaused: isPaused,
            isRecordingMeeting: isRecordingMeeting,
            needsAttention: wordsAreWaiting || setupNeedsAttention,
            recordingIsDegraded: recordingIsDegraded || microphoneMissing
        )

        Image(nsImage: MenuBarArt.image(picture))
            .environment(\.layoutDirection, .leftToRight)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                MenuBarStatus.accessibilityLabel(
                    state: state,
                    isPaused: isPaused,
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
        image.accessibilityDescription = nil
        images[picture] = image
        return image
    }
}
