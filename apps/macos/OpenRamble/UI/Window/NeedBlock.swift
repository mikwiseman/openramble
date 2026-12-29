import SwiftUI

/// Something that needs the person, on the page it is about: what it is, why,
/// and what helps.
struct NeedBlock<Repair: View>: View {
    let title: String
    let detail: String?
    @ViewBuilder let repair: () -> Repair

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            SignView(sign: .need, size: 20)
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).written(WindowType.textStrong)
                    if let detail { Text(detail).written(WindowType.small, Bauspiel.Palette.secondary) }
                }
                .accessibilityElement(children: .combine)
                repair()
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: 560, alignment: .leading)
        .background(Bauspiel.Palette.well, in: .rect(cornerRadius: WindowSize.rowRadius, style: .continuous))
        .modifier(ContrastEdge(shape: .rect(cornerRadius: WindowSize.rowRadius, style: .continuous)))
        .environment(\.pillsLieFlat, true)
        .accessibilityElement(children: .contain)
    }
}
