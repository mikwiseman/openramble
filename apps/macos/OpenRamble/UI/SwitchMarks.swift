import SwiftUI

// The two switches in the small window. They come only when the pointer is there, each with its
// name: a sign without a word told nobody what it is.

extension SwitchMark {
    /// "“Only me” is on."
    var sentence: String {
        isOn ? L10n.mac("“%@” is on.", one.title()) : L10n.mac("“%@” is off.", one.title())
    }
}

/// Both under the line of a take, in the same piece of glass, while the pointer rests on it. The
/// window tells them where the pointer is, because it takes no other clicks.
struct NamedSwitches: View {
    static let row: CGFloat = 32
    /// To the edge of the glass, so that the round end of a row runs along its corner.
    static let inset = Bauspiel.Size.capsuleRadius - row / 2

    let switches: [SwitchMark]
    let pointed: MainSwitch?
    let place: @MainActor (MainSwitch, CGRect) -> Void

    var body: some View {
        VStack(spacing: 2) {
            ForEach(switches, id: \.one) { mark in
                HStack(spacing: 0) {
                    LabelText(mark.one.title(), role: Bauspiel.Typography.labelCompact)
                        .foregroundStyle(Bauspiel.Palette.ink)
                        .lineLimit(1)
                        .fixedSize()
                    Spacer(minLength: 16)
                    SwitchFace(isOn: mark.isOn, size: SwitchFace.small)
                }
                .padding(.leading, 12)
                .padding(.trailing, 8)
                .frame(height: Self.row)
                .background(pointed == mark.one ? Bauspiel.Palette.well : .clear, in: Capsule(style: .circular))
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { place(mark.one, $0) }
            }
        }
        .padding(.horizontal, Self.inset)
        .animation(Bauspiel.Motion.quick, value: pointed)
        .accessibilityHidden(true)
    }
}

/// What a lesson brought, at the end of its page: that it is on, and the way back.
struct SwitchIsOn: View {
    let one: MainSwitch

    var body: some View {
        HStack(spacing: 14) {
            SwitchFace(isOn: true, size: SwitchFace.small)
            VStack(alignment: .leading, spacing: 1) {
                Text(SwitchMark(one: one, isOn: true).sentence).written(WindowType.text)
                Text(one.howToTurnOff()).written(WindowType.small, Bauspiel.Palette.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
