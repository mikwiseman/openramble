import SwiftUI

/// The field of reeds at the size of a watch: the same drawing and the same
/// rules as on Mac and iPhone (`design/motion/README.md`), at 20 pictures a
/// second, which a wrist cannot tell from 60 and the battery can.
struct WatchReeds: View {
    let phase: ReedField.Phase
    /// How loud the microphone is now, 0 to 1.
    let level: @MainActor () -> Double

    @State private var motion = ReedMotion(size: .stage)
    @State private var moves = true
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.isLuminanceReduced) private var dimmed

    private static let paint = ReedField.Paint(
        ink: WatchPalette.cgColor(WatchPalette.inkHex),
        sun: WatchPalette.cgColor(WatchPalette.liveHex),
        sunHigh: WatchPalette.cgColor(WatchPalette.dotHex)
    )

    var body: some View {
        GeometryReader { place in
            // The arm is down: the picture stands, and the system asks for a
            // new one when it sees fit.
            TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !moves || dimmed)) { time in
                Canvas { context, size in
                    draw(in: &context, size: size, at: time.date)
                }
                .onChange(of: time.date) { if !motion.isMoving { moves = false } }
            }
            .frame(height: place.size.height * (1 + ReedField.sky))
            .frame(height: place.size.height, alignment: .bottom)
        }
        .onChange(of: phase, initial: true) {
            motion.turn(to: phase)
            moves = true
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The reeds are drawn for a page at least this tall. On a lower one the
    /// whole field is made smaller, as if seen from further away. Otherwise the
    /// lines of writing lie on top of each other.
    private static let page = 90.0

    private func draw(in context: inout GraphicsContext, size: CGSize, at date: Date) {
        let height = size.height / (1 + ReedField.sky)
        guard height > 0 else { return }
        let scale = min(1, height / Self.page)
        if phase == .listening { motion.level = level() }
        motion.move(
            width: size.width / scale, height: height / scale,
            at: date.timeIntervalSinceReferenceDate, still: still || dimmed
        )
        guard let field = motion.field else { return }
        // Writing begins where the reader's lines do, and so does the wind.
        let mirrored = context.environment.layoutDirection == .rightToLeft
        context.withCGContext { canvas in
            canvas.translateBy(x: mirrored ? size.width : 0, y: size.height - height)
            canvas.scaleBy(x: mirrored ? -scale : scale, y: scale)
            field.draw(in: canvas, paint: Self.paint)
        }
    }
}
