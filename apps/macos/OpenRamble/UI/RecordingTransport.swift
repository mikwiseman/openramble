import DictationCore
import SwiftUI

/// Playback for a finished recording: back, play, forward, the clocks and a
/// flat track. Play is the one ink block; the rest are soft.
struct RecordingTransport: View {
    @ObservedObject var player: RecordingPlayer
    var flags: [MomentFlag] = []
    /// The chord that flags, as it is set now. The system hands it to
    /// `AppState.flagFromShortcut`, never to this button.
    var flagShortcut: KeyCombination?
    /// Puts a flag on the moment that plays now.
    var onFlag: (() -> Void)?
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
                }
                .buttonStyle(InkIconBlockStyle())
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

            if let onFlag {
                Button(action: onFlag) { ToolIcon(symbol: "flag") }
                    .buttonStyle(IconBlockButtonStyle())
                    .help(Self.flagHelp(flagShortcut))
                    .accessibilityLabel(L10n.tr("Flag"))
                    .disabled(player.duration == 0)
            }
        }
        .padding(12)
        .glassBlock()
        .frame(maxWidth: 748)
        .frame(maxWidth: .infinity)
    }

    static func flagHelp(_ shortcut: KeyCombination?) -> String {
        let name = L10n.tr("Flag this moment")
        guard let keys = shortcut?.displayString else { return name }
        // Keys read from left to right in Hebrew too.
        return L10n.shared.language.isRightToLeft ? "\(name) (\u{2066}\(keys)\u{2069})" : "\(name) (\(keys))"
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
                    .fill(Bauspiel.Palette.playback)
                    .frame(width: filledWidth, height: trackHeight)

                if !flags.isEmpty, player.duration > 0 {
                    let timeline = MomentFlagTimeline(flags: flags)
                    let markers = timeline.normalizedPositions(totalDuration: player.duration)
                    let xs = RecordingWaveformLayout.markerXPositions(
                        normalizedPositions: markers.map(\.position),
                        width: width
                    )
                    ForEach(Array(zip(markers, xs).enumerated()), id: \.offset) { _, pair in
                        let flag = pair.0.flag
                        let x = min(max(3, pair.1), max(3, width - 3))
                        Button {
                            player.seek(to: flag.offsetSeconds)
                        } label: {
                            VStack(spacing: 1) {
                                Circle()
                                    .fill(Bauspiel.Palette.ink)
                                    .frame(width: 5, height: 5)
                                Rectangle()
                                    .fill(Bauspiel.Palette.ink)
                                    .frame(width: 1.5, height: 9)
                            }
                        }
                        .buttonStyle(.plain)
                        .offset(x: x - 2.5, y: -2)
                        .help(flag.label ?? L10n.tr("Flag added at %@.", flag.formattedTimestamp))
                        .accessibilityLabel(L10n.tr("Go to the flag at %@", flag.formattedTimestamp))
                    }
                }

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

/// Play: the transport's one ink block. With no audio to play the block goes
/// and the sign stays, grey, as on every push that cannot act.
private struct InkIconBlockStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        InkIconBlock(configuration: configuration)
    }
}

private struct InkIconBlock: View {
    let configuration: ButtonStyleConfiguration

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        let pressed = configuration.isPressed && isEnabled
        let shape = RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
        configuration.label
            .foregroundStyle(isEnabled ? Bauspiel.Palette.onInk : Bauspiel.Palette.grey)
            .frame(width: Bauspiel.Size.iconBlock, height: Bauspiel.Size.iconBlock)
            .background(fill(pressed: pressed), in: shape)
            .offset(y: pressed && !reduceMotion ? Bauspiel.Motion.flatTravel : 0)
            .animation(pressed ? Bauspiel.Motion.press : Bauspiel.Motion.release, value: pressed)
            .animation(Bauspiel.Motion.quick, value: isHovered)
            .contentShape(shape)
            .onHover { isHovered = $0 }
    }

    private func fill(pressed: Bool) -> Color {
        guard isEnabled else { return .clear }
        return pressed ? Bauspiel.Palette.ink3 : (isHovered ? Bauspiel.Palette.ink2 : Bauspiel.Palette.ink)
    }
}
