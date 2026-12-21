import SwiftUI

/// Opaque reading plane. Only the controls above it refract the light.
struct NeutralSurface: View {
    @Environment(\.colorScheme) private var scheme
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
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .ignoresSafeArea()
    }
}

enum RambleAppearance: String, CaseIterable {
    case system, light, dark
    static let key = "rambleAppearance"

    var scheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    #if os(macOS)
    @MainActor func apply() {
        switch self {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
    #endif
}

/// Turning off must still work after switching microphones or losing the model.
enum VoiceLockShortcut {
    case turnOff, turnOn, teach

    init(enabled: Bool, modelReady: Bool, profileReady: Bool) {
        self = enabled ? .turnOff : (modelReady && profileReady ? .turnOn : .teach)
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
