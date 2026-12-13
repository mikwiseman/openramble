import SwiftUI

/// The ready pose sits on a baseline, even in right-to-left layouts.
struct BrandMarkGlyph: View {
    var size: CGFloat = 28

    var body: some View {
        VoiceBars(heights: Skyline.pose, size: size, live: false, resting: true)
    }
}
