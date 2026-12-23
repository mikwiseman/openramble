import DictationCore
import SwiftUI

/// The line on the page of a dictation, between its words and its buttons.
struct DictationLine: View {
    let entry: HistoryEntry
    let file: URL
    @ObservedObject var player: HistoryAudioPlayer

    var body: some View {
        LinePlayer(
            id: entry.id, file: file, isNew: entry.isJustMade, isPlaying: player.playingID == entry.id,
            heard: { player.heard(entry.id) },
            hold: { if player.playingID == entry.id { player.pause() } },
            seek: { player.play(entry.id, url: file, from: $0) }
        )
    }
}

extension HistoryEntry {
    /// It came a moment ago, so its line grows in front of the person.
    var isJustMade: Bool { abs((continuedAt ?? date).timeIntervalSinceNow) < 4 }
}
