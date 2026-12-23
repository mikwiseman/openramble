import DictationCore
import SwiftUI

/// A dictation: its words above, its voice below.
struct DictationPage: View {
    var state: AppState
    let window: WindowModel
    let entry: HistoryEntry
    @ObservedObject var player: RecordingPlayer

    var body: some View { Color.clear }
}
