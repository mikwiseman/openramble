import CoreGraphics
import DictationCore
import Foundation
import RambleCore
import SwiftUI

// The field of Ramble with the noisy guests standing between its far and near
// reeds, and the twelve small reeds at the top of the page. Numbers follow
// `apps/desktop/ui/window/stage.js` and `game.js`.

/// Fills the foot of the page. A `gust` is wind that nobody spoke: it carries
/// words away on the walk around Ramble.
struct GameField: View {
    private let guests: [FfiGuest]
    private let playing: [FfiGuest]
    private let peeks: [FfiGuest: Double]
    private let isLive: Bool
    private let wind: @MainActor () -> Double
    private let loud: @MainActor (FfiGuest) -> Double
    private let gust: @MainActor () -> Double

    @State private var stage = GameStage()
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.self) private var environment

    init(
        guests: [FfiGuest], playing: [FfiGuest], peeks: [FfiGuest: Double],
        isLive: Bool, wind: @escaping @MainActor () -> Double, loud: @escaping @MainActor (FfiGuest) -> Double,
        gust: @escaping @MainActor () -> Double = { 0 }
    ) {
        self.guests = guests
        self.playing = playing
        self.peeks = peeks
        self.isLive = isLive
        self.wind = wind
        self.loud = loud
        self.gust = gust
    }

    var body: some View {
        let sheet = Bauspiel.Palette.sheet.resolve(in: environment).cgColor
        let isActive = activeState != .inactive
        GeometryReader { place in
            FieldSurface(
                ink: Bauspiel.Palette.ink, sky: ReedField.sky, sun: Bauspiel.Palette.live
            ) { [stage, still, isActive, guests, playing, peeks, isLive, wind, loud, gust, sheet] in
                stage.configure(
                    guests: guests, playing: playing, peeks: peeks,
                    isLive: isLive, isActive: isActive, wind: wind, loud: loud, gust: gust, sheet: sheet
                )
                return stage.picturesPerSecond(still: still)
            } picture: { [stage, still, isActive, guests, playing, peeks, isLive, wind, loud, gust, sheet] width, height, time in
                stage.configure(
                    guests: guests, playing: playing, peeks: peeks,
                    isLive: isLive, isActive: isActive, wind: wind, loud: loud, gust: gust, sheet: sheet
                )
                return stage.snapshot(width: width, height: height, at: time, still: still)
            }
            // The glow of a loud voice reaches over the field.
            .frame(height: place.size.height * (1 + ReedField.sky))
            .frame(height: place.size.height, alignment: .bottom)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Holds the field and guest animations between frames so reading wind and
/// loudness never rebuilds the page around the field.
@MainActor
final class GameStage {
    static let seed: UInt32 = 11
    /// A stage as wide as this holds everybody in full size.
    static let fullWidth = 900.0
    /// Seconds in which a guest comes up out of the reeds, or goes down.
    static let comingDuration = 0.7

    enum SunState: Equatable {
        case none, up
    }

    struct GuestState: Equatable {
        var here = 0.0
        var wanted = false
        var isPlaying = false
        var peeks = 1.0
        var isAsleep = false
        var loud = 0.0
    }

    private(set) var field: ReedField?
    private(set) var sun = SunState.none
    private(set) var guests: [FfiGuest: GuestState] = Dictionary(
        uniqueKeysWithValues: GameFolk.drawOrder.map { ($0, GuestState()) }
    )

    private var hasConfigured = false
    private var isLive = false
    private var isActive = true
    private var wind: @MainActor () -> Double = { 0 }
    private var loud: @MainActor (FfiGuest) -> Double = { _ in 0 }
    private var gust: @MainActor () -> Double = { 0 }
    private var sheet: CGColor = CGColor(gray: 1, alpha: 1)
    private var last: TimeInterval?

    static func ease(_ part: Double) -> Double {
        let rest = 1 - part
        return 1 - rest * rest * rest
    }

    /// Comes a little too far up, and settles.
    static func pop(_ part: Double) -> Double {
        let delta = part - 1
        return 1 + 2.2 * delta * delta * delta + 1.2 * delta * delta
    }

    func configure(
        guests wanted: [FfiGuest], playing: [FfiGuest], peeks: [FfiGuest: Double],
        isLive: Bool, isActive: Bool = true,
        wind: @escaping @MainActor () -> Double, loud: @escaping @MainActor (FfiGuest) -> Double,
        gust: @escaping @MainActor () -> Double = { 0 },
        sheet: CGColor
    ) {
        self.wind = wind
        self.loud = loud
        self.gust = gust
        self.sheet = sheet

        // Coming back from an unfocused rest must not jump ahead by the elapsed pause.
        if isActive != self.isActive {
            self.isActive = isActive
            if isActive { last = nil }
        }

        if !hasConfigured {
            hasConfigured = true
            self.isLive = isLive
            sun = isLive ? .up : .none
            if isLive { field?.setSun(down: 1) }
        } else if isLive != self.isLive {
            self.isLive = isLive
            if isLive {
                // Start below the reeds so the sun rises smoothly when the microphone opens.
                if sun == .none { field?.setSun(down: 1) }
                sun = .up
            } else {
                // The red sun is the recording light: it goes out the moment the microphone closes.
                sun = .none
            }
        }

        for guest in GameFolk.drawOrder {
            var state = guests[guest] ?? GuestState()
            state.wanted = wanted.contains(guest)
            state.isPlaying = playing.contains(guest)
            state.peeks = peeks[guest] ?? 1.0
            // Peeking guests (such as the goose on the front page) stay awake.
            state.isAsleep = state.wanted && !state.isPlaying && peeks[guest] == nil
            guests[guest] = state
        }
    }

    private var rests: Bool { !isActive && !isLive }

    func picturesPerSecond(still: Bool) -> Int {
        if rests { return 0 }
        if still {
            guard field != nil else { return 60 }
            if isLive { return 20 }
            let settled = guests.values.allSatisfy { $0.here == ($0.wanted ? 1 : 0) }
            return settled ? 0 : 60
        }
        guard let field else { return 60 }
        let moving = guests.values.contains {
            ($0.wanted ? 1.0 : 0.0) != $0.here || ($0.here > 0 && $0.isPlaying)
        }
        let calm = field.grown == 1 && field.down == 0 && field.lying == 0 && field.level < 0.01
            && field.reeds.allSatisfy { abs($0.speed) < 0.15 }
        return isLive || moving || !calm || gust() > 0 ? 60 : 20
    }

    func snapshot(width: Double, height: Double, at time: TimeInterval, still: Bool) -> StageSnapshot? {
        // An unfocused, silent window gets just one frame. Finish the entrance on that
        // frame or the goose and reeds stay invisible until the window gains focus.
        let still = still || rests
        guard width > 0, height > 0 else { return nil }
        if field?.width != width || field?.height != height {
            field = field?.replanted(width: width, height: height, seed: Self.seed)
                ?? .planted(width: width, height: height, size: .stage, seed: Self.seed)
        }
        guard var current = field else { return nil }

        let seconds = min(0.1, max(0, last.map { time - $0 } ?? 0))
        last = time

        let sizeScale = min(1.0, max(0.56, width / Self.fullWidth))
        var drawn: [StageSnapshot.DrawnGuest] = []
        var trodden: [(centerX: Double, width: Double, here: Double, peeks: Double)] = []

        for guest in GameFolk.drawOrder {
            var one = guests[guest] ?? GuestState()
            if still {
                one.here = one.wanted ? 1 : 0
            } else {
                let delta = (one.wanted ? seconds : -seconds) / Self.comingDuration
                one.here = min(1, max(0, one.here + delta))
            }

            if one.here > 0 {
                if still {
                    // Under Reduce Motion guests appear without moving, regardless of loudness.
                    one.loud = 0
                } else {
                    let target = one.isPlaying ? min(1, max(0, loud(guest))) : 0
                    one.loud += (target - one.loud) * (target > one.loud ? 0.6 : 0.22)
                }
                let spec = GameFolk.spec(for: guest)
                let guestHeight = min(spec.high * height, spec.high * 420)
                    * (spec.at == 0.5 ? max(0.8, sizeScale) : sizeScale)
                let guestWidth = guestHeight * Double(spec.box.width) / Double(spec.box.height)
                let up = still ? one.here : (one.wanted ? Self.pop(one.here) : Self.ease(one.here))
                let shiftY = (1 - up * one.peeks) * guestHeight * 1.06
                let centerX = spec.at * width
                let rect = CGRect(
                    x: centerX - guestWidth / 2,
                    y: height - guestHeight + shiftY,
                    width: guestWidth,
                    height: guestHeight
                )
                drawn.append(StageSnapshot.DrawnGuest(
                    guest: guest,
                    rect: rect,
                    loud: still ? 0 : one.loud,
                    time: still ? 0 : time,
                    isAsleep: one.isAsleep
                ))
                trodden.append((centerX: centerX, width: guestWidth, here: one.here, peeks: one.peeks))
                if !still, one.loud > 0.12 {
                    let at = centerX + Double.random(in: -0.5...0.5) * guestWidth
                    let speed = Double.random(in: -0.5...0.5) * width * 1.4 * one.loud
                    current.brush(at: at, speed: speed)
                }
            } else {
                one.loud = 0
            }
            guests[guest] = one
        }

        // Guests stand on trodden reeds, or the field would hide them.
        current.tread { reed in
            var tall = 1.0
            for one in trodden {
                let away = (reed.x - one.centerX) / max(1, one.width * 0.56)
                let a2 = away * away
                let cut = (reed.depth == 2 ? 0.76 : 0.6) * Self.ease(one.here) * one.peeks * exp(-(a2 * a2 * a2))
                tall = min(tall, 1 - cut)
            }
            return tall
        }

        sun = isLive ? .up : .none
        if still {
            current.stand(level: isLive ? min(1, max(0, wind())) : 0, phase: .listening)
        } else {
            // Nobody has to speak for a gust, so no sun comes up with it. While
            // the microphone is open only the voice moves the field.
            let level = isLive ? min(1, max(0, wind())) : max(ReedField.breeze(at: current.time), min(1, gust()))
            current.step(seconds, level: level, phase: .listening)
        }
        // Keep the sun hidden when the microphone is closed; `showsSun` gates painting on `isLive`.
        field = current
        return StageSnapshot(field: current, guests: drawn, showsSun: isLive, sheet: sheet)
    }
}

/// One frame of the game's stage: far reeds (with sun if live), guests, near reeds.
struct StageSnapshot: ReedDrawing {
    struct DrawnGuest: Equatable {
        let guest: FfiGuest
        let rect: CGRect
        let loud: Double
        let time: Double
        let isAsleep: Bool
    }

    let field: ReedField
    let guests: [DrawnGuest]
    let showsSun: Bool
    let sheet: CGColor

    func draw(in context: CGContext, paint: ReedField.Paint) {
        var farPaint = paint
        if !showsSun {
            farPaint.sun = nil
            farPaint.sunHigh = nil
        }
        field.draw(in: context, paint: farPaint, layer: .far)

        if !guests.isEmpty {
            context.saveGState()
            // Clip guests at the ground while keeping room above for the pop overshoot.
            context.clip(to: CGRect(
                x: 0, y: -field.height * ReedField.sky,
                width: field.width, height: field.height * (1 + ReedField.sky)
            ))
            for one in guests {
                GameFolk.drawGuest(
                    one.guest,
                    pose: .live(loud: one.loud, time: one.time),
                    isAsleep: one.isAsleep,
                    in: context, rect: one.rect,
                    ink: paint.ink, page: sheet
                )
            }
            context.restoreGState()
        }

        var nearPaint = paint
        nearPaint.sun = nil
        nearPaint.sunHigh = nil
        // Far reeds and guests lie beneath this layer, so mist must fade only the near reeds.
        nearPaint.isAlone = false
        field.draw(in: context, paint: nearPaint, layer: .near)
    }
}

// MARK: - Twelve small reeds at the top

/// Twelve small reeds at the top: what came through stands by height, what was
/// lost lies down, and what is still to come waits as a short upright mark.
struct StoryReeds: View {
    private let lines: [FfiGameLine]
    private let of: Int
    @Environment(\.layoutDirection) private var direction
    @Environment(\.self) private var environment

    init(lines: [FfiGameLine], of: Int) {
        self.lines = lines
        self.of = of
    }

    var body: some View {
        let count = max(1, of > 0 ? of : 12)
        // One unit of padding around the 0...(count * 11) x 0...26 box keeps round caps unclipped.
        let width = CGFloat(count * 11 + 2)
        let ink = Bauspiel.Palette.ink.resolve(in: environment).cgColor
        let secondary = Bauspiel.Palette.secondary.resolve(in: environment).cgColor
        let edge = Bauspiel.Palette.edge.resolve(in: environment).cgColor
        let isRTL = direction == .rightToLeft
        let shownLines = lines
        Canvas { context, size in
            context.withCGContext { cg in
                if isRTL {
                    cg.translateBy(x: size.width, y: 0)
                    cg.scaleBy(x: -1, y: 1)
                }
                Self.draw(
                    lines: shownLines, of: count, in: cg,
                    rect: CGRect(origin: .zero, size: size),
                    ink: ink, secondary: secondary, edge: edge
                )
            }
        }
        .frame(width: width, height: 28)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    nonisolated static func draw(
        lines: [FfiGameLine], of: Int, in context: CGContext, rect: CGRect,
        ink: CGColor, secondary: CGColor, edge: CGColor
    ) {
        let count = max(1, of > 0 ? of : 12)
        let viewBox = CGRect(x: -1, y: -1, width: Double(count * 11) + 2, height: 28)
        guard rect.width > 0, rect.height > 0 else { return }
        let scale = min(rect.width / viewBox.width, rect.height / viewBox.height)
        let dx = rect.midX - viewBox.midX * scale
        let dy = rect.midY - viewBox.midY * scale

        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: dx, y: dy)
        context.scaleBy(x: scale, y: scale)
        context.setLineWidth(2.4)
        context.setLineCap(.round)
        context.setLineJoin(.round)

        for at in 0..<count {
            let x = 4.0 + Double(at) * 11.0
            let path = CGMutablePath()
            let color: CGColor
            if at < lines.count {
                let one = lines[at]
                let height = min(1, max(0, one.height))
                let tall = 8 + height * 16
                switch one.verdict {
                case .lost:
                    path.move(to: CGPoint(x: x - 3, y: 24.5))
                    path.addLine(to: CGPoint(x: x + 5, y: 24.5))
                    color = edge
                case .through:
                    path.move(to: CGPoint(x: x, y: 25))
                    path.addQuadCurve(
                        to: CGPoint(x: x + 4.5, y: 25 - tall),
                        control: CGPoint(x: x, y: 25 - tall * 0.6)
                    )
                    color = ink
                }
            } else {
                path.move(to: CGPoint(x: x, y: 25))
                path.addLine(to: CGPoint(x: x, y: 21))
                color = at == lines.count ? secondary : edge
            }
            context.setStrokeColor(color)
            context.addPath(path)
            context.strokePath()
        }
    }
}
