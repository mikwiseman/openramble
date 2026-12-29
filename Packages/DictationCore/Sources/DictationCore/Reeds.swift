import CoreGraphics
import Foundation

/// The recording animation: a field of reeds, a red sun, and your voice as the
/// wind. One drawing for every size, from the full stage to the small capsule.
///
/// The Swift side of `apps/desktop/ui/reeds.js`, which is the source of truth;
/// `design/motion/golden.json` holds both to the same numbers. A field is plain
/// numbers: `step` moves it by a time and a loudness, `draw` paints it, and
/// neither keeps a clock of its own.
public struct ReedField: Sendable {
    public enum Size: String, Sendable { case stage, capsule, days }
    public enum Phase: String, Sendable { case listening, paused, writing, resting }

    /// Which rows of reeds to paint: all of them, or only the far or near ones
    /// when something stands inside the field.
    public enum Layer: Sendable {
        case all, far, near

        func holds(_ depth: Int) -> Bool {
            switch self {
            case .all: true
            case .far: depth < 2
            case .near: depth >= 2
            }
        }
    }

    /// Where a reed lies down as a word: its left end, its line and its length.
    public struct Place: Equatable, Sendable {
        public var x, y, length: Double
    }

    public struct Reed: Sendable {
        public let x, across: Double
        public let depth: Int
        public let length, width: Double
        /// Shortens a reed where somebody stands on it, 0 to 1.
        var scale = 1.0
        public let ear: Bool
        public let stiff, own: Double
        /// How far a day bends when nothing moves it.
        var rest = 0.0
        public var lean = 0.0
        public var speed = 0.0
        /// When it lies down: 0 with the first words, 1 with the last.
        public var turn = 0.0
        public var place = Place(x: 0, y: 0, length: 0)
    }

    struct Row: Sendable {
        var gap = 0.0, height = 0.0, width = 0.0
        let ink, stiff: Double
        var ears = 0.0
    }

    enum Motion {
        /// The springs always move in steps of this size.
        static let tick = 1.0 / 120
        /// Seconds a gust needs to cross the field.
        static let wind = 0.62
        /// The furthest a reed bends, in radians.
        static let lean = 0.95
        /// Seconds for the field to grow.
        static let rise = 0.42
        /// Seconds for the statistics to grow.
        static let days = 1.1
        /// Seconds for the reeds to lie down as lines of text.
        static let settle = 0.8
        /// Seconds for the sun to go down when paused.
        static let sink = 0.5
    }

    /// How long a page waits for its reeds to lie down.
    public static let settling = Motion.settle

    public let width, height: Double
    public let size: Size
    public internal(set) var reeds: [Reed]
    let rows: [Row]
    public private(set) var time = 0.0
    private var left = 0.0
    /// 0 bare ground, 1 the full field.
    public private(set) var grown = 0.0
    /// 0 the sun is up, 1 it has set (paused).
    public private(set) var down = 0.0
    /// 0 standing, 1 lying as lines of text.
    public private(set) var lying = 0.0
    /// How loud the place is when nobody speaks close by.
    public private(set) var room = 0.0
    public private(set) var level = 0.0
    /// The loudness of the last second, newest first.
    private var heard = [Float](repeating: 0, count: 128)

    /// How dark the lines of writing are. Beside a word or a page of text they
    /// are quiet. Where the reeds are all there is, they have to be seen.
    public var written = 0.1

    /// In the statistics, the day that is read out: it stands in full ink.
    public var chosen: Int?

    /// Nothing is above the ground, so nothing has to be drawn.
    public var isBare: Bool { grown == 0 }

    private init(width: Double, height: Double, size: Size, reeds: [Reed]) {
        self.width = width
        self.height = height
        self.size = size
        self.reeds = reeds
        rows = Self.rows(size)
    }

    /// Three rows of reeds on the stage, one in the capsule. Far reeds are fine
    /// and pale.
    private static func rows(_ size: Size) -> [Row] {
        switch size {
        case .stage: [
            Row(gap: 5.5, height: 0.52, width: 0.9, ink: 0.2, stiff: 74),
            Row(gap: 7.5, height: 0.66, width: 1.4, ink: 0.42, stiff: 56, ears: 0.1),
            Row(gap: 13, height: 0.8, width: 2.3, ink: 0.9, stiff: 42, ears: 0.22),
        ]
        case .capsule: [Row(gap: 5, height: 0.8, width: 2, ink: 0.92, stiff: 90)]
        case .days: [Row(ink: 0.95, stiff: 60)]
        }
    }
}

// MARK: - Planting

extension ReedField {
    /// A repeatable random number in 0..<1: the same field grows on every
    /// platform.
    struct Chance {
        private var state: UInt32
        init(seed: UInt32) { state = seed }

        mutating func next() -> Double {
            state &+= 0x6d2b_79f5
            var mixed = (state ^ (state >> 15)) &* (1 | state)
            mixed = (mixed &+ ((mixed ^ (mixed >> 7)) &* (61 | mixed))) ^ mixed
            return Double(mixed ^ (mixed >> 14)) / 4_294_967_296
        }
    }

    /// A field before anything has grown.
    public static func planted(width: Double, height: Double, size: Size = .stage, seed: UInt32 = 7) -> ReedField {
        var chance = Chance(seed: seed)
        let stage = size == .stage
        let swell = [chance.next() * 6.28, chance.next() * 6.28, chance.next() * 6.28]
        var reeds: [Reed] = []
        for (depth, row) in rows(size).enumerated() {
            let edge = stage ? row.gap * 3 : -row.gap / 2
            var x = -edge
            while x <= width + edge {
                let at = x + (stage ? (chance.next() - 0.5) * row.gap * 0.9 : 0)
                let across = at / width
                // Slow swells in the heights give the field a skyline of its own.
                let slow = 0.11 * sin(across * 5.1 + swell[depth])
                let quick = 0.07 * sin(across * 13.7 + swell[(depth + 1) % 3])
                let skyline = 0.8 + slow + quick
                // The order of the random numbers is part of the drawing.
                let length = height * row.height * skyline * (0.72 + 0.4 * chance.next())
                let thick = row.width * (0.8 + 0.4 * chance.next())
                let ear = chance.next() < row.ears
                let stiff = row.stiff * (0.85 + 0.3 * chance.next())
                reeds.append(Reed(
                    x: at, across: across, depth: depth, length: length, width: thick,
                    ear: ear, stiff: stiff, own: chance.next() * 6.28
                ))
                x += row.gap
            }
        }
        // Read from the left: the first reeds to lie down are the first words.
        let order = reeds.indices.sorted { (reeds[$0].x, $0) < (reeds[$1].x, $1) }
        let places = writing(reeds.count, width: width, height: height, size: size, chance: &chance)
        for (turn, index) in order.enumerated() where turn < places.count {
            reeds[index].place = places[turn]
            reeds[index].turn = Double(turn) / Double(reeds.count)
        }
        return ReedField(width: width, height: height, size: size, reeds: reeds)
    }

    /// The statistics: one reed for each day, as tall as the words spoken that
    /// day. A day without words is only a short stub, and the best day carries
    /// an ear. No sound moves this field, only a hand (`brush`).
    ///
    /// With `winds`, a day also bends: the longer the person spoke in one
    /// breath, the deeper, as in the picture of a year (`YearDay.winds`). The
    /// last ones reach no further than `beyond` over the end of the field.
    ///
    /// With `best`, the days are measured against that many words instead of
    /// their own best day, and one without words has not even a stub: so a part
    /// of the words can lie over all of them.
    public static func planted(
        days words: [Int], winds: [Double] = [], best other: Int? = nil, width: Double, height: Double, beyond: Double = 0,
        seed: UInt32 = 7
    ) -> ReedField {
        var chance = Chance(seed: seed)
        let best = max(1, other ?? words.max() ?? 0)
        let stub = other == nil ? 5.0 : 0
        let gap = width / Double(max(1, words.count))
        let reeds = words.enumerated().map { day, count in
            let tall = height * (0.1 + 0.78 * (Double(count) / Double(best)).squareRoot())
            let stiff = 60 * (0.85 + 0.3 * chance.next())
            var reed = Reed(
                x: (Double(day) + 0.5) * gap, across: (Double(day) + 0.5) / Double(words.count), depth: 0,
                length: count > 0 ? tall : stub,
                width: min(4, max(1.2, gap * 0.3)) * (count > 0 ? 1 : 0.7),
                ear: count == best, stiff: stiff, own: chance.next() * 6.28
            )
            reed.rest = sin(reed.own) * 0.06
            if winds.indices.contains(day), count > 0 {
                let end = clamped((width + beyond - reed.x) / tall)
                reed.rest = min(0.1 + 0.6 * winds[day] + reed.rest, asin(end))
            }
            return reed
        }
        var field = ReedField(width: width, height: height, size: .days, reeds: reeds)
        field.chosen = reeds.indices.last
        return field
    }

    /// The same moment on a field of another size: a window that is resized
    /// keeps what it had, not a new spring.
    public func replanted(width: Double, height: Double, seed: UInt32 = 7) -> ReedField {
        var field = Self.planted(width: width, height: height, size: size, seed: seed)
        field.time = time
        field.grown = grown
        field.down = down
        field.lying = lying
        field.room = room
        field.level = level
        field.heard = heard
        field.written = written
        // Every reed goes on as the one that stood where it stands now.
        let before = reeds.sorted { $0.across < $1.across }
        guard !before.isEmpty else { return field }
        var near = 0
        for index in field.reeds.indices.sorted(by: { field.reeds[$0].across < field.reeds[$1].across }) {
            let across = field.reeds[index].across
            while near + 1 < before.count, abs(before[near + 1].across - across) <= abs(before[near].across - across) { near += 1 }
            field.reeds[index].lean = before[near].lean
            field.reeds[index].speed = before[near].speed
        }
        return field
    }

    /// The lines of writing the reeds lie down as, each word as wide as a word
    /// is.
    private static func writing(
        _ count: Int, width: Double, height: Double, size: Size, chance: inout Chance
    ) -> [Place] {
        let stage = size == .stage
        let lines = stage ? 5 : 1
        // Lines longer than this are hard to read, so a wide window keeps margins.
        let inset = stage ? max(width * 0.07, (width - 712) / 2) : width * 0.05
        let room = width - inset * 2
        let space: Double = stage ? 7 : 4
        var words: [Place] = []
        for line in 0..<lines {
            let full = room * (line == lines - 1 && lines > 1 ? 0.46 : 0.86 + 0.14 * chance.next())
            var x = 0.0
            while x < full {
                let long = min(full - x, room * (0.06 + 0.15 * chance.next()))
                if long > 6 {
                    words.append(Place(x: inset + x, y: height * (stage ? 0.32 + Double(line) * 0.075 : 0.5), length: long))
                }
                x += long + space
            }
        }
        guard !words.isEmpty else { return [] }
        return (0..<count).map { words[Int(Double($0) / Double(count) * Double(words.count))] }
    }
}

// MARK: - Moving

extension ReedField {
    /// Moves the field on by `seconds`. `level` is the loudness, 0 to 1.
    public mutating func step(_ seconds: Double, level: Double, phase: Phase = .listening) {
        left = min(left + seconds, 0.1)
        while left >= Motion.tick {
            left -= Motion.tick
            tick(level: phase == .listening ? clamped(level) : 0, phase: phase)
        }
    }

    /// Reduce Motion: the reeds stand still, the days where they rest, and only
    /// the sun says how loud it is. Growing and lying down are a change without a movement.
    public mutating func stand(level: Double, phase: Phase) {
        // Asked for with every loudness: once all is where the phase wants it,
        // there is nothing to move.
        if !hasTurned(to: phase) { for _ in 0..<12 { step(0.1, level: 0, phase: phase) } }
        for index in reeds.indices { (reeds[index].lean, reeds[index].speed) = (reeds[index].rest, 0) }
        self.level = phase == .listening ? clamped(level) : 0
    }

    /// All that a phase changes has changed.
    private func hasTurned(to phase: Phase) -> Bool {
        if phase == .resting { return grown == 0 }
        return grown == 1 && down == (phase == .listening ? 0 : 1) && lying == (phase == .writing ? 1 : 0)
    }

    /// The wind on a field that hears nothing: a light gust every eight seconds.
    public static func breeze(at time: Double) -> Double { 0.34 * pow(max(0, sin(time * 0.8 - 0.6)), 6) }

    /// A hand moves through the reeds at `x`, `speed` points a second: the reeds
    /// there give way.
    public mutating func brush(at x: Double, speed: Double) {
        let push = min(3, max(-3, speed / width)) * 2.2
        for index in reeds.indices {
            let near = (reeds[index].x - x) / (width * 0.035)
            reeds[index].speed = min(9, max(-9, reeds[index].speed + push * exp(-near * near)))
        }
    }

    /// Shortens reeds where somebody stands in the field, by a factor in 0...1.
    public mutating func tread(_ scale: (Reed) -> Double) {
        for index in reeds.indices { reeds[index].scale = clamped(scale(reeds[index])) }
    }

    /// Moves the sun directly to `down` (0 up, 1 set), for a field that begins
    /// without a sun and later opens the microphone.
    public mutating func setSun(down value: Double) { down = clamped(value) }

    /// The days have grown and no reed moves: nothing more has to be drawn.
    public var isStill: Bool { grown == 1 && reeds.allSatisfy { abs($0.speed) < 0.002 } }

    private mutating func tick(level loud: Double, phase: Phase) {
        let dt = Motion.tick
        time += dt
        grown = toward(grown, phase == .resting ? 0 : 1, dt / (size == .days ? Motion.days : Motion.rise))
        // At rest everything fades where it is: the sun does not come up to leave.
        if phase != .resting {
            down = toward(down, phase == .listening ? 0 : 1, dt / Motion.sink)
            lying = toward(lying, phase == .writing ? 1 : 0, dt / Motion.settle)
        }
        // Noise that never stops is not wind: only what rises above the room
        // moves the reeds.
        room += (loud - room) * (loud > room ? 0.0014 : 0.02)
        let wind = clamped((loud - room) / (1 - room))
        // A gust comes at once and leaves slowly.
        level += (wind - level) * (wind > level ? 0.22 : 0.05)
        heard.removeLast()
        heard.insert(Float(level), at: 0)

        let calm = 1 - down
        for index in reeds.indices {
            let reed = reeds[index]
            let gust = loudness(ago: reed.across * Motion.wind + Double(2 - reed.depth) * 0.03)
            let breath = sin(time * 1.15 + reed.across * 7 + Double(reed.depth)) * 0.045
                + sin(time * 2.3 + reed.own) * 0.012
            let flutter = sin(time * 11 + reed.own) * 0.1 * gust
            let goal = size == .days
                ? reed.rest
                : (tanh(gust * 1.35) * Motion.lean + flutter) * calm + breath * (0.35 + 0.65 * calm)
            // A light spring: it leans, swings back past straight, and settles.
            reeds[index].speed += ((goal - reed.lean) * reed.stiff - reed.speed * 7.2) * dt
            reeds[index].lean += reeds[index].speed * dt
        }
    }

    /// How loud it was `ago` seconds ago, between the two nearest samples.
    private func loudness(ago: Double) -> Double {
        let at = min(Double(heard.count - 2), max(0, ago / Motion.tick))
        let whole = Int(at)
        return mix(Double(heard[whole]), Double(heard[whole + 1]), at - Double(whole))
    }
}

// MARK: - Drawing

extension ReedField {
    /// The reeds' colour, and the sun's: its lower edge and its bright top. A
    /// field that no microphone hears has no sun.
    public struct Paint {
        public var ink: CGColor
        public var sun, sunHigh: CGColor?
        /// The field is alone on its sheet, with nothing painted under it.
        public var isAlone = false
        public init(ink: CGColor, sun: CGColor? = nil, sunHigh: CGColor? = nil) {
            self.ink = ink
            self.sun = sun
            self.sunHigh = sunHigh
        }
    }

    /// Paints the field into a context whose origin is the top left corner. For
    /// a field that moves `ReedPainter` is much faster.
    public func draw(in context: CGContext, paint: Paint) {
        draw(in: context, paint: paint, layer: .all)
    }

    /// Paints only the given rows of reeds. The near layer never paints the sun.
    public func draw(in context: CGContext, paint: Paint, layer: Layer) {
        let stage = size == .stage
        // The mist takes away from what is drawn, so where something else lies
        // under the field it needs a layer of its own, as large as the page.
        let misty = stage && lying < 1
        let isLayered = misty && !paint.isAlone
        if isLayered { context.beginTransparencyLayer(auxiliaryInfo: nil) }
        if stage, layer != .near, let sun = paint.sun, let sunHigh = paint.sunHigh {
            drawSun(in: context, sun: sun, sunHigh: sunHigh)
        }
        // Neighbours of one shade are filled together. Core Graphics goes over
        // the whole box around a shape, however little of it is filled: a shape
        // with reeds from one end of the page to the other costs a page.
        var tufts: [Tuft: CGMutablePath] = [:]
        var depth = -1
        func fill() {
            var shade = 0
            for (tuft, path) in tufts.sorted(by: { $0.key < $1.key }) {
                if tuft.shade != shade {
                    shade = tuft.shade
                    context.setFillColor(paint.ink.copy(alpha: Double(shade) / Self.shades) ?? paint.ink)
                }
                context.addPath(path)
                context.fillPath()
            }
            tufts = [:]
        }
        for (index, reed) in reeds.enumerated() where layer.holds(reed.depth) {
            if reed.depth != depth { fill(); depth = reed.depth }
            add(reed, isChosen: index == chosen, to: &tufts)
        }
        fill()
        if misty { drawMist(in: context) }
        if isLayered { context.endTransparencyLayer() }
    }

    /// Reeds of one row that are filled together.
    private struct Tuft: Hashable, Comparable {
        /// Points along the ground.
        static let width = 40.0
        let shade, place: Int
        static func < (one: Tuft, two: Tuft) -> Bool { (one.shade, one.place) < (two.shade, two.place) }
    }

    static let shades = 40.0

    /// How one reed stands at this moment.
    struct Pose {
        let foot, belly, tip: CGPoint
        let thick, taper: Double
        /// Of `shades` steps between nothing and full ink.
        let shade: Int
        /// The seed head, a slim drop that ends at the tip: its middle, half its
        /// length and half its width.
        let ear: (middle: CGPoint, angle: Double, long: Double, half: Double)?
    }

    /// `nil` for a reed that cannot be seen.
    func pose(_ reed: Reed, isChosen: Bool) -> Pose? {
        let stage = size == .stage, days = size == .days
        let row = rows[reed.depth]
        // The field grows outward from the middle, where the sun comes up, and
        // the days grow as they came: the first one first.
        let up = eased(clamped(
            days ? grown * 1.8 - reed.across * 0.8 : grown * 1.7 - abs(reed.across - 0.5) * 1.4
        ))
        guard up > 0 else { return nil }
        // Each reed lies down in its turn, first to last, as writing does.
        let flat = eased(clamped(lying * 1.6 - reed.turn * 0.6))
        let lean = mix(reed.lean + (days ? (1 - up) * 0.6 : 0), .pi / 2, flat)
        let length = reed.length * reed.scale
        guard length > 0 || flat > 0 else { return nil }
        let long = mix(length * up, reed.place.length, flat)
        let ground = height * (stage ? 1.01 : days ? 0.995 : 0.97)
        let foot = CGPoint(x: mix(reed.x, reed.place.x, flat), y: mix(ground, reed.place.y, flat))
        let low = mix(lean, lean * 0.22, 1 - flat)
        let tip = CGPoint(x: foot.x + sin(lean) * long, y: foot.y - cos(lean) * long)
        let belly = CGPoint(x: foot.x + sin(low) * long * 0.56, y: foot.y - cos(low) * long * 0.56)
        // A leaning reed turns its face to the light, so a gust is a bright wave.
        let light = isChosen ? 1 : (days ? 0.4 : 0.46) + 0.54 * clamped(abs(reed.lean) * 1.6)
        let strength = mix(row.ink * light * mix(1, 0.6, down) * up, written, flat)
        let shade = Int((strength * Self.shades).rounded())
        guard shade > 0 else { return nil }
        var ear: (CGPoint, Double, Double, Double)?
        if reed.ear, flat == 0 {
            let angle = Double(atan2(tip.y - belly.y, tip.x - belly.x))
            let half = (6 + length * 0.045) * up
            let middle = CGPoint(x: tip.x - cos(angle) * half * 0.7, y: tip.y - sin(angle) * half * 0.7)
            ear = (middle, angle, half, reed.width * 0.85)
        }
        return Pose(
            foot: foot, belly: belly, tip: tip,
            thick: mix(reed.width, stage ? 5 : 3, flat), taper: mix(0.3, 1, flat), shade: shade, ear: ear
        )
    }

    /// Adds one reed as it stands to its neighbours of the same shade.
    private func add(_ reed: Reed, isChosen: Bool, to tufts: inout [Tuft: CGMutablePath]) {
        guard let pose = pose(reed, isChosen: isChosen) else { return }
        // All reeds that lie down as one word have one foot, so they stay one.
        let tuft = Tuft(shade: pose.shade, place: Int((pose.foot.x / Tuft.width).rounded(.down)))
        let path = tufts[tuft] ?? CGMutablePath()
        tufts[tuft] = path
        blade(in: path, foot: pose.foot, belly: pose.belly, tip: pose.tip, thick: pose.thick, taper: pose.taper)
        guard let ear = pose.ear else { return }
        // Turned over, so it winds the way the reed does and leaves no hole.
        path.addEllipse(
            in: CGRect(x: -ear.long, y: -ear.half, width: ear.long * 2, height: ear.half * 2),
            transform: CGAffineTransform(translationX: ear.middle.x, y: ear.middle.y).rotated(by: ear.angle)
                .scaledBy(x: 1, y: -1)
        )
    }

    /// The feet of the reeds are lost in mist, so the field has no hard edge.
    private func drawMist(in context: CGContext) {
        let deep = 1 - eased(lying)
        guard let fade = gradient(
            CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: deep)
        ) else { return }
        context.saveGState()
        context.setBlendMode(.destinationOut)
        context.clip(to: CGRect(x: 0, y: height * 0.72, width: width, height: height * 0.28))
        context.drawLinearGradient(
            fade, start: CGPoint(x: 0, y: height * 0.72), end: CGPoint(x: 0, y: height), options: []
        )
        context.restoreGState()
    }

    /// A loud voice lights the sky above the field too: this much of the
    /// field's height, which a view leaves free over it.
    public static let sky = 0.19

    /// How far the sun is up, 0 to 1, how large it is, how far its glow reaches
    /// and how strong that is. `nil` once it has set.
    var sunNow: (up: Double, middle: CGPoint, radius: Double, reach: Double, glow: Double)? {
        let up = eased(grown) * (1 - eased(down))
        guard up > 0 else { return nil }
        let radius = min(width * 0.8, height) * 0.145 * (1 + level * 0.06)
        let middle = CGPoint(x: width * 0.5, y: mix(height * 0.86, height * 0.4, up))
        return (up, middle, radius, radius * (2.3 + level * 1.5), (0.16 + 0.14 * level) * up)
    }

    /// The sun is the recording light: up while the microphone is open.
    private func drawSun(in context: CGContext, sun: CGColor, sunHigh: CGColor) {
        guard let (up, middle, radius, reach, glows) = sunNow else { return }
        func shaded(_ colour: CGColor, _ alpha: Double) -> CGColor { colour.copy(alpha: alpha) ?? colour }
        if let glow = gradient(shaded(sunHigh, glows), shaded(sunHigh, 0)) {
            context.saveGState()
            context.clip(to: CGRect(x: middle.x - reach, y: middle.y - reach, width: reach * 2, height: reach * 2))
            context.drawRadialGradient(
                glow, startCenter: middle, startRadius: radius * 0.7, endCenter: middle, endRadius: reach,
                options: .drawsBeforeStartLocation
            )
            context.restoreGState()
        }
        guard let face = gradient(shaded(sunHigh, up), shaded(sun, up)) else { return }
        context.saveGState()
        context.addEllipse(in: CGRect(x: middle.x - radius, y: middle.y - radius, width: radius * 2, height: radius * 2))
        context.clip()
        context.drawLinearGradient(
            face, start: CGPoint(x: middle.x, y: middle.y - radius), end: CGPoint(x: middle.x, y: middle.y + radius),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
        context.restoreGState()
    }

    private func gradient(_ from: CGColor, _ to: CGColor) -> CGGradient? {
        CGGradient(colorsSpace: from.colorSpace, colors: [from, to] as CFArray, locations: [0, 1])
    }
}

extension ReedPainter.Colours {
    public init(_ paint: ReedField.Paint) {
        func parts(_ colour: CGColor?) -> ReedPainter.Colour? {
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let parts = colour?.converted(to: space, intent: .defaultIntent, options: nil)?.components, parts.count >= 3
            else { return nil }
            return ReedPainter.Colour(Float(parts[0]), Float(parts[1]), Float(parts[2]))
        }
        self.init(ink: parts(paint.ink) ?? .zero, sun: parts(paint.sun), sunHigh: parts(paint.sunHigh))
    }
}

// MARK: - One reed

/// One reed: widest at the foot, thin at the tip, and round at both ends.
func blade(
    in path: CGMutablePath, foot: CGPoint, belly: CGPoint, tip: CGPoint, thick: Double, taper: Double
) {
    let half = thick / 2
    let low = atan2(belly.y - foot.y, belly.x - foot.x) + .pi / 2
    let high = atan2(tip.y - belly.y, tip.x - belly.x) + .pi / 2
    let waist = half * mix(taper, 1, 0.6)
    func at(_ point: CGPoint, _ angle: Double, _ by: Double) -> CGPoint {
        CGPoint(x: point.x + cos(angle) * by, y: point.y + sin(angle) * by)
    }
    path.move(to: at(foot, low, half))
    path.addQuadCurve(to: at(tip, high, half * taper), control: at(belly, (low + high) / 2, waist))
    path.addArc(center: tip, radius: half * taper, startAngle: high, endAngle: high + .pi, clockwise: true)
    path.addQuadCurve(to: at(foot, low, -half), control: at(belly, (low + high) / 2, -waist))
    path.addArc(center: foot, radius: half, startAngle: low + .pi, endAngle: low, clockwise: true)
    path.closeSubpath()
}

// MARK: - Arithmetic

func clamped(_ value: Double, _ low: Double = 0, _ high: Double = 1) -> Double { min(high, max(low, value)) }
/// Exactly `to` in the end: reeds that lie down as one word lie in one place,
/// and `ReedPainter` fills that place once.
func mix(_ from: Double, _ to: Double, _ amount: Double) -> Double { amount == 1 ? to : from + (to - from) * amount }
func eased(_ amount: Double) -> Double { amount * amount * (3 - 2 * amount) }
private func toward(_ value: Double, _ goal: Double, _ by: Double) -> Double {
    value < goal ? min(goal, value + by) : max(goal, value - by)
}
