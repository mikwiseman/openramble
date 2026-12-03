import SwiftUI

/// Playback for a finished recording: back, play, forward, the clocks and a
/// flat track. Play is the one ink block; the rest are soft.
struct RecordingTransport: View {
    @ObservedObject var player: RecordingPlayer
    @State private var scrubPosition: TimeInterval?
    @State private var wasPlayingBeforeScrub = false
    @State private var isScrubbing = false
    @State private var isTrackHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var position: TimeInterval { scrubPosition ?? player.currentTime }
    private var progress: Double {
        guard player.duration > 0 else { return 0 }
        return min(1, max(0, position / player.duration))
    }

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 4) {
                Button { player.skip(by: -RecordingPlayer.skipInterval) } label: {
                    ToolIcon(symbol: "gobackward.15")
                }
                .buttonStyle(IconBlockButtonStyle())
                .accessibilityLabel(L10n.tr("Skip back 15 seconds"))

                Button { player.toggle() } label: {
                    ToolIcon(symbol: player.isPlaying ? "pause.fill" : "play.fill")
                        .foregroundStyle(Bauspiel.Palette.onInk)
                        .frame(width: Bauspiel.Size.iconBlock, height: Bauspiel.Size.iconBlock)
                        .background(
                            Bauspiel.Palette.ink,
                            in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(player.isPlaying ? L10n.tr("Pause") : L10n.tr("Play"))

                Button { player.skip(by: RecordingPlayer.skipInterval) } label: {
                    ToolIcon(symbol: "goforward.15")
                }
                .buttonStyle(IconBlockButtonStyle())
                .accessibilityLabel(L10n.tr("Skip forward 15 seconds"))
            }
            .disabled(player.duration == 0)

            Text(RecordingTime.clock(position))
                .bauspiel(Bauspiel.Typography.meta)
                .foregroundStyle(Bauspiel.Palette.ink)
                .frame(minWidth: 40, alignment: .trailing)

            scrubber
                .disabled(player.duration == 0)

            Text(RecordingTime.clock(player.duration))
                .bauspiel(Bauspiel.Typography.meta)
                .foregroundStyle(Bauspiel.Palette.grey)
                .frame(minWidth: 40, alignment: .leading)
        }
        .contentBlock(padding: 8)
        .frame(maxWidth: 748)
        .frame(maxWidth: .infinity)
    }

    private var scrubber: some View {
        let expanded = isTrackHovered || isScrubbing
        let trackHeight: CGFloat = 4
        let thumbHeight: CGFloat = isScrubbing ? 16 : (isTrackHovered ? 12 : 0)

        return GeometryReader { geometry in
            let width = max(1, geometry.size.width)
            let filledWidth = width * progress

            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(Bauspiel.Palette.soft3)
                    .frame(height: trackHeight)

                Rectangle()
                    .fill(Bauspiel.Palette.ink)
                    .frame(width: filledWidth, height: trackHeight)

                if thumbHeight > 0 && player.duration > 0 {
                    RoundedRectangle(cornerRadius: Bauspiel.Radius.small)
                        .fill(Bauspiel.Palette.ink)
                        .frame(width: 4, height: thumbHeight)
                        .offset(x: min(max(0, filledWidth - 2), width - 4))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard player.duration > 0 else { return }
                        if !isScrubbing {
                            isScrubbing = true
                            wasPlayingBeforeScrub = player.isPlaying
                            player.pause()
                        }
                        let fraction = min(1, max(0, value.location.x / width))
                        scrubPosition = fraction * player.duration
                    }
                    .onEnded { value in
                        guard player.duration > 0 else { return }
                        let fraction = min(1, max(0, value.location.x / width))
                        let target = fraction * player.duration
                        isScrubbing = false
                        scrubPosition = nil
                        player.seek(to: target)
                        if wasPlayingBeforeScrub { player.toggle() }
                    }
            )
            .onHover { isTrackHovered = $0 }
            .animation(reduceMotion ? nil : Bauspiel.Motion.quick, value: expanded)
            .animation(reduceMotion ? nil : Bauspiel.Motion.quick, value: thumbHeight)
        }
        .frame(height: 24)
        .accessibilityRepresentation {
            Slider(
                value: Binding(
                    get: { position },
                    set: { player.seek(to: $0) }
                ),
                in: 0...max(player.duration, 0.01)
            )
            .accessibilityLabel(L10n.tr("Position"))
            .accessibilityValue(L10n.tr("Position %@ of %@", String(describing: RecordingTime.spoken(position)), String(describing: RecordingTime.spoken(player.duration))))
        }
    }
}
