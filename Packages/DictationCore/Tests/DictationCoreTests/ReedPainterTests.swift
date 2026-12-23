import CoreGraphics
import XCTest
@testable import DictationCore

final class ReedPainterTests: XCTestCase {
    private let paint = ReedField.Paint(
        ink: CGColor(srgbRed: 0.95, green: 0.94, blue: 0.92, alpha: 1),
        sun: CGColor(srgbRed: 0.85, green: 0.2, blue: 0.15, alpha: 1),
        sunHigh: CGColor(srgbRed: 1, green: 0.4, blue: 0.3, alpha: 1)
    )

    /// A field in the middle of a gust.
    private func windy(_ size: ReedField.Size = .stage, width: Double = 400, height: Double = 180) -> ReedField {
        var field = ReedField.planted(width: width, height: height, size: size)
        for picture in 0..<140 { field.step(1 / 60, level: 0.3 + 0.3 * abs(sin(Double(picture) / 20))) }
        return field
    }

    private func pixels(_ field: ReedField, scale: Double = 2, _ paint: (UnsafeMutableRawPointer, Int, Int) -> Void) -> [UInt8] {
        let width = Int(field.width * scale), height = Int(field.height * scale)
        // Whatever was on the sheet before has to be gone.
        var bytes = [UInt8](repeating: 77, count: width * height * 4)
        bytes.withUnsafeMutableBytes { paint($0.baseAddress!, width, height) }
        return bytes
    }

    private func painted(_ field: ReedField, isMirrored: Bool = false) -> [UInt8] {
        pixels(field) { address, width, height in
            ReedPainter().paint(
                field, on: .init(address, width: width, height: height, bytesPerRow: width * 4),
                at: .init(x: isMirrored ? field.width : 0, scale: 2, isMirrored: isMirrored), in: .init(paint)
            )
        }
    }

    private func drawn(_ field: ReedField) -> [UInt8] {
        pixels(field) { address, width, height in
            let context = CGContext(
                data: address, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            )!
            context.clear(CGRect(x: 0, y: 0, width: width, height: height))
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 2, y: -2)
            field.draw(in: context, paint: paint)
        }
    }

    /// Two ways to smooth an edge never agree on every pixel of it, but nobody
    /// can tell the pictures apart.
    private func assertSame(_ field: ReedField, _ name: String, file: StaticString = #filePath, line: UInt = #line) {
        let apart = zip(painted(field), drawn(field)).map { abs(Int($0) - Int($1)) }
        let average = Double(apart.reduce(0, +)) / Double(apart.count)
        let far = Double(apart.count { $0 > 32 }) / Double(apart.count)
        XCTAssertLessThan(average, 2, name, file: file, line: line)
        XCTAssertLessThan(far, 0.01, name, file: file, line: line)
    }

    func testItPaintsWhatCoreGraphicsDraws() {
        var field = windy()
        assertSame(field, "a voice")
        for _ in 0..<12 { field.step(1 / 60, level: 0, phase: .paused) }
        assertSame(field, "the sun goes down")
        for _ in 0..<120 { field.step(1 / 60, level: 0, phase: .writing) }
        assertSame(field, "lines of writing")
        assertSame(windy(.capsule, width: 72, height: 28), "the capsule")
        var days = ReedField.planted(days: [100, 0, 340, 20, 80, 500, 60], width: 300, height: 120)
        days.stand(level: 0, phase: .listening)
        assertSame(days, "the days")
    }

    /// In Arabic and Hebrew the wind comes from the right.
    func testAMirroredFieldIsTheSameFromTheOtherSide() {
        let field = windy()
        let width = Int(field.width * 2)
        let one = painted(field), other = painted(field, isMirrored: true)
        var most = 0
        for pixel in 0..<one.count / 4 {
            let across = pixel / width * width + (width - 1 - pixel % width)
            for part in 0..<4 { most = max(most, abs(Int(one[pixel * 4 + part]) - Int(other[across * 4 + part]))) }
        }
        XCTAssertLessThanOrEqual(most, 12)
    }

    /// A field that is higher than its sheet, or stands beside it, is cut off.
    func testAFieldThatLeavesItsSheetIsCutOff() {
        let field = windy()
        var bytes = [UInt8](repeating: 0, count: 200 * 60 * 4)
        bytes.withUnsafeMutableBytes { address in
            for (x, y) in [(0.0, 0.0), (0, 90), (0, -90), (-300, 0), (300, 0), (900, 900)] {
                ReedPainter().paint(
                    field, on: .init(address.baseAddress!, width: 200, height: 60, bytesPerRow: 200 * 4),
                    at: .init(x: x, y: y, scale: 1), in: .init(paint)
                )
            }
        }
        XCTAssertTrue(bytes.allSatisfy { $0 == 0 }, "the last one was all outside")
    }

    func testAnEmptyFieldLeavesAClearSheet() {
        XCTAssertTrue(painted(.planted(width: 100, height: 50)).allSatisfy { $0 == 0 })
    }
}
