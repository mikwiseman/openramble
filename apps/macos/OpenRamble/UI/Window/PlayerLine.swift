import AppKit
import AVFoundation
import Combine
import DictationAudio
import DictationCore
import SwiftUI

// The voice at the foot of a page: a button to hear it, the line it left, and
// the time. While it plays only these small views follow the clock, and the
// page above them is not drawn again.

/// The sound of something that was said.
struct SaidVoice: Hashable, Sendable {
    let id: UUID
    var sound: URL?
    var film: URL?
    /// Its loudness, written down while it was recorded.
    var peaks: URL?
    /// Its length as the library knows it, until the file is open.
    var seconds: TimeInterval = 0
    /// The line of a recording goes across the page. The line of a dictation is
    /// as long as the dictation.
    var fills = false

    func across(_ fills: Bool) -> SaidVoice {
        var voice = self
        voice.fills = fills
        return voice
    }

    /// Reeds in its line.
    var parts: Int { fills ? LineMeasure.across : ReedLine.reeds(in: seconds) }
}

extension RecordingPlayer {
    /// Plays on from a place, whatever it was doing.
    func play(from time: TimeInterval) {
        pause()
        seek(to: time)
        toggle()
    }
}

struct VoiceFoot: View {
    let player: RecordingPlayer
    let voice: SaidVoice
    var moments: [MomentFlag] = []
    var removeMoment: (UUID) -> Void = { _ in }

    @State private var trouble: VoiceTrouble?
    @Environment(\.windowShape) private var shape
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        HStack(spacing: 20) {
            if trouble == .gone {
                Text(VoiceTrouble.gone.title).written(WindowType.small, Bauspiel.Palette.secondary)
            } else {
                PlayButton(player: player)
                VoiceLine(player: player, voice: voice, moments: moments, removeMoment: removeMoment)
                VoiceTime(player: player, seconds: voice.seconds)
            }
        }
        .frame(height: LineMeasure.height + 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottomLeading) {
            if trouble == .silent {
                Text(VoiceTrouble.silent.title)
                    .written(WindowType.small, Bauspiel.Palette.danger)
                    .fixedSize()
                    .offset(y: 22)
            }
        }
        .padding(.horizontal, shape.side)
        // The line makes room for what is said under it.
        .padding(.bottom, (trouble == .silent ? 36 : 26) + shape.lift)
        .frame(maxHeight: .infinity, alignment: .bottom)
        .animation(still ? nil : Bauspiel.Motion.move, value: trouble)
        .onReceive(player.$failedToLoad.combineLatest(player.$duration, player.$videoPlayer)) { hasFailed, length, film in
            let next = VoiceTrouble.of(hasFailed: hasFailed, length: length, hasFilm: film != nil)
            if next != trouble { trouble = next }
        }
        .accessibilityElement(children: .contain)
    }
}

/// Plays and pauses.
private struct PlayButton: View {
    let player: RecordingPlayer
    @State private var isPlaying = false

    var body: some View {
        let label = isPlaying ? L10n.tr("Pause") : L10n.tr("Play")
        Button { player.toggle() } label: {
            ToolIcon(symbol: isPlaying ? "pause.fill" : "play.fill", size: 20, solid: true)
        }
        .buttonStyle(.pill(.ink, height: 48, round: true))
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAction(named: Text(L10n.tr("Skip back 15 seconds"))) {
            player.skip(by: -RecordingPlayer.skipInterval)
        }
        .accessibilityAction(named: Text(L10n.tr("Skip forward 15 seconds"))) {
            player.skip(by: RecordingPlayer.skipInterval)
        }
        .onReceive(player.$isPlaying) { if $0 != isPlaying { isPlaying = $0 } }
    }
}

/// How long it is, and from the start of it where it is.
private struct VoiceTime: View {
    private static let role = WindowType.Role(face: .text, size: 13, lineHeight: 18, tracking: 0, tabular: true)

    let player: RecordingPlayer
    let seconds: TimeInterval
    /// Whole seconds: ten pictures of the same number are one.
    @State private var shown: Int?

    var body: some View {
        let time = shown.map(TimeInterval.init) ?? seconds
        Text(RecordingTime.clock(time))
            .written(Self.role, Bauspiel.Palette.secondary)
            .lineLimit(1)
            .fixedSize()
            .frame(minWidth: 40, alignment: .trailing)
            .accessibilityLabel(RecordingTime.spoken(time))
            .onReceive(player.$currentTime.combineLatest(player.$duration, player.$isPlaying)) { position, length, isPlaying in
                guard length > 0 else { return }
                let next = Int(VoicePlace.clock(position, of: length, isPlaying: isPlaying))
                if next != shown { shown = next }
            }
    }
}

/// The line across the foot. A click or a drag goes to that place in the sound.
private struct VoiceLine: View {
    let player: RecordingPlayer
    let voice: SaidVoice
    let moments: [MomentFlag]
    let removeMoment: (UUID) -> Void

    /// How loud each part was. Until that is known there is no line.
    @State private var wind: [UInt8]?
    @State private var length: TimeInterval = 0

    var body: some View {
        GeometryReader { space in
            let wind = wind ?? VoiceWinds.shared.known(voice.id, across: voice.fills)
            let parts = wind?.count ?? voice.parts
            let measure = LineMeasure(parts: parts, room: space.size.width - LineMeasure.tail, fills: voice.fills)
            VoiceHandle(player: player, length: length, width: measure.width)
                .background(alignment: .bottomLeading) {
                    VoiceReeds(player: player, line: wind.map { measure.line(of: $0) }, scale: measure.scale)
                        .frame(width: measure.width, height: LineMeasure.height)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .overlay(alignment: .bottomLeading) {
                    ZStack(alignment: .bottomLeading) {
                        ForEach(moments) { moment in
                            MomentPin(moment: moment, go: { player.play(from: moment.offsetSeconds) }, remove: { removeMoment(moment.id) })
                                .padding(.leading, measure.width * moment.normalizedPosition(totalDuration: length) - MomentPin.width / 2)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onReceive(player.$duration) {
            let next = $0 > 0 ? $0 : voice.seconds
            if next != length { length = next }
        }
        .task(id: voice) {
            let found = await VoiceWinds.shared.wind(of: voice)
            if !Task.isCancelled { wind = found }
        }
    }
}

/// The place in the sound, for a hand, for the keyboard and for VoiceOver.
private struct VoiceHandle: View {
    let player: RecordingPlayer
    let length: TimeInterval
    let width: CGFloat

    @State private var isHeld = false
    /// Whole seconds, for VoiceOver.
    @State private var second = 0
    @FocusState private var isFocused: Bool
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        Color.clear
            .frame(width: width)
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { hold(at: $0.location.x) }
                    .onEnded { _ in letGo() }
            )
            .focusable(interactions: .activate)
            .focused($isFocused)
            .modifier(FocusRing(shape: .rect(cornerRadius: 8), isShown: isFocused))
            .onMoveCommand { move in
                let ahead: MoveCommandDirection = direction == .rightToLeft ? .left : .right
                let back: MoveCommandDirection = direction == .rightToLeft ? .right : .left
                if move == ahead { skip(forward: true) } else if move == back { skip(forward: false) }
            }
            .accessibilityElement()
            .accessibilityLabel(L10n.tr("Position"))
            .accessibilityValue(
                L10n.tr("Position %@ of %@", RecordingTime.spoken(TimeInterval(second)), RecordingTime.spoken(length))
            )
            .accessibilityAdjustableAction { change in
                switch change {
                case .increment: skip(forward: true)
                case .decrement: skip(forward: false)
                @unknown default: break
                }
            }
            .accessibilityAction { player.toggle() }
            .onReceive(player.$currentTime) { if Int($0) != second { second = Int($0) } }
    }

    private func skip(forward: Bool) {
        player.skip(by: forward ? RecordingPlayer.skipInterval : -RecordingPlayer.skipInterval)
    }

    private func hold(at x: CGFloat) {
        guard length > 0 else { return }
        if !isHeld {
            isHeld = true
            // Snatches of sound under a moving hand are only noise.
            player.pause()
        }
        player.seek(to: length * VoicePlace.share(at: x, of: width, isMirrored: direction == .rightToLeft))
    }

    private func letGo() {
        guard isHeld else { return }
        isHeld = false
        // At the very end there is nothing left to hear, and Play would begin
        // again.
        if !player.isPlaying, player.currentTime < length - 0.05 { player.toggle() }
    }
}

/// A moment that was marked, standing in the line where it was.
private struct MomentPin: View {
    static let width: CGFloat = 20

    let moment: MomentFlag
    let go: () -> Void
    let remove: () -> Void
    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    var body: some View {
        let label = L10n.mac("Go to the bookmark at %@", moment.formattedTimestamp)
        Button(action: go) {
            VStack(spacing: 0) {
                Circle().frame(width: 8, height: 8).scaleEffect(isHovered ? 1.3 : 1)
                Rectangle().frame(width: 1.5)
            }
            .foregroundStyle(Bauspiel.Palette.ink)
            .frame(width: Self.width, height: LineMeasure.height + 4)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .focused($isFocused)
        .modifier(FocusRing(shape: .rect(cornerRadius: 4), isShown: isFocused))
        .onHover { isHovered = $0 }
        .animation(Bauspiel.Motion.quick, value: isHovered)
        .contextMenu {
            Button(L10n.mac("Remove this bookmark"), role: .destructive, action: remove)
        }
        .help(moment.label ?? label)
        .accessibilityLabel(label)
        .accessibilityValue(moment.label ?? "")
        .accessibilityAction(named: Text(L10n.mac("Remove this bookmark")), remove)
    }
}

// MARK: - The bars

/// The line on a layer that draws itself, so a voice that plays costs a few
/// strokes and not a page.
private struct VoiceReeds: NSViewRepresentable {
    let player: RecordingPlayer
    let line: ReedLine?
    let scale: CGFloat
    @Environment(\.accessibilityReduceMotion) private var still

    func makeNSView(context: Context) -> VoiceReedsView { VoiceReedsView(player: player) }

    func updateNSView(_ view: VoiceReedsView, context: Context) {
        view.show(
            line, scale: scale,
            ink: Bauspiel.Palette.ink.resolve(in: context.environment).cgColor,
            isMirrored: context.environment.layoutDirection == .rightToLeft,
            grows: !still
        )
    }
}

/// Draws while the voice plays and while its line grows. At rest it draws once.
final class VoiceReedsView: NSView {
    private static let growth: TimeInterval = 0.9

    private var line: ReedLine?
    private var scale: CGFloat = 1
    private var ink: CGColor?
    private var isMirrored = false

    private var position: TimeInterval = 0
    /// When the player said that position: between two of its ticks the line
    /// goes on by itself.
    private var saidAt: CFTimeInterval = 0
    private var length: TimeInterval = 0
    private var isPlaying = false
    private var growsSince: CFTimeInterval?

    private var clock: CADisplayLink?
    private var hearing: AnyCancellable?
    private var covering: AnyCancellable?

    init(player: RecordingPlayer) {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        hearing = player.$currentTime.combineLatest(player.$duration, player.$isPlaying)
            .sink { [weak self] position, length, isPlaying in
                self?.hear(position, of: length, isPlaying: isPlaying)
            }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("VoiceReedsView is made in code") }

    func show(_ line: ReedLine?, scale: CGFloat, ink: CGColor, isMirrored: Bool, grows: Bool) {
        if self.line == nil, line != nil, grows { growsSince = CACurrentMediaTime() }
        self.line = line
        self.scale = scale
        self.ink = ink
        self.isMirrored = isMirrored
        redraw()
    }

    private func hear(_ position: TimeInterval, of length: TimeInterval, isPlaying: Bool) {
        let isSame = position == self.position && length == self.length && isPlaying == self.isPlaying
        self.position = position
        self.length = length
        self.isPlaying = isPlaying
        saidAt = CACurrentMediaTime()
        // While it plays the display's own clock asks for the next picture.
        if !isSame, clock == nil || !isPlaying { redraw() }
    }

    /// Another picture, and more after it for as long as something moves.
    @objc private func redraw() {
        needsDisplay = true
        if let since = growsSince, CACurrentMediaTime() - since > Self.growth { growsSince = nil }

        let pictures = growsSince != nil ? 60 : isPlaying ? VoicePlace.pictures(reeds: line?.reeds.count ?? 0, length: length) : 0
        guard pictures > 0, isSeen else {
            clock?.invalidate()
            clock = nil
            return
        }
        if clock == nil {
            clock = displayLink(target: self, selector: #selector(redraw))
            clock?.add(to: .main, forMode: .common)
        }
        let wanted = Float(pictures)
        if clock?.preferredFrameRateRange.preferred != wanted {
            clock?.preferredFrameRateRange = CAFrameRateRange(minimum: min(wanted, 30), maximum: wanted, preferred: wanted)
        }
    }

    /// Nothing is drawn behind other windows.
    private var isSeen: Bool { window?.occlusionState.contains(.visible) ?? false }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        covering = window.map { window in
            NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification, object: window)
                .sink { [weak self] _ in self?.redraw() }
        }
        redraw()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let line, let ink, let canvas = NSGraphicsContext.current?.cgContext else { return }
        let now = CACurrentMediaTime()
        let place = isPlaying ? min(length, position + min(0.25, now - saidAt)) : position
        canvas.translateBy(x: isMirrored ? bounds.width : 0, y: bounds.height - LineMeasure.height)
        canvas.scaleBy(x: isMirrored ? -scale : scale, y: scale)
        line.drawBars(
            in: canvas, ink: ink,
            played: VoicePlace.heard(place, of: length, isPlaying: isPlaying),
            grown: growsSince.map { min(1, (now - $0) / Self.growth) } ?? 1
        )
    }
}

extension ReedLine {
    /// A sound that is over, as every player draws one: upright bars around one middle, the louder the
    /// taller. What has been heard is dark and the rest is pale. The grass is kept for the moment in
    /// which somebody speaks.
    func drawBars(in context: CGContext, ink: CGColor, played: Double?, grown: Double) {
        let thick = 1.7, middle = height / 2
        let heard = CGMutablePath(), rest = CGMutablePath()
        for (at, reed) in reeds.enumerated() {
            let turn = (Double(at) + 0.5) / Double(reeds.count)
            // It comes from its first bar to its last.
            let share = min(1, max(0, (grown * 1.25 - turn) * 5))
            guard share > 0 else { continue }
            // Silence is a dot. The loudest reeds are taller than the line, because they lean.
            let half = max(0.05, (min(height, reed.length * 0.82) * share - thick) / 2)
            let path = turn <= played ?? 1 ? heard : rest
            path.move(to: CGPoint(x: reed.x, y: middle - half))
            path.addLine(to: CGPoint(x: reed.x, y: middle + half))
        }
        context.setLineWidth(thick)
        context.setLineCap(.round)
        for (path, share) in [(rest, 0.3), (heard, 1)] {
            context.setStrokeColor(ink.faded(to: share))
            context.addPath(path)
            context.strokePath()
        }
    }
}

// MARK: - How loud it was

/// How loud each part of a sound was, as `ReedLine` takes it.
@MainActor
final class VoiceWinds {
    static let shared = VoiceWinds()
    /// A few hundred bytes each, and this many are what a person goes back to.
    private static let most = 512

    private struct Line: Hashable {
        let id: UUID
        let isAcross: Bool
    }

    private var known: [Line: (voice: SaidVoice, wind: [UInt8])] = [:]
    private var order: [Line] = []

    /// The line it had when it was last on the screen.
    func known(_ id: UUID, across: Bool = false) -> [UInt8]? {
        known[Line(id: id, isAcross: across)]?.wind ?? LineShelf.shared.known(id)
    }

    /// `nil` only when the task that asks was cancelled. A sound that cannot be
    /// measured is a line of stubs, on which its places can still be found.
    func wind(of voice: SaidVoice) async -> [UInt8]? {
        let line = Line(id: voice.id, isAcross: voice.fills)
        if let known = known[line], known.voice == voice { return known.wind }
        var found: [UInt8]?
        if let peaks = voice.peaks {
            let parts = voice.parts
            found = await Task.detached(priority: .userInitiated) { Self.wind(written: peaks, parts: parts) }.value
            if let found {
                if known.updateValue((voice, found), forKey: line) == nil { order.append(line) }
                if order.count > Self.most { known[order.removeFirst()] = nil }
            }
        }
        // The shelf keeps what it measures, and sees when a file has changed.
        if found == nil, let sound = voice.sound {
            found = await LineShelf.shared.wind(of: voice.id, in: sound)
        }
        return Task.isCancelled ? nil : found ?? [UInt8](repeating: 255, count: voice.parts)
    }

    /// From the peaks that were written while it was recorded.
    private nonisolated static func wind(written peaks: URL, parts: Int) -> [UInt8]? {
        guard let peaks = try? PeakFile.read(url: peaks) else { return nil }
        let wind = PeakWind.wind(of: peaks.channels, parts: parts)
        // A recording of a few seconds has too few peaks for a line.
        return wind.count >= ReedLine.short * 2 ? wind : nil
    }
}
