import SwiftUI

/// The words of a take that is still being spoken.
enum LivePage {
    /// Settled words in ink, the ones still being heard in grey.
    static func words(settled: String, tentative: String) -> AttributedString {
        var kept = AttributedString(settled)
        kept.foregroundColor = Bauspiel.Palette.ink
        var heard = AttributedString((settled.isEmpty || tentative.isEmpty ? "" : " ") + tentative)
        heard.foregroundColor = Bauspiel.Palette.secondary
        return kept + heard
    }
}
