import SwiftUI

/// Opaque reading plane. Only the controls above it refract the light.
struct NeutralSurface: View {
    var recording = false
    var showsWave = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let dark = scheme == .dark
        let silver = Color(red: 0.62, green: 0.66, blue: 0.72)
        ZStack {
            Bauspiel.Palette.page
            if !solid && contrast != .increased {
                LinearGradient(colors: [silver.opacity(dark ? 0.13 : 0.17), .clear, .clear,
                                        silver.opacity(dark ? 0.14 : 0.24)],
                               startPoint: .topLeading, endPoint: .bottom)
                if showsWave {
                    // A single reflected edge lifts toward Record, then settles.
                    // No idle render loop. The level meter alone responds to sound.
                    ReedReflection(lift: recording && !still ? 1 : 0)
                        .fill(LinearGradient(colors: [silver.opacity(0.38), .clear,
                             Bauspiel.Palette.playback.opacity(0.22), silver.opacity(0.48), .clear],
                                             startPoint: .leading, endPoint: .trailing))
                        .opacity(dark ? 0.57 : 0.69)
                        .animation(still ? nil : .spring(duration: 0.56, bounce: 0.19), value: recording)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .ignoresSafeArea()
    }
}

private struct ReedReflection: Shape {
    var lift: CGFloat
    var animatableData: CGFloat {
        get { lift }
        set { lift = newValue }
    }
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = min(rect.height * 0.25, 220)
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: x * w, y: rect.maxY - h * y)
        }
        var path = Path()
        path.move(to: point(0, 0.6))
        path.addCurve(to: point(0.48, 0.65 + lift * 0.14),
                      control1: point(0.22, 0.61), control2: point(0.24, 0.27))
        path.addCurve(to: point(1, 0.57), control1: point(0.81, 1.07 + lift * 0.22),
                      control2: point(0.84, 0.63))
        path.addCurve(to: point(0.5, 0.6), control1: point(0.85, 0.23), control2: point(0.73, 1.17))
        path.addCurve(to: point(0, 0.43), control1: point(0.28, 0.61), control2: point(0.18, 0.33))
        path.closeSubpath()
        return path
    }
}

/// The live shape changes without replacing the view tracking the press.
struct RecordDisc: View {
    let active: Bool
    let diameter: CGFloat
    var showsRing = true
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        let core = diameter * (active ? 0.40 : 0.77)
        RoundedRectangle(cornerRadius: core * (active ? 0.24 : 0.5), style: .continuous)
            .fill(Bauspiel.Brand.dot.gradient)
            .frame(width: core, height: core)
            .shadow(color: Bauspiel.Brand.dot.opacity(active ? 0.29 : 0.14), radius: active ? 7 : 3, y: 2)
            .animation(still ? nil : .spring(duration: 0.24, bounce: 0.1), value: active)
            .frame(width: diameter, height: diameter)
            .background {
                if !showsRing {
                    Color.clear
                } else if #available(iOS 26, macOS 26, *), !solid && contrast != .increased {
                    Circle().fill(.clear).glassEffect(.regular.interactive(), in: .circle)
                } else {
                    Circle().fill(Bauspiel.Palette.soft)
                }
            }
            .overlay {
                if showsRing {
                    Circle().strokeBorder(Bauspiel.Palette.edge.opacity(contrast == .increased ? 1 : 0.38), lineWidth: 1)
                }
            }
            .contentShape(Circle())
    }
}
