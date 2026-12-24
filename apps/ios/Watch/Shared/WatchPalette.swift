import CoreGraphics
import SwiftUI

/// The dark colours of `design/tokens.json`: a watch has no light page. A test
/// holds them to the iPhone's.
enum WatchPalette {
    static let inkHex: UInt32 = 0xF5F5F6
    static let captionHex: UInt32 = 0xA9B0BA
    static let raisedHex: UInt32 = 0x24262C
    static let liveHex: UInt32 = 0xFF8171
    static let dotHex: UInt32 = 0xFF3B30

    static let ink = color(inkHex)
    static let caption = color(captionHex)
    static let raised = color(raisedHex)
    /// The recording light.
    static let dot = color(dotHex)

    static func color(_ hex: UInt32) -> Color {
        Color(.sRGB, red: part(hex, 16), green: part(hex, 8), blue: part(hex, 0))
    }

    static func cgColor(_ hex: UInt32) -> CGColor {
        CGColor(srgbRed: part(hex, 16), green: part(hex, 8), blue: part(hex, 0), alpha: 1)
    }

    private static func part(_ hex: UInt32, _ shift: UInt32) -> Double { Double(hex >> shift & 0xFF) / 255 }
}
