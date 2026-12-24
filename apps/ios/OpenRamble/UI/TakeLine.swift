import DictationCore
import SwiftUI

/// The line of an opened dictation: where its sound is. It stands above the
/// buttons, on a soft block of its own. A tap or a drag plays from there, and
/// the flags stand on it as marks. The time at its end says how far the sound
/// has come, and at rest how long it is.
///
/// VoiceOver hears the time, which moves in steps of five seconds; Play is
/// among the buttons.
struct TakeLine: View {
    let take: Take
    let sound: URL
    let player: AudioPlayer

    /// Where a finger holds the line, 0 to 1.
    @State private var hand: Double?

    /// Seconds. A sound that is not open yet is as long as its dictation.
    private var length: TimeInterval { player.length ?? take.duration }

    private var marks: [Double] {
        (take.momentFlags ?? []).map { $0.normalizedPosition(totalDuration: length) }.sorted()
    }

    var body: some View {
        let marks = marks
        // While it plays the line asks for itself, and nothing here is composed again.
        let rest = player.isPlaying ? nil : player.position
        HStack(spacing: 12) {
            LinePlayer(
                id: take.id, file: sound, gap: 2.4...4.5, fills: true,
                isPlaying: player.isPlaying, marks: marks, ground: Bauspiel.Palette.sheet,
                heard: { Self.share(of: rest ?? player.now, in: length) },
                hold: { if player.isPlaying { player.pause() } },
                follow: { hand = $0 },
                seek: { player.play(sound, from: $0 * length) }
            )
            // A continued dictation is another sound.
            .id(take.duration)
            PlaceTime(player: player, sound: sound, length: length, hand: hand)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Bauspiel.Palette.well, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
        .frame(maxWidth: 520)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        // A finger that passes a flag feels it.
        .sensoryFeedback(trigger: hand.map { hand in marks.count(where: { $0 <= hand }) }) { before, now in
            before != nil && now != nil && before != now ? .selection : nil
        }
    }

    /// How much of a sound of `length` seconds has been heard, 0 to 1, and
    /// `nil` while it is at rest.
    static func share(of now: TimeInterval?, in length: TimeInterval) -> Double? {
        now.map { length > 0 ? min(1, max(0, $0 / length)) : 0 }
    }
}

/// "0:06". It alone is composed again as the sound goes on.
private struct PlaceTime: View {
    let player: AudioPlayer
    let sound: URL
    let length: TimeInterval
    let hand: Double?

    var body: some View {
        let now = hand.map { $0 * length } ?? player.position
        // The longest it can be holds the room, so the line stays as it is.
        Text(verbatim: Self.clock(length))
            .hidden()
            .overlay(alignment: .trailing) { Text(verbatim: Self.clock(now ?? length)) }
            .typeset(Bauspiel.Typography.meta)
            .monospacedDigit()
            .foregroundStyle(Bauspiel.Palette.secondary)
            .lineLimit(1)
            .fixedSize()
            // The words need the room more.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: L10n.tr("Position")))
            .accessibilityValue(Text(verbatim: L10n.tr("Position %@ of %@", Self.clock(now ?? 0), Self.clock(length))))
            .accessibilityAdjustableAction { direction in
                player.move(sound, to: (now ?? 0) + (direction == .increment ? 5 : -5))
            }
    }

    /// `m:ss` under an hour, and `h:mm:ss` from then on.
    static func clock(_ seconds: TimeInterval) -> String {
        Duration.seconds(max(0, seconds.rounded(.down)))
            .formatted(.time(pattern: seconds < 3_600 ? .minuteSecond : .hourMinuteSecond))
    }
}
