import SwiftUI

/// The screen's one main action: a filled ink block.
extension View {
    func prominentActionButtonStyle() -> some View {
        buttonStyle(InkButtonStyle())
    }
}
