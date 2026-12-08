import SwiftUI

// The parts of Bauspiel the app shares with its keyboard, share and widget
// extensions: the two faces set at their roles, the six signs, and the
// record block.

extension View {
    /// Sets text in one of Bauspiel's roles: its face, size, tracking and
    /// line height, scaled with Dynamic Type, a weight heavier under Bold Text.
    func typeset(_ role: Bauspiel.Typography.Role) -> some View {
        modifier(Typeset(role: role))
    }
}

private struct Typeset: ViewModifier {
    let role: Bauspiel.Typography.Role
    @Environment(\.legibilityWeight) private var weight

    func body(content: Content) -> some View {
        // Both faces are Geologica, whose own line is 1.25 of its size; the
        // rest of the role's line is spacing.
        let natural = role.size * 1.25
        content
            .font(role.font(boldText: weight == .bold))
            .tracking(role.size * role.tracking)
            .lineSpacing(max(0, role.lineHeight - natural))
    }
}

/// The six signs: a fixed meaning each, shape first and colour second.
enum Sign: String {
    /// Your voice starts here.
    case record = "rec"
    /// Press to finish the take.
    case stop
    /// The app hears you: five columns.
    case listening = "sky"
    /// Your words are on the way: three blue dots.
    case writing = "dots"
    /// The words are in place: a green disc with a tick cut through it.
    case done
    /// Something stopped. Look here.
    case needsYou = "need"

    /// The asset: its own 16 pt drawing at 18 and under, in one colour when
    /// asked (a template that takes the ink around it).
    func image(size: CGFloat, mono: Bool = false) -> Image {
        let name = "sg-\(rawValue)\(mono ? "-mono" : "")\(size <= 18 ? "-16" : "")"
        // A sign always stands beside its word, so it says nothing itself.
        return Image(decorative: name)
    }
}

/// One sign at a size: the height of its box, as `--s` in the design system.
struct SignView: View {
    let sign: Sign
    var size: CGFloat = 20
    var mono = false

    var body: some View {
        sign.image(size: size, mono: mono)
            .resizable()
            .scaledToFit()
            .frame(height: size)
            .accessibilityHidden(true)
    }
}

/// The writing sign while it runs: the dots land left to right, then one at a
/// time hops; under Reduce Motion they pulse in place instead.
struct WritingDots: View {
    /// A dot's width.
    var dot: CGFloat = 6
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date.now

    private typealias Seconds = Bauspiel.Motion.Seconds

    var body: some View {
        TimelineView(.animation) { context in
            let elapsed = context.date.timeIntervalSince(start)
            HStack(spacing: dot * 0.5) {
                ForEach(0..<3, id: \.self) { index in
                    let place = Self.place(of: index, at: elapsed, reduceMotion: reduceMotion)
                    Circle()
                        .fill(Bauspiel.Palette.blue)
                        .frame(width: dot, height: dot)
                        .offset(y: place.offset)
                        .opacity(place.opacity)
                }
            }
            .frame(height: dot + Bauspiel.Motion.dotsDrop)
        }
        .onAppear { start = .now }
        .accessibilityHidden(true)
    }

    /// Where one dot is, `elapsed` seconds after the dots appeared.
    static func place(of index: Int, at elapsed: TimeInterval, reduceMotion: Bool) -> (offset: CGFloat, opacity: Double) {
        if reduceMotion {
            let phase = (elapsed + Double(index) * Seconds.dotsPulse / 3)
                .truncatingRemainder(dividingBy: Seconds.dotsPulse) / Seconds.dotsPulse
            let low = Double(Bauspiel.Motion.pulseLow)
            return (0, low + (1 - low) * (0.5 + 0.5 * cos(phase * 2 * .pi)))
        }
        let landsAt = Double(index) * Seconds.dotsStagger
        if elapsed < landsAt { return (-Bauspiel.Motion.dotsDrop, 0) }
        if elapsed < landsAt + Seconds.dotsLand {
            let t = (elapsed - landsAt) / Seconds.dotsLand
            let eased = 1 - pow(1 - t, 3)
            return (-Bauspiel.Motion.dotsDrop * (1 - eased), eased)
        }
        // After landing, each dot hops in its own third of the loop.
        let loopStart = 2 * Seconds.dotsStagger + Seconds.dotsLand
        guard elapsed > loopStart else { return (0, 1) }
        let inLoop = (elapsed - loopStart).truncatingRemainder(dividingBy: Seconds.dotsLoop)
        let hopStart = Double(index) * Seconds.dotsHop
        guard inLoop >= hopStart, inLoop < hopStart + Seconds.dotsHop else { return (0, 1) }
        let t = (inLoop - hopStart) / Seconds.dotsHop
        return (-Bauspiel.Motion.dotsHopHeight * sin(t * .pi), 1)
    }
}

/// The record block: the thing you push to speak. A red disc on a darker rim
/// that is how far it travels; while you speak it is the stop block, the same
/// block squared at 6/7 the size. It never greys out: when something stands
/// in the way, pressing it starts the fix.
///
/// `onPress` hears the block go down and come up, for the keyboard, where
/// holding it is a way to speak.
struct RecordBlock: View {
    let recording: Bool
    let action: () -> Void
    var onPress: ((Bool) -> Void)?

    var body: some View {
        Button(action: action) {
            // The style draws the block; the label only gives it its size.
            Color.clear.frame(width: Bauspiel.Size.record, height: Bauspiel.Size.record + Bauspiel.Size.recordRim)
        }
        .buttonStyle(RecordBlockStyle(recording: recording, onPress: onPress))
        .accessibilityLabel(recording ? "Stop" : "Record")
        .accessibilityHint(recording ? "Stops listening and writes your words." : "Starts listening.")
    }
}

private struct RecordBlockStyle: ButtonStyle {
    let recording: Bool
    let onPress: ((Bool) -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        let side = recording ? Bauspiel.Size.stop : Bauspiel.Size.record
        let rim = recording ? Bauspiel.Size.stopRim : Bauspiel.Size.recordRim
        let radius = recording ? Bauspiel.Size.stopRadius : Bauspiel.Size.record / 2
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        // Under Reduce Motion the face stays and takes the rim's colour.
        let travel = pressed && !reduceMotion ? rim : 0
        ZStack {
            shape.fill(Bauspiel.Palette.redRim)
                .frame(width: side, height: side)
                .offset(y: rim)
            shape.fill(pressed && reduceMotion ? Bauspiel.Palette.redRim : Bauspiel.Palette.red)
                .frame(width: side, height: side)
                .offset(y: travel)
        }
        .frame(width: Bauspiel.Size.record, height: Bauspiel.Size.record)
        .padding(.bottom, Bauspiel.Size.recordRim)
        .contentShape(.rect)
        .animation(pressed ? Bauspiel.Motion.press : Bauspiel.Motion.release, value: pressed)
        .animation(reduceMotion ? .linear(duration: Bauspiel.Motion.Seconds.crossFade) : Bauspiel.Motion.move, value: recording)
        .onChange(of: pressed) { _, pressed in onPress?(pressed) }
    }
}
