import SwiftUI

/// The words of a take that is still being spoken.
enum LivePage {
    /// Settled words in ink, the ones still being heard in grey.
    static func words(
        settled: String, tentative: String, ink: Color = Bauspiel.Palette.ink
    ) -> AttributedString {
        var kept = AttributedString(settled)
        kept.foregroundColor = ink
        var heard = AttributedString(space(settled, tentative) + tentative)
        heard.foregroundColor = Bauspiel.Palette.secondary
        return kept + heard
    }

    static func space(_ settled: String, _ tentative: String) -> String {
        settled.isEmpty || tentative.isEmpty ? "" : " "
    }
}
