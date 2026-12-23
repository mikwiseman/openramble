import DictationCore
import SwiftUI

/// The line of a dictation that can be listened along: a click or a drag plays
/// from there, what was heard is dark, and a gust goes through the reeds at the
/// place that is heard. It takes any width and any height, and knows nothing of
/// the page around it: the sound is given to it, and it asks for a place in it.
/// For the keyboard and for VoiceOver there has to be a Play button beside it.
struct LinePlayer: View {
    let id: UUID
    let file: URL
    var height = 28.0
    /// Points between two reeds. They stand as far apart as the width lets them.
    var gap: ClosedRange<Double> = 3...4.5
    var thickness = ReedLine.thickness
    /// The dictation was made a moment ago: its line grows.
    var isNew = false
    var isPlaying = false
    /// How much of the sound has been heard, 0 to 1, and `nil` while it is at
    /// rest. Asked once for every picture while it plays.
    var heard: @MainActor () -> Double? = { nil }
    /// The pointer has taken hold of the line. The sound waits until `seek`.
    var hold: () -> Void = {}
    /// Play from here, 0 to 1.
    let seek: (Double) -> Void

    @State private var measured: [UInt8]?
    /// The sound leaves no line: a thin rule stands in its place.
    @State private var isEmpty = false
    /// Where the pointer holds the line, 0 to 1.
    @State private var hand: Double?
    @Environment(\.layoutDirection) private var direction

    /// The points between two of `reeds` in `room`.
    static func gap(_ reeds: Int, in room: Double, height: Double, _ range: ClosedRange<Double>) -> Double {
        let free = (room - LineView.reach(height)) / Double(max(1, reeds))
        return min(range.upperBound, max(range.lowerBound, free))
    }

    var body: some View {
        GeometryReader { place in
            if let wind = measured ?? LineShelf.shared.known(id) {
                line(wind, room: place.size.width)
            } else if isEmpty {
                BlockDivider(inset: 0).frame(maxHeight: .infinity)
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
        .task(id: file) {
            let found = await LineShelf.shared.wind(of: id, in: file)
            guard !Task.isCancelled else { return }
            withAnimation(isNew ? nil : .easeOut(duration: 0.2)) {
                measured = found
                isEmpty = found == nil
            }
        }
    }

    private func line(_ wind: [UInt8], room: Double) -> some View {
        let line = LineView(
            wind: wind, height: height, gap: Self.gap(wind.count, in: room, height: height, gap), thickness: thickness,
            grows: isNew, isPlaying: isPlaying && hand == nil, played: { [hand] in hand ?? heard() }
        )
        let width = min(room, line.width)
        return line
            .frame(width: width)
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        if hand == nil { hold() }
                        let x = direction == .rightToLeft ? width - drag.location.x : drag.location.x
                        hand = min(1, max(0, x / line.length(in: width)))
                    }
                    .onEnded { _ in
                        if let hand { seek(hand) }
                        hand = nil
                    }
            )
            .help(L10n.tr("Play this audio"))
            .transition(.opacity)
    }
}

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
