import SwiftUI

// The two switches in the small window. They come only when the pointer is there, each with its
// name and a switch that is clearly on or off: a sign without a word told nobody what it is.

extension SwitchMark {
    /// "“Only me” is on."
    var sentence: String {
        isOn ? L10n.mac("“%@” is on.", one.title()) : L10n.mac("“%@” is off.", one.title())
    }
}

/// Both under the small window, while the pointer rests on it. The window tells them where the
/// pointer is, because it takes no other clicks.
struct NamedSwitches: View {
    let switches: [SwitchMark]
    let pointed: MainSwitch?
    let place: @MainActor (MainSwitch, CGRect) -> Void
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        HStack(spacing: 0) {
            ForEach(switches, id: \.one) { mark in
                HStack(spacing: 10) {
                    LabelText(mark.one.title(), role: Bauspiel.Typography.labelCompact)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .lineLimit(1)
                        .fixedSize()
                    SmallSwitch(isOn: mark.isOn)
                }
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(pointed == mark.one ? Bauspiel.Palette.well : .clear, in: Capsule(style: .continuous))
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { place(mark.one, $0) }
            }
        }
        .padding(.horizontal, 6)
        .frame(height: Bauspiel.Size.capsuleHeight)
        .animation(still ? nil : Bauspiel.Motion.quick, value: switches)
        .accessibilityHidden(true)
    }
}

/// A switch as macOS draws it, as high as a line of words.
struct SmallSwitch: View {
    static let size = CGSize(width: 28, height: 16)

    let isOn: Bool

    var body: some View {
        let outline = Capsule(style: .circular)
        Circle()
            .fill(isOn ? Bauspiel.Palette.onInk : Bauspiel.Palette.ink)
            .padding(isOn ? 2.5 : 4)
            .frame(width: Self.size.height, height: Self.size.height)
            .frame(width: Self.size.width, height: Self.size.height, alignment: isOn ? .trailing : .leading)
            .background(isOn ? Bauspiel.Palette.ink : .clear, in: outline)
            .overlay { outline.strokeBorder(Bauspiel.Palette.ink, lineWidth: isOn ? 0 : 1.2) }
            .accessibilityHidden(true)
    }
}

/// What a lesson brought, at the end of its page: that it is on, and the way back.
struct SwitchIsOn: View {
    let one: MainSwitch

    var body: some View {
        HStack(spacing: 14) {
            SmallSwitch(isOn: true)
            VStack(alignment: .leading, spacing: 1) {
                Text(SwitchMark(one: one, isOn: true).sentence).written(WindowType.text)
                Text(one.howToTurnOff()).written(WindowType.small, Bauspiel.Palette.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
