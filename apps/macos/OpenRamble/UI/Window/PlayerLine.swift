import AppKit
import AVFoundation
import Combine
import DictationAudio
import DictationCore
import SwiftUI

// The voice in the dock of a page: a button to hear it, the line it left, and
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
}

extension RecordingPlayer {
    /// Plays on from a place, whatever it was doing.
    func play(from time: TimeInterval) {
        pause()
        seek(to: time)
        toggle()
    }
}

/// The voice, as the first part of a dock. It takes all the room that the buttons after it leave.
struct DockVoice: View {
    let player: RecordingPlayer
    /// `nil` until the page knows what there is to hear.
    let voice: SaidVoice?
    var moments: [MomentFlag] = []
    var removeMoment: (UUID) -> Void = { _ in }

    @State private var trouble: VoiceTrouble?

    var body: some View {
        // Until this sound is asked for, the player still speaks of the one before.
        let why = voice == nil ? nil : trouble
        HStack(spacing: 10) {
            if why != .gone { PlayButton(player: player) }
            if let why {
                Text(why.title)
                    .written(WindowType.small, why == .silent ? Bauspiel.Palette.danger : Bauspiel.Palette.secondary)
                    .lineLimit(2)
                    .padding(.leading, why == .gone ? 12 : 0)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if let voice {
                VoiceLine(player: player, voice: voice, moments: moments, removeMoment: removeMoment)
                VoiceTime(player: player, seconds: voice.seconds)
            } else {
                Spacer(minLength: 0)
            }
        }
        .padding(.trailing, 10)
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
            ToolIcon(symbol: isPlaying ? "pause.fill" : "play.fill", size: 18, solid: true)
        }
        .buttonStyle(.pill(.quiet, round: true))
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
    /// Not tabular: Onest sets its narrow 1 in a gap then.
    private static let role = WindowType.Role(face: .text, size: 13, lineHeight: 18, tracking: 0, tabular: false)

    let player: RecordingPlayer
    let seconds: TimeInterval
    /// Whole seconds: ten pictures of the same number are one.
    @State private var shown: Int?

    var body: some View {
        let time = shown.map(TimeInterval.init) ?? seconds
        // The widest that it gets, so that the line before it keeps its length while it counts.
        let widest = String(RecordingTime.clock(max(time, seconds)).map { $0.isNumber ? "0" : $0 })
        Text(verbatim: widest)
            .written(Self.role)
            .lineLimit(1)
            .fixedSize()
            .hidden()
            .overlay(alignment: .leading) {
                Text(RecordingTime.clock(time))
                    .written(Self.role, Bauspiel.Palette.secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .accessibilityLabel(RecordingTime.spoken(time))
            }
            .onReceive(player.$currentTime.combineLatest(player.$duration, player.$isPlaying)) { position, length, isPlaying in
                guard length > 0 else { return }
                let next = Int(VoicePlace.clock(position, of: length, isPlaying: isPlaying))
                if next != shown { shown = next }
            }
    }
}

/// The line of the sound. A click or a drag goes to that place in it.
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
            let width = space.size.width
            let wind = wind ?? VoiceWinds.shared.known(voice.id)
            let measure = LineMeasure(parts: wind?.count ?? LineMeasure.across, room: width)
            VoiceHandle(player: player, length: length, width: width)
                .background {
                    VoiceReeds(player: player, line: wind.map { measure.line(of: $0) })
                        .frame(width: width, height: LineMeasure.height)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .overlay(alignment: .leading) {
                    ZStack(alignment: .leading) {
                        ForEach(moments) { moment in
                            MomentPin(moment: moment, go: { player.play(from: moment.offsetSeconds) }, remove: { removeMoment(moment.id) })
                                .padding(.leading, MomentPin.lead(at: width * moment.normalizedPosition(totalDuration: length)))
                        }
                    }
                }
        }
        .frame(minWidth: 24, maxWidth: .infinity)
        .frame(height: WindowSize.pill)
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
    /// What answers a click. The pin itself is drawn far narrower.
    private static let width: CGFloat = 24

    /// Its middle stands at that place of the line. At the very start the dot stays in the line.
    static func lead(at place: CGFloat) -> CGFloat { max(7, place) - width / 2 }

    let moment: MomentFlag
    let go: () -> Void
    let remove: () -> Void
    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    var body: some View {
        let label = L10n.mac("Go to the bookmark at %@", moment.formattedTimestamp)
        Button(action: go) {
            VStack(spacing: 0) {
                Circle().frame(width: 6, height: 6).scaleEffect(isHovered ? 1.3 : 1)
                Rectangle().frame(width: 1.5)
            }
            .foregroundStyle(Bauspiel.Palette.ink)
            // A little taller than the tallest bar.
            .padding(.vertical, 7)
            .frame(width: Self.width, height: WindowSize.pill)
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
    @Environment(\.accessibilityReduceMotion) private var still

    func makeNSView(context: Context) -> VoiceReedsView { VoiceReedsView(player: player) }

    func updateNSView(_ view: VoiceReedsView, context: Context) {
        view.show(
            line,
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

    func show(_ line: ReedLine?, ink: CGColor, isMirrored: Bool, grows: Bool) {
        if self.line == nil, line != nil, grows { growsSince = CACurrentMediaTime() }
        self.line = line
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
        canvas.translateBy(x: isMirrored ? bounds.width : 0, y: (bounds.height - LineMeasure.height) / 2)
        canvas.scaleBy(x: isMirrored ? -1 : 1, y: 1)
        line.drawBars(
            in: canvas, ink: ink,
            played: VoicePlace.heard(place, of: length, isPlaying: isPlaying),
            grown: growsSince.map { min(1, (now - $0) / Self.growth) } ?? 1
        )
    }
}

extension ReedLine {
    /// A sound that is over, as every player draws one: upright bars around one middle, the louder the
    /// taller. They are quiet, and in ink as far as the sound was heard.
    func drawBars(in context: CGContext, ink: CGColor, played: Double?, grown: Double) {
        let thick = Double(LineMeasure.bar), middle = height / 2
        let heard = CGMutablePath(), rest = CGMutablePath()
        for (at, reed) in reeds.enumerated() {
            let turn = (Double(at) + 0.5) / Double(reeds.count)
            // It comes from its first bar to its last.
            let share = min(1, max(0, (grown * 1.25 - turn) * 5))
            guard share > 0 else { continue }
            // Silence is a dot, and the loudest are as tall as the sign for Play beside them.
            let half = max(0.05, (min(height, reed.length * 0.7) * share - thick) / 2)
            let path = turn <= played ?? 0 ? heard : rest
            path.move(to: CGPoint(x: reed.x, y: middle - half))
            path.addLine(to: CGPoint(x: reed.x, y: middle + half))
        }
        context.setLineWidth(thick)
        context.setLineCap(.round)
        for (path, share) in [(rest, 0.45), (heard, 1)] {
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

    private var known: [UUID: (voice: SaidVoice, wind: [UInt8])] = [:]
    private var order: [UUID] = []

    /// The line it had when it was last on the screen.
    func known(_ id: UUID) -> [UInt8]? {
        known[id]?.wind ?? LineShelf.shared.known(id, atLeast: LineMeasure.across)
    }

    /// `nil` only when the task that asks was cancelled. A sound that cannot be
    /// measured is a line of dots, on which its places can still be found.
    func wind(of voice: SaidVoice) async -> [UInt8]? {
        if let known = known[voice.id], known.voice == voice { return known.wind }
        var found: [UInt8]?
        if let peaks = voice.peaks {
            found = await Task.detached(priority: .userInitiated) { Self.wind(written: peaks) }.value
            if let found {
                if known.updateValue((voice, found), forKey: voice.id) == nil { order.append(voice.id) }
                if order.count > Self.most { known[order.removeFirst()] = nil }
            }
        }
        // The shelf keeps what it measures, and sees when a file has changed.
        if found == nil, let sound = voice.sound {
            found = await LineShelf.shared.wind(of: voice.id, in: sound, atLeast: LineMeasure.across)
        }
        return Task.isCancelled ? nil : found ?? [UInt8](repeating: 255, count: LineMeasure.across)
    }

    /// From the peaks that were written while it was recorded.
    private nonisolated static func wind(written peaks: URL) -> [UInt8]? {
        guard let peaks = try? PeakFile.read(url: peaks) else { return nil }
        let wind = PeakWind.wind(of: peaks.channels, parts: LineMeasure.across)
        // A recording of a few seconds has too few peaks for a line.
        return wind.count >= ReedLine.short * 2 ? wind : nil
    }
}
