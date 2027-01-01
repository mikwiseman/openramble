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
    static let row = Bauspiel.Size.capsuleHeight
    static let inset: CGFloat = 6
    static let gap: CGFloat = 4

    @Environment(\.accessibilityReduceMotion) private var still

    let switches: [SwitchMark]
    let pointed: MainSwitch?
    let place: @MainActor (MainSwitch, CGRect) -> Void

    var body: some View {
        VStack(spacing: Self.gap) {
            ForEach(switches, id: \.one) { mark in
                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 1) {
                        LabelText(mark.one.title(), role: Bauspiel.Typography.labelCompact)
                            .foregroundStyle(Bauspiel.Palette.ink)
                        Text(mark.explanation())
                            .bauspiel(Bauspiel.Typography.note)
                            .foregroundStyle(Bauspiel.Palette.secondary)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.trailing, 12)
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
        .animation(still ? nil : Bauspiel.Motion.quick, value: pointed)
        .accessibilityHidden(true)
    }
}

/// VoiceOver can reach both switches and any shown live words without pointing,
/// even at the smallest size. Keep the existing announcement policy: the person
/// chooses when to read them.
struct ListeningControls: ViewModifier {
    let rows: [SwitchMark]
    let label: String
    let words: String?
    let cover: String?
    let turn: (MainSwitch) -> Void

    func body(content: Content) -> some View {
        if rows.isEmpty && words == nil && cover == nil {
            content
        } else {
            content.accessibilityRepresentation {
                VStack {
                    Text(label)
                    if let words {
                        Text(words)
                            .accessibilityLabel(L10n.tr("Your words"))
                            .accessibilityValue(words)
                    } else if let cover {
                        Text(cover)
                    }
                    ForEach(rows, id: \.one) { mark in
                        Toggle(mark.one.title(), isOn: Binding(
                            get: { mark.isOn }, set: { _ in turn(mark.one) }
                        ))
                        .toggleStyle(.switch)
                        .accessibilityLabel([mark.one.title(), mark.explanation()].joined(separator: ", "))
                    }
                }
            }
        }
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
