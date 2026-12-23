import DictationCore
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

    func testAFieldThatMovesIsPaintedBesideTheMainThread() {
        let easel = Easel()
        let page = Stage()
        defer { page.close() }
        page.show(
            FieldSurface(ink: Bauspiel.Palette.ink) { 60 } picture: { _, _, _ in Told(easel: easel) }
                .frame(width: 370, height: 400)
        )
        Stage.run(until: { easel.beside.withLock { $0 } >= 20 }, 10)
        XCTAssertGreaterThanOrEqual(easel.beside.withLock { $0 }, 20)
        // The first one of a size, so that no page comes without its field.
        XCTAssertLessThanOrEqual(easel.onMain.withLock { $0 }, 2)
    }
}
