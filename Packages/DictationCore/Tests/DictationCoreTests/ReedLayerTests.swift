import CoreGraphics
import XCTest
@testable import DictationCore

/// Layered reed drawing, treading, and sun placement used when guests stand
/// inside the field.
final class ReedLayerTests: XCTestCase {
    private let paint = ReedField.Paint(
        ink: CGColor(srgbRed: 0.1, green: 0.1, blue: 0.12, alpha: 1),
        sun: CGColor(srgbRed: 0.85, green: 0.2, blue: 0.15, alpha: 1),
        sunHigh: CGColor(srgbRed: 1, green: 0.4, blue: 0.3, alpha: 1)
    )

    private func grownField(width: Double = 320, height: Double = 180) -> ReedField {
        var field = ReedField.planted(width: width, height: height, size: .stage, seed: 11)
        for _ in 0..<80 { field.step(1.0 / 60.0, level: 0.4, phase: .listening) }
        return field
    }

    private func pixels(_ field: ReedField, scale: Double = 2, _ render: (UnsafeMutableRawPointer, Int, Int) -> Void) -> [UInt8] {
        let width = Int(field.width * scale)
        let height = Int(field.height * scale)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { render($0.baseAddress!, width, height) }
        return bytes
    }

    private func painted(_ field: ReedField, layer: ReedField.Layer) -> [UInt8] {
        pixels(field) { address, width, height in
            ReedPainter().paint(
                field,
                on: .init(address, width: width, height: height, bytesPerRow: width * 4),
                at: .init(scale: 2),
                in: .init(paint),
                layer: layer
            )
        }
    }

    private func drawn(_ field: ReedField, layer: ReedField.Layer) -> [UInt8] {
        pixels(field) { address, width, height in
            let context = CGContext(
                data: address, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            )!
            context.clear(CGRect(x: 0, y: 0, width: width, height: height))
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 2, y: -2)
            var alone = paint
            alone.isAlone = true
            field.draw(in: context, paint: alone, layer: layer)
        }
    }

    /// BGRA bytes from `premultipliedFirst | byteOrder32Little`: red is byte 2, green is byte 1.
    private func redPixels(in bgra: [UInt8]) -> Int {
        stride(from: 0, to: bgra.count, by: 4).filter { bgra[$0 + 2] > 180 && bgra[$0 + 1] < 90 }.count
    }

    private func alphaPixels(in bgra: [UInt8]) -> Int {
        stride(from: 0, to: bgra.count, by: 4).filter { bgra[$0 + 3] > 20 }.count
    }

    func testFarAndNearLayersMatchBetweenPainterAndCoreGraphics() {
        let field = grownField()
        for layer in [ReedField.Layer.far, .near] {
            let one = painted(field, layer: layer)
            let other = drawn(field, layer: layer)
            let apart = zip(one, other).map { abs(Int($0) - Int($1)) }
            let average = Double(apart.reduce(0, +)) / Double(apart.count)
            let far = Double(apart.count { $0 > 32 }) / Double(apart.count)
            XCTAssertLessThan(average, 2, "layer \(layer)")
            XCTAssertLessThan(far, 0.01, "layer \(layer)")
        }
    }

    func testFarLayerContainsOnlyDepthsZeroAndOneAndNearLayerOnlyDepthTwo() {
        XCTAssertTrue(ReedField.Layer.all.holds(0))
        XCTAssertTrue(ReedField.Layer.all.holds(1))
        XCTAssertTrue(ReedField.Layer.all.holds(2))
        XCTAssertTrue(ReedField.Layer.far.holds(0))
        XCTAssertTrue(ReedField.Layer.far.holds(1))
        XCTAssertFalse(ReedField.Layer.far.holds(2))
        XCTAssertFalse(ReedField.Layer.near.holds(0))
        XCTAssertFalse(ReedField.Layer.near.holds(1))
        XCTAssertTrue(ReedField.Layer.near.holds(2))

        // Verify the actual pixel output of `.far` and `.near` against fields
        // filtered independently by `reed.depth` and drawn with `.all`.
        let field = grownField()
        var farOnly = field
        farOnly.reeds = field.reeds.filter { $0.depth == 0 || $0.depth == 1 }
        var nearOnly = field
        nearOnly.reeds = field.reeds.filter { $0.depth == 2 }

        XCTAssertFalse(farOnly.reeds.isEmpty)
        XCTAssertFalse(nearOnly.reeds.isEmpty)
        XCTAssertEqual(drawn(field, layer: .far), drawn(farOnly, layer: .all))
        XCTAssertEqual(painted(field, layer: .far), painted(farOnly, layer: .all))

        // `.near` never draws the sun, so compare against `nearOnly` painted without a sun.
        var noSun = paint
        noSun.sun = nil
        noSun.sunHigh = nil
        let expectedNearDrawn = pixels(nearOnly) { address, width, height in
            let context = CGContext(
                data: address, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            )!
            context.clear(CGRect(x: 0, y: 0, width: width, height: height))
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 2, y: -2)
            var alone = noSun
            alone.isAlone = true
            nearOnly.draw(in: context, paint: alone, layer: .all)
        }
        let expectedNearPainted = pixels(nearOnly) { address, width, height in
            ReedPainter().paint(
                nearOnly,
                on: .init(address, width: width, height: height, bytesPerRow: width * 4),
                at: .init(scale: 2),
                in: .init(noSun),
                layer: .all
            )
        }
        XCTAssertEqual(drawn(field, layer: .near), expectedNearDrawn)
        XCTAssertEqual(painted(field, layer: .near), expectedNearPainted)
        XCTAssertNotEqual(drawn(field, layer: .far), drawn(field, layer: .near))
    }

    func testOnlyFarLayerPaintsTheSun() {
        let field = grownField()
        let far = drawn(field, layer: .far)
        let near = drawn(field, layer: .near)
        XCTAssertGreaterThan(redPixels(in: far), 200)
        XCTAssertEqual(redPixels(in: near), 0, "the near reeds stand in front of guests and carry no sun")
        XCTAssertGreaterThan(alphaPixels(in: near), 500)
    }

    func testTreadingShortensReedsAndRestoresOriginalHeight() {
        var field = grownField()
        let before = drawn(field, layer: .all)

        field.tread { _ in 0.25 }
        let trodden = drawn(field, layer: .all)
        let half = before.count / 2
        let upperBefore = alphaPixels(in: Array(before.prefix(half)))
        let upperTrodden = alphaPixels(in: Array(trodden.prefix(half)))
        XCTAssertLessThan(upperTrodden, upperBefore)

        field.tread { _ in 1.0 }
        let restored = drawn(field, layer: .all)
        XCTAssertEqual(restored, before)
    }

    func testSetSunDownHidesSunUntilListeningRaisesItAgain() {
        var field = grownField()
        XCTAssertGreaterThan(redPixels(in: drawn(field, layer: .far)), 200)

        field.setSun(down: 1)
        XCTAssertEqual(field.down, 1)
        XCTAssertEqual(redPixels(in: drawn(field, layer: .far)), 0)

        for _ in 0..<40 { field.step(1.0 / 60.0, level: 0, phase: .listening) }
        XCTAssertLessThan(field.down, 0.1)
        XCTAssertGreaterThan(redPixels(in: drawn(field, layer: .far)), 200)
    }
}
