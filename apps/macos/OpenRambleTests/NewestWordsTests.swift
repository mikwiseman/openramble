import AppKit
import CoreText
import SwiftUI
import XCTest

/// What the capsule draws of the words while they are spoken, read from the
/// picture itself.
@MainActor
final class NewestWordsTests: XCTestCase {
    private let width = 360, margin = 16
    /// How far the dots stay from the capsule's edge, whose line is 1.5 points
    /// of it, and from the words.
    private let fromEdge = 6.0, fromWords = 2.0...4.0

    override class func setUp() {
        super.setUp()
        // The test bundle carries no fonts: register the one the app ships.
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        CTFontManagerRegisterFontsForURL(root.appending(path: "design/fonts/Onest.ttf") as CFURL, .process, nil)
    }

    /// "…" says that older words have gone. It hangs beside the first line, on
    /// its baseline, nearer to the words than to the capsule's edge.
    func testTheDotsStandClearOfTheEdgeAndOfTheWords() throws {
        let picture = try draw("xxx\nxxx\nxxx")
        let dots = try XCTUnwrap(picture.ink(in: 0..<margin))
        XCTAssertGreaterThanOrEqual(dots.minX, fromEdge)
        XCTAssertTrue(fromWords.contains(CGFloat(margin) - dots.maxX), "\(dots)")
        let firstLine = try XCTUnwrap(picture.ink(in: margin..<width, above: picture.height / 2))
        XCTAssertEqual(dots.maxY, firstLine.maxY, accuracy: 1)
    }

    func testTheDotsComeOnlyWhenWordsAreLeftOut() throws {
        XCTAssertNil(try draw("xxx").ink(in: 0..<margin))
        XCTAssertNil(try draw("xxx\nxxx").ink(in: 0..<margin))
    }

    /// Nothing moves to make room for the dots.
    func testTheWordsStayWhereTheyAreWhenTheDotsCome() throws {
        let without = try draw("second line\nthird"), with = try draw("first\nsecond line\nthird")
        XCTAssertEqual(with.height, without.height)
        XCTAssertEqual(with.columns(margin..<width), without.columns(margin..<width))
    }

    /// Hebrew begins at the right, and so do its dots, whatever language the
    /// app itself speaks. English words keep theirs at the left.
    func testTheDotsStandWhereTheWordsBegin() throws {
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            let hebrew = try draw("אבג\nאבג\nאבג", in: direction)
            let dots = try XCTUnwrap(hebrew.ink(in: (width - margin)..<width), "app \(direction)")
            XCTAssertGreaterThanOrEqual(CGFloat(width) - dots.maxX, fromEdge)
            XCTAssertTrue(fromWords.contains(dots.minX - CGFloat(width - margin)), "\(dots)")
            XCTAssertNil(hebrew.ink(in: 0..<margin), "app \(direction)")
            XCTAssertNotNil(try draw("xxx\nxxx\nxxx", in: direction).ink(in: 0..<margin), "app \(direction)")
        }
    }

    private func draw(_ words: String, in direction: LayoutDirection = .leftToRight) throws -> Drawing {
        let onest = CTFontCreateWithName(Bauspiel.Typography.labelFace as CFString, 11, nil)
        XCTAssertEqual(CTFontCopyFamilyName(onest) as String, "Onest",
                       "design/fonts/Onest.ttf is not registered: the words are drawn in another font and nothing measured here counts")
        let view = NewestWords(words: words, margin: CGFloat(margin))
            .frame(width: CGFloat(width))
            .background(Color.white)
            .environment(\.layoutDirection, direction)
            .environment(\.colorScheme, .light)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        return try Drawing(XCTUnwrap(renderer.cgImage))
    }
}

/// A picture drawn at two pixels a point, measured in points.
private struct Drawing {
    private let grey: [UInt8]
    private let across: Int
    private let down: Int
    var height: Int { down / 2 }

    init(_ image: CGImage) throws {
        across = image.width
        down = image.height
        var pixels = [UInt8](repeating: 255, count: across * down)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let canvas = CGContext(
                data: bytes.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            canvas.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        guard drawn else { throw CocoaError(.coderInvalidValue) }
        grey = pixels
    }

    /// The box around everything drawn in these columns, or nil on bare ground.
    func ink(in columns: Range<Int>, above bottom: Int? = nil) -> CGRect? {
        var box: CGRect?
        let last = min(down, (bottom ?? height) * 2)
        let left = columns.lowerBound * 2
        let right = min(across, columns.upperBound * 2)
        for y in 0..<last {
            for x in left..<right where grey[y * across + x] < 200 {
                let dot = CGRect(x: Double(x) / 2, y: Double(y) / 2, width: 0.5, height: 0.5)
                box = box?.union(dot) ?? dot
            }
        }
        return box
    }

    func columns(_ columns: Range<Int>) -> [UInt8] {
        let left = columns.lowerBound * 2
        let right = columns.upperBound * 2
        var found: [UInt8] = []
        for y in 0..<down {
            let row = y * across
            found.append(contentsOf: grey[(row + left)..<(row + right)])
        }
        return found
    }
}
