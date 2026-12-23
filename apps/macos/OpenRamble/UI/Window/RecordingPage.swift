import DictationCore
import SwiftUI

/// A recording: its words above, its voice below.
struct RecordingPage: View {
    var state: AppState
    let window: WindowModel
    let recording: MeetingRecordingMetadata
    @ObservedObject var player: RecordingPlayer

    var body: some View { Color.clear }
}
