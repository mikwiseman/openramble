import SwiftUI

/// The sizes the one window writes in, all Onest. The values live in
/// `design/tokens.json` and are generated into `Tokens.swift`.
typealias WindowType = Bauspiel.WindowType
typealias WindowSize = Bauspiel.WindowSize

extension Bauspiel.WindowType {
    /// The larger what was said is, the shorter it is.
    static func said(_ text: String) -> Role { text.count <= 140 ? words : wordsLong }
}

extension View {
    /// Text in one of the window's sizes, in one of the inks.
    func written(_ role: WindowType.Role, _ ink: Color = Bauspiel.Palette.ink) -> some View {
        bauspiel(role).foregroundStyle(ink)
    }
}
