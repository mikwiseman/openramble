import DictationCore
import SwiftUI

/// Everything that was said, with the search above it and the three places.
struct WindowSidebar: View {
    var state: AppState
    @Bindable var window: WindowModel
    let player: RecordingPlayer

    var body: some View { Color.clear }
}
