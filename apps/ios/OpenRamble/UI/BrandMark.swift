import SwiftUI

// The OpenRamble mark, drawn the way the Mac draws it: a red half for the
// voice, three ink bars for the words, rounded to whole pixels. The shape is
// the Mac's (`apps/macos/OpenRamble/UI/Blocks.swift`), which draws it from
// `design/marks/make.py`; change them together.

struct BrandMarkGlyph: View {
    var size: CGFloat = 28
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        ZStack {
            BrandMarkShape(part: .voice, pixels: displayScale).fill(Bauspiel.Palette.red)
            BrandMarkShape(part: .words, pixels: displayScale).fill(Bauspiel.Palette.ink)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct BrandMarkShape: Shape {
    enum Part { case voice, words }
    let part: Part
    /// Screen pixels to a point.
    var pixels: CGFloat = 2

    /// A mark is not text: it is the same in Hebrew as on the Dock, voice on
    /// the left and words on the right. Shapes mirror unless they say so.
    var layoutDirectionBehavior: LayoutDirectionBehavior { .fixed }

    func path(in rect: CGRect) -> Path {
        // Everything below is in pixels, from the disc's top left corner.
        let across = max(3, (min(rect.width, rect.height) * pixels).rounded())
        var gap = max(1, (across * 40 / 608).rounded())
        if (across - gap).truncatingRemainder(dividingBy: 2) != 0 { gap += 1 }
        let corner = across * 12 / 608 < 0.5 ? 0 : across * 12 / 608
        let radius = across / 2
        let inner = radius - corner
        let outward = radius / inner
        // From a corner's centre out to the circle.
        func onCircle(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: radius + (x - radius) * outward, y: radius + (y - radius) * outward)
        }
        func reach(_ offset: CGFloat) -> CGFloat { max(0, inner * inner - offset * offset).squareRoot() }

        var pen = Pen(
            scale: 1 / pixels,
            origin: CGPoint(x: rect.midX - radius / pixels, y: rect.midY - radius / pixels)
        )
        switch part {
        case .voice:
            let edge = (across - gap) / 2
            let rise = reach(edge - corner - radius)
            let top = onCircle(edge - corner, radius - rise), bottom = onCircle(edge - corner, radius + rise)
            pen.move(edge, radius + rise)
            pen.line(edge, radius - rise)
            pen.arc(top.x, top.y, radius: corner, sweep: false)
            pen.arc(bottom.x, bottom.y, radius: radius, sweep: false)
            pen.arc(edge, radius + rise, radius: corner, sweep: false)
            pen.close()
        case .words:
            let edge = (across + gap) / 2
            let free = across - 2 * gap
            let even = (free / 3).rounded(.down), left = free - 3 * even
            let heights = [even + (left == 2 ? 1 : 0), even + (left == 1 ? 1 : 0), even + (left == 2 ? 1 : 0)]
            var top: CGFloat = 0
            for (index, height) in heights.enumerated() {
                let bottom = top + height
                if index == 0 {                 // the cut meets the circle: no top edge
                    let y = radius - reach(edge + corner - radius)
                    let start = onCircle(edge + corner, y)
                    pen.move(edge, y)
                    pen.arc(start.x, start.y, radius: corner, sweep: true)
                } else {
                    let x = radius + reach(top + corner - radius)
                    let start = onCircle(x, top + corner)
                    pen.move(edge, top + corner)
                    pen.arc(edge + corner, top, radius: corner, sweep: true)
                    pen.line(x, top)
                    pen.arc(start.x, start.y, radius: corner, sweep: true)
                }
                if index == heights.count - 1 { // and no bottom edge
                    let y = radius + reach(edge + corner - radius)
                    let end = onCircle(edge + corner, y)
                    pen.arc(end.x, end.y, radius: radius, sweep: true)
                    pen.arc(edge, y, radius: corner, sweep: true)
                } else {
                    let x = radius + reach(bottom - corner - radius)
                    let end = onCircle(x, bottom - corner)
                    pen.arc(end.x, end.y, radius: radius, sweep: true)
                    pen.arc(x, bottom, radius: corner, sweep: true)
                    pen.line(edge + corner, bottom)
                    pen.arc(edge, bottom - corner, radius: corner, sweep: true)
                }
                pen.close()
                top = bottom + gap
            }
        }
        return pen.path
    }

    /// The SVG path commands the mark uses: move, line, a small circular arc.
    private struct Pen {
        let scale: CGFloat
        let origin: CGPoint
        var path = Path()
        private var current = CGPoint.zero

        init(scale: CGFloat, origin: CGPoint) {
            self.scale = scale
            self.origin = origin
        }

        private func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: origin.x + x * scale, y: origin.y + y * scale)
        }

        mutating func move(_ x: CGFloat, _ y: CGFloat) {
            current = point(x, y)
            path.move(to: current)
        }

        mutating func line(_ x: CGFloat, _ y: CGFloat) {
            current = point(x, y)
            path.addLine(to: current)
        }

        mutating func close() { path.closeSubpath() }

        /// SVG `A r r 0 0 sweep x y`: the shorter arc of a circle. `sweep`
        /// is SVG's: true turns clockwise on screen.
        mutating func arc(_ x: CGFloat, _ y: CGFloat, radius: CGFloat, sweep: Bool) {
            guard radius > 0 else { return line(x, y) }     // a corner too small to round
            let end = point(x, y)
            let r = radius * scale
            let dx = end.x - current.x, dy = end.y - current.y
            let chord = max(hypot(dx, dy), .ulpOfOne)
            let rise = (max(0, r * r - chord * chord / 4)).squareRoot()
            // The centre sits beside the chord's middle; for the shorter arc,
            // on the side opposite the way it turns.
            let side: CGFloat = sweep ? 1 : -1
            let centre = CGPoint(
                x: (current.x + end.x) / 2 - side * rise * dy / chord,
                y: (current.y + end.y) / 2 + side * rise * dx / chord
            )
            path.addArc(
                center: centre,
                radius: r,
                startAngle: .radians(atan2(current.y - centre.y, current.x - centre.x)),
                endAngle: .radians(atan2(end.y - centre.y, end.x - centre.x)),
                clockwise: !sweep
            )
            current = end
        }
    }
}
