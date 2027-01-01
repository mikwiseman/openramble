import CoreText
import Foundation

enum Clip: String, CaseIterable {
    case work, film
}

/// Only generated pixels. The origin for the text measurement is the top left.
struct Screens {
    static let width = 1920, height = 1080, seconds = 20
    static let text = CGRect(x: 64, y: 96, width: 512, height: 128)
    private let rgb = CGColorSpaceCreateDeviceRGB()
    private let layout = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
    private let font = CTFontCreateWithName("Menlo" as CFString, 13, nil)

    private func label(_ text: String, in ctx: CGContext, y: Int) {
        let line = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
        ])
        ctx.textPosition = CGPoint(x: 64, y: y)
        CTLineDraw(CTLineCreateWithAttributedString(line), ctx)
    }

    private func picture(_ width: Int, _ height: Int, paint: (CGContext) -> Void) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: 0, space: rgb, bitmapInfo: layout)!
        paint(ctx)
        return ctx.makeImage()!
    }

    private func page(_ index: Int) -> CGImage {
        picture(Self.width, 2160) { ctx in
            let code = index == 1
            ctx.setFillColor(gray: code ? 0.12 : 0.98, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: Self.width, height: 2160))
            ctx.setFillColor(gray: code ? 0.95 : 0.08, alpha: 1)
            let notes = [
                "The narrow trail follows the river for 37 metres before it turns east.",
                "A stand of firs on the north bank hides a row of fishing huts.",
                "Look for the first of three footbridges across the inlet.",
                "Cross here for the lower path, or keep climbing to the ridge."
            ]
            for i in 0..<(index < 2 ? 106 : 10) {
                let text = switch index {
                case 0: "Page \(i + 1)    \(notes[i % notes.count])"
                case 1: "  \(100 + i)    let item\(i) = samples[\(i)] * scale + offset   // compute distance in metres"
                default: "Route \(index - 1)    Station \(i)     Height \(i * index * 127) m      Distance \(i * 13) km"
                }
                label(text, in: ctx, y: 2070 - 19 * i)
            }
            if index > 1 {
                ctx.setFillColor(red: 0.12, green: 0.13 * CGFloat(index), blue: 0.58, alpha: 1)
                for bar in 0..<16 {
                    ctx.fill(CGRect(x: 64 + bar * 72, y: 1220, width: 52, height: (bar * index * 57) % 540 + 24))
                }
            }
        }
    }

    // A textured landscape pans inside the player, with a nearer layer moving faster.
    private lazy var landscape = picture(2048, 720) { ctx in
        ctx.setFillColor(red: 0.39, green: 0.68, blue: 0.85, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 2048, height: 720))
        for n in 0..<9000 {
            let x = (n * 473) % 2048
            let y = (n * 193) % 447 + Int(90 * sin(Double(x) * 0.017))
            ctx.setFillColor(red: 0.12, green: 0.23 + CGFloat(n % 31) / 100, blue: 0.2, alpha: 1)
            ctx.fillEllipse(in: CGRect(x: x, y: y, width: 29, height: 37))
        }
    }

    private mutating func film(_ ctx: CGContext, time: Double) {
        ctx.saveGState()
        ctx.clip(to: CGRect(x: 610, y: 300, width: 1280, height: 720))
        ctx.draw(landscape, in: CGRect(x: 230 + (375 * cos(time * 0.6)).rounded(), y: 300, width: 2048, height: 720))
        ctx.setFillColor(gray: 0.13, alpha: 1)
        for i in 0..<10 {
            ctx.fill(CGRect(x: 610 + 154 * i - Int(time * 237) % 154, y: 300, width: 19, height: 154 + i * 5))
        }
        ctx.restoreGState()
    }

    private func bubble(_ ctx: CGContext, time: Double, large: Bool) {
        ctx.saveGState()
        ctx.translateBy(x: 286 + 62 * sin(time), y: 232 + 36 * cos(time))
        let scale = large ? 1.7 : 1.0
        ctx.scaleBy(x: scale, y: scale)
        let bounds = CGRect(x: -108, y: -108, width: 216, height: 216)
        ctx.addEllipse(in: bounds)
        ctx.clip()
        ctx.setFillColor(red: 0.27, green: 0.39, blue: 0.56, alpha: 1)
        ctx.fill(bounds)
        ctx.translateBy(x: 11 * sin(time * 3), y: 7 * cos(time * 2))
        ctx.setFillColor(gray: 0.16, alpha: 1)
        ctx.fillEllipse(in: CGRect(x: -96, y: -180, width: 192, height: 140))
        ctx.setFillColor(red: 0.84, green: 0.66, blue: 0.51, alpha: 1)
        ctx.fillEllipse(in: CGRect(x: -54, y: -56, width: 108, height: 138))
        ctx.setFillColor(gray: 0.16, alpha: 1)
        for x in [-24, 16] { ctx.fillEllipse(in: CGRect(x: x, y: 15, width: 8, height: 10)) }
        ctx.fillEllipse(in: CGRect(x: -15, y: -29, width: 30, height: 8 + 7 * sin(time * 17)))
        ctx.restoreGState()
    }

    // Vary fine detail inside the bubble even when the rest of the page is still.
    private func grain(_ data: UnsafeMutableRawPointer, stride: Int, time: Double, large: Bool) {
        let radius = large ? 183 : 108
        let cx = Int(286 + 62 * sin(time)), cy = Self.height - Int(232 + 36 * cos(time))
        var seed = UInt32(time * 1000)
        for y in -radius...radius {
            let half = Int(sqrt(Double(radius * radius - y * y)))
            let row = data.advanced(by: (cy + y) * stride).assumingMemoryBound(to: UInt32.self)
            for x in (cx - half)..<(cx + half) {
                seed = 1664525 &* seed &+ 1013904223
                row[x] = row[x] &+ (seed >> 28) * 0x010101 &- 0x070707
            }
        }
    }

    private lazy var pages = (0...4).map(page)

    mutating func paint(_ data: UnsafeMutableRawPointer, stride: Int, clip: Clip, time: Double) {
        let ctx = CGContext(data: data, width: Self.width, height: Self.height, bitsPerComponent: 8,
                            bytesPerRow: stride, space: rgb, bitmapInfo: layout)!
        let index = clip == .film ? 0 : time < 5 ? 0 : time < 11 ? 1 : 2 + Int(time - 11) / 3
        let scroll = clip == .work && index == 0 ? Int(time * 196) : 0
        ctx.draw(pages[index], in: CGRect(x: 0, y: -1080 + scroll, width: Self.width, height: 2160))
        if index == 1 {
            ctx.setFillColor(gray: 0.12, alpha: 1)
            ctx.fill(CGRect(x: 64, y: 907, width: 820, height: 19))
            ctx.setFillColor(red: 0.72, green: 0.89, blue: 1, alpha: 1)
            let typed = "  104    let total = samples.reduce(0, +) * scale"
            label(String(typed.prefix(Int((time - 5) * 8))) + "|", in: ctx, y: 914)
        }
        if clip == .film { film(ctx, time: time) }
        bubble(ctx, time: time, large: clip == .film)
        ctx.setFillColor(red: 0.95, green: 0.28, blue: 0.12, alpha: 1)
        ctx.fillEllipse(in: CGRect(x: 925 + 432 * sin(time), y: 510 + 214 * cos(time * 2), width: 14, height: 14))
        ctx.flush()
        grain(data, stride: stride, time: time, large: clip == .film)
    }
}
