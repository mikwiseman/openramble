import DictationCore
import IOSurface
@testable import OpenRamble
import SwiftUI
import Synchronization
import XCTest

/// The reeds are drawn up to sixty times a second while a person speaks. Drawn
/// on the main thread they took two thirds of it.
@MainActor
final class StaysFastReedsTests: XCTestCase {
    private final class Easel: Sendable {
        let onMain = Mutex(0), beside = Mutex(0)
        func painted() { Thread.isMainThread ? onMain.withLock { $0 += 1 } : beside.withLock { $0 += 1 } }
    }

    /// Says on which thread it was drawn.
    private struct Told: ReedDrawing {
        let easel: Easel
        func draw(in context: CGContext, paint: ReedField.Paint) { easel.painted() }
    }

    /// How many pictures this machine shows at all.
    @MainActor
    private final class Screen: NSObject {
        private(set) var pictures = 0
        private var clock: CADisplayLink?

        func open() {
            clock = CADisplayLink(target: self, selector: #selector(shown))
            clock?.add(to: .main, forMode: .common)
        }

        func close() { clock?.invalidate() }

        @objc private func shown() { pictures += 1 }
    }

    func testAFieldThatMovesIsPaintedBesideTheMainThread() {
        let easel = Easel(), screen = Screen()
        let page = Stage()
        screen.open()
        defer {
            screen.close()
            page.close()
        }
        page.show(
            FieldSurface(ink: Bauspiel.Palette.ink) { 60 } picture: { _, _, _ in Told(easel: easel) }
                .frame(width: 370, height: 400)
        )
        // A Mac that draws a screen for nobody may show two pictures a second,
        // or three in a minute. At least every second one of them is painted.
        Stage.run(until: { easel.beside.withLock { $0 } >= 20 }, 60)
        let beside = easel.beside.withLock { $0 }
        XCTAssertGreaterThan(beside, 0)
        XCTAssertGreaterThanOrEqual(beside, min(20, screen.pictures / 2), "\(screen.pictures) pictures were shown")
        // The first one of a size, so that no page comes without its field.
        XCTAssertLessThanOrEqual(easel.onMain.withLock { $0 }, 2)
    }

    /// What is on the layer is what `ReedField.draw` paints: the right way up, a
    /// pixel for a pixel, in the right colours, and from the right in Hebrew.
    func testTheFieldOnTheScreenIsTheFieldThatIsDrawn() throws {
        // With the sky over it 238 points, which no screen rounds.
        var field = ReedField.planted(width: 300, height: 200)
        for picture in 0..<140 { field.step(1 / 60, level: 0.3 + 0.3 * abs(sin(Double(picture) / 20))) }
        for scale in [2.0, 3] {
            for (scheme, direction) in [(ColorScheme.light, LayoutDirection.leftToRight), (.dark, .rightToLeft)] {
                let page = Stage()
                defer { page.close() }
                page.show(
                    FieldSurface(ink: Bauspiel.Palette.ink, sky: ReedField.sky, sun: Bauspiel.Palette.live) { 60 } picture: { _, _, _ in field }
                        .frame(width: 300, height: 238)
                        .environment(\.colorScheme, scheme).environment(\.layoutDirection, direction)
                )
                let layer = try XCTUnwrap(page.find(FieldLayer.self))
                XCTAssertNotNil(layer.layer.contents, "it is there with the page")
                layer.traitOverrides.displayScale = scale
                Stage.run(1)
                let surface = try XCTUnwrap(layer.layer.contents as? IOSurface)
                let width = Int((layer.bounds.width * scale).rounded(.up)), height = Int((layer.bounds.height * scale).rounded(.up))
                XCTAssertEqual([surface.width, surface.height], [width, height])

                var environment = EnvironmentValues()
                environment.colorScheme = scheme
                var paint = ReedField.Paint(
                    ink: Bauspiel.Palette.ink.resolve(in: environment).cgColor,
                    sun: Bauspiel.Palette.live.resolve(in: environment).cgColor,
                    sunHigh: Bauspiel.Brand.dot.resolve(in: environment).cgColor
                )
                paint.isAlone = true
                var drawn = [UInt8](repeating: 0, count: width * height * 4)
                try drawn.withUnsafeMutableBytes { bytes in
                    let canvas = try XCTUnwrap(CGContext(
                        data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                        space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                    ))
                    canvas.translateBy(x: 0, y: CGFloat(height))
                    canvas.scaleBy(x: scale, y: -scale)
                    canvas.translateBy(x: direction == .rightToLeft ? layer.bounds.width : 0, y: layer.bounds.height - 200)
                    if direction == .rightToLeft { canvas.scaleBy(x: -1, y: 1) }
                    field.draw(in: canvas, paint: paint)
                }

                surface.lock(options: .readOnly, seed: nil)
                let shown = surface.baseAddress.assumingMemoryBound(to: UInt8.self)
                var sum = 0, far = 0, inked = 0
                for row in 0..<height {
                    for part in 0..<width * 4 {
                        let one = Int(shown[row * surface.bytesPerRow + part]), other = Int(drawn[row * width * 4 + part])
                        sum += abs(one - other)
                        if abs(one - other) > 32 { far += 1 }
                        if other > 32 { inked += 1 }
                    }
                }
                surface.unlock(options: .readOnly, seed: nil)
                let name = "\(scale) pixels, \(scheme), \(direction)"
                XCTAssertGreaterThan(inked, drawn.count / 20, "there is something to compare, \(name)")
                XCTAssertLessThan(Double(sum) / Double(drawn.count), 2, name)
                XCTAssertLessThan(Double(far) / Double(drawn.count), 0.01, name)
            }
        }
    }

    /// A phone that is turned stretches the last picture until the next one is
    /// there, and a field that comes to rest keeps its picture.
    func testThereIsAPictureInEverySizeAndAtRest() throws {
        var field = ReedField.planted(width: 300, height: 160)
        for _ in 0..<140 { field.step(1 / 60, level: 0.5) }
        let page = Stage(), room = Room()
        defer { page.close() }
        page.show(RoomPage(room: room, field: field))
        Stage.run(0.3)
        let layer = try XCTUnwrap(page.find(FieldLayer.self))
        for (width, height) in [(360.0, 120.0), (200, 300)] {
            (room.width, room.height) = (width, height)
            page.draw()
            XCTAssertNotNil(layer.layer.contents)
            Stage.run(0.5)
            let surface = try XCTUnwrap(layer.layer.contents as? IOSurface)
            XCTAssertEqual(layer.bounds.size, CGSize(width: width, height: height))
            XCTAssertEqual(Double(surface.width), width * layer.traitCollection.displayScale, accuracy: 1)
            XCTAssertEqual(Double(surface.height), height * layer.traitCollection.displayScale, accuracy: 1)
        }
        room.pictures = 0
        Stage.run(0.5)
        XCTAssertNotNil(layer.layer.contents, "it stands")
    }

    /// A keyboard has little memory: a field that moves needs three pictures,
    /// and one that is gone keeps none. Only the last on the screen may stay
    /// there a moment.
    func testItsPicturesAreLetGo() throws {
        final class Seen { weak var surface: IOSurface?; init(_ surface: IOSurface) { self.surface = surface } }
        var seen: [IOSurfaceID: Seen] = [:]
        func left() -> Int { autoreleasepool { seen.values.count { $0.surface != nil } } }
        var field = ReedField.planted(width: 132, height: 36, size: .capsule)
        for _ in 0..<140 { field.step(1 / 60, level: 0.5) }
        for _ in 0..<5 {
            try autoreleasepool {
                let page = Stage(), room = Room()
                (room.width, room.height) = (132, 36)
                page.show(RoomPage(room: room, field: field))
                let layer = try XCTUnwrap(page.find(FieldLayer.self))
                Stage.run(until: {
                    autoreleasepool {
                        if let surface = layer.layer.contents as? IOSurface { seen[surface.surfaceID] = Seen(surface) }
                    }
                    return false
                }, 1)
                page.close()
            }
        }
        Stage.run(1)
        // The number of one that was let go is given to a new one.
        XCTAssertGreaterThanOrEqual(seen.count, 2, "they moved")
        XCTAssertLessThanOrEqual(left(), 3, "of \(seen.count)")
    }
}

@MainActor @Observable
private final class Room {
    var width = 300.0
    var height = 160.0
    var pictures = 60
}

private struct RoomPage: View {
    let room: Room
    let field: ReedField

    var body: some View {
        let pictures = room.pictures
        FieldSurface(ink: Bauspiel.Palette.ink) { pictures } picture: { _, _, _ in field }
            .frame(width: room.width, height: room.height)
    }
}
