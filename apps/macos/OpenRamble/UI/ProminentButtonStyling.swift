import SwiftUI

/// The screen's one decisive primary action: high-contrast architectural ink
/// capsule that stays crisp and unmistakable in Light, Dark, active, and
/// unfocused windows.
extension View {
    func prominentActionButtonStyle() -> some View {
        buttonStyle(InkButtonStyle(prominent: true))
    }
}
