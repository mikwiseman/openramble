import SwiftUI

/// The letter and recording dot keep their order in every writing direction.
struct BrandMarkGlyph: View {
    var size: CGFloat = 28

    var body: some View {
        Image(.brand)
            .resizable()
            .foregroundStyle(Bauspiel.Palette.ink)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// The two paths and colours of Paper.icon, on a circular recording button.
struct RambleRecordFace: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let night = scheme == .dark
        let ink = Color(red: 0.075, green: 0.075, blue: 0.133)
        let gold = Color(red: 1, green: 0.824, blue: 0.267)
        let paper = LinearGradient(
            colors: [Color(red: 1, green: 0.859, blue: 0.235), Color(red: 1, green: 0.749, blue: 0.086)],
            startPoint: .top, endPoint: .bottom
        )
        ZStack {
            Circle()
                .fill(night ? AnyShapeStyle(ink) : AnyShapeStyle(paper))
                .overlay {
                    Circle()
                        .strokeBorder(night ? gold : ink, lineWidth: contrast == .increased ? 3 : 0.5)
                        .opacity(contrast == .increased ? 1 : 0.28)
                }
                .shadow(color: gold.opacity(reduceTransparency ? 0 : 0.18), radius: 32, y: 12)
            Image("record-reed")
                .resizable()
                .foregroundStyle(night ? gold : ink)
            Image("record-dot")
                .resizable()
                .foregroundStyle(night ? Color(red: 1, green: 0.314, blue: 0.212) : Color(red: 0.965, green: 0.184, blue: 0.063))
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}
