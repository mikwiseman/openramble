import Foundation

/// Paints a field of reeds into the pixels of a sheet, several times faster than
/// Core Graphics does.
///
/// A reed is a few pixels wide and hundreds high. For every row this looks only
/// at the pixels between its two edges, and how much of each lies inside is
/// exact. `ReedField.draw` paints the same picture into any `CGContext`, and
/// `ReedPainterTests` holds the two together.
public final class ReedPainter {
    /// Red, green and blue in sRGB, 0 to 1.
    public typealias Colour = SIMD3<Float>

    public struct Colours: Sendable {
        public var ink: Colour
        /// The sun's lower edge and its bright top.
        public var sun, sunHigh: Colour?
        public init(ink: Colour, sun: Colour? = nil, sunHigh: Colour? = nil) {
            self.ink = ink
            self.sun = sun
            self.sunHigh = sunHigh
        }
    }

    /// Rows of pixels from the top: blue, green, red and alpha, the colours
    /// multiplied by the alpha.
    public struct Sheet {
        let pixels: UnsafeMutablePointer<UInt32>
        let width, height, stride: Int
        public init(_ address: UnsafeMutableRawPointer, width: Int, height: Int, bytesPerRow: Int) {
            pixels = address.assumingMemoryBound(to: UInt32.self)
            (self.width, self.height, stride) = (width, height, bytesPerRow / 4)
        }
    }

    /// Where the field stands on the sheet. A mirrored field begins at `x` and
    /// goes to the left.
    public struct Place: Sendable {
        let x, y, scale: Double
        let isMirrored: Bool
        public init(x: Double = 0, y: Double = 0, scale: Double, isMirrored: Bool = false) {
            (self.x, self.y, self.scale, self.isMirrored) = (x, y, scale, isMirrored)
        }

        func callAsFunction(_ point: CGPoint) -> SIMD2<Float> {
            SIMD2(
                Float((x + (isMirrored ? -1 : 1) * Double(point.x)) * scale),
                Float((y + Double(point.y)) * scale)
            )
        }
    }

    private var stencil = Stencil(width: 0, height: 0)

    public init() {}

    /// Clears the sheet and paints the field on it.
    public func paint(
        _ field: ReedField, on sheet: Sheet, at place: Place, in colours: Colours, layer: ReedField.Layer = .all
    ) {
        guard sheet.width > 0, sheet.height > 0 else { return }
        if stencil.width != sheet.width || stencil.height != sheet.height {
            stencil = Stencil(width: sheet.width, height: sheet.height)
        }
        for row in 0..<sheet.height { (sheet.pixels + row * sheet.stride).update(repeating: 0, count: sheet.width) }

        if layer != .near, field.size == .stage, let sun = field.sunNow, let low = colours.sun, let high = colours.sunHigh {
            paint(sun, low: low, high: high, on: sheet, at: place)
        }
        var last: (reed: ReedField.Reed, pose: ReedField.Pose)?
        func fill() {
            guard let shade = last?.pose.shade else { return }
            stencil.fill(sheet, with: colours.ink, strength: Double(shade) / ReedField.shades)
            last = nil
        }
        for (index, reed) in field.reeds.enumerated() where layer.holds(reed.depth) {
            guard let pose = field.pose(reed, isChosen: index == field.chosen) else { continue }
            // Reeds that lie down as one word become one stroke. Filled one
            // after the other they would be darker than the words around them.
            if let last, field.lying == 0 || last.pose.shade != pose.shade || last.reed.depth != reed.depth
                || last.reed.place != reed.place { fill() }
            if last?.pose.foot == pose.foot, last?.pose.tip == pose.tip { continue }
            stencil.add(pose, at: place)
            last = (reed, pose)
        }
        fill()
        if field.size == .stage, field.lying < 1 { paintMist(of: field, on: sheet, at: place) }
    }

    /// The glow is painted first of all, on an empty sheet, and the face over it.
    private func paint(
        _ sun: (up: Double, middle: CGPoint, radius: Double, reach: Double, glow: Double),
        low: Colour, high: Colour, on sheet: Sheet, at place: Place
    ) {
        let middle = place(sun.middle)
        let radius = Float(sun.radius * place.scale), reach = Float(sun.reach * place.scale)
        /// The pixels within `half` of a place, on a side of `most` pixels.
        func across(_ at: Float, _ half: Float, _ most: Int) -> Range<Int> {
            let first = min(most, max(0, Int((at - half).rounded(.down))))
            return first..<max(first, min(most, Int((at + half).rounded(.up))))
        }

        // The colours of the glow by the square of the distance, which needs no
        // root for every pixel.
        let steps = 4_096
        let glow = (0...steps).map { step in
            let far = reach * (Float(step) / Float(steps)).squareRoot()
            return Ink(high, Float(sun.glow) * min(1, (reach - far) / (reach - radius * 0.7))).pixel
        }
        let scale = Float(steps) / (reach * reach)
        glow.withUnsafeBufferPointer { glow in
            // It fades so slowly that four pixels at a time have one colour.
            let rows = across(middle.y, reach, sheet.height)
            for row in stride(from: rows.lowerBound, to: rows.upperBound, by: 2) {
                let y = Float(row) + 1 - middle.y
                let columns = across(middle.x, max(0, reach * reach - y * y).squareRoot(), sheet.width)
                let pixels = sheet.pixels + row * sheet.stride
                for column in stride(from: columns.lowerBound, to: columns.upperBound - 1, by: 2) {
                    let x = Float(column) + 1 - middle.x
                    let colour = glow[min(steps, Int((x * x + y * y) * scale))]
                    pixels[column] = colour
                    pixels[column + 1] = colour
                }
                guard row + 1 < rows.upperBound, !columns.isEmpty else { continue }
                (pixels + sheet.stride + columns.lowerBound)
                    .update(from: pixels + columns.lowerBound, count: columns.count)
            }
        }

        for row in across(middle.y, radius + 1, sheet.height) {
            let y = Float(row) + 0.5 - middle.y
            let face = Ink(high + (low - high) * min(1, max(0, (y + radius) / (radius * 2))))
            let pixels = sheet.pixels + row * sheet.stride
            for column in across(middle.x, max(0, (radius + 1) * (radius + 1) - y * y).squareRoot(), sheet.width) {
                let x = Float(column) + 0.5 - middle.x
                let inside = min(1, max(0, radius + 0.5 - (x * x + y * y).squareRoot()))
                pixels[column] = face.over(pixels[column], UInt32(inside * Float(sun.up) * 256 + 0.5))
            }
        }
    }

    /// The feet of the reeds are lost in mist, so the field has no hard edge.
    private func paintMist(of field: ReedField, on sheet: Sheet, at place: Place) {
        let deep = 1 - eased(field.lying)
        let top = (place.y + field.height * 0.72) * place.scale, bottom = (place.y + field.height) * place.scale
        // While a window is resized the sheet may end above the mist.
        let first = min(sheet.height, max(0, Int(top.rounded(.down))))
        for row in first..<max(first, min(sheet.height, Int(bottom.rounded(.up)))) {
            let left = UInt32((256 * (1 - deep * clamped((Double(row) + 0.5 - top) / (bottom - top)))).rounded())
            let pixels = sheet.pixels + row * sheet.stride
            for column in 0..<sheet.width { pixels[column] = Ink.none.over(pixels[column], 256 - left) }
        }
    }
}

/// A colour that is laid over pixels. A pixel is blended in two halves, two of
/// its four parts at a time.
private struct Ink {
    /// Blue and red, green and alpha.
    private let even, odd: UInt32

    /// Takes away and adds nothing.
    static let none = Ink(.zero, 0)

    init(_ colour: ReedPainter.Colour, _ strength: Float = 1) {
        let parts = SIMD4<UInt32>(SIMD4(colour.z, colour.y, colour.x, 1) * strength * 255 + 0.5)
        (even, odd) = (parts.x | parts.z << 16, parts.y | parts.w << 16)
    }

    var pixel: UInt32 { even | odd << 8 }

    /// `amount` of 256 parts of this colour over a pixel.
    @inline(__always)
    func over(_ pixel: UInt32, _ amount: UInt32) -> UInt32 {
        let left = 256 &- amount
        let one = (even &* amount &+ (pixel & 0x00ff_00ff) &* left &+ 0x0080_0080) >> 8 & 0x00ff_00ff
        let two = (odd &* amount &+ (pixel >> 8 & 0x00ff_00ff) &* left &+ 0x0080_0080) & 0xff00_ff00
        return one | two
    }
}

/// How much of every pixel lies inside a shape, for one shape at a time.
///
/// Every edge notes in the rows it crosses how much it covers of its own pixel
/// and of all pixels to its right. Added up from the left, an edge that goes up
/// and one that goes down leave what lies between them.
private struct Stencil {
    /// A whole pixel.
    private static let one = 65_536
    let width, height: Int
    private var cover: [Int32]
    /// The first and the last column that the shape touches, for every row.
    private var from, to: [Int32]
    private var rows = (first: Int.max, last: -1)

    init(width: Int, height: Int) {
        (self.width, self.height) = (width, height)
        cover = Array(repeating: 0, count: (width + 2) * height)
        from = Array(repeating: .max, count: height)
        to = Array(repeating: -1, count: height)
    }

    /// One reed: widest at the foot, thin at the tip, and round at both ends.
    mutating func add(_ pose: ReedField.Pose, at place: ReedPainter.Place) {
        let foot = place(pose.foot), belly = place(pose.belly), tip = place(pose.tip)
        let half = Float(pose.thick * place.scale / 2), taper = Float(pose.taper)
        let low = atan2(belly.y - foot.y, belly.x - foot.x) + .pi / 2
        let high = atan2(tip.y - belly.y, tip.x - belly.x) + .pi / 2
        let waist = half * (taper + (1 - taper) * 0.6)
        func side(_ angle: Float, _ by: Float) -> SIMD2<Float> { SIMD2(cos(angle) * by, sin(angle) * by) }
        let atFoot = side(low, half), atBelly = side((low + high) / 2, waist), atTip = side(high, half * taper)

        // So many straight pieces that none is a tenth of a pixel off.
        let bend = foot - belly * 2 + tip
        let pieces = max(1, Int(((bend * bend).sum().squareRoot() * 2.5).squareRoot().rounded(.up)))
        draw(from: foot + atFoot) { pen in
            pen.curve(to: tip + atTip, by: belly + atBelly, pieces)
            pen.turn(around: tip, half * taper, from: high)
            pen.curve(to: foot - atFoot, by: belly - atBelly, pieces)
            pen.turn(around: foot, half, from: low + .pi)
        }
        guard let ear = pose.ear else { return }
        let middle = place(ear.middle)
        // From the belly to the tip, whichever way the field stands.
        let along = simd(tip - belly), across = SIMD2(along.y, -along.x)
        let long = Float(ear.long * place.scale), wide = Float(ear.half * place.scale)
        draw(from: middle + along * long) { pen in
            for step in 1...20 {
                let angle = Float(step) * .pi / 10
                pen.line(to: middle + along * (cos(angle) * long) + across * (sin(angle) * wide))
            }
        }
    }

    private func simd(_ way: SIMD2<Float>) -> SIMD2<Float> { way / max(0.0001, (way * way).sum().squareRoot()) }

    private mutating func draw(from start: SIMD2<Float>, _ draw: (inout Pen) -> Void) {
        let width = width, height = height
        cover.withUnsafeMutableBufferPointer { cover in
            from.withUnsafeMutableBufferPointer { from in
                to.withUnsafeMutableBufferPointer { to in
                    guard let cover = cover.baseAddress, let from = from.baseAddress, let to = to.baseAddress else { return }
                    var pen = Pen(width: width, height: height, cover: cover, from: from, to: to, rows: rows, at: start)
                    draw(&pen)
                    rows = pen.rows
                }
            }
        }
    }

    private struct Pen {
        let width, height: Int
        let cover: UnsafeMutablePointer<Int32>
        let from, to: UnsafeMutablePointer<Int32>
        var rows: (first: Int, last: Int)
        var at: SIMD2<Float>
        private var one: Int { Stencil.one }

        mutating func curve(to end: SIMD2<Float>, by control: SIMD2<Float>, _ pieces: Int) {
            let start = at
            for piece in 1..<max(1, pieces) {
                let part = Float(piece) / Float(pieces), rest = 1 - part
                line(to: start * (rest * rest) + control * (2 * rest * part) + end * (part * part))
            }
            line(to: end)
        }

        /// Half a circle, against the clock on a page whose rows go down.
        mutating func turn(around middle: SIMD2<Float>, _ radius: Float, from angle: Float) {
            let pieces = Int(radius.squareRoot() * 3) + 2
            for piece in 1...pieces {
                let now = angle - .pi * Float(piece) / Float(pieces)
                line(to: middle + SIMD2(cos(now), sin(now)) * radius)
            }
        }

        mutating func line(to end: SIMD2<Float>) {
            let start = at
            at = end
            // Whole numbers, 65,536 to a pixel: what an edge adds to a row, the
            // edge on the other side takes away again to the last bit.
            let from = (x: fixed(start.x), y: fixed(start.y)), to = (x: fixed(end.x), y: fixed(end.y))
            guard from.y != to.y else { return }
            let (top, bottom) = from.y < to.y ? (from, to) : (to, from)
            let highest = max(0, top.y), lowest = min(height &* one, bottom.y)
            guard highest < lowest else { return }
            let slope = (bottom.x &- top.x) &* one / (bottom.y &- top.y)
            // Rows for every column: how much of a row lies left of a place.
            let rise = slope == 0 ? 0 : one &* one / abs(slope)
            var x = top.x &+ ((highest &- top.y) &* slope) >> 16
            var y = highest
            let first = highest >> 16, last = (lowest &- 1) >> 16
            rows = (min(rows.first, first), max(rows.last, last))
            for row in first...last {
                let below = min((row &+ 1) &* one, lowest), tall = below &- y
                let next = tall == one ? x &+ slope : x &+ (slope &* tall) >> 16
                note(min(x, next), max(x, next), tall, from.y < to.y ? 1 : -1, rise, in: row)
                (x, y) = (next, below)
            }
        }

        private func fixed(_ place: Float) -> Int { Int((place * 65_536).rounded()) }

        /// An edge that goes from `left` to `right` within one row.
        @inline(__always)
        private func note(_ left: Int, _ right: Int, _ tall: Int, _ way: Int, _ rise: Int, in row: Int) {
            let left = min(width &* one, max(0, left)), right = min(width &* one, max(0, right))
            let line = cover + row &* (width &+ 2)
            var column = left >> 16, from = left, rest = tall
            self.from[row] = min(self.from[row], Int32(truncatingIfNeeded: column))
            // Where it crosses several pixels, each gets the part right of the edge.
            while right > (column &+ 1) &* one, rest > 0 {
                let side = (column &+ 1) &* one
                let here = min(rest, ((side &- from) &* rise) >> 16)
                add(here, past: (from &+ side) >> 1 &- column &* one, way, line + column)
                rest &-= here
                from = side
                column &+= 1
            }
            add(rest, past: (from &+ right) >> 1 &- column &* one, way, line + column)
            to[row] = max(to[row], Int32(truncatingIfNeeded: column &+ 1))
        }

        @inline(__always)
        private func add(_ tall: Int, past: Int, _ way: Int, _ place: UnsafeMutablePointer<Int32>) {
            let next = (tall &* past) >> 16
            place[0] &+= Int32(truncatingIfNeeded: way &* (tall &- next))
            place[1] &+= Int32(truncatingIfNeeded: way &* next)
        }
    }

    /// Fills the shape and wipes the stencil.
    mutating func fill(_ sheet: ReedPainter.Sheet, with ink: ReedPainter.Colour, strength: Double) {
        guard rows.first <= rows.last else { return }
        let ink = Ink(ink)
        let full = Int((min(1, strength) * 256).rounded())
        cover.withUnsafeMutableBufferPointer { cover in
            for row in rows.first...rows.last where to[row] >= 0 {
                let line = cover.baseAddress! + row * (width + 2)
                let pixels = sheet.pixels + row * sheet.stride
                var sum = 0
                let last = Int(to[row])
                for column in Int(from[row])...last {
                    sum &+= Int(line[column])
                    line[column] = 0
                    let amount = UInt32(truncatingIfNeeded: (min(Self.one, abs(sum)) &* full &+ Self.one / 2) >> 16)
                    guard amount > 0, column < width else { continue }
                    pixels[column] = ink.over(pixels[column], amount)
                }
                (from[row], to[row]) = (.max, -1)
            }
        }
        rows = (.max, -1)
    }
}
