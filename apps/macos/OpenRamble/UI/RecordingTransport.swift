import SwiftUI

/// Precision audio playback deck for a finished recording.
///
/// A custom scrubbing bar expands smoothly on hover or drag for effortless
/// seeking, paired with a tactile circular play button and tabular clocks.
struct RecordingTransport: View {
    @ObservedObject var player: RecordingPlayer
    @State private var scrubPosition: TimeInterval?
    @State private var wasPlayingBeforeScrub = false
    @State private var isScrubbing = false
    @State private var isTrackHovered = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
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
                    Image(systemName: "gobackward.15")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(TactilePillButtonStyle(horizontalPadding: 0, height: 30, isCircular: true))
                .accessibilityLabel(L10n.tr("Skip back 15 seconds"))

                Button { player.toggle() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(colorScheme == .dark ? Color.black : Color.white)
                        .offset(x: player.isPlaying ? 0 : 1)
                        .frame(width: 34, height: 34)
                        .background(
                            colorScheme == .dark ? Color.white : Color(white: 0.12),
                            in: Circle()
                        )
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(player.isPlaying ? L10n.tr("Pause") : L10n.tr("Play"))

                Button { player.skip(by: RecordingPlayer.skipInterval) } label: {
                    Image(systemName: "goforward.15")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(TactilePillButtonStyle(horizontalPadding: 0, height: 30, isCircular: true))
                .accessibilityLabel(L10n.tr("Skip forward 15 seconds"))
            }
            .disabled(player.duration == 0)
            .opacity(player.duration == 0 ? 0.4 : 1)

            Text(RecordingTime.clock(position))
                .font(.small.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(minWidth: 40, alignment: .trailing)

            scrubber
                .disabled(player.duration == 0)

            Text(RecordingTime.clock(player.duration))
                .font(.small.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(minWidth: 40, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(
            SurfacePalette.recessed(for: colorScheme),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    SurfacePalette.hairline(for: colorScheme, increasedContrast: contrast == .increased),
                    lineWidth: contrast == .increased ? GlassTokens.Stroke.emphasised : GlassTokens.Stroke.hairline
                )
        }
        .frame(maxWidth: 748)
        .frame(maxWidth: .infinity)
    }

    private var scrubber: some View {
        let expanded = isTrackHovered || isScrubbing
        let trackHeight: CGFloat = expanded ? 6 : 4
        let thumbDiameter: CGFloat = isScrubbing ? 13 : (isTrackHovered ? 11 : 0)

        return GeometryReader { geometry in
            let width = max(1, geometry.size.width)
            let filledWidth = width * progress

            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.10))
                    .frame(height: trackHeight)

                Capsule(style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.88) : Color(white: 0.15))
                    .frame(width: max(trackHeight, filledWidth), height: trackHeight)

                if thumbDiameter > 0 && player.duration > 0 {
                    Circle()
                        .fill(colorScheme == .dark ? Color.white : Color(white: 0.12))
                        .frame(width: thumbDiameter, height: thumbDiameter)
                        .shadow(color: .black.opacity(0.22), radius: 2.5, y: 1)
                        .offset(x: min(max(0, filledWidth - thumbDiameter / 2), width - thumbDiameter))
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
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: expanded)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: thumbDiameter)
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
