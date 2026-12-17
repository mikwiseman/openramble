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
