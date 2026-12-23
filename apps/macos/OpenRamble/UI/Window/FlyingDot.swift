import SwiftUI

/// Places in the window that something travels between.
enum WindowSpot: Hashable {
    /// The red dot on the Record button.
    case record
    /// The sun of the page that records.
    case sun
}

struct WindowSpots: PreferenceKey {
    static var defaultValue: [WindowSpot: Anchor<CGRect>] { [:] }

    static func reduce(value: inout [WindowSpot: Anchor<CGRect>], nextValue: () -> [WindowSpot: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, new in new }
    }
}

extension View {
    /// This is where the dot leaves from, or where it arrives.
    func spot(_ spot: WindowSpot) -> some View {
        anchorPreference(key: WindowSpots.self, value: .bounds) { [spot: $0] }
    }
}

/// The dot leaves the Record button and becomes the sun: the recording light
/// goes where the voice is drawn. Under Reduce Motion it does not travel.
struct FlyingDot: View {
    let spots: [WindowSpot: Anchor<CGRect>]
    let isRecording: Bool
    @State private var flight = 0
    @Environment(\.accessibilityReduceMotion) private var still

    static let seconds = 0.42

    private struct Stage {
        var way: CGFloat = 0
        var opacity = 0.0
    }

    var body: some View {
        GeometryReader { place in
            if let start = spots[.record].map({ place[$0] }), let end = spots[.sun].map({ place[$0] }) {
                Circle()
                    .fill(Bauspiel.Brand.dot)
                    .frame(width: start.width, height: start.width)
                    .keyframeAnimator(initialValue: Stage(), trigger: flight) { dot, stage in
                        dot
                            .scaleEffect(1 + (end.width / max(1, start.width) - 1) * stage.way)
                            .position(
                                x: start.midX + (end.midX - start.midX) * stage.way,
                                // Thrown, not pulled: it rises before it is there.
                                y: start.midY + (end.midY - start.midY) * stage.way - 60 * sin(.pi * stage.way)
                            )
                            .opacity(stage.opacity)
                    } keyframes: { _ in
                        KeyframeTrack(\.way) {
                            CubicKeyframe(1, duration: Self.seconds)
                        }
                        KeyframeTrack(\.opacity) {
                            LinearKeyframe(1, duration: 0.01)
                            LinearKeyframe(1, duration: Self.seconds * 0.75)
                            LinearKeyframe(0, duration: Self.seconds * 0.25)
                        }
                    }
            }
        }
        .onChange(of: isRecording) { _, starts in if starts, !still { flight += 1 } }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
