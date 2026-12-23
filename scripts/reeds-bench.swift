// How long one picture of the reeds takes, painted as the app paints it.
//
//   core=Packages/DictationCore/Sources/DictationCore
//   swiftc -O -parse-as-library $core/Reed*.swift scripts/reeds-bench.swift -o /tmp/reeds
//   /tmp/reeds                  # this Mac
//   taskpolicy -b /tmp/reeds    # its slow cores, a stand-in for an old one
//
// With a folder as its argument it leaves two pictures there, a loud voice and
// the reeds that lie down, to be compared after a change to the drawing.

import CoreGraphics
import Foundation
import ImageIO

@main
enum ReedsBench {
    static let paint: ReedField.Paint = {
        var paint = ReedField.Paint(
            ink: CGColor(srgbRed: 0.95, green: 0.94, blue: 0.92, alpha: 1),
            sun: CGColor(srgbRed: 0.85, green: 0.2, blue: 0.15, alpha: 1),
            sunHigh: CGColor(srgbRed: 1, green: 0.4, blue: 0.3, alpha: 1)
        )
        paint.isAlone = true
        return paint
    }()

    static func main() {
        if CommandLine.arguments.count > 1 {
            leavePictures(in: URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true))
            return
        }
        time("stage 1080x480", ReedField.planted(width: 1080, height: 480), sky: ReedField.sky)
        time("stage 1080x280", ReedField.planted(width: 1080, height: 280), sky: ReedField.sky)
        time("phone 390x420", ReedField.planted(width: 390, height: 420), sky: ReedField.sky, scale: 3)
        time("capsule 72x28", ReedField.planted(width: 72, height: 28, size: .capsule), sky: 0)
    }

    /// Seconds of speech: gusts with quiet between them.
    static func loudness(_ time: Double) -> Double { 0.3 + 0.3 * abs(sin(time * 3)) }

    static func time(_ name: String, _ planted: ReedField, sky: Double, scale: Double = 2) {
        var field = planted
        var moment = 0.0
        func move() {
            moment += 1.0 / 60
            field.step(1.0 / 60, level: loudness(moment))
        }
        for _ in 0..<120 { move() }
        let sheet = Sheet(field, sky: sky, scale: scale)
        for (way, paint) in [("the painter", sheet.paint), ("Core Graphics", sheet.draw)] {
            let all = (0..<100).map { _ in
                move()
                let start = DispatchTime.now().uptimeNanoseconds
                paint(field)
                return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
            }.sorted()
            print(String(
                format: "REEDS %@, %@: %d reeds, median %.2f ms, 95%% %.2f ms",
                name, way, field.reeds.count, all[50], all[95]
            ))
        }
    }

    static func leavePictures(in folder: URL) {
        var loud = ReedField.planted(width: 1080, height: 480)
        for picture in 0..<140 { loud.step(1.0 / 60, level: loudness(Double(picture) / 60)) }
        var lying = loud
        for _ in 0..<120 { lying.step(1.0 / 60, level: 0, phase: .writing) }
        for (name, field) in [("loud", loud), ("lying", lying)] {
            let sheet = Sheet(field, sky: ReedField.sky, scale: 2)
            sheet.paint(field)
            guard let picture = sheet.context.makeImage(),
                  let file = CGImageDestinationCreateWithURL(
                      folder.appending(path: "\(name).png") as CFURL, "public.png" as CFString, 1, nil
                  )
            else { fatalError("no picture") }
            CGImageDestinationAddImage(file, picture, nil)
            CGImageDestinationFinalize(file)
        }
    }

    struct Sheet {
        let context: CGContext
        let page: CGRect
        let scale: Double
        let painter = ReedPainter()

        init(_ field: ReedField, sky: Double, scale: Double) {
            self.scale = scale
            page = CGRect(x: 0, y: 0, width: field.width, height: field.height * (1 + sky))
            context = CGContext(
                data: nil, width: Int(page.width * scale), height: Int(page.height * scale), bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            )!
            context.translateBy(x: 0, y: CGFloat(context.height))
            context.scaleBy(x: scale, y: -scale)
        }

        func paint(_ field: ReedField) {
            guard let pixels = context.data else { return }
            painter.paint(
                field,
                on: .init(pixels, width: context.width, height: context.height, bytesPerRow: context.bytesPerRow),
                at: .init(y: page.height - field.height, scale: scale), in: .init(ReedsBench.paint)
            )
        }

        func draw(_ field: ReedField) {
            context.clear(page)
            context.saveGState()
            context.translateBy(x: 0, y: page.height - field.height)
            field.draw(in: context, paint: ReedsBench.paint)
            context.restoreGState()
        }
    }
}
