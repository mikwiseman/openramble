import DictationCore
import SwiftUI

// MARK: - Step 1: Tactile Key + Live Capsule Preview

/// The key stage from Bauspiel's motion sheet: pressing the real dictation key
/// pushes the key cap down and lights the five-column red skyline inside a tiny
/// floating capsule directly above it.
struct WelcomeKeyStage: View {
    let hotkeyTitle: String
    let hotkeyShortTitle: String
    let isKeyDown: Bool
    let wasPressed: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 14) {
            miniCapsule
                .accessibilityHidden(true)

            KeyCap(title: hotkeyShortTitle, size: .hero, isPressed: isKeyDown)

            HStack(spacing: 6) {
                if wasPressed && !isKeyDown {
                    SignView(sign: .done, size: 16)
                        .transition(.scale(scale: Bauspiel.Motion.doneScale).combined(with: .opacity))
                }
                Text(statusLine)
                    .bauspiel(Bauspiel.Typography.body)
                    .foregroundStyle(isKeyDown || wasPressed ? Bauspiel.Palette.ink : Bauspiel.Palette.grey)
            }
            .frame(height: 20)
            .animation(reduceMotion ? nil : Bauspiel.Motion.doneIn, value: wasPressed)
            .animation(reduceMotion ? nil : Bauspiel.Motion.quick, value: isKeyDown)
            .accessibilityHidden(true)
        }
    }

    private var statusLine: String {
        if isKeyDown {
            return L10n.tr("Listening. Let go to paste your words.")
        }
        if wasPressed {
            return L10n.tr("That is your dictation key.")
        }
        return L10n.tr("Press %@ to test your key.", hotkeyTitle)
    }

    private var miniCapsule: some View {
        HStack(spacing: 10) {
            if isKeyDown {
                LiveDemoSkyline(active: true, color: Bauspiel.Palette.red)
                LabelText(L10n.tr("Listening"), role: Bauspiel.Typography.smallLabel)
                    .foregroundStyle(Bauspiel.Palette.ink)
            } else if wasPressed {
                SignView(sign: .done, size: 16)
                    .transition(.scale(scale: Bauspiel.Motion.doneScale).combined(with: .opacity))
                LabelText(L10n.mac("Pasted"), role: Bauspiel.Typography.smallLabel)
                    .foregroundStyle(Bauspiel.Palette.ink)
            } else {
                SkylineSign(levels: Skyline.rest, colour: Bauspiel.Palette.soft3, rests: true)
                    .scaleEffect(0.75)
                    .frame(width: 28, height: 18)
                LabelText(L10n.tr("Ready"), role: Bauspiel.Typography.smallLabel)
                    .foregroundStyle(Bauspiel.Palette.grey)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 32)
        .glassBlock(.capsule)
        .animation(reduceMotion ? nil : Bauspiel.Motion.slide, value: isKeyDown)
        .animation(reduceMotion ? nil : Bauspiel.Motion.doneIn, value: wasPressed)
    }
}

/// Gentle animated Bauspiel skyline for interactive onboarding previews.
/// Honors Reduce Motion with a calm static waveform.
struct LiveDemoSkyline: View {
    let active: Bool
    let color: Color
    var scale: CGFloat = 0.72

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion || !active {
            SkylineSign(
                levels: active ? [2, 4, 5, 3, 2] : Skyline.rest,
                colour: color,
                rests: !active
            )
            .scaleEffect(scale)
            .frame(width: 40 * scale, height: 24 * scale)
        } else {
            TimelineView(.animation(minimumInterval: 0.14)) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate
                let levels = (0..<5).map { col -> Int in
                    let wave = 0.5 + 0.5 * sin(t * 5.2 + Double(col) * 1.15)
                    return min(5, max(1, 1 + Int((wave * 4).rounded())))
                }
                SkylineSign(levels: levels, colour: color)
                    .scaleEffect(scale)
                    .frame(width: 40 * scale, height: 24 * scale)
            }
        }
    }
}

// MARK: - Step 4: Visual Previews for Meetings, Screen & Files

/// Miniature architectural diagram of OpenRamble's local two-channel meeting
/// recorder: floating record bar, separated You/Others speaker turns, and
/// optional call-detection Record pill.
struct MeetingsPreviewCanvas: View {
    let callDetectionEnabled: Bool
    let recordingShortcut: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Compact recording capsule — room for full labels in every language
            HStack(spacing: 8) {
                SignView(sign: .rec, size: 13)
                Text("14:22")
                    .bauspiel(Bauspiel.Typography.timer)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .fixedSize()
                Spacer(minLength: 4)
                HStack(spacing: 5) {
                    Text(L10n.tr("You"))
                        .bauspiel(Bauspiel.Typography.meta)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .fixedSize()
                    miniLevelBars(heights: [4, 9, 12, 7, 5], color: Bauspiel.Palette.red)
                }
                HStack(spacing: 5) {
                    Text(L10n.tr("Others"))
                        .bauspiel(Bauspiel.Typography.meta)
                        .foregroundStyle(Bauspiel.Palette.grey)
                        .fixedSize()
                    miniLevelBars(heights: [3, 6, 10, 8, 4], color: Bauspiel.Palette.ink)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Bauspiel.Palette.page, in: Capsule(style: .continuous))
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(Bauspiel.Palette.soft3, lineWidth: 1)
            }

            // Miniature live transcript with speaker labels
            VStack(alignment: .leading, spacing: 9) {
                speakerTurn(
                    speaker: L10n.tr("You"),
                    time: "00:12",
                    line: L10n.tr("Let’s keep the release small and ship today.")
                )
                BlockDivider(inset: 0)
                speakerTurn(
                    speaker: L10n.tr("Alex"),
                    time: "00:18",
                    line: L10n.tr("Sounds good, I’ll verify the update feed.")
                )
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Bauspiel.Palette.page, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))

            // Optional floating call-detection capsule preview
            HStack(spacing: 8) {
                ToolIcon(symbol: "person.2", size: 14)
                    .foregroundStyle(callDetectionEnabled ? Bauspiel.Palette.ink : Bauspiel.Palette.grey)
                Text(L10n.tr("%@ call detected", "Zoom"))
                    .bauspiel(Bauspiel.Typography.note)
                    .foregroundStyle(callDetectionEnabled ? Bauspiel.Palette.ink : Bauspiel.Palette.grey)
                    .lineLimit(1)
                Spacer(minLength: 4)
                SignView(sign: .rec, size: 14, ink: callDetectionEnabled ? nil : Bauspiel.Palette.soft3)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Bauspiel.Palette.page, in: Capsule(style: .continuous))
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(
                        callDetectionEnabled ? Bauspiel.Palette.ink : Bauspiel.Palette.soft3,
                        lineWidth: callDetectionEnabled ? 1.5 : 1
                    )
            }
            .animation(reduceMotion ? nil : Bauspiel.Motion.quick, value: callDetectionEnabled)

            // Bottom honest tags — plain ink/grey, never colored pills
            HStack(spacing: 6) {
                previewTag(L10n.tr("No bots join"))
                previewTag(L10n.tr("Offline speakers"))
                previewTag(recordingShortcut)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentBlock(padding: 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.tr("Preview of local meeting recording showing You and Others audio levels, separated speaker transcript lines, and the optional call detected pill."))
    }

    private func speakerTurn(speaker: String, time: String, line: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                LabelText(speaker, role: Bauspiel.Typography.smallLabel)
                    .foregroundStyle(Bauspiel.Palette.ink)
                Text(time)
                    .bauspiel(Bauspiel.Typography.meta)
                    .foregroundStyle(Bauspiel.Palette.grey)
            }
            Text(line)
                .bauspiel(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func miniLevelBars(heights: [CGFloat], color: Color) -> some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(Array(heights.enumerated()), id: \.offset) { _, h in
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(color)
                    .frame(width: 2.5, height: h)
            }
        }
        .frame(height: 12, alignment: .bottom)
    }

    private func previewTag(_ title: String) -> some View {
        Text(title)
            .bauspiel(Bauspiel.Typography.meta)
            .foregroundStyle(Bauspiel.Palette.grey)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Bauspiel.Palette.page, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
            .lineLimit(1)
    }
}

/// Interactive miniature display showing screen recording with a clickable
/// movable camera bubble and floating stop bar.
struct ScreenRecordingPreviewCanvas: View {
    let screenShortcut: String

    @State private var bubbleCorner: BubbleCorner = .bottomLeading
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum BubbleCorner: CaseIterable {
        case topLeading, topTrailing, bottomLeading, bottomTrailing

        var alignment: Alignment {
            switch self {
            case .topLeading: return .topLeading
            case .topTrailing: return .topTrailing
            case .bottomLeading: return .bottomLeading
            case .bottomTrailing: return .bottomTrailing
            }
        }

        var next: BubbleCorner {
            switch self {
            case .bottomLeading: return .bottomTrailing
            case .bottomTrailing: return .topTrailing
            case .topTrailing: return .topLeading
            case .topLeading: return .bottomLeading
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Display surface
            ZStack(alignment: bubbleCorner.alignment) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 5) {
                        ForEach(0..<3, id: \.self) { _ in
                            Circle()
                                .fill(Bauspiel.Palette.soft3)
                                .frame(width: 6, height: 6)
                        }
                        Spacer()
                    }
                    RoundedRectangle(cornerRadius: Bauspiel.Radius.small)
                        .fill(Bauspiel.Palette.soft)
                        .frame(width: 110, height: 8)
                    RoundedRectangle(cornerRadius: Bauspiel.Radius.small)
                        .fill(Bauspiel.Palette.soft)
                        .frame(maxWidth: .infinity)
                        .frame(height: 6)
                    RoundedRectangle(cornerRadius: Bauspiel.Radius.small)
                        .fill(Bauspiel.Palette.soft)
                        .frame(width: 150, height: 6)
                    Spacer(minLength: 0)
                }
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Bauspiel.Palette.page, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))

                // Interactive movable camera bubble
                Button {
                    withAnimation(reduceMotion ? nil : Bauspiel.Motion.move) {
                        bubbleCorner = bubbleCorner.next
                    }
                } label: {
                    ZStack {
                        Circle()
                            .fill(Bauspiel.Palette.soft)
                            .frame(width: 44, height: 44)
                        Circle()
                            .strokeBorder(Bauspiel.Palette.ink, lineWidth: 1.5)
                            .frame(width: 44, height: 44)
                        ToolIcon(symbol: "video", size: 16)
                            .foregroundStyle(Bauspiel.Palette.ink)
                    }
                }
                .buttonStyle(.plain)
                .padding(10)
                .help(L10n.tr("Click to move the camera bubble"))
                .accessibilityLabel(L10n.tr("Move camera bubble preview"))
            }
            .frame(height: 156)

            // Floating HUD capsule beneath display
            HStack(spacing: 8) {
                SignView(sign: .rec, size: 12)
                Text("01:24")
                    .bauspiel(Bauspiel.Typography.timer)
                    .foregroundStyle(Bauspiel.Palette.ink)
                Spacer(minLength: 4)
                ToolIcon(symbol: "pause.fill", size: 12)
                    .foregroundStyle(Bauspiel.Palette.ink)
                SignView(sign: .stop, size: 12)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Bauspiel.Palette.page, in: Capsule(style: .continuous))
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(Bauspiel.Palette.soft3, lineWidth: 1)
            }

            HStack(spacing: 6) {
                Text(L10n.tr("Local MP4 + transcript"))
                    .bauspiel(Bauspiel.Typography.meta)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Bauspiel.Palette.page, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
                Text(screenShortcut)
                    .bauspiel(Bauspiel.Typography.meta)
                    .foregroundStyle(Bauspiel.Palette.grey)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Bauspiel.Palette.page, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
                Spacer(minLength: 0)
                Text(L10n.tr("Click bubble"))
                    .bauspiel(Bauspiel.Typography.meta)
                    .foregroundStyle(Bauspiel.Palette.grey)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentBlock(padding: 0)
    }
}

/// Miniature Bauspiel drop zone matching `ImportDropOverlay`, flowing into a
/// searchable word-timed transcript.
struct FileImportPreviewCanvas: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(spacing: 8) {
                ToolIcon(symbol: "square.and.arrow.down", size: 18)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .frame(width: 34, height: 34)
                    .background(Bauspiel.Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))

                LabelText(L10n.tr("Drop to transcribe"), role: Bauspiel.Typography.label)
                    .foregroundStyle(Bauspiel.Palette.ink)

                HStack(spacing: 5) {
                    ForEach(["M4A", "MP3", "WAV", "MP4", "MOV"], id: \.self) { ext in
                        Text(ext)
                            .bauspiel(Bauspiel.Typography.meta)
                            .foregroundStyle(Bauspiel.Palette.grey)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Bauspiel.Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.small, style: .continuous))
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
            .padding(.horizontal, 10)
            .background(Bauspiel.Palette.page, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
                    .strokeBorder(Bauspiel.Palette.edge, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
            }

            // Resulting searchable word-timed transcript preview
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    ToolIcon(symbol: "play.fill", size: 12)
                        .foregroundStyle(Bauspiel.Palette.ink)
                    Text("00:42")
                        .bauspiel(Bauspiel.Typography.meta)
                        .foregroundStyle(Bauspiel.Palette.grey)
                    Spacer()
                    KeyCap(title: "⌘K", size: .inline)
                }
                Text(L10n.tr("Tap any word to jump playback straight to that moment."))
                    .bauspiel(Bauspiel.Typography.note)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Bauspiel.Palette.page, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentBlock(padding: 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.tr("Preview of dropping M4A, MP3, WAV, MP4, or MOV files into History to get a searchable, clickable transcript."))
    }
}

// MARK: - Step 5: Menu Bar Anchor, 4 Signs, Interactive Cards

/// Anchors where OpenRamble lives once onboarding closes: the macOS menu bar
/// at the top of the screen, its four one-click actions, and the four Bauspiel signs.
struct MenuBarAnchorDiagram: View {
    let lastTakeShortcut: String
    let recordingShortcut: String
    let screenShortcut: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // White page block: top bar identity + 4 untruncated menu actions
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    BrandMarkGlyph(size: 16)
                        .padding(4)
                        .background(Bauspiel.Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous)
                                .strokeBorder(Bauspiel.Palette.ink, lineWidth: 1.5)
                        }
                    LabelText(L10n.tr("Menu bar"), role: Bauspiel.Typography.label)
                        .foregroundStyle(Bauspiel.Palette.ink)
                    Text(L10n.tr("Top right of your screen"))
                        .bauspiel(Bauspiel.Typography.note)
                        .foregroundStyle(Bauspiel.Palette.grey)
                    Spacer(minLength: 8)
                    // Subtle miniature macOS status bar cues on the right
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(Bauspiel.Palette.soft3)
                            .frame(width: 14, height: 6)
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(Bauspiel.Palette.soft3)
                            .frame(width: 10, height: 6)
                        Text("09:41")
                            .bauspiel(Bauspiel.Typography.meta)
                            .foregroundStyle(Bauspiel.Palette.grey)
                    }
                    .accessibilityHidden(true)
                }

                Rectangle()
                    .fill(Bauspiel.Palette.soft)
                    .frame(height: 1)
                    .accessibilityHidden(true)

                // Four spacious menu bar controls — zero truncation in English or Russian
                HStack(spacing: 10) {
                    menuActionTile(symbol: "doc.on.clipboard", label: L10n.tr("Last 3 takes"), key: lastTakeShortcut)
                    menuActionTile(symbol: "person.2", label: L10n.tr("Record"), key: recordingShortcut)
                    menuActionTile(symbol: "display", label: L10n.tr("Screen"), key: screenShortcut)
                    menuActionTile(symbol: "books.vertical", label: L10n.tr("History"), key: "⌘K")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Bauspiel.Palette.page, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))

            // The four signs — one colour, one meaning
            HStack(spacing: 0) {
                signLegend(sign: .sky, title: L10n.tr("Listening"))
                Spacer(minLength: 8)
                signLegend(sign: .dots, title: L10n.mac("Writing"))
                Spacer(minLength: 8)
                signLegend(sign: .done, title: L10n.tr("Done / copied"))
                Spacer(minLength: 8)
                signLegend(sign: .need, title: L10n.tr("Needs you"))
            }
            .padding(.horizontal, 6)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentBlock(padding: 0)
    }

    private func menuActionTile(symbol: String, label: String, key: String) -> some View {
        HStack(spacing: 6) {
            ToolIcon(symbol: symbol, size: 14)
                .foregroundStyle(Bauspiel.Palette.ink)
            Text(label)
                .bauspiel(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.ink)
                .lineLimit(1)
            Spacer(minLength: 2)
            Text(key)
                .bauspiel(Bauspiel.Typography.meta)
                .foregroundStyle(Bauspiel.Palette.grey)
                .lineLimit(1)
                .fixedSize()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Bauspiel.Palette.soft, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func signLegend(sign: Sign, title: String) -> some View {
        HStack(spacing: 7) {
            SignView(sign: sign, size: 16)
            LabelText(title, role: Bauspiel.Typography.smallLabel)
                .foregroundStyle(Bauspiel.Palette.ink)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Interactive Clean Verbatim before/after card on Step 5.
struct OnboardingCleanVerbatimCard: View {
    @State private var showCleaned = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ToolIcon(symbol: "text.badge.checkmark", size: 18)
                    .foregroundStyle(Bauspiel.Palette.ink)
                LabelText(L10n.tr("Clean Verbatim"))
                    .foregroundStyle(Bauspiel.Palette.ink)
                Spacer(minLength: 4)
                BlockSwitcher(
                    options: [false, true],
                    selection: $showCleaned,
                    title: { $0 ? L10n.tr("Typed") : L10n.tr("Spoken") }
                )
            }

            Text(showCleaned
                ? L10n.tr("The deploy passed.")
                : L10n.tr("Um, so the deploy failed, uh, scratch that, the deploy passed."))
                .bauspiel(Bauspiel.Typography.body)
                .foregroundStyle(showCleaned ? Bauspiel.Palette.ink : Bauspiel.Palette.grey)
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .topLeading)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Bauspiel.Palette.page, in: RoundedRectangle(cornerRadius: Bauspiel.Radius.block, style: .continuous))
                .animation(reduceMotion ? nil : Bauspiel.Motion.quick, value: showCleaned)

            Text(L10n.tr("Drops fillers and cancellations without rewriting. Terminals stay single-line and support \"Send it\"."))
                .bauspiel(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.grey)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentBlock(padding: 14)
    }
}

/// Compact one-click AI app setup card on Step 5 (Antigravity, Claude, Codex).
struct OnboardingAIConnectCard: View {
    @State private var snapshot: AIWorkflowBridge.BridgeSnapshot
    @State private var isWorking = false
    @State private var promptCopied = false
    @State private var errorMessage: String?
    private let refreshOnAppear: Bool

    init(
        snapshot: AIWorkflowBridge.BridgeSnapshot = AIWorkflowBridge.inspect(),
        refreshOnAppear: Bool = true
    ) {
        _snapshot = State(initialValue: snapshot)
        self.refreshOnAppear = refreshOnAppear
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ToolIcon(symbol: "sparkles", size: 18)
                    .foregroundStyle(Bauspiel.Palette.ink)
                LabelText(L10n.tr("AI apps and auto-publish"))
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if snapshot.isConnected {
                    SignView(sign: .done, size: 16)
                }
            }

            Text(L10n.tr("Connect Antigravity, Claude, or Codex in one click to personalize names and auto-publish finished meetings."))
                .bauspiel(Bauspiel.Typography.note)
                .foregroundStyle(Bauspiel.Palette.grey)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)

            HStack(spacing: 8) {
                Button {
                    connect()
                } label: {
                    if isWorking {
                        WritingDots()
                    } else {
                        ToolLabel(
                            snapshot.isConnected ? L10n.tr("Connected") : L10n.tr("Set Up Automatically"),
                            symbol: snapshot.isConnected ? nil : "sparkles",
                            done: snapshot.isConnected
                        )
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .buttonStyle(SoftButtonStyle())
                .disabled(isWorking)

                if snapshot.isConnected {
                    Button {
                        if (try? HostOnlyPasteboard().copyHostOnly(AIWorkflowBridge.personalizePrompt)) != nil {
                            promptCopied = true
                            Task {
                                try? await Task.sleep(for: .seconds(2))
                                promptCopied = false
                            }
                        }
                    } label: {
                        ToolLabel(
                            promptCopied ? L10n.tr("Copied") : L10n.tr("Prompt"),
                            symbol: "doc.on.doc",
                            done: promptCopied
                        )
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(SoftButtonStyle())
                    .help(L10n.tr("Copy a prompt to paste into your AI app so it personalizes your Mac and iPhone dictionary"))
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .bauspiel(Bauspiel.Typography.meta)
                    .foregroundStyle(Bauspiel.Palette.ink)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentBlock(padding: 14)
        .onAppear {
            if refreshOnAppear {
                snapshot = AIWorkflowBridge.inspect()
            }
        }
    }

    private func connect() {
        isWorking = true
        errorMessage = nil
        Task.detached(priority: .userInitiated) {
            do {
                let updated = try AIWorkflowBridge.connectAll()
                await MainActor.run {
                    snapshot = updated
                    isWorking = false
                }
            } catch {
                await MainActor.run {
                    isWorking = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}
