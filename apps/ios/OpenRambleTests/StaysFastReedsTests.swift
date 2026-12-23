import DictationCore
@testable import OpenRamble
import SwiftUI
import UIKit
import XCTest

/// The reeds are drawn sixty times a second while a person speaks.
@MainActor
final class StaysFastReedsTests: XCTestCase {
    /// A second of them held the main thread for two thirds of a second. They
    /// are painted beside it, and nobody can see that they are.
    func testTheReedsArePaintedBesideTheMainThreadAndLookTheSame() throws {
        let motion = ReedMotion(size: .stage)
        motion.turn(to: .listening)
        motion.level = 0.8
        for step in 0..<120 { motion.move(width: 370, height: 400, at: Double(step) / 60) }
        let field = try XCTUnwrap(motion.field)
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            let page = Stage()
            defer { page.close() }
            page.show(
                FieldSurface(ink: Bauspiel.Palette.ink, sky: motion.sky, hasSun: true) { 0 } picture: { _, _, _ in field }
                    .frame(width: 370, height: 400 * (1 + motion.sky))
                    .environment(\.layoutDirection, direction)
            )
            Stage.run(0.3)
            let reeds = try XCTUnwrap(page.find(FieldLayer.self))
            XCTAssertTrue(reeds.layer.drawsAsynchronously)
            let beside = try picture(of: reeds)
            reeds.layer.drawsAsynchronously = false
            reeds.setNeedsDisplay()
            Stage.run(0.3)
            let before = try picture(of: reeds)
            XCTAssertGreaterThan(Set(before).count, 50, "there is something to compare")
            let most = zip(beside, before).lazy.map { abs(Int($0) - Int($1)) }.max() ?? 0
            XCTAssertLessThanOrEqual(most, 2, "of 255, \(direction)")
        }
    }

    private func picture(of view: UIView) throws -> [UInt8] {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        let image = try XCTUnwrap(UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { canvas in
            UIColor.white.setFill()
            canvas.fill(view.bounds)
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }.cgImage)
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        bytes.withUnsafeMutableBytes { room in
            CGContext(
                data: room.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return bytes
    }
}
