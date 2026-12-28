import AppKit
import CoreGraphics
import CoreText
import DictationCore
import Foundation
import RambleCore

// The picture that a person takes home: the field as their voice left it, and
// in it whoever they were heard over. It holds no word they said. Matches
// `apps/desktop/ui/window/postcard.js`.

enum GameCard {
    static let width = 1080
    static let height = 1350
    private static let margin = 88.0
    /// The field takes so much of the foot of the picture.
    private static let fieldHeight = 620.0
    private static let fieldScale = 1.5

    /// 1080 x 1350, in light colours.
    @MainActor
    static func picture(
        lines: [FfiGameLine], beaten: [FfiGuest], title: String, head: String, text: String, game: String
    ) -> NSImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }

        let ink = lightColor(Bauspiel.NSPalette.ink)
        let page = lightColor(Bauspiel.NSPalette.page)

        // Draw from the top left corner, matching the reeds and guest coordinates.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)

        context.setFillColor(page)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        // The words.
        let headFont = OnestCascade.ctFont(Bauspiel.Typography.textFace, size: 84)
        let bodyFont = OnestCascade.ctFont(Bauspiel.Typography.textFace, size: 38)
        let signFont = OnestCascade.ctFont(Bauspiel.Typography.labelFace, size: 34)

        var y = margin + 66
        for line in wrap(head, maxWidth: Double(width) - margin * 2, font: headFont) {
            drawText(line, at: CGPoint(x: margin, y: y), font: headFont, color: ink, in: context)
            y += 100
        }
        let muted = ink.copy(alpha: 0.62) ?? ink
        for line in [title, text] where !line.isEmpty {
            drawText(line, at: CGPoint(x: margin, y: y), font: bodyFont, color: muted, in: context)
            y += 56
        }

        // The pages, each as tall as the voice stood over the noise or as many words came through.
        let from = y + 118
        let lostInk = ink.copy(alpha: 0.3) ?? ink
        context.saveGState()
        context.setLineWidth(8)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for (turn, line) in lines.enumerated() {
            let x = margin + 6 + Double(turn) * 40
            let amount = min(1, max(0, line.height))
            let tall = 26 + amount * 74
            let path = CGMutablePath()
            path.move(to: CGPoint(x: x, y: from))
            switch line.verdict {
            case .lost:
                context.setStrokeColor(lostInk)
                path.addLine(to: CGPoint(x: x + 20, y: from))
            case .through:
                context.setStrokeColor(ink)
                path.addQuadCurve(
                    to: CGPoint(x: x + 17, y: from - tall),
                    control: CGPoint(x: x, y: from - tall * 0.6)
                )
            }
            context.addPath(path)
            context.strokePath()
        }
        context.restoreGState()

        // The field, in the wind of this voice, and who stands in it.
        let fieldWidth = Double(width) / fieldScale
        let fieldHeightScaled = fieldHeight / fieldScale
        var field = ReedField.planted(
            width: fieldWidth, height: fieldHeightScaled, size: .stage, seed: GameStage.seed
        )
        let wind: Double = lines.isEmpty
            ? 0.2
            : lines.reduce(0.0) { $0 + min(1, max(0, $1.height)) } / Double(lines.count)
        let level = max(0.15, wind)
        for _ in 0..<72 {
            field.step(1.0 / 30.0, level: level, phase: .listening)
        }

        // The goose stands behind the smaller guests, as in the live field.
        let ordered = beaten.filter { $0 == .goose } + beaten.filter { $0 != .goose }
        let placed = ordered.map { guest -> (guest: FfiGuest, x: Double, width: Double, height: Double) in
            let spec = GameFolk.spec(for: guest)
            let guestHeight = min(1, spec.high) * fieldHeightScaled * (spec.at == 0.5 ? 0.9 : 0.8)
            let guestWidth = guestHeight * Double(spec.box.width) / Double(spec.box.height)
            return (guest: guest, x: spec.at * fieldWidth, width: guestWidth, height: guestHeight)
        }

        field.tread { reed in
            var factor = 1.0
            for one in placed {
                let away = (reed.x - one.x) / max(1, one.width * 0.46)
                let a2 = away * away
                factor *= 1 - (reed.depth == 2 ? 0.76 : 0.6) * exp(-(a2 * a2 * a2))
            }
            return factor
        }

        // The far reeds, the guests, and the near reeds, one over the other.
        let fieldTop = Double(height) - fieldHeight
        let fieldClip = CGRect(x: 0, y: fieldTop, width: Double(width), height: fieldHeight)
        let paint = ReedField.Paint(ink: ink)
        let settledField = field

        func drawLayer(_ layer: ReedField.Layer) {
            context.saveGState()
            context.clip(to: fieldClip)
            context.translateBy(x: 0, y: CGFloat(fieldTop))
            context.scaleBy(x: CGFloat(fieldScale), y: CGFloat(fieldScale))
            settledField.draw(in: context, paint: paint, layer: layer)
            context.restoreGState()
        }

        drawLayer(.far)
        context.saveGState()
        context.clip(to: fieldClip)
        for one in placed {
            let rect = CGRect(
                x: (one.x - one.width / 2) * fieldScale,
                y: Double(height) - one.height * fieldScale,
                width: one.width * fieldScale,
                height: one.height * fieldScale
            )
            GameFolk.drawGuest(one.guest, pose: .card, isAsleep: false, in: context, rect: rect, ink: ink, page: page)
        }
        context.restoreGState()
        drawLayer(.near)

        // Whose field it is.
        let signed = game.isEmpty ? "ramble.is" : "\(game) · ramble.is"
        let signWidth = measure(signed, font: signFont)
        drawText(
            signed, at: CGPoint(x: Double(width) - margin - signWidth, y: from),
            font: signFont, color: ink, in: context
        )

        guard let cgImage = context.makeImage() else { return nil }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        rep.size = NSSize(width: width, height: height)
        let image = NSImage(size: NSSize(width: width, height: height))
        image.addRepresentation(rep)
        return image
    }

    /// Wraps `text` into lines no wider than `maxWidth` in `font`.
    static func wrap(_ text: String, maxWidth: Double, font: CTFont) -> [String] {
        var lines = [""]
        for word in text.split(separator: " ", omittingEmptySubsequences: false).map(String.init) {
            let current = lines[lines.count - 1]
            let candidate = current.isEmpty ? word : "\(current) \(word)"
            if measure(candidate, font: font) <= maxWidth || current.isEmpty {
                lines[lines.count - 1] = candidate
            } else {
                lines.append(word)
            }
        }
        return lines
    }

    @MainActor
    private static func lightColor(_ color: NSColor) -> CGColor {
        var resolved = color.cgColor
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            resolved = color.cgColor
        }
        return resolved
    }

    private static func makeLine(_ text: String, font: CTFont, color: CGColor) -> CTLine {
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ]
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    }

    private static func measure(_ text: String, font: CTFont) -> Double {
        let line = makeLine(text, font: font, color: CGColor(gray: 0, alpha: 1))
        return CTLineGetTypographicBounds(line, nil, nil, nil)
    }

    private static func drawText(
        _ text: String, at point: CGPoint, font: CTFont, color: CGColor, in context: CGContext
    ) {
        guard !text.isEmpty else { return }
        let line = makeLine(text, font: font, color: color)
        context.saveGState()
        // Undo the top-left flip so glyphs draw upright with `point.y` as the baseline.
        context.translateBy(x: point.x, y: point.y)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        context.textPosition = .zero
        CTLineDraw(line, context)
        context.restoreGState()
    }
}
