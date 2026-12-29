import CoreText
import DictationCore
import SwiftUI

/// The two small pictures on Home, made of the strokes that Ramble draws everywhere:
/// three voices, of which only one stays, and a mouth that says something.
enum ReedPicture: Equatable {
    case voices
    /// With the words under it.
    case mouth
    case mouthAlone

    struct Stroke: Equatable {
        let from: CGPoint
        /// Where a reed bends. A stroke of the mouth is straight.
        var bend: CGPoint?
        let to: CGPoint
    }

    /// Strokes of one ink.
    struct Row: Equatable {
        var strokes: [Stroke] = []
        /// How dark they are, 0 to 1.
        let ink: Double
    }

    /// One picture. `on` goes from 0 to 1 when the switch does, and `time` begins when
    /// it starts to move. `life` is 1 then and 0 when it stands still, in a moment that
    /// shows what it is about.
    struct Moment: Equatable {
        var time = 0.0
        var on = 0.0
        var life = 0.0
    }

    static let width: CGFloat = 3
    /// Lip reading writes English, whatever language the window speaks.
    static let words = ["Running", "ten", "minutes", "late"]
    /// Nobody speaks in them, so they rest in a good moment: everybody is talking, and
    /// the mouth is half open.
    private static let rest = (voices: 38.9, mouth: 1.7)

    func rows(in size: CGSize, _ moment: Moment) -> [Row] {
        guard size.width > 60, size.height > 20 else { return [] }
        return self == .voices ? Self.voices(in: size, moment) : [Self.mouth(in: size, moment, hasWords: self == .mouth)]
    }

    // MARK: Three voices

    private static func voices(in size: CGSize, _ moment: Moment) -> [Row] {
        let gap: CGFloat = 8
        let count = Int((size.width - 48) / gap)
        let left = (size.width - CGFloat(count - 1) * gap) / 2
        // The person sits in the middle.
        return [(0.27, 3.0), (0.63, 0), (0.93, 6)].map { place, voice in
            let isOwn = voice == 0
            let on = moment.on
            let most = isOwn ? mix(0.2, 0.36, on) : 0.2 * mix(1, 0.06, on)
            var row = Row(ink: isOwn ? mix(0.75, 1, on) : mix(0.75, 0.22, on))
            for index in 0..<count {
                // A voice goes along the row as the wind does.
                let late = Double(index) * 0.045
                let still = loudness(rest.voices - late, voice)
                let loud = mix(still, loudness(rest.voices + moment.time - late, voice), moment.life)
                let tall = 3 + size.height * CGFloat(most * loud)
                let x = left + CGFloat(index) * gap, y = size.height * place
                row.strokes.append(Stroke(
                    from: CGPoint(x: x, y: y), bend: CGPoint(x: x, y: y - tall * 0.6),
                    to: CGPoint(x: x + tall * 0.35, y: y - tall)
                ))
            }
            return row
        }
    }

    /// Syllables, words and small pauses.
    static func loudness(_ time: Double, _ voice: Double) -> Double {
        let word = min(1, max(0, 0.25 + 0.5 * sin(time * 1.7 + voice * 2.1) + 0.5 * sin(time * 0.9 + voice)))
        return word * (0.35 + 0.65 * abs(sin(time * 7.3 + voice * 5)))
    }

    // MARK: A mouth

    private static func mouth(in size: CGSize, _ moment: Moment, hasWords: Bool) -> Row {
        let still = shape(at: rest.mouth), moving = shape(at: rest.mouth + moment.time)
        let open = mix(0.02, mix(still.open, moving.open, moment.life), moment.on)
        let round = mix(0.2, mix(still.round, moving.round, moment.life), moment.on)
        let half = min(size.width * 0.27, size.height * 0.62)
        let wide = half * CGFloat(mix(1, 0.8, round))
        // It makes room for its words.
        let gives = hasWords ? moment.on : 0
        let tall = half * CGFloat(mix(1, 0.84, gives))
        let middle = size.height * CGFloat(mix(0.5, 0.355, gives))
        let count = Int((wide * 2 / 7).rounded())
        var row = Row(ink: mix(0.75, 1, moment.on))
        for index in 1..<max(2, count) {
            let along = Double(index) / Double(count) * 2 - 1
            let lips = lips(at: along, open: open, round: round)
            let x = size.width / 2 + CGFloat(along) * wide
            func y(_ part: Double) -> CGFloat { middle + CGFloat(part) * tall }
            // Two lips that touch are still two.
            let between: CGFloat = 2.6
            row.strokes.append(Stroke(
                from: CGPoint(x: x, y: y(lips.top)), to: CGPoint(x: x, y: max(y(lips.top), y(lips.upper) - between))
            ))
            row.strokes.append(Stroke(
                from: CGPoint(x: x, y: min(y(lips.bottom), y(lips.lower) + between)), to: CGPoint(x: x, y: y(lips.bottom))
            ))
        }
        return row
    }

    private static func shape(at time: Double) -> (open: Double, round: Double) {
        let word = sin(time * 1.3 + 1)
        return (
            min(1, 0.1 + 0.62 * abs(sin(time * 3.1)) * (0.45 + 0.55 * word * word)),
            0.5 + 0.5 * sin(time * 1.9 + 0.6)
        )
    }

    /// The edges of both lips, `along` the mouth from -1 to 1, in heights of it from
    /// its middle. The upper lip has its bow.
    static func lips(
        at along: Double, open: Double, round: Double
    ) -> (top: Double, upper: Double, lower: Double, bottom: Double) {
        let side = abs(along)
        let rim = pow(max(0, 1 - pow(side, 1.9)), 0.85)
        let bow = 1 + 0.16 * exp(-pow((side - 0.24) / 0.15, 2)) - 0.2 * exp(-pow(along / 0.11, 2))
        let gap = open * pow(max(0, 1 - pow(side / 0.93, 2.2)), 0.8)
        let line = 0.02 * cos(along * 9) * rim * (1 - open)
        let upper = -0.42 * gap - line
        return (
            upper - rim * bow * mix(0.3, 0.25, round), upper, 0.58 * gap - line,
            0.58 * gap + pow(1 - side * side, 0.9) * mix(0.42, 0.36, round)
        )
    }

    /// The words come one after the other and stay for a moment.
    static func ink(ofWord index: Int, _ moment: Moment) -> Double {
        let turn = (moment.time * 1.8).truncatingRemainder(dividingBy: 6.4)
        let comes = min(1, max(0, (turn - Double(index) * 0.9 - 0.4) * 4)), goes = min(1, max(0, (6.3 - turn) * 3))
        return moment.on * mix(1, comes * goes, moment.life)
    }

    private static func mix(_ from: Double, _ to: Double, _ share: Double) -> Double { from + (to - from) * share }
}

/// When a picture moves: for a moment when it comes, when its switch is pressed and when
/// the pointer comes to it. Then it stands again, as everything in the window does.
struct PictureClock: Equatable {
    static let awake: TimeInterval = 3
    static let turn: TimeInterval = 0.45
    /// To come alive, which it does out of the picture that stood there, and to come to
    /// rest.
    static let start: TimeInterval = 0.25
    static let settle: TimeInterval = 0.8

    private(set) var isOn: Bool
    private var turned = Date.distantPast
    private var woke = Date.distantPast
    private(set) var until = Date.distantPast

    init(isOn: Bool) { self.isOn = isOn }

    func isAwake(at now: Date) -> Bool { now < until }

    mutating func wake(at now: Date) {
        if !isAwake(at: now) { woke = now }
        until = now.addingTimeInterval(Self.awake)
    }

    mutating func turn(_ isOn: Bool, at now: Date) {
        guard isOn != self.isOn else { return }
        self.isOn = isOn
        turned = now
        wake(at: now)
    }

    func moment(at now: Date) -> ReedPicture.Moment {
        let share = Self.eased(now.timeIntervalSince(turned) / Self.turn)
        let life = min(now.timeIntervalSince(woke) / Self.start, until.timeIntervalSince(now) / Self.settle)
        return ReedPicture.Moment(
            time: isAwake(at: now) ? now.timeIntervalSince(woke) : 0,
            on: isOn ? share : 1 - share,
            life: Self.eased(life)
        )
    }

    private static func eased(_ share: Double) -> Double {
        let share = min(1, max(0, share))
        return share * share * (3 - 2 * share)
    }
}

/// One moment of a picture as it is painted, off the main thread.
struct ReedPictureDrawing: ReedDrawing {
    let picture: ReedPicture
    let moment: ReedPicture.Moment
    /// Of the picture as it is drawn on Home.
    let size: CGSize
    /// Above 1 the same picture is seen from closer, with thicker strokes.
    var zoom: CGFloat = 1

    func draw(in context: CGContext, paint: ReedField.Paint) {
        context.saveGState()
        defer { context.restoreGState() }
        context.scaleBy(x: zoom, y: zoom)
        context.setLineWidth(ReedPicture.width)
        context.setLineCap(.round)
        for row in picture.rows(in: size, moment) {
            for stroke in row.strokes {
                context.move(to: stroke.from)
                if let bend = stroke.bend {
                    context.addQuadCurve(to: stroke.to, control: bend)
                } else {
                    context.addLine(to: stroke.to)
                }
            }
            context.setStrokeColor(paint.ink.faded(to: row.ink))
            context.strokePath()
        }
        if picture == .mouth, moment.on > 0 { write(in: context, paint: paint) }
    }

    private func write(in context: CGContext, paint: ReedField.Paint) {
        let font = LipWordsType.shared.font, gap: CGFloat = 5
        let words = ReedPicture.words.enumerated().map { index, word in
            let ink = paint.ink.faded(to: ReedPicture.ink(ofWord: index, moment))
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: word, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink,
            ]))
            return (line: line, width: CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
        }
        let whole = words.reduce(gap * CGFloat(words.count - 1)) { $0 + $1.width }
        context.saveGState()
        // Letters stand on their line, and the picture is drawn from its top.
        context.translateBy(x: (size.width - whole) / 2, y: size.height - LipWordsType.rise)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        var x: CGFloat = 0
        for word in words {
            context.textPosition = CGPoint(x: x, y: 0)
            CTLineDraw(word.line, context)
            x += word.width + gap
        }
        context.restoreGState()
    }
}

/// The type of the words, made once: it is asked for thirty times a second.
private final class LipWordsType: @unchecked Sendable {
    static let shared = LipWordsType()
    /// From the foot of the picture to their line.
    static let rise: CGFloat = 5
    let font = OnestCascade.ctFont(Bauspiel.Typography.labelFace, size: WindowType.textStrong.size)
}

extension CGColor {
    func faded(to share: Double) -> CGColor { copy(alpha: alpha * CGFloat(share)) ?? self }
}

/// A picture on its card. It says nothing to a screen reader: the switch does. It is
/// painted on a layer of its own, beside the main thread, as every field of reeds is: in
/// SwiftUI's canvas each of its pictures went through the whole page.
struct ReedPictureView: View {
    let picture: ReedPicture
    let isOn: Bool
    let isHovered: Bool
    let zoom: CGFloat
    @State private var clock: PictureClock
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.layoutDirection) private var direction

    init(_ picture: ReedPicture, isOn: Bool, isHovered: Bool, zoom: CGFloat = 1) {
        self.picture = picture
        self.zoom = zoom
        self.isOn = isOn
        self.isHovered = isHovered
        _clock = State(initialValue: PictureClock(isOn: isOn))
    }

    var body: some View {
        FieldSurface(ink: Bauspiel.Palette.ink) { [clock, still] in
            !still && clock.isAwake(at: .now) ? 30 : 0
        } picture: { [picture, isOn, clock, still, zoom] width, height, _ in
            ReedPictureDrawing(
                picture: picture,
                moment: still ? ReedPicture.Moment(on: isOn ? 1 : 0) : clock.moment(at: .now),
                size: CGSize(width: width / zoom, height: height / zoom), zoom: zoom
            )
        }
        // The words of the lips are English, and written from the left.
        .environment(\.layoutDirection, picture == .voices ? direction : .leftToRight)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
        .onAppear { clock.wake(at: .now) }
        .onChange(of: isOn) { _, isOn in clock.turn(isOn, at: .now) }
        .onChange(of: isHovered) { _, isHovered in if isHovered { clock.wake(at: .now) } }
    }
}
